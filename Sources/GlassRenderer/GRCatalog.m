#import "GRCatalog.h"
#import "GRGraphicIcon.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import <ImageIO/ImageIO.h>

// CoreUI's catalog API, found with the Objective-C runtime (class_copyMethodList / class_copyPropertyList) on macOS 27:
// - CUICatalog -iconLayerStackWithName:… gives a CUINamedIconLayerStack for one appearance (NSAppearanceNameAqua or
//   UIAppearanceLight, …DarkAqua or UIAppearanceDark, ISAppearanceTintable; nil and the "System"/"Any" names give
//   nothing). Its `layers` are the background (a CUINamedGradient or CUINamedColor) and then the groups,
//   CUINamedIconLayerGroup, bottom to top.
// - A group's `layers` are CUINamedLayerVectorSVGImage (an SVG: `svgDocument`) or CUINamedLayerImage (a bitmap: `image`),
//   bottom to top, each with a `frame` in canvas points (y down), opacity, blend mode, `hasLightingEffects` (Glass) and
//   `gradientOrColorName` with `color` / `gradient` (the fill).
@interface NSObject (GRCatalogPrivate)
- (id)initWithURL:(NSURL *)url error:(NSError **)error;
- (NSArray *)appearanceNames;
- (NSArray *)allImageNames;
- (id)iconLayerStackWithName:(NSString *)name scaleFactor:(double)scale deviceIdiom:(long)idiom deviceSubtype:(unsigned long)subtype
                displayGamut:(unsigned long)gamut appearanceName:(NSString *)appearance locale:(id)locale;
- (id)iconImageWithName:(NSString *)name scaleFactor:(double)scale displayGamut:(unsigned long)gamut layoutDirection:(long)direction desiredSize:(CGSize)size;
- (id)iconImageWithName:(NSString *)name scaleFactor:(double)scale deviceIdiom:(long)idiom deviceSubtype:(unsigned long)subtype
           displayGamut:(long)gamut layoutDirection:(long)direction sizeClassHorizontal:(long)h sizeClassVertical:(long)v
            desiredSize:(CGSize)size appearanceName:(NSString *)appearance;
- (id)imageWithName:(NSString *)name scaleFactor:(double)scale;
- (NSArray *)layers;
- (CGSize)size;
- (NSString *)name;
- (CGRect)frame;
- (double)opacity;
- (int)blendMode;
- (double)blurStrength;
- (BOOL)hasLightingEffects;
- (BOOL)gathersSpecularByElement;
- (long)shadowStyle;
- (double)shadowOpacity;
- (BOOL)hasSpecular;
- (long)specularPlacement;
- (double)translucency;
- (double)refractionStrength;
- (id)initWithSize:(CGSize)size scale:(NSInteger)scale deviceClass:(NSInteger)deviceClass appearance:(NSUInteger)appearance renderingMode:(id)mode;
- (void)setDesignGeneration:(long)generation;
- (id)finalizedIconWithDescriptor:(id)descriptor error:(NSError **)error;
- (CGImageRef)renderedIconWithConfiguration:(id)configuration;
- (void)setCanvasSize:(CGSize)size;
- (void)setEffectsAreEnabled:(BOOL)enabled;
- (void)setChicletDropShadow:(NSNumber *)shadow;
- (id)_themeStore;
- (unsigned int)distilledInCoreUIVersion;
- (NSDictionary *)localizations;
- (void)_setPreferredLocalization:(NSString *)localization;
- (void)setRelativeIconInset:(NSNumber *)inset;
+ (id)clear;
+ (id)color;
+ (id)tintWithRed:(double)red green:(double)green blue:(double)blue alpha:(double)alpha;
- (double)refractionHeight;
- (NSString *)gradientOrColorName;
- (CGColorRef)color;
- (CGColorRef)cgColor;
- (id)gradient;
- (long)gradientType;
- (CGPoint)gradientStartPoint;
- (CGPoint)gradientEndPoint;
- (NSArray *)colors;
- (NSArray *)colorStops;
- (void *)svgDocument;
- (CGImageRef)image;
- (id)_rendition;
- (id)renditionKey;
- (long)colorSpaceID;
- (BOOL)isFlippable;
- (long)themeDirection;
@end

typedef void (*SVGWrite)(void *document, CFMutableDataRef data, CFDictionaryRef options);

@implementation GRCatalog {
    NSObject *_catalog;
    NSURL *_url;
    NSMutableDictionary<NSString *, GRCatalog *> *_localized;   // localization → a catalog opened for it
}

static SVGWrite svgWrite(void) {
    static SVGWrite fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_NOW);
        fn = h ? (SVGWrite)dlsym(h, "CGSVGDocumentWriteToData") : NULL;
    });
    return fn;
}

// CoreSVG's own reading and drawing, to check what its writer wrote (see GRFaithfulSVG).
typedef void *(*SVGCreate)(CFDataRef data, CFDictionaryRef options);
typedef void (*SVGDraw)(CGContextRef context, void *document);
typedef CGSize (*SVGCanvasSize)(void *document);
typedef void (*SVGRelease)(void *document);
static SVGCreate gSVGCreate;
static SVGDraw gSVGDraw;
static SVGCanvasSize gSVGCanvasSize;
static SVGRelease gSVGRelease;

static BOOL loadSVGDrawing(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_NOW);
        if (!h) return;
        gSVGCreate = (SVGCreate)dlsym(h, "CGSVGDocumentCreateFromData");
        gSVGDraw = (SVGDraw)dlsym(h, "CGContextDrawSVGDocument");
        gSVGCanvasSize = (SVGCanvasSize)dlsym(h, "CGSVGDocumentGetCanvasSize");
        gSVGRelease = (SVGRelease)dlsym(h, "CGSVGDocumentRelease");
    });
    return gSVGCreate && gSVGDraw && gSVGCanvasSize && gSVGRelease;
}

// CoreSVG's document tree, as IconComposerFoundation walks it to tell light artwork in Dark (see GRSVGPaintColors).
typedef struct { uint8_t bytes[40]; } SVGColor;   // CGSVGColor, returned by value (36 bytes used)
typedef void *(*SVGRoot)(void *document);
typedef int (*SVGNodeType)(void *node);
typedef size_t (*SVGChildCount)(void *node);
typedef void *(*SVGChild)(void *node, size_t index);
typedef void *(*SVGFindAttribute)(void *node, int atom);
typedef void *(*SVGPaintNone)(void);
typedef bool (*SVGAttributePaint)(void *attribute, void **paint);
typedef int (*SVGPaintType)(void *paint);
typedef SVGColor (*SVGPaintColor)(void *paint);
typedef void *(*SVGPaintGradient)(void *paint);
typedef size_t (*SVGStopCount)(void *gradient);
typedef void *(*SVGStop)(void *gradient, size_t index);
typedef SVGColor (*SVGStopColor)(void *stop);
typedef CGColorRef (*SVGColorCG)(SVGColor *color);
static SVGRoot gSVGRoot; static SVGNodeType gSVGNodeType; static SVGChildCount gSVGChildCount; static SVGChild gSVGChild;
static SVGFindAttribute gSVGFind; static SVGPaintNone gSVGPaintNone; static SVGAttributePaint gSVGPaint;
static SVGPaintType gSVGPaintType; static SVGPaintColor gSVGPaintColor; static SVGPaintGradient gSVGPaintGradient;
static SVGStopCount gSVGStopCount; static SVGStop gSVGStop; static SVGStopColor gSVGStopColor; static SVGColorCG gSVGColorCG;

static BOOL loadSVGTree(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!loadSVGDrawing()) return;
        void *h = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_NOW);
        gSVGRoot = (SVGRoot)dlsym(h, "CGSVGDocumentGetRootNode");
        gSVGNodeType = (SVGNodeType)dlsym(h, "CGSVGNodeGetType");
        gSVGChildCount = (SVGChildCount)dlsym(h, "CGSVGNodeGetChildCount");
        gSVGChild = (SVGChild)dlsym(h, "CGSVGNodeGetChildAtIndex");
        gSVGFind = (SVGFindAttribute)dlsym(h, "CGSVGNodeFindAttribute");
        gSVGPaintNone = (SVGPaintNone)dlsym(h, "CGSVGPaintCreateNone");
        gSVGPaint = (SVGAttributePaint)dlsym(h, "CGSVGAttributeGetPaint");
        gSVGPaintType = (SVGPaintType)dlsym(h, "CGSVGPaintGetType");
        gSVGPaintColor = (SVGPaintColor)dlsym(h, "CGSVGPaintGetColor");
        gSVGPaintGradient = (SVGPaintGradient)dlsym(h, "CGSVGPaintGetGradient");
        gSVGStopCount = (SVGStopCount)dlsym(h, "CGSVGGradientGetNumberOfStops");
        gSVGStop = (SVGStop)dlsym(h, "CGSVGGradientGetStop");
        gSVGStopColor = (SVGStopColor)dlsym(h, "CGSVGGradientStopGetColor");
        gSVGColorCG = (SVGColorCG)dlsym(h, "CGSVGColorCreateCGColor");
    });
    return gSVGRoot && gSVGNodeType && gSVGChildCount && gSVGChild && gSVGFind && gSVGPaintNone && gSVGPaint && gSVGPaintType
        && gSVGPaintColor && gSVGPaintGradient && gSVGStopCount && gSVGStop && gSVGStopColor && gSVGColorCG;
}

static void collectPaintColors(void *node, NSMutableArray *colors, int depth) {
    if (!node || depth > 256) return;
    // Shapes only (type 2): the root's own defaults (a black fill) and groups' (their shapes inherit them) do not count.
    if (gSVGNodeType(node) == 2) {
        for (int k = 0; k < 2; k++) {
            void *attribute = gSVGFind(node, k == 0 ? 0x12 : 0x39);   // CoreSVG's atoms for fill and stroke
            if (!attribute) continue;
            id none = (__bridge_transfer id)gSVGPaintNone();   // created: released by ARC
            void *paint = (__bridge void *)none;
            gSVGPaint(attribute, &paint);   // (the attribute's own paint, not retained)
            if (!paint) continue;
            switch (gSVGPaintType(paint)) {
            case 1: {   // a colour
                SVGColor c = gSVGPaintColor(paint);
                CGColorRef cg = gSVGColorCG(&c);
                if (cg) [colors addObject:CFBridgingRelease(cg)];
                break;
            }
            case 2: {   // a gradient: its stops
                void *gradient = gSVGPaintGradient(paint);
                size_t n = gradient ? gSVGStopCount(gradient) : 0;
                for (size_t i = 0; i < n; i++) {
                    void *stop = gSVGStop(gradient, i);
                    if (!stop) continue;
                    SVGColor c = gSVGStopColor(stop);
                    CGColorRef cg = gSVGColorCG(&c);
                    if (cg) [colors addObject:CFBridgingRelease(cg)];
                }
                break;
            }
            default: break;   // none, currentColor
            }
        }
    }
    size_t n = gSVGChildCount(node);
    for (size_t i = 0; i < n; i++) collectPaintColors(gSVGChild(node, i), colors, depth + 1);
}

NSArray *GRSVGPaintColors(NSData *svg) {
    if (!loadSVGTree()) return nil;
    void *document = gSVGCreate((__bridge CFDataRef)svg, NULL);
    if (!document) return nil;
    NSMutableArray *colors = [NSMutableArray array];
    @autoreleasepool { collectPaintColors(gSVGRoot(document), colors, 0); }
    gSVGRelease(document);
    return colors;
}

/// Every colour the document paints with is tagged Display P3 (Chrome's: color(display-p3 …) in the SVG it was compiled
/// from, in a rendition not marked P3). CoreSVG's writer writes those numbers as plain hex, read back as sRGB: duller
/// by up to 1.8 levels on average.
static BOOL documentColorsAreP3(void *document) {
    if (!loadSVGTree()) return NO;
    NSMutableArray *colors = [NSMutableArray array];
    @autoreleasepool { collectPaintColors(gSVGRoot(document), colors, 0); }
    if (colors.count == 0) return NO;
    for (id c in colors) {
        CFStringRef name = CGColorSpaceCopyName(CGColorGetColorSpace((__bridge CGColorRef)c));
        BOOL p3 = name && CFEqual(name, kCGColorSpaceDisplayP3);
        if (name) CFRelease(name);
        if (!p3) return NO;
    }
    return YES;
}

/// A document drawn by CoreSVG into 160 × 160 RGBA bytes, its canvas stretched over them.
static NSData *svgPixels(void *document, CGSize canvas) {
    const size_t side = 160;
    NSMutableData *bytes = [NSMutableData dataWithLength:side * side * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(bytes.mutableBytes, side, side, 8, side * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    if (canvas.width > 0 && canvas.height > 0) CGContextScaleCTM(ctx, side / canvas.width, side / canvas.height);
    gSVGDraw(ctx, document);
    CGContextRelease(ctx);
    return bytes;
}

static double meanDifference(NSData *a, NSData *b) {
    if (!a || !b || a.length != b.length || a.length == 0) return 255;
    const uint8_t *x = a.bytes, *y = b.bytes;
    double sum = 0;
    for (NSUInteger i = 0; i < a.length; i++) sum += abs((int)x[i] - (int)y[i]);
    return sum / a.length;
}

/// The shapes that have a stroke and no fill of their own (attribute or style) given `fill="none"`.
static NSData *strokesUnfilled(NSData *svg) {
    NSString *text = [[NSString alloc] initWithData:svg encoding:NSUTF8StringEncoding];
    if (!text) return svg;
    NSRegularExpression *shape = [NSRegularExpression regularExpressionWithPattern:@"<(circle|ellipse|rect|path|polygon|polyline)\\b([^>]*?)(/?)>"
                                                                           options:0 error:nil];
    NSMutableString *out = [NSMutableString string];
    __block NSUInteger at = 0;
    [shape enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        NSString *attributes = [text substringWithRange:[m rangeAtIndex:2]];
        BOOL stroked = [attributes containsString:@"stroke="] || [attributes containsString:@"stroke:"];
        BOOL filled = [attributes containsString:@" fill="] || [attributes containsString:@"fill:"];
        [out appendString:[text substringWithRange:NSMakeRange(at, m.range.location - at)]];
        if (stroked && !filled) {
            [out appendFormat:@"<%@ fill=\"none\"%@%@>", [text substringWithRange:[m rangeAtIndex:1]], attributes, [text substringWithRange:[m rangeAtIndex:3]]];
        } else {
            [out appendString:[text substringWithRange:m.range]];
        }
        at = NSMaxRange(m.range);
    }];
    [out appendString:[text substringFromIndex:at]];
    return [out dataUsingEncoding:NSUTF8StringEncoding];
}

/// VITRO_SVGDUMP=dir (a debugging aid): each layer's written SVG, and the document and the written file drawn at 1024.
static void GRDumpSVG(void *document, NSData *written, CGSize canvas, double difference) {
    static int counter = 0;
    NSString *dir = [NSString stringWithUTF8String:getenv("VITRO_SVGDUMP")];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    int k = __sync_add_and_fetch(&counter, 1);
    NSString *base = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%02d-%.2f", k, difference]];
    [written writeToFile:[base stringByAppendingString:@".svg"] atomically:YES];
    void *back = gSVGCreate((__bridge CFDataRef)written, NULL);
    for (int which = 0; which < 2; which++) {
        void *doc = which == 0 ? document : back;
        if (!doc) continue;
        const size_t side = 1024;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef ctx = CGBitmapContextCreate(NULL, side, side, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(space);
        if (canvas.width > 0 && canvas.height > 0) CGContextScaleCTM(ctx, side / canvas.width, side / canvas.height);
        gSVGDraw(ctx, doc);
        CGImageRef image = CGBitmapContextCreateImage(ctx);
        NSURL *url = [NSURL fileURLWithPath:[base stringByAppendingString:which == 0 ? @"-doc.png" : @"-written.png"]];
        CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
        CGImageDestinationAddImage(dest, image, NULL);
        CGImageDestinationFinalize(dest);
        CFRelease(dest); CGImageRelease(image); CGContextRelease(ctx);
    }
    if (back) gSVGRelease(back);
}

/// The written file's hex colours as Display P3, for comparing a P3 layer as it will be read: Vitro writes them so
/// (IconImport.displayP3Colors), and plain hex, read as sRGB, made every P3 layer look lost (Photo Booth 12.4 levels,
/// Safari 8.2, Contacts 4.9: all 0.00 once read as P3).
static NSData *asDisplayP3(NSData *svg) {
    NSString *text = [[NSString alloc] initWithData:svg encoding:NSUTF8StringEncoding];
    if (!text) return svg;
    // What CoreSVG's writer writes: #rrggbb or rgb(r,g,b) (VLC's cone).
    NSRegularExpression *colour = [NSRegularExpression regularExpressionWithPattern:
        @"((?:fill|stroke|stop-color|flood-color|lighting-color)\\s*[=:]\\s*\"?)(?:#([0-9a-fA-F]{6})\\b|rgb\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)\\s*\\))"
                                                                            options:0 error:nil];
    NSMutableString *out = [NSMutableString string];
    __block NSUInteger at = 0;
    [colour enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        double r, g, b;
        if ([m rangeAtIndex:2].location != NSNotFound) {
            unsigned v = 0;
            [[NSScanner scannerWithString:[text substringWithRange:[m rangeAtIndex:2]]] scanHexInt:&v];
            r = ((v >> 16) & 255) / 255.0; g = ((v >> 8) & 255) / 255.0; b = (v & 255) / 255.0;
        } else {
            r = [text substringWithRange:[m rangeAtIndex:3]].intValue / 255.0;
            g = [text substringWithRange:[m rangeAtIndex:4]].intValue / 255.0;
            b = [text substringWithRange:[m rangeAtIndex:5]].intValue / 255.0;
        }
        [out appendString:[text substringWithRange:NSMakeRange(at, m.range.location - at)]];
        [out appendFormat:@"%@color(display-p3 %.4f %.4f %.4f)", [text substringWithRange:[m rangeAtIndex:1]], r, g, b];
        at = NSMaxRange(m.range);
    }];
    [out appendString:[text substringFromIndex:at]];
    return [out dataUsingEncoding:NSUTF8StringEncoding];
}

/// How far a written file draws from the document, read as it will be (P3 layers' colours as P3).
static double roundTripDifference(NSData *want, NSData *written, CGSize canvas, BOOL p3) {
    void *back = gSVGCreate((__bridge CFDataRef)(p3 ? asDisplayP3(written) : written), NULL);
    double d = back ? meanDifference(want, svgPixels(back, canvas)) : 255;
    if (back) gSVGRelease(back);
    return d;
}

/// CoreSVG's writer leaves out `fill="none"`: a shape with a stroke only (Swiftcord's rings) came back filled black,
/// SVG's default, wherever the file was read again (Vitro, ictool, Icon Composer). The written file is drawn by CoreSVG
/// and compared with the document it came from; when they differ, stroked shapes without a fill get fill="none", and
/// that copy is kept if it draws closer to the document.
static NSData *GRFaithfulSVG(void *document, NSData *written, BOOL p3) {
    if (!loadSVGDrawing()) return written;
    CGSize canvas = gSVGCanvasSize(document);
    NSData *want = svgPixels(document, canvas);
    double before = roundTripDifference(want, written, canvas, p3);
    if (getenv("VITRO_SVGDUMP")) GRDumpSVG(document, p3 ? asDisplayP3(written) : written, canvas, before);
    if (getenv("VITRO_SVGLOG")) fprintf(stderr, "svg round trip: %.2f%s\n", before, p3 ? " (P3)" : "");
    if (before < 0.5) return written;
    NSData *fixed = strokesUnfilled(written);
    if ([fixed isEqualToData:written]) return written;
    double after = roundTripDifference(want, fixed, canvas, p3);
    if (getenv("VITRO_SVGLOG")) fprintf(stderr, "svg round trip: %.2f, with fill=none %.2f%s\n", before, after, after < before ? " (taken)" : "");
    return after < before ? fixed : written;
}

- (nullable instancetype)initWithURL:(NSURL *)url error:(NSError **)error {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI", RTLD_NOW);
        cls = objc_getClass("CUICatalog");
    });
    if (!cls) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError
                                            userInfo:@{NSLocalizedDescriptionKey: @"CoreUI's CUICatalog is not available on this system."}];
        return nil;
    }
    if (!(self = [super init])) return nil;
    NSError *e = nil;
    _url = url;
    _catalog = [[cls alloc] initWithURL:url error:&e];
    if (!_catalog) {
        if (error) *error = e ?: [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadCorruptFileError
                                                 userInfo:@{NSLocalizedDescriptionKey: @"The asset catalog could not be read.", NSFilePathErrorKey: url.path}];
        return nil;
    }
    return self;
}

- (NSArray<NSString *> *)appearanceNames {
    return [_catalog respondsToSelector:@selector(appearanceNames)] ? ([_catalog appearanceNames] ?: @[]) : @[];
}

/// Appearances that can hold an icon stack (the catalog's "System" / "Any" entries never do).
- (NSArray<NSString *> *)stackAppearances {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *a in self.appearanceNames) {
        if (![a isEqual:@"NSAppearanceNameSystem"] && ![a isEqual:@"UIAppearanceAny"]) [out addObject:a];
    }
    return out;
}

- (id)stackObject:(NSString *)name appearance:(NSString *)appearance idiom:(long)idiom {
    if (![_catalog respondsToSelector:@selector(iconLayerStackWithName:scaleFactor:deviceIdiom:deviceSubtype:displayGamut:appearanceName:locale:)]) return nil;
    id stack = [_catalog iconLayerStackWithName:name scaleFactor:1 deviceIdiom:idiom deviceSubtype:0 displayGamut:0 appearanceName:appearance locale:nil];
    return [stack respondsToSelector:@selector(layers)] ? stack : nil;
}

/// iOS and macOS catalogs file their stacks under no idiom; watchOS catalogs under the watch idiom (5), where the
/// lookup without one finds nothing (measured on the watchOS 27.2 runtime: NanoMaps' stack only with 5).
- (id)stackObject:(NSString *)name appearance:(NSString *)appearance {
    return [self stackObject:name appearance:appearance idiom:0] ?: [self stackObject:name appearance:appearance idiom:5];
}

- (BOOL)isWatchStack:(NSString *)name {
    for (NSString *a in [self stackAppearances]) {
        if ([self stackObject:name appearance:a idiom:0]) return NO;
        if ([self stackObject:name appearance:a idiom:5]) return YES;
    }
    return NO;
}

- (nullable CGImageRef)renderStack:(NSString *)name dark:(BOOL)dark clear:(BOOL)clear pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass {
    GRGraphicAppearance a = clear ? (dark ? GRGraphicAppearanceClearDark : GRGraphicAppearanceClearLight)
                                  : (dark ? GRGraphicAppearanceDark : GRGraphicAppearanceLight);
    return [self renderStack:name appearance:a pixels:pixels deviceClass:deviceClass];
}

- (nullable CGImageRef)renderStack:(NSString *)name appearance:(GRGraphicAppearance)look pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass {
    return [self renderStack:name appearance:look pixels:pixels deviceClass:deviceClass generation:27];
}

- (nullable CGImageRef)renderStack:(NSString *)name appearance:(GRGraphicAppearance)look pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass generation:(NSInteger)generation {
    BOOL dark = GRAppearanceIsDark(look), clear = GRAppearanceIsMono(look);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ dlopen("/System/Library/PrivateFrameworks/IconRendering.framework/IconRendering", RTLD_NOW); });
    Class descriptorClass = NSClassFromString(@"ICRFinalizationDescriptor"), configClass = NSClassFromString(@"ICRGlobalConfiguration"),
          modes = NSClassFromString(@"ICRRenderingMode");
    if (!descriptorClass || !configClass || !modes) return NULL;
    NSArray *names = self.appearanceNames;
    NSString *appearance = nil;
    if (clear && [names containsObject:@"ISAppearanceTintable"]) appearance = @"ISAppearanceTintable";
    for (NSString *a in dark ? @[@"NSAppearanceNameDarkAqua", @"UIAppearanceDark"] : @[@"NSAppearanceNameAqua", @"UIAppearanceLight"]) {
        if (!appearance && [names containsObject:a]) appearance = a;
    }
    id stack = [self stackObject:name appearance:appearance ?: (dark ? @"NSAppearanceNameDarkAqua" : @"NSAppearanceNameAqua")];
    if (!stack && dark) stack = [self stackObject:name appearance:[names containsObject:@"UIAppearanceLight"] ? @"UIAppearanceLight" : @"NSAppearanceNameAqua"];
    if (![stack respondsToSelector:@selector(finalizedIconWithDescriptor:error:)]) return NULL;
    id mode = clear ? [modes clear] : [modes color];
    if (GRAppearanceIsTinted(look)) {   // the tint's Display P3 components, as Icon Composer passes them (GRRenderer)
        CGColorRef tint = [GRGraphicIcon tintColor] ?: CGColorGetConstantColor(kCGColorWhite);
        CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
        CGColorRef c = CGColorCreateCopyByMatchingToColorSpace(p3, kCGRenderingIntentDefault, tint, NULL);
        CGColorSpaceRelease(p3);
        const CGFloat *k = c ? CGColorGetComponents(c) : NULL;
        if (k) mode = [modes tintWithRed:k[0] green:k[1] blue:k[2] alpha:k[3]];
        if (c) CGColorRelease(c);
    }
    id descriptor = [[descriptorClass alloc] initWithSize:CGSizeMake(pixels, pixels) scale:1 deviceClass:deviceClass
                                               appearance:dark ? 1 : 0 renderingMode:mode];
    [descriptor setDesignGeneration:generation == 26 ? 1 : 2];   // the descriptor's 1 and 2 (see GRRenderer)
    NSError *error = nil;
    id finalized = [stack finalizedIconWithDescriptor:descriptor error:&error];
    if (!finalized) return NULL;
    id configuration = [[configClass alloc] init];
    [configuration setCanvasSize:CGSizeMake(pixels, pixels)];
    [configuration setEffectsAreEnabled:YES];
    [configuration setChicletDropShadow:@NO];      // otherwise the plate is drawn inset, with a shadow around it
    [configuration setRelativeIconInset:@0];
    CGImageRef image = [finalized renderedIconWithConfiguration:configuration];   // +0
    return image ? CGImageRetain(image) : NULL;
}

- (NSArray<NSString *> *)iconStackNames {
    // A stack named X keeps its groups as "X/Group…" and its artwork as "X_Assets/…": those prefixes are the candidates.
    NSArray *all = [_catalog respondsToSelector:@selector(allImageNames)] ? [_catalog allImageNames] : @[];
    NSMutableSet<NSString *> *candidates = [NSMutableSet set];
    for (NSString *n in all) {
        if (![n isKindOfClass:NSString.class]) continue;
        NSRange slash = [n rangeOfString:@"/"];
        if (slash.location == NSNotFound) continue;
        NSString *prefix = [n substringToIndex:slash.location];
        if ([prefix hasSuffix:@"_Assets"]) prefix = [prefix substringToIndex:prefix.length - 7];
        [candidates addObject:prefix];
    }
    NSArray *appearances = [self stackAppearances];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *c in candidates) {
        for (NSString *a in appearances) {
            if ([self stackObject:c appearance:a]) { [out addObject:c]; break; }
        }
    }
    return [out sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

static NSArray *point(CGPoint p) { return @[@(p.x), @(p.y)]; }

static NSDictionary *fillOf(id object) {
    NSMutableDictionary *f = [NSMutableDictionary dictionary];
    if ([object respondsToSelector:@selector(name)] && [object name]) f[@"name"] = [object name];
    id gradient = nil;
    CGColorRef color = NULL;
    if ([object respondsToSelector:@selector(gradientType)]) {
        gradient = object;   // the background itself
    } else if ([object respondsToSelector:@selector(cgColor)]) {
        color = [object cgColor];
    } else if ([object respondsToSelector:@selector(gradientOrColorName)]) {
        NSString *name = [object gradientOrColorName];
        if (name.length == 0) {
            // A layer of a stack built at run time carries its fill as a plain colour without a name (the Clock dock
            // tile's hands and Clock's dial numerals: white in Dark).
            CGColorRef plain = [object respondsToSelector:@selector(color)] ? [object color] : NULL;
            if (!plain) return nil;
            f[@"color"] = (__bridge id)plain;
            return f;
        }
        f[@"name"] = name;
        gradient = [object gradient];
        if (!gradient) color = [object color];
    }
    if (gradient) {
        f[@"gradientType"] = @([gradient gradientType]);
        f[@"colors"] = [gradient colors] ?: @[];
        f[@"stops"] = [gradient colorStops] ?: @[];
        f[@"start"] = point([gradient gradientStartPoint]);
        f[@"end"] = point([gradient gradientEndPoint]);
        return f;
    }
    if (color) {
        f[@"color"] = (__bridge id)color;
        return f;
    }
    return nil;
}

- (NSArray<NSString *> *)localizations {
    NSObject *store = [_catalog respondsToSelector:@selector(_themeStore)] ? [_catalog _themeStore] : nil;
    NSDictionary *names = [store respondsToSelector:@selector(localizations)] ? [store localizations] : nil;
    return [names isKindOfClass:NSDictionary.class] ? [names.allKeys sortedArrayUsingSelector:@selector(compare:)] : @[];
}

/// The catalog opened again with `localization` preferred (self for nil). Switching one CUICatalog's preferred
/// localization back and forth stops working: on Dictionary, after six languages its lookups returned nothing, and
/// lookups for a language set earlier gave the default artwork. One catalog per language, set once, does not.
- (GRCatalog *)localized:(nullable NSString *)localization {
    if (localization.length == 0) return self;
    @synchronized (self) {
        if (!_localized) _localized = [NSMutableDictionary dictionary];
        GRCatalog *c = _localized[localization];
        if (!c) {
            c = [[GRCatalog alloc] initWithURL:_url error:nil];
            if (!c || ![c->_catalog respondsToSelector:@selector(_setPreferredLocalization:)]) return self;
            [c->_catalog _setPreferredLocalization:localization];
            _localized[localization] = c;
        }
        return c;
    }
}

- (nullable NSDictionary *)iconStack:(NSString *)name appearance:(NSString *)appearance localization:(nullable NSString *)localization {
    return [[self localized:localization] iconStack:name appearance:appearance];
}

- (nullable CGImageRef)renderStack:(NSString *)name dark:(BOOL)dark clear:(BOOL)clear pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass localization:(nullable NSString *)localization {
    return [[self localized:localization] renderStack:name dark:dark clear:clear pixels:pixels deviceClass:deviceClass];
}

- (nullable NSDictionary *)iconStack:(NSString *)name appearance:(NSString *)appearance {
    id stack = [self stackObject:name appearance:appearance];
    if (!stack) return nil;
    NSMutableDictionary *out = [GRStackDictionary(stack) mutableCopy];
    // The CoreUI that compiled the catalog (975: iOS 26.5's, 1011: macOS and iOS 27.2's), which changes how System
    // Light and Dark backgrounds are stored (IconImport.fillJSON).
    id store = [_catalog respondsToSelector:@selector(_themeStore)] ? [_catalog _themeStore] : nil;
    if ([out[@"background"] isKindOfClass:NSDictionary.class] && [store respondsToSelector:@selector(distilledInCoreUIVersion)]) {
        NSMutableDictionary *f = [out[@"background"] mutableCopy];
        f[@"coreUIVersion"] = @([store distilledInCoreUIVersion]);
        out[@"background"] = f;
    }
    return out;
}

NSDictionary *GRStackDictionary(id stack) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    CGSize size = [stack respondsToSelector:@selector(size)] ? [stack size] : CGSizeMake(1024, 1024);
    out[@"size"] = @[@(size.width), @(size.height)];
    NSMutableArray *groups = [NSMutableArray array];
    SVGWrite write = svgWrite();
    for (id item in [stack layers]) {
        if (![item respondsToSelector:@selector(gathersSpecularByElement)]) {   // the background
            NSDictionary *fill = fillOf(item);
            if (fill && !out[@"background"]) out[@"background"] = fill;
            continue;
        }
        NSMutableDictionary *g = [NSMutableDictionary dictionary];
        g[@"name"] = [item name] ?: @"";
        g[@"opacity"] = @([item opacity]);
        g[@"blendMode"] = @([item blendMode]);
        g[@"blur"] = @([item blurStrength]);
        g[@"individualLighting"] = @([item gathersSpecularByElement]);
        g[@"shadowStyle"] = @([item shadowStyle]);
        g[@"shadowOpacity"] = @([item shadowOpacity]);
        g[@"specular"] = @([item hasSpecular]);
        g[@"specularPlacement"] = @([item specularPlacement]);
        g[@"translucency"] = @([item translucency]);
        g[@"refractionStrength"] = @([item refractionStrength]);
        g[@"refractionHeight"] = @([item refractionHeight]);
        NSMutableArray *layers = [NSMutableArray array];
        for (id l in [item layers]) {
            NSMutableDictionary *d = [NSMutableDictionary dictionary];
            d[@"name"] = [l name] ?: @"";
            CGRect r = [l respondsToSelector:@selector(frame)] ? [l frame] : CGRectZero;
            d[@"frame"] = @[@(r.origin.x), @(r.origin.y), @(r.size.width), @(r.size.height)];
            d[@"opacity"] = @([l opacity]);
            d[@"blendMode"] = @([l blendMode]);
            d[@"glass"] = @([l hasLightingEffects]);
            if ([l respondsToSelector:@selector(blurStrength)]) d[@"blur"] = @([l blurStrength]);
            NSDictionary *fill = fillOf(l);
            if (fill) d[@"fill"] = fill;
            // A layer copied into a stack built at run time (the Clock dock tile's ISLayeredIcon) has no rendition key,
            // and asking it for its rendition fails an assertion in CoreUI.
            BOOL keyed = [l respondsToSelector:@selector(renditionKey)] && [l renditionKey];
            id rendition = keyed && [l respondsToSelector:@selector(_rendition)] ? [l _rendition] : nil;
            // Mirrored in right-to-left languages (Icon Composer's "asset-mirroring"): the asset was compiled left to right
            // (its key's direction 5, assetutil's "5 - Pointing Right"), mostly also Flippable. A localized layer's base
            // artwork (Dictionary's "1.latin", Font Book's "5.a") is direction 5 without Flippable and the system mirrors
            // it all the same (measured with IconServices, languageDirection 2); its languages' own artwork is neither.
            id key = keyed ? [l renditionKey] : nil;
            BOOL leftToRight = [key respondsToSelector:@selector(themeDirection)] && [key themeDirection] == 5;
            if (leftToRight || ([rendition respondsToSelector:@selector(isFlippable)] && [rendition isFlippable])) d[@"flippable"] = @YES;
            if ([l respondsToSelector:@selector(svgDocument)] && [l svgDocument] && write) {
                NSMutableData *data = [NSMutableData data];
                write([l svgDocument], (__bridge CFMutableDataRef)data, NULL);
                // The colour space the SVG's colours are in (CoreUI's numbering; assetutil prints "p3" or "generic"):
                // none for a stack built at run time (sRGB).
                if ([rendition respondsToSelector:@selector(colorSpaceID)]) d[@"colorSpaceID"] = @([rendition colorSpaceID]);
                // Its colours drawn as Display P3: the rendition's colour space (3), or every colour tagged so.
                BOOL p3 = [d[@"colorSpaceID"] intValue] == 3 || documentColorsAreP3([l svgDocument]);
                if (p3) d[@"colorsP3"] = @YES;
                if (data.length) d[@"svg"] = GRFaithfulSVG([l svgDocument], data, p3);
            }
            if (!d[@"svg"] && [l respondsToSelector:@selector(image)]) {
                CGImageRef image = [l image];
                if (image) d[@"image"] = (__bridge id)image;
            }
            [layers addObject:d];
        }
        g[@"layers"] = layers;
        [groups addObject:g];
    }
    out[@"groups"] = groups;
    return out;
}

- (nullable CGImageRef)flatIcon:(NSString *)name {
    CGImageRef best = NULL;
    // iOS catalogs tag their prebuilt renditions with an idiom (1 phone, 2 pad; measured on the iOS 26.5 runtime): the
    // lookup without one finds nothing there. Light (no appearance) first.
    SEL withIdiom = @selector(iconImageWithName:scaleFactor:deviceIdiom:deviceSubtype:displayGamut:layoutDirection:sizeClassHorizontal:sizeClassVertical:desiredSize:appearanceName:);
    if ([_catalog respondsToSelector:withIdiom]) {
        for (NSNumber *idiom in @[@0, @1, @2, @3, @5, @7, @8]) {
            for (NSNumber *scale in @[@1, @2, @3]) {   // a 60 pt icon's largest is its 3× rendition
                id image = [_catalog iconImageWithName:name scaleFactor:scale.doubleValue deviceIdiom:idiom.longValue deviceSubtype:0 displayGamut:0
                                       layoutDirection:0 sizeClassHorizontal:0 sizeClassVertical:0 desiredSize:CGSizeMake(1024, 1024) appearanceName:nil];
                CGImageRef cg = [image respondsToSelector:@selector(image)] ? [image image] : NULL;
                if (cg && (!best || CGImageGetWidth(cg) > CGImageGetWidth(best))) best = cg;
            }
            if (best && CGImageGetWidth(best) >= 1024) break;
        }
    }
    if (!best && [_catalog respondsToSelector:@selector(iconImageWithName:scaleFactor:displayGamut:layoutDirection:desiredSize:)]) {
        for (NSNumber *scale in @[@1, @2, @3]) {
            id image = [_catalog iconImageWithName:name scaleFactor:scale.doubleValue displayGamut:0 layoutDirection:0 desiredSize:CGSizeMake(1024, 1024)];
            CGImageRef cg = [image respondsToSelector:@selector(image)] ? [image image] : NULL;
            if (cg && (!best || CGImageGetWidth(cg) > CGImageGetWidth(best))) best = cg;
        }
    }
    if (!best && [_catalog respondsToSelector:@selector(imageWithName:scaleFactor:)]) {
        for (NSNumber *scale in @[@1, @2, @3]) {
            id image = [_catalog imageWithName:name scaleFactor:scale.doubleValue];
            CGImageRef cg = [image respondsToSelector:@selector(image)] ? [image image] : NULL;
            if (cg && (!best || CGImageGetWidth(cg) > CGImageGetWidth(best))) best = cg;
        }
    }
    return best ? CGImageRetain(best) : NULL;
}

@end
