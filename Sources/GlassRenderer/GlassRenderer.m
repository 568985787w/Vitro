#import "GlassRenderer.h"
#import "GRMaps.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>

// Private selectors, declared on NSObject so they can be sent to objects created by name.
// Receivers are typed NSObject * (not id) to avoid clashes with same-named public methods.
typedef void (*StepsSetter)(const intptr_t *, void * __attribute__((swift_context))) __attribute__((swiftcall));
@interface NSObject (ICRPrivate)
- (id)initWithName:(NSString *)name withSize:(CGSize)size atScale:(double)scale;
- (void)addLayer:(id)layer;
- (void)setFrame:(CGRect)frame;
- (void)setImage:(CGImageRef)image;
- (void)setSvgDocumentURL:(NSURL *)url;
- (void)setColor:(CGColorRef)color;
- (void)setGradient:(id)gradient;
- (void)setColors:(NSArray *)colors andStops:(NSArray *)stops;
- (void)setGradientStartPoint:(CGPoint)point;
- (void)setGradientEndPoint:(CGPoint)point;
- (void)setGradientType:(NSInteger)type;
- (void)setAppearance:(NSString *)name;
- (void)setCGColor:(CGColorRef)color;
- (void)setScale:(double)value;
- (void)setOpacity:(double)value;
- (void)setBlendMode:(int)value;
- (void)setHasLightingEffects:(BOOL)value;
- (void)setGathersSpecularByElement:(BOOL)value;
- (void)setHasSpecular:(BOOL)value;
- (void)setShadowStyle:(NSInteger)value;
- (void)setShadowOpacity:(double)value;
- (void)setTranslucency:(double)value;
- (void)setBlurStrength:(double)value;
- (void)setRefractionHeight:(double)value;
- (void)setRefractionStrength:(double)value;
- (void)setNeedsSynchronousUpdate:(BOOL)value;
- (void)setRendersAsynchronously:(BOOL)value;
- (id)initWithSize:(CGSize)size scale:(NSInteger)scale deviceClass:(NSInteger)deviceClass appearance:(NSUInteger)appearance renderingMode:(id)mode;
- (void)setDesignGeneration:(NSInteger)value;
- (void)setUseLegacyInsetting:(id)value;
- (id)finalizedIconWithDescriptor:(id)descriptor error:(NSError **)error;
- (CGImageRef)renderedFullBleedIconWithConfiguration:(id)configuration;
- (CGImageRef)renderedIconWithConfiguration:(id)configuration;
- (void)setSpecularPlacement:(NSInteger)value;
+ (id)clear;
+ (id)tintWithRed:(double)r green:(double)g blue:(double)b alpha:(double)a;
- (void)setCanvasSize:(CGSize)size;
- (void)setChicletDropShadow:(NSNumber *)value;
- (void)setRelativeIconInset:(NSNumber *)value;
- (void)setEffectsAreEnabled:(BOOL)value;
- (void)setLightAngle:(double)value;
- (void)setLightIntensity:(double)value;
+ (id)color;
+ (id)currentEnvironment;
- (id)infoString;
- (id)initWithFinalizedIcon:(id)icon;
- (void)setLightAngle:(double)value;
- (void)setLightIntensity:(double)value;
@end

@implementation GRLayer {
    CGImageRef _image;
    CGColorRef _fillColor;
}
- (instancetype)init {
    if ((self = [super init])) { _opacity = 1; _glass = YES; _blendMode = 0; _gradientStart = CGPointMake(0.5, 0); _gradientEnd = CGPointMake(0.5, 1); }
    return self;
}
- (CGImageRef)image { return _image; }
- (void)setImage:(CGImageRef)image {
    if (image == _image) return;
    CGImageRelease(_image);
    _image = CGImageRetain(image);
}
- (CGColorRef)fillColor { return _fillColor; }
- (void)setFillColor:(CGColorRef)color {
    if (color == _fillColor) return;
    CGColorRelease(_fillColor);
    _fillColor = CGColorRetain(color);
}
- (void)dealloc { CGImageRelease(_image); CGColorRelease(_fillColor); }
@end

@implementation GRGroup
- (instancetype)init {
    if ((self = [super init])) {
        _layers = @[]; _glass = YES; _specular = YES; _shadowStyle = 3; _shadowOpacity = 0.5;
        _translucency = 0.5; _blur = 0.2; _refractionHeight = 0.5; _refractionStrength = 0.5; _opacity = 1; _individualLighting = YES;
    }
    return self;
}
@end

@implementation GRScene
- (instancetype)init {
    if ((self = [super init])) { _groups = @[]; _lightIntensity = 1; _steps = GRStepsAll; _designGeneration = 27; _region = CGRectNull; }
    return self;
}
- (void)setTintColor:(CGColorRef)color {
    if (color == _tintColor) return;
    CGColorRelease(_tintColor);
    _tintColor = CGColorRetain(color);
}
- (void)setCompositingSpace:(CGColorSpaceRef)space {
    if (space == _compositingSpace) return;
    CGColorSpaceRelease(_compositingSpace);
    _compositingSpace = CGColorSpaceRetain(space);
}
- (void)setBackdrop:(CGImageRef)image {
    if (image == _backdrop) return;
    CGImageRelease(_backdrop);
    _backdrop = CGImageRetain(image);
}
- (void)dealloc { CGColorRelease(_tintColor); CGImageRelease(_backdrop); CGColorSpaceRelease(_compositingSpace); }
@end

@interface GRRenderer ()
+ (BOOL)finalize:(GRScene *)scene finalized:(NSObject **)outFinalized configuration:(NSObject **)outConfiguration;
+ (BOOL)drawsLive:(GRScene *)scene;
+ (CGImageRef)renderLive:(NSObject *)finalized configuration:(NSObject *)configuration scene:(GRScene *)scene CF_RETURNS_RETAINED;
+ (CGImageRef)renderLiveAgain:(GRScene *)scene CF_RETURNS_RETAINED;
@end

/// One icon drawn off screen: its layers, the renderer and the texture it draws into. Several are kept (translucency
/// fades and crossings render more than one scene; the canvas and the exploded view's plate render on their own queues).
@interface GRLiveIcon : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) NSArray *images;
@property (nonatomic, strong) CALayer *root, *plate;
@property (nonatomic, strong) CARenderer *renderer;
@property (nonatomic, strong) id<MTLBuffer> buffer;
@property (nonatomic) size_t width, height, row;
@property (nonatomic) CGColorSpaceRef space;   // what it composites in (extended), the image's space
@end
@implementation GRLiveIcon
- (void)dealloc { CGColorSpaceRelease(_space); }
@end

static StepsSetter gStepsSetter;
static Ivar gConfigStorage;

/// GRMaps: told before and after each scene is finalized (GRMaps.h).
static void (^gFinalizeObserver)(GRScene *, BOOL);
void GRSetFinalizeObserver(void (^observer)(GRScene *, BOOL)) { gFinalizeObserver = [observer copy]; }

#pragma mark - A part of the canvas

// The finalized icon draws itself with RenderBox: `-[RBDevice renderImageInRect:options:renderer:]`, the rectangle the
// whole canvas and the renderer block the icon's drawing into a display list. A part of the canvas is that call with the
// part's rectangle instead (the drawing unchanged): set for one call on this thread by `renderScene` (`GRScene.region`).
// VITRO_RBLOG=1 prints each call's rectangle and options.
static _Thread_local CGRect gRegionRect;
static _Thread_local BOOL gRegionSet;
typedef CGImageRef (*GRRenderImageIMP)(id, SEL, CGRect, NSDictionary *, id);
static GRRenderImageIMP gRenderImage;

static CGImageRef GRRenderImageInRect(id self, SEL _cmd, CGRect rect, NSDictionary *options, id renderer) {
    CGRect used = rect;
    if (gRegionSet) used = CGRectOffset(gRegionRect, rect.origin.x, rect.origin.y);
    if (getenv("VITRO_RBLOG")) NSLog(@"RBDevice renderImageInRect %@ -> %@ options %@", NSStringFromRect(rect), NSStringFromRect(used), options);
    return gRenderImage(self, _cmd, used, options, renderer);
}

static BOOL GRRegionHook(void) {
    static BOOL ok;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class c = NSClassFromString(@"RBDevice");
        Method m = c ? class_getInstanceMethod(c, @selector(renderImageInRect:options:renderer:)) : NULL;
        if (!m) return;
        gRenderImage = (GRRenderImageIMP)method_setImplementation(m, (IMP)GRRenderImageInRect);
        ok = YES;
    });
    return ok;
}

@implementation GRRenderer

+ (BOOL)canRenderRegion { return GRRegionHook(); }

/// The renderer's mode object. Tint takes the colour's Display P3 components and an alpha, as Icon Composer passes them
/// (measured: ictool's TintedLight/Dark match the spectrum colour's P3 components exactly, not its sRGB ones).
+ (id)renderingMode:(GRScene *)scene {
    Class modes = NSClassFromString(@"ICRRenderingMode");
    switch (scene.mode) {
    case GRModeClear: return [modes clear];
    case GRModeTint: {
        CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
        CGColorRef c = scene.tintColor ? CGColorCreateCopyByMatchingToColorSpace(p3, kCGRenderingIntentDefault, scene.tintColor, NULL) : NULL;
        CGColorSpaceRelease(p3);
        const CGFloat *k = c ? CGColorGetComponents(c) : NULL;
        id mode = k ? [modes tintWithRed:k[0] green:k[1] blue:k[2] alpha:k[3]] : [modes tintWithRed:1 green:1 blue:1 alpha:1];
        if (c) CGColorRelease(c);
        return mode;
    }
    default: return [modes color];
    }
}

+ (NSString *)loadProblem {
    static NSString *problem;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // RenderBox draws a pipeline it has not compiled yet with its generic "uber" shader and compiles the specialised
        // one in the background: the first renders in a process came out up to 2 levels different from the later ones
        // (Tips Tinted Dark: renders 1-3 each their own result, then the same), and under load, or with renders on
        // several threads, which renders those were changed from run to run. Invisible layers then left noise-only
        // planes in the exploded view's Clear/Tinted (each plane is what changed between two renders). With the
        // specialised shaders only: one result every time (24 renders, 6 at once), no slower (first render 27 vs 47 ms,
        // a turning 3D view the same). The price: ictool renders once per process, so it gets the mixed first render,
        // which Vitro's exports matched exactly in Clear and Tinted (0.00 levels); now 0.01-0.05 off on average, the
        // same at most. (RB_UBER_SHADER=3, the generic shader for everything, is also repeatable and matches ictool as
        // the first render did, but every render took 16 instead of 12 ms.) Not overridden when set, so
        // RB_UBER_SHADER=1 compares. The app also sets it in Info.plist, before anything in AppKit could start RenderBox.
        setenv("RB_UBER_SHADER", "0", 0);
        if (!dlopen("/System/Library/PrivateFrameworks/IconRendering.framework/IconRendering", RTLD_NOW | RTLD_GLOBAL)) {
            problem = [NSString stringWithFormat:@"IconRendering 无法加载：%s", dlerror()];
            return;
        }
        gStepsSetter = (StepsSetter)dlsym(RTLD_DEFAULT, "$s13IconRendering19GlobalConfigurationV07enabledB5StepsAC0bF0Vvs");
        gConfigStorage = class_getInstanceVariable(NSClassFromString(@"ICRGlobalConfiguration"), "globalConfiguration");
        if (!gStepsSetter || !gConfigStorage) {
            problem = @"系统里的 IconRendering 与本工具不兼容（找不到渲染步骤接口）";
            return;
        }
        for (NSString *name in @[@"CUIMutableNamedIconLayerStack", @"CUIMutableNamedIconLayerGroup", @"CUIMutableNamedLayerImage",
                                 @"CUIMutableNamedColor", @"ICRFinalizationDescriptor", @"ICRRenderingMode"]) {
            if (!NSClassFromString(name)) { problem = [@"缺少私有类：" stringByAppendingString:name]; return; }
        }
    });
    return problem;
}

+ (NSString *)environmentInfo {
    if ([self loadProblem]) return @"unavailable";
    return [[NSClassFromString(@"ICREnvironment") currentEnvironment] infoString] ?: @"unknown";
}

/// A layer's gradient as the renderer takes it: two colours, linear (type 1, as Icon Composer's compiled icons; type 0
/// with two colours draws the first), or one colour of type 0, an automatic gradient whose other colour the renderer
/// derives (how actool compiles "Use Automatic Color").
static NSObject *GRLayerGradient(GRLayer *l) {
    NSObject *gradient = [[NSClassFromString(@"CUIMutableNamedGradient") alloc] init];
    BOOL automatic = l.gradientColors.count == 1;
    [gradient setColors:l.gradientColors andStops:automatic ? @[@0] : @[@0, @1]];
    [gradient setGradientStartPoint:l.gradientStart];
    [gradient setGradientEndPoint:l.gradientEnd];
    [gradient setGradientType:automatic ? 0 : 1];
    return gradient;
}

/// The scene as the renderer's finalized icon, and the configuration it is drawn with (light, steps, canvas size).
+ (BOOL)finalize:(GRScene *)scene finalized:(NSObject **)outFinalized configuration:(NSObject **)outConfiguration {
    CGSize pixels = scene.pixelSize;
    NSObject *stack = [[NSClassFromString(@"CUIMutableNamedIconLayerStack") alloc] initWithName:@"vitro" withSize:pixels atScale:1];
    NSObject *fill;
    NSArray *plate = scene.plateColors;
    if (plate.count == 1 && scene.plateSolid) {
        fill = [[NSClassFromString(@"CUIMutableNamedColor") alloc] init];
        [(id)fill setCGColor:(__bridge CGColorRef)plate[0]];
    } else if (plate.count > 0) {
        BOOL automatic = plate.count == 1;
        NSObject *gradient = [[NSClassFromString(@"CUIMutableNamedGradient") alloc] init];
        [gradient setColors:plate andStops:automatic ? @[@0] : @[@0, @1]];
        [gradient setGradientStartPoint:CGPointMake(0.5, 0)];
        [gradient setGradientEndPoint:CGPointMake(0.5, 1)];
        [gradient setGradientType:automatic ? 0 : 1];
        fill = gradient;
    } else {
        fill = [[NSClassFromString(@"CUIMutableNamedColor") alloc] init];
        CGColorRef clear = CGColorCreateGenericRGB(0, 0, 0, 0);
        [(id)fill setCGColor:clear]; CGColorRelease(clear);
    }
    [stack addLayer:fill]; // CoreUI expects an icon-plate fill first; the step mask leaves it out of the image
    // A Dark plate is the icon's own Dark background only in a stack marked as Dark, as a compiled icon's Dark stack is.
    // Unmarked, the renderer takes the icon for one without a Dark version and draws System Dark over any plate
    // (against ictool: a red Dark background 55.20 → 0.14 grey levels, System Light 150.30 → 0.33).
    if (scene.dark && plate.count > 0) [(id)stack setAppearance:@"NSAppearanceNameDarkAqua"];

    for (GRGroup *g in scene.groups) {
        NSObject *group = [[NSClassFromString(@"CUIMutableNamedIconLayerGroup") alloc] init];
        [group setOpacity:g.opacity];
        [group setBlendMode:g.blendMode];
        [group setHasLightingEffects:g.glass];
        [group setGathersSpecularByElement:g.individualLighting];
        [group setHasSpecular:g.specular];
        [group setSpecularPlacement:g.specularPlacement];
        [group setShadowStyle:g.shadowStyle];
        [group setShadowOpacity:g.shadowOpacity];
        [group setTranslucency:g.translucency];
        [group setBlurStrength:g.blur];
        [group setRefractionHeight:g.refractionHeight];
        [group setRefractionStrength:g.refractionStrength];
        for (GRLayer *l in g.layers) {
            if (l.svgURL) {
                NSObject *layer = [[NSClassFromString(@"CUIMutableNamedLayerVectorSVGImage") alloc] init];
                [layer setScale:1];
                [layer setSvgDocumentURL:l.svgURL];
                [layer setOpacity:l.opacity];
                [layer setFrame:l.frame];
                [layer setHasLightingEffects:l.glass];
                [layer setBlendMode:l.blendMode];
                if (l.fillColor) [layer setColor:l.fillColor];
                if (l.gradientColors.count) [layer setGradient:GRLayerGradient(l)];
                [group addLayer:layer];
                continue;
            }
            if (!l.image) continue;
            NSObject *layer = [[NSClassFromString(@"CUIMutableNamedLayerImage") alloc] init];
            [layer setScale:1];
            [layer setImage:l.image];
            // The image is the shape; the renderer fills it, alpha and all (a partly transparent fill, see RenderEngine).
            if (l.fillColor) [layer setColor:l.fillColor];
            if (l.gradientColors.count) [layer setGradient:GRLayerGradient(l)];
            [layer setOpacity:l.opacity];
            [layer setFrame:l.frame];
            [layer setHasLightingEffects:l.glass];
            [layer setBlendMode:l.blendMode];
            [group addLayer:layer];
        }
        [stack addLayer:group];
    }

    NSObject *descriptor = [[NSClassFromString(@"ICRFinalizationDescriptor") alloc] initWithSize:pixels scale:1 deviceClass:scene.deviceClass
        appearance:scene.dark ? 1 : 0
        renderingMode:[GRRenderer renderingMode:scene]];
    // The descriptor takes an enum, not the year: 1 = generation 26, 2 = generation 27 (0 and anything else also
    // render as 27). Measured: passing 26 or 27 gave identical pixels; 1 gives 26's full rim and ignores refraction.
    [descriptor setDesignGeneration:scene.designGeneration == 26 ? 1 : 2];
    // Unset (nil), the renderer insets the layers the old way, rounded to whole pixels: at 16 px the artwork moved by up
    // to a pixel and came out soft, and 1024 px got isolated rim-light specks (110 on Icon-Composer). Icon Composer
    // builds its icon on its own 1024-point canvas, with no such inset. Against ictool: 16 px 9.3 → 1.5 levels, 1024 px
    // 0.78 → 0.69 (both unsupersampled vs the old 2×), Clear Light ~0.15 → 0.0, Tinted Dark ~0.3 → 0.0.
    [descriptor setUseLegacyInsetting:@NO];
    NSError *error = nil;
    void (^observer)(GRScene *, BOOL) = gFinalizeObserver;
    if (observer) observer(scene, YES);
    NSObject *finalized = [stack finalizedIconWithDescriptor:descriptor error:&error];
    if (observer) observer(scene, NO);
    if (!finalized) { NSLog(@"GlassRenderer: finalization failed: %@", error); return NO; }

    NSObject *configuration = [[NSClassFromString(@"ICRGlobalConfiguration") alloc] init];
    [configuration setCanvasSize:pixels];
    [configuration setChicletDropShadow:@(scene.shadowInset > 0)];
    [configuration setRelativeIconInset:@(scene.shadowInset)];
    [configuration setEffectsAreEnabled:scene.designGeneration > 0];
    [configuration setLightAngle:scene.lightAngle];
    [configuration setLightIntensity:scene.lightIntensity];
    intptr_t steps = scene.steps;
    gStepsSetter(&steps, (char *)(__bridge void *)configuration + ivar_getOffset(gConfigStorage));
    *outFinalized = finalized;
    *outConfiguration = configuration;
    return YES;
}

+ (CGImageRef)renderScene:(GRScene *)scene finalizeMs:(double *)finalizeMs renderMs:(double *)renderMs {
    if ([self loadProblem] || scene.groups.count == 0) return NULL; // the renderer returns nil for a stack without groups
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    if ([self drawsLive:scene]) {
        CGImageRef again = [self renderLiveAgain:scene];
        if (again) {
            if (finalizeMs) *finalizeMs = 0;
            if (renderMs) *renderMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000;
            return again;
        }
    }
    NSObject *finalized = nil, *configuration = nil;
    if (![self finalize:scene finalized:&finalized configuration:&configuration]) return NULL;
    CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();

    // Clear's full-bleed output is a channel-encoded intermediate for the system compositor; the icon render
    // composites it (the step mask still leaves out the plate, rim and mask). Verified on a 1920×1080 canvas.
    if ([self drawsLive:scene]) {
        CGImageRef live = [self renderLive:finalized configuration:configuration scene:scene];
        if (live) {
            if (finalizeMs) *finalizeMs = (t1 - t0) * 1000;
            if (renderMs) *renderMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000;
            return live;
        }
    }
    BOOL part = !CGRectIsNull(scene.region) && !CGRectIsEmpty(scene.region) && GRRegionHook();
    if (part) { gRegionRect = scene.region; gRegionSet = YES; }
    else if (getenv("VITRO_RBLOG")) GRRegionHook();
    CGImageRef image = (scene.mode != GRModeColor && scene.fullBleed) ? [finalized renderedFullBleedIconWithConfiguration:configuration]
                     : (scene.mode != GRModeColor || scene.icon) ? [finalized renderedIconWithConfiguration:configuration]
                                                 : [finalized renderedFullBleedIconWithConfiguration:configuration]; // +0
    gRegionSet = NO;
    CGImageRetain(image);
    if (finalizeMs) *finalizeMs = (t1 - t0) * 1000;
    if (renderMs) *renderMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000;
    return image;
}


#pragma mark - Clear and Tinted over a backdrop

// Clear and Tinted as the system shows them: Icon Composer's canvas (IconComposerKit) puts the icon layer
// (ICRIconLayer, which draws the finalized icon with RenderBox) over IconRendering's ICRSimulatedGlassChicletLayer,
// the icon plate as clear glass over a background picture. The flat render (renderedIconWithConfiguration:) composites
// the same icon over a fixed grey plate instead. Both layers are drawn off screen with CARenderer into a half-float
// texture in extended sRGB, the space the flat render uses, so the engine's blends work on either.
// The chiclet layer's settings are Swift-only properties: they are written into its storage (ivar offsets from the
// runtime; the style is a 64-byte plain struct, the configuration a Swift struct copied with its value witnesses).

typedef struct { const void *metadata; intptr_t state; } GRMetadataResponse;
typedef GRMetadataResponse (*GRMetadataAccessor)(intptr_t) __attribute__((swiftcall));
typedef void *(*GRCopyWitness)(void *dest, const void *src, const void *metadata);

static const void *gConfigMetadata;
static GRCopyWitness gConfigInitCopy, gConfigAssignCopy;
static Class gIconLayerClass, gChicletClass;
static Ivar gStyleIvar, gChicletStyleIvar, gChicletRectIvar, gChicletImageIvar, gChicletConfigIvar, gIconLayerInner, gInnerConfigIvar;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;

+ (NSString *)liveProblem {
    static NSString *problem;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if ((problem = [self loadProblem])) return;
        if (getenv("VITRO_FLATCLEAR")) { problem = @"VITRO_FLATCLEAR"; return; }
        gIconLayerClass = NSClassFromString(@"ICRIconLayer");
        gChicletClass = NSClassFromString(@"_TtC13IconRendering29ICRSimulatedGlassChicletLayer");
        GRMetadataAccessor accessor = (GRMetadataAccessor)dlsym(RTLD_DEFAULT, "$s13IconRendering19GlobalConfigurationVMa");
        if (!gIconLayerClass || !gChicletClass || !accessor) { problem = @"IconRendering has no icon layer or glass plate layer"; return; }
        gConfigMetadata = accessor(0).metadata;
        void * const *witnesses = ((void * const * const *)gConfigMetadata)[-1];
        gConfigInitCopy = (GRCopyWitness)witnesses[2];
        gConfigAssignCopy = (GRCopyWitness)witnesses[3];
        size_t configSize = (size_t)witnesses[8];
        gStyleIvar = class_getInstanceVariable(gIconLayerClass, "_iconStyle");
        gIconLayerInner = class_getInstanceVariable(gIconLayerClass, "iconLayer");
        gChicletStyleIvar = class_getInstanceVariable(gChicletClass, "iconStyle");
        gChicletRectIvar = class_getInstanceVariable(gChicletClass, "chicletRect");
        gChicletImageIvar = class_getInstanceVariable(gChicletClass, "backgroundImage");
        gChicletConfigIvar = class_getInstanceVariable(gChicletClass, "globalConfig");
        Class inner = NSClassFromString(@"_TtC13IconRenderingP33_3CB4D465124AF83E56BB6D3FD774C00021ICRIconRenderingLayer");
        gInnerConfigIvar = inner ? class_getInstanceVariable(inner, "globalConfig") : NULL;
        // The layouts this code was written against (IconRendering-120): style 64 bytes, configuration 104.
        if (!gStyleIvar || !gIconLayerInner || !gChicletStyleIvar || !gChicletRectIvar || !gChicletImageIvar || !gChicletConfigIvar
            || !gInnerConfigIvar || configSize != 104
            || ivar_getOffset(gChicletRectIvar) - ivar_getOffset(gChicletStyleIvar) != 64
            || ivar_getOffset(gChicletConfigIvar) - ivar_getOffset(gChicletImageIvar) != 8) {
            problem = @"IconRendering's layers changed (icon style, plate or configuration layout)";
            return;
        }
        gDevice = MTLCreateSystemDefaultDevice();
        gQueue = [gDevice newCommandQueue];
        if (!gQueue) problem = @"no Metal device";
    });
    return problem;
}

static inline void *GRField(id object, Ivar ivar) { return (char *)(__bridge void *)object + ivar_getOffset(ivar); }

+ (BOOL)drawsLive:(GRScene *)scene {
    return scene.backdrop && !scene.fullBleed && scene.icon && scene.mode != GRModeColor && ![self liveProblem];
}

static void GRAppendColor(NSMutableString *k, CGColorRef color) {
    if (!color) { [k appendString:@"-"]; return; }
    CFStringRef space = CGColorSpaceGetName(CGColorGetColorSpace(color));
    [k appendFormat:@"%@:", space ? (__bridge NSString *)space : @"?"];
    size_t n = CGColorGetNumberOfComponents(color);
    const CGFloat *c = CGColorGetComponents(color);
    for (size_t i = 0; i < n; i++) [k appendFormat:i ? @",%.5f" : @"%.5f", c ? c[i] : 0];
}

static void GRAppendColors(NSMutableString *k, NSArray *colors) {
    if (!colors.count) { [k appendString:@"-"]; return; }
    [k appendString:@"["];
    for (NSUInteger i = 0; i < colors.count; i++) {
        if (i) [k appendString:@";"];
        GRAppendColor(k, (__bridge CGColorRef)colors[i]);
    }
    [k appendString:@"]"];
}

/// Everything the icon layer's picture depends on (not the backdrop). Images by identity: the cache keeps them alive,
/// so an address is not reused while it is a key.
static NSString *GRSceneKey(GRScene *scene, NSMutableArray *images) {
    NSMutableString *k = [NSMutableString stringWithFormat:@"%.0fx%.0f m%ld d%d s%ld g%ld c%ld a%.6f i%.6f",
        scene.pixelSize.width, scene.pixelSize.height, (long)scene.mode, scene.dark, (long)scene.steps,
        (long)scene.designGeneration, (long)scene.deviceClass, scene.lightAngle, scene.lightIntensity];
    if (scene.tintColor) { [k appendString:@" t"]; GRAppendColor(k, scene.tintColor); }
    if (scene.plateColors.count) { [k appendFormat:@" p%d", scene.plateSolid]; GRAppendColors(k, scene.plateColors); }
    if (scene.shadowInset > 0) [k appendFormat:@" sh%.4f", scene.shadowInset];
    if (scene.compositingSpace) [k appendFormat:@" cs%@", (__bridge NSString *)CGColorSpaceGetName(scene.compositingSpace) ?: @"?"];
    for (GRGroup *g in scene.groups) {
        [k appendFormat:@" [%d %d %ld %.4f %.4f %.4f %.4f %.4f %.4f %d %d %ld",
            g.glass, g.specular, (long)g.shadowStyle, g.shadowOpacity, g.translucency, g.blur, g.refractionHeight,
            g.refractionStrength, g.opacity, g.blendMode, g.individualLighting, (long)g.specularPlacement];
        for (GRLayer *l in g.layers) {
            [k appendFormat:@" (%p v%lu %@ %.4f %d %d %@ ", l.image, (unsigned long)l.imageVersion, NSStringFromRect(l.frame), l.opacity, l.glass, l.blendMode,
                l.svgURL.path ?: @"-"];
            GRAppendColor(k, l.fillColor);
            [k appendString:@" "];
            GRAppendColors(k, l.gradientColors);
            [k appendFormat:@" %@ %@)", NSStringFromPoint(l.gradientStart), NSStringFromPoint(l.gradientEnd)];
            if (l.image) [images addObject:(__bridge id)l.image];
        }
        [k appendString:@"]"];
    }
    return k;
}

/// The kept icons, shared by every thread (an icon in use is taken out, so no two threads draw the same one).
static NSMutableArray<GRLiveIcon *> *gLiveCache;
static NSLock *gLiveLock;
static void GRLiveCacheSetUp(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gLiveCache = [NSMutableArray array]; gLiveLock = [NSLock new]; });
}
/// The cache entry for `key`, taken out of the cache, or nil.
static GRLiveIcon *GRLiveTake(NSString *key) {
    GRLiveCacheSetUp();
    [gLiveLock lock];
    GRLiveIcon *found = nil;
    for (NSUInteger i = 0; i < gLiveCache.count; i++) {
        if ([gLiveCache[i].key isEqualToString:key]) { found = gLiveCache[i]; [gLiveCache removeObjectAtIndex:i]; break; }
    }
    [gLiveLock unlock];
    return found;
}
/// Back into the cache, first; the oldest go beyond 32 icons or 384 MB of textures (a supersampled 3072 px frame is
/// 75 MB; the preview's All Appearances holds small hero and waterfall tiles together).
static void GRLivePut(GRLiveIcon *entry) {
    GRLiveCacheSetUp();
    [gLiveLock lock];
    [gLiveCache insertObject:entry atIndex:0];
    size_t bytes = 0;
    for (NSUInteger i = 0; i < gLiveCache.count; i++) {
        bytes += gLiveCache[i].buffer.length;
        if (i > 0 && (i >= 32 || bytes > ((size_t)384 << 20))) { [gLiveCache removeObjectsInRange:NSMakeRange(i, gLiveCache.count - i)]; break; }
    }
    [gLiveLock unlock];
}

static void GRStopAnimations(CALayer *layer) {
    [layer removeAllAnimations];
    for (CALayer *sub in layer.sublayers) GRStopAnimations(sub);
}

static void GRConfigureLivePlate(GRLiveIcon *entry, GRScene *scene) {
    CGRect canvas = CGRectMake(0, 0, entry.width, entry.height);
    CALayer *plate = entry.plate;
    CGRect reach = CGRectIsEmpty(scene.backdropRect) ? canvas : scene.backdropRect;
    plate.frame = reach;
    CGRect chiclet = CGRectOffset(canvas, -reach.origin.x, -reach.origin.y);
    memcpy(GRField(plate, gChicletRectIvar), &chiclet, sizeof chiclet);
    CGImageRef *picture = GRField(plate, gChicletImageIvar);
    if (*picture != scene.backdrop) {
        CGImageRef old = *picture;
        *picture = CGImageRetain(scene.backdrop);
        CGImageRelease(old);
    }
    [plate setNeedsLayout];
    // Laid out here, with actions off: laid out later, during the frame's commit, the plate's layers moved to the new
    // place with an implicit animation (measured: 1700 pixels of a pan step still in between after two frames).
    [plate layoutIfNeeded];
    GRStopAnimations(plate);
    for (CALayer *sub in plate.sublayers) {
        if ([sub respondsToSelector:@selector(setNeedsSynchronousUpdate:)]) [(id)sub setNeedsSynchronousUpdate:YES];
        [sub setNeedsDisplay];
    }
}

static CGImageRef GRReadLiveImage(GRLiveIcon *entry) CF_RETURNS_RETAINED {
    size_t w = entry.width, h = entry.height, out = w * 8, row = entry.row;
    CFMutableDataRef data = CFDataCreateMutable(NULL, out * h);
    CFDataSetLength(data, out * h);
    UInt8 *bytes = CFDataGetMutableBytePtr(data);
    const UInt8 *texels = entry.buffer.contents;
    // The texture's first row is the bottom of the layer tree.
    if (h >= 64) {
        dispatch_apply(h, DISPATCH_APPLY_AUTO, ^(size_t y) { memcpy(bytes + (h - 1 - y) * out, texels + y * row, out); });
    } else {
        for (size_t y = 0; y < h; y++) memcpy(bytes + (h - 1 - y) * out, texels + y * row, out);
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGImageRef result = CGImageCreate(w, h, 16, 64, out, entry.space,
                                      kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little,
                                      provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CFRelease(data);
    return result;
}

/// The plate over this scene's backdrop, drawn into the texture, read the right way up. New layers take two frames so
/// RenderBox fills every image queue; a kept icon whose plate updates synchronously needs only one.
+ (CGImageRef)drawLive:(GRLiveIcon *)entry scene:(GRScene *)scene passes:(int)passes CF_RETURNS_RETAINED {
    CFAbsoluteTime l0 = CFAbsoluteTimeGetCurrent(), l1 = l0, l2;
    size_t w = entry.width, h = entry.height;
    CGRect canvas = CGRectMake(0, 0, w, h);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    GRConfigureLivePlate(entry, scene);
    [CATransaction commit];
    CFAbsoluteTime lc = CFAbsoluteTimeGetCurrent(), lf = 0, lr = 0;
    for (int pass = 0; pass < passes; pass++) {
        // CARenderer draws over what the texture holds: cleared first, or the icon's soft edge built up frame by frame.
        id<MTLCommandBuffer> clear = [gQueue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [clear blitCommandEncoder];
        [blit fillBuffer:entry.buffer range:NSMakeRange(0, entry.buffer.length) value:0];
        [blit endEncoding];
        [clear commit];
        [CATransaction flush];
        if (pass == 0) lf = CFAbsoluteTimeGetCurrent();
        [entry.renderer beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
        [entry.renderer addUpdateRect:canvas];
        [entry.renderer render];
        [entry.renderer endFrame];
        if (pass == 0) lr = CFAbsoluteTimeGetCurrent();
        id<MTLCommandBuffer> fence = [gQueue commandBuffer];
        [fence commit];
        [fence waitUntilCompleted];
        if (pass == 0) l1 = CFAbsoluteTimeGetCurrent();
    }
    l2 = CFAbsoluteTimeGetCurrent();
    CGImageRef result = GRReadLiveImage(entry);
    if (getenv("VITRO_LIVELOG")) NSLog(@"live %zux%zu (%dp): frame 1 %.1f (layout %.1f, flush %.1f, render %.1f, gpu %.1f), rest %.1f, read %.1f ms", w, h, passes,
                                       (l1 - l0) * 1000, (lc - l0) * 1000, (lf - lc) * 1000, (lr - lf) * 1000, (l1 - lr) * 1000,
                                       (l2 - l1) * 1000, (CFAbsoluteTimeGetCurrent() - l2) * 1000);
    return result;
}

/// The same icon as a recent render, over this scene's backdrop: no finalization, and only the plate draws again.
+ (CGImageRef)renderLiveAgain:(GRScene *)scene CF_RETURNS_RETAINED {
    GRLiveIcon *entry = GRLiveTake(GRSceneKey(scene, [NSMutableArray array]));
    if (!entry) return NULL;
    static BOOL twoPass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ twoPass = getenv("VITRO_LIVE2PASS") != NULL; });
    CGImageRef image = [self drawLive:entry scene:scene passes:twoPass ? 2 : 1];
    GRLivePut(entry);
    return image;
}

+ (NSArray *)renderScenes:(NSArray<GRScene *> *)scenes {
    NSUInteger count = scenes.count;
    if (count == 0) return @[];
    NSMutableArray *results = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) [results addObject:[NSNull null]];
    NSMutableArray<GRLiveIcon *> *entries = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<GRScene *> *liveScenes = [NSMutableArray arrayWithCapacity:count];
    NSMutableIndexSet *liveIndices = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < count; i++) {
        GRScene *scene = scenes[i];
        if ([self drawsLive:scene]) {
            GRLiveIcon *entry = GRLiveTake(GRSceneKey(scene, [NSMutableArray array]));
            if (entry) {
                [entries addObject:entry];
                [liveScenes addObject:scene];
                [liveIndices addIndex:i];
                continue;
            }
        }
        CGImageRef single = [self renderScene:scene finalizeMs:NULL renderMs:NULL];
        if (single) { results[i] = (__bridge_transfer id)single; }
    }
    if (entries.count > 0) {
        static BOOL twoPass;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ twoPass = getenv("VITRO_LIVE2PASS") != NULL; });
        int passes = twoPass ? 2 : 1;
        CFAbsoluteTime l0 = CFAbsoluteTimeGetCurrent();
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (NSUInteger j = 0; j < entries.count; j++) GRConfigureLivePlate(entries[j], liveScenes[j]);
        [CATransaction commit];
        CFAbsoluteTime lc = CFAbsoluteTimeGetCurrent(), lf = 0, lr = 0, l1 = 0;
        for (int pass = 0; pass < passes; pass++) {
            id<MTLCommandBuffer> clear = [gQueue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [clear blitCommandEncoder];
            for (GRLiveIcon *entry in entries) [blit fillBuffer:entry.buffer range:NSMakeRange(0, entry.buffer.length) value:0];
            [blit endEncoding];
            [clear commit];
            [CATransaction flush];
            if (pass == 0) lf = CFAbsoluteTimeGetCurrent();
            CFTimeInterval now = CACurrentMediaTime();
            for (GRLiveIcon *entry in entries) {
                [entry.renderer beginFrameAtTime:now timeStamp:NULL];
                [entry.renderer addUpdateRect:CGRectMake(0, 0, entry.width, entry.height)];
                [entry.renderer render];
                [entry.renderer endFrame];
            }
            if (pass == 0) lr = CFAbsoluteTimeGetCurrent();
            id<MTLCommandBuffer> fence = [gQueue commandBuffer];
            [fence commit];
            [fence waitUntilCompleted];
            if (pass == 0) l1 = CFAbsoluteTimeGetCurrent();
        }
        __block NSUInteger j = 0;
        [liveIndices enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
            GRLiveIcon *entry = entries[j++];
            CGImageRef image = GRReadLiveImage(entry);
            if (image) results[idx] = (__bridge_transfer id)image;
            GRLivePut(entry);
        }];
        if (getenv("VITRO_LIVELOG")) {
            NSLog(@"live batch %lu (%dp): %.1f ms (layout %.1f, flush %.1f, render %.1f, gpu %.1f, read %.1f)",
                  (unsigned long)entries.count, passes, (CFAbsoluteTimeGetCurrent() - l0) * 1000,
                  (lc - l0) * 1000, (lf - lc) * 1000, (lr - lf) * 1000, (l1 - lr) * 1000, (CFAbsoluteTimeGetCurrent() - l1) * 1000);
        }
    }
    return results;
}

static CGImageRef GRMask(GRScene *scene, NSObject *finalized, NSObject *configuration) CF_RETURNS_RETAINED;

+ (CGImageRef)renderLive:(NSObject *)finalized configuration:(NSObject *)configuration scene:(GRScene *)scene CF_RETURNS_RETAINED {
    size_t w = (size_t)scene.pixelSize.width, h = (size_t)scene.pixelSize.height;
    if (w == 0 || h == 0 || w > 16384 || h > 16384) return NULL;
    CGImageRef mask = GRMask(scene, finalized, configuration);
    if (!mask) return NULL;
    const void *config = (char *)(__bridge void *)configuration + ivar_getOffset(gConfigStorage);
    CGRect canvas = CGRectMake(0, 0, w, h);
    NSMutableArray *images = [NSMutableArray array];
    GRLiveIcon *entry = [GRLiveIcon new];
    entry.key = GRSceneKey(scene, images);
    entry.images = images;
    entry.width = w; entry.height = h;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *root = [CALayer layer];
    root.frame = canvas;
    root.geometryFlipped = YES;   // scene pixels: top-left origin
    // The plate draws the backdrop over its whole layer: cut to the icon's shape.
    CALayer *cut = [CALayer layer];
    cut.frame = canvas;
    cut.contents = (__bridge id)mask;
    root.mask = cut;
    CGImageRelease(mask);

    CALayer *icon = [[gIconLayerClass alloc] initWithFinalizedIcon:finalized];
    [(id)icon setLightAngle:scene.lightAngle];
    [(id)icon setLightIntensity:scene.lightIntensity];
    icon.frame = canvas;
    [icon layoutIfNeeded];
    // The icon layer's renderer layer takes the same configuration (light, steps, canvas size, no inset).
    CALayer *inner = (__bridge CALayer *)*(void **)GRField(icon, gIconLayerInner);
    if (inner) { gConfigAssignCopy(GRField(inner, gInnerConfigIvar), config, gConfigMetadata); [inner setNeedsDisplay]; }

    CALayer *plate = [[gChicletClass alloc] init];
    memcpy(GRField(plate, gChicletStyleIvar), GRField(icon, gStyleIvar), 64);
    gConfigInitCopy(GRField(plate, gChicletConfigIvar), config, gConfigMetadata);   // was nil: a new layer
    [root addSublayer:plate];
    [root addSublayer:icon];
    [CATransaction commit];
    entry.root = root;
    entry.plate = plate;

    // A linear texture over a shared buffer: the frame is read with one copy (a tiled texture read back row by row took
    // 30 ms at 1024 px, 115 ms at 2048).
    entry.row = (w * 8 + 255) / 256 * 256;
    entry.buffer = [gDevice newBufferWithLength:entry.row * h options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [entry.buffer newTextureWithDescriptor:td offset:0 bytesPerRow:entry.row];
    // Composited in the window's space (extended, so the blend's whites above 1 survive), or extended sRGB.
    CGColorSpaceRef space = scene.compositingSpace ? CGColorSpaceCreateExtended(scene.compositingSpace) : NULL;
    if (!space) space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    entry.space = space;   // (owned by the entry)
    entry.renderer = [CARenderer rendererWithMTLTexture:texture options:@{kCARendererColorSpace: (__bridge id)space,
                                                                            kCARendererMetalCommandQueue: gQueue}];
    entry.renderer.layer = root;
    entry.renderer.bounds = canvas;

    CGImageRef image = [self drawLive:entry scene:scene passes:2];
    GRLivePut(entry);   // the scene, a fade's second render, a crossing variant, the still frame, the exploded view's plate…
    return image;
}

/// The icon's shape (the flat render's coverage), which depends only on the size and the platform: kept.
static CGImageRef GRMask(GRScene *scene, NSObject *finalized, NSObject *configuration) {
    NSString *key = [NSString stringWithFormat:@"%.0fx%.0f/%ld/%ld", scene.pixelSize.width, scene.pixelSize.height,
                     (long)scene.deviceClass, (long)scene.designGeneration];
    static NSMutableDictionary *masks;
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ masks = [NSMutableDictionary dictionary]; lock = [NSLock new]; });
    [lock lock];
    CGImageRef mask = (__bridge CGImageRef)masks[key];
    if (mask) CGImageRetain(mask);
    [lock unlock];
    if (mask) return mask;
    mask = [finalized renderedIconWithConfiguration:configuration];   // +0
    if (!mask) return NULL;
    CGImageRetain(mask);
    [lock lock];
    if (masks.count > 64) [masks removeAllObjects];
    masks[key] = (__bridge id)mask;
    [lock unlock];
    return mask;
}

+ (CGImageRef)compositeClearBackground:(CGColorRef)background plate:(IOSurfaceRef)plate planes:(NSArray *)planes filter:(NSString *)filter size:(CGSize)size {
    if ([self liveProblem]) return NULL;
    size_t w = (size_t)size.width, h = (size_t)size.height;
    if (w == 0 || h == 0) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    CFPropertyListRef spaceList = CGColorSpaceCopyPropertyList(space);
    CGRect frame = CGRectMake(0, 0, w, h);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *root = [CALayer layer];
    root.frame = frame;
    root.backgroundColor = background;
    if (plate) {
        CALayer *p = [CALayer layer];
        p.frame = frame;
        p.contents = (__bridge id)plate;
        [root addSublayer:p];
    }
    CALayer *veil = [CALayer layer];
    veil.frame = frame;
    veil.compositingFilter = filter;
    CALayer *base = [CALayer layer];
    base.frame = frame;
    CGColorRef black = CGColorCreateGenericGray(0, 1);
    base.backgroundColor = black;
    CGColorRelease(black);
    [veil addSublayer:base];
    for (id surface in planes) {
        // Tagged as the render's own space, as the view tags them as the window's: handed over as they are.
        if (spaceList) IOSurfaceSetValue((__bridge IOSurfaceRef)surface, kIOSurfaceColorSpace, spaceList);
        CALayer *l = [CALayer layer];
        l.frame = frame;
        l.contents = surface;
        [veil addSublayer:l];
    }
    [root addSublayer:veil];
    [CATransaction commit];
    if (spaceList) CFRelease(spaceList);

    size_t row = (w * 8 + 255) / 256 * 256;
    id<MTLBuffer> buffer = [gDevice newBufferWithLength:row * h options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [buffer newTextureWithDescriptor:td offset:0 bytesPerRow:row];
    CARenderer *renderer = [CARenderer rendererWithMTLTexture:texture options:@{kCARendererColorSpace: (__bridge id)space,
                                                                               kCARendererMetalCommandQueue: gQueue}];
    renderer.layer = root;
    renderer.bounds = frame;
    for (int pass = 0; pass < 2; pass++) {
        memset(buffer.contents, 0, buffer.length);
        [CATransaction flush];
        [renderer beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
        [renderer addUpdateRect:frame];
        [renderer render];
        [renderer endFrame];
        id<MTLCommandBuffer> fence = [gQueue commandBuffer];
        [fence commit];
        [fence waitUntilCompleted];
    }
    size_t out = w * 8;
    CFMutableDataRef data = CFDataCreateMutable(NULL, out * h);
    CFDataSetLength(data, out * h);
    UInt8 *bytes = CFDataGetMutableBytePtr(data);
    const UInt8 *texels = buffer.contents;
    dispatch_apply(h, DISPATCH_APPLY_AUTO, ^(size_t y) { memcpy(bytes + (h - 1 - y) * out, texels + y * row, out); });   // first row is the bottom
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGImageRef result = CGImageCreate(w, h, 16, 64, out, space,
                                      kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little,
                                      provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CFRelease(data);
    CGColorSpaceRelease(space);
    return result;
}

@end

@implementation GRLightIcon {
    NSObject *_finalized, *_configuration;
}

+ (instancetype)iconWithScene:(GRScene *)scene {
    if (!scene.icon || scene.mode != GRModeColor || !CGRectIsNull(scene.region) ||
        !scene.groups.count || [GRRenderer loadProblem]) return nil;
    GRLightIcon *icon = [GRLightIcon new];
    NSObject *finalized = nil, *configuration = nil;
    if (![GRRenderer finalize:scene finalized:&finalized configuration:&configuration]) return nil;
    icon->_finalized = finalized;
    icon->_configuration = configuration;
    return icon;
}

- (CGImageRef)renderAtAngle:(double)angle intensity:(double)intensity {
    [_configuration setLightAngle:angle];
    [_configuration setLightIntensity:intensity];
    return CGImageRetain([_finalized renderedIconWithConfiguration:_configuration]);
}
@end

@interface GRLiveTile ()
@property (nonatomic, strong) CALayer *root, *plate, *icon;
@property (nonatomic) CGFloat points;
@property (nonatomic) BOOL movingThumbnail;
@end

@implementation GRLiveTile

+ (instancetype)tileWithScene:(GRScene *)scene points:(CGFloat)points {
    if ([GRRenderer liveProblem] || points <= 0) return nil;
    NSObject *finalized = nil, *configuration = nil;
    if (![GRRenderer finalize:scene finalized:&finalized configuration:&configuration]) return nil;
    CGImageRef mask = GRMask(scene, finalized, configuration);
    if (!mask) return nil;
    const void *config = (char *)(__bridge void *)configuration + ivar_getOffset(gConfigStorage);
    CGFloat scale = scene.pixelSize.width / points;
    CGRect bounds = CGRectMake(0, 0, points, points);
    GRLiveTile *tile = [GRLiveTile new];
    tile.points = points;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *root = [CALayer layer];
    root.bounds = bounds;
    root.anchorPoint = CGPointZero;
    root.geometryFlipped = YES;
    root.contentsScale = scale;
    CALayer *cut = [CALayer layer];   // the plate draws its picture over its whole layer: cut to the icon's shape
    cut.frame = bounds;
    cut.contents = (__bridge id)mask;
    root.mask = cut;
    CGImageRelease(mask);
    CALayer *icon = [[gIconLayerClass alloc] initWithFinalizedIcon:finalized];
    [(id)icon setLightAngle:scene.lightAngle];
    [(id)icon setLightIntensity:scene.lightIntensity];
    // The icon layer lays the finalized icon out at its size in points, which is the scene's pixels: at more than one
    // pixel a point (the preview's @2x and @3x Clear and Tinted tiles) the icon came out that much larger, cut off at
    // the tile's edges. So it is that many points large, one pixel each, and scaled down to the tile.
    icon.contentsScale = 1;
    icon.anchorPoint = CGPointZero;
    icon.bounds = CGRectMake(0, 0, scene.pixelSize.width, scene.pixelSize.height);
    icon.position = CGPointZero;
    icon.transform = CATransform3DMakeScale(1 / scale, 1 / scale, 1);
    [icon layoutIfNeeded];
    CALayer *inner = (__bridge CALayer *)*(void **)GRField(icon, gIconLayerInner);
    if (inner) { inner.contentsScale = 1; gConfigAssignCopy(GRField(inner, gInnerConfigIvar), config, gConfigMetadata); [inner setNeedsDisplay]; }
    CALayer *plate = [[gChicletClass alloc] init];
    plate.contentsScale = scale;
    memcpy(GRField(plate, gChicletStyleIvar), GRField(icon, gStyleIvar), 64);
    gConfigInitCopy(GRField(plate, gChicletConfigIvar), config, gConfigMetadata);
    plate.frame = bounds;
    [root addSublayer:plate];
    [root addSublayer:icon];
    [CATransaction commit];
    tile.root = root;
    tile.plate = plate;
    tile.icon = icon;
    return tile;
}

- (void)setLightAngle:(double)angle intensity:(double)intensity {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *inner = (__bridge CALayer *)*(void **)GRField(self.icon, gIconLayerInner);
    // Let RenderBox draw the artwork into its image queue off the main thread. The
    // glass plate and its backdrop still move synchronously with the canvas.
    BOOL async = [inner respondsToSelector:@selector(setRendersAsynchronously:)];
    if (async) [(id)inner setRendersAsynchronously:YES];
    [(id)self.icon setLightAngle:angle];
    [(id)self.icon setLightIntensity:intensity];
    if (async) {
        // Submit this angle now, including when the tile is between layer trees.
        [self.icon layoutIfNeeded];
        [inner displayIfNeeded];
    }
    [CATransaction commit];
}

- (CALayer *)layer { return self.root; }

- (void)setBackdrop:(CGImageRef)picture rect:(CGRect)rect {
    [self setBackdrop:picture rect:rect movingThumbnail:NO];
}

- (void)setBackdrop:(CGImageRef)picture rect:(CGRect)rect movingThumbnail:(BOOL)movingThumbnail {
    CALayer *plate = self.plate;
    CGImageRef *held = GRField(plate, gChicletImageIvar);
    if (*held == picture && CGRectEqualToRect(plate.frame, rect) && self.movingThumbnail == movingThumbnail) return;
    self.movingThumbnail = movingThumbnail;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    plate.frame = rect;
    CGRect chiclet = CGRectMake(-rect.origin.x, -rect.origin.y, self.points, self.points);
    memcpy(GRField(plate, gChicletRectIvar), &chiclet, sizeof chiclet);
    if (*held != picture) {
        CGImageRef old = *held;
        *held = CGImageRetain(picture);
        CGImageRelease(old);
    }
    [plate setNeedsLayout];
    [plate layoutIfNeeded];
    GRStopAnimations(plate);
    static BOOL async;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ async = getenv("VITRO_ASYNCPLATE") != NULL; });
    for (CALayer *sub in plate.sublayers) {
        sub.contentsScale = movingThumbnail ? 1 : plate.contentsScale;
        // The plate is a RenderBox layer drawing into an image queue, which the window server shows when the image is
        // ready: without this, the new picture came a frame after the layers moved in some frames (the glass a
        // frame behind the backdrop). Synchronous: drawn with this transaction.
        if (!async && [sub respondsToSelector:@selector(setNeedsSynchronousUpdate:)]) [(id)sub setNeedsSynchronousUpdate:YES];
        [sub setNeedsDisplay];
    }
    [CATransaction commit];
}

@end
