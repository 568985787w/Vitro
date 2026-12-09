#import "GRGraphicIcon.h"
#import "GRCatalog.h"
#import <objc/runtime.h>
#import <dlfcn.h>

// How the system draws a graphic icon, found with the Objective-C runtime and by calling it (macOS 27.2):
// - ISGraphicIconConfigurationParser reads the recipe dictionary (symbolName, symbolColors, enclosureColors as system
//   colour numbers, renderingMode); ISGraphicIconConfiguration carries those, and
//   +[ISGraphicSymbolDescriptor descriptorFromGraphicIconConfiguration:] makes the descriptor (an
//   IFGraphicSymbolDescriptor: name, size, appearance, appearanceVariant…).
// - -[IFSymbol imageForGraphicSymbolDescriptor:] draws it in this process: it builds a CUINamedIconLayerStack (an
//   automatic-gradient background in the enclosure colour, one group, the symbol as a bitmap layer) and hands it to
//   IconRendering through -[CUINamedIconLayerStack finalizedIconWithDescriptor:error:], with an ICRFinalizationDescriptor
//   (device class 7, appearance 0 or 1, rendering mode colour or clear). IconServices' agent draws the same image.
// - Appearance and variant on the descriptor: (0, 0) Default, (1, 0) Dark, (0, 2) Clear Light, (1, 2) Clear Dark.
//   Dark rebuilds the stack before finalizing it: a grey background and the symbol redrawn in the enclosure colour.
//   A tint colour on the descriptor changes nothing: Tinted is applied when the icon is shown.
// So the stack that reaches IconRendering is read with a hook on that method, for the calling thread only.

@interface NSObject (GRGraphicPrivate)
- (id)initWithConfigurationDictionary:(NSDictionary *)dict;
- (NSString *)symbolName;
- (NSArray *)symbolColors;
- (NSArray *)enclosureColors;
- (long)renderingMode;
- (void)setSymbolColors:(NSArray *)colors;
- (void)setEnclosureColors:(NSArray *)colors;
- (void)setRenderingMode:(long)mode;
+ (id)descriptorFromGraphicIconConfiguration:(id)configuration;
- (void)setName:(NSString *)name;
- (void)setSize:(CGSize)size;
- (void)setAppearance:(long)appearance;
- (void)setAppearanceVariant:(long)variant;
- (void)setTintColor:(id)color;
- (id)initWithCGColor:(CGColorRef)color;
- (id)initWithSymbolName:(NSString *)name bundleURL:(NSURL *)url;
- (id)imageForGraphicSymbolDescriptor:(id)descriptor;
- (id)_graphicVariantVectorGlyphForGraphicSymbolDescriptor:(id)descriptor resolvedRenderingMode:(long *)mode
                                          allowXOffsetFlip:(BOOL)allow shouldFlipSymbolImage:(BOOL *)flip;
- (CGImageRef)CGImage;
- (id)initWithType:(NSString *)type;
- (id)initWithURL:(NSURL *)url;
- (void)setLanguageDirection:(unsigned long)direction;
- (id)initWithSize:(CGSize)size scale:(double)scale;
- (id)prepareImageForDescriptor:(id)descriptor;
- (id)imageForDescriptor:(id)descriptor;
- (id)initWithDate:(NSDate *)date calendar:(NSCalendar *)calendar format:(long)format;
- (id)getLayerGroupOfHand:(id)hand withAngle:(double)angle;
- (id)initWithTypeIdentifier:(NSString *)type layerGroups:(NSArray *)groups;
@end

static id (*originalFinalize)(id, SEL, id, NSError **);
static __thread BOOL capturing;
static __thread CFTypeRef captured;   // the stack as plain values, retained

static id finalizeHook(id self, SEL cmd, id descriptor, NSError **error) {
    if (capturing && !captured) captured = CFBridgingRetain(GRStackDictionary(self));
    return originalFinalize(self, cmd, descriptor, error);
}

static CGColorRef gTint;

/// An IconServices descriptor set for one appearance: dark or light, variant 2 for Clear and Tinted (measured), and for
/// Tinted the tint as an IFColor (a CGColor or NSColor is refused: it asks the colour for a digest).
static void GRApplyAppearance(NSObject *descriptor, GRGraphicAppearance appearance) {
    [descriptor setAppearance:GRAppearanceIsDark(appearance) ? 1 : 0];
    [descriptor setAppearanceVariant:GRAppearanceIsMono(appearance) ? 2 : 0];
    if (GRAppearanceIsTinted(appearance) && [descriptor respondsToSelector:@selector(setTintColor:)]) {
        CGColorRef tint = gTint ?: CGColorGetConstantColor(kCGColorWhite);
        id color = [[NSClassFromString(@"IFColor") alloc] initWithCGColor:tint];
        if (color) [descriptor setTintColor:color];
    }
}

@implementation GRGraphicIcon

+ (void)setTintColor:(CGColorRef)color {
    @synchronized (self) {
        CGColorRef old = gTint;
        gTint = color ? CGColorRetain(color) : NULL;
        if (old) CGColorRelease(old);
    }
}

+ (CGColorRef)tintColor { return gTint; }

+ (nullable NSString *)loadProblem {
    static NSString *problem;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSString *f in @[@"CoreUI", @"IconFoundation", @"IconServices", @"IconRendering"]) {
            NSString *path = [NSString stringWithFormat:@"/System/Library/PrivateFrameworks/%@.framework/%@", f, f];
            dlopen(path.UTF8String, RTLD_NOW | RTLD_GLOBAL);
        }
        for (NSString *name in @[@"ISGraphicIconConfigurationParser", @"ISGraphicIconConfiguration", @"ISGraphicSymbolDescriptor", @"IFSymbol", @"CUINamedIconLayerStack"]) {
            if (!NSClassFromString(name)) { problem = [@"Missing private class: " stringByAppendingString:name]; return; }
        }
        Method m = class_getInstanceMethod(NSClassFromString(@"CUINamedIconLayerStack"), NSSelectorFromString(@"finalizedIconWithDescriptor:error:"));
        if (!m) { problem = @"Missing -[CUINamedIconLayerStack finalizedIconWithDescriptor:error:]"; return; }
        originalFinalize = (void *)method_setImplementation(m, (IMP)finalizeHook);
    });
    return problem;
}

static NSError *failure(NSString *text) {
    return [NSError errorWithDomain:@"GRGraphicIcon" code:1 userInfo:@{NSLocalizedDescriptionKey: text}];
}

+ (nullable NSDictionary *)stackForRecipe:(NSDictionary *)recipe appearance:(GRGraphicAppearance)appearance
                                   points:(CGFloat)points render:(CGImageRef *)render error:(NSError **)error {
    if (render) *render = NULL;
    NSString *problem = [self loadProblem];
    if (problem) { if (error) *error = failure(problem); return nil; }
    NSObject *parser = [[NSClassFromString(@"ISGraphicIconConfigurationParser") alloc] initWithConfigurationDictionary:recipe];
    NSString *symbolName = [parser symbolName];
    if (symbolName.length == 0) { if (error) *error = failure(@"The recipe names no symbol."); return nil; }
    NSObject *configuration = [[NSClassFromString(@"ISGraphicIconConfiguration") alloc] init];
    [configuration setSymbolColors:[parser symbolColors]];
    [configuration setEnclosureColors:[parser enclosureColors]];
    [configuration setRenderingMode:[parser renderingMode]];
    NSObject *descriptor = [NSClassFromString(@"ISGraphicSymbolDescriptor") descriptorFromGraphicIconConfiguration:configuration];
    [descriptor setName:symbolName];
    [descriptor setSize:CGSizeMake(points, points)];
    GRApplyAppearance(descriptor, appearance);
    NSObject *symbol = [[NSClassFromString(@"IFSymbol") alloc] initWithSymbolName:symbolName bundleURL:nil];

    if (captured) { CFRelease(captured); captured = NULL; }
    capturing = YES;
    id image = [symbol imageForGraphicSymbolDescriptor:descriptor];
    capturing = NO;
    NSDictionary *stack = captured ? CFBridgingRelease(captured) : nil;
    captured = NULL;
    CGImageRef cg = [image respondsToSelector:@selector(CGImage)] ? [image CGImage] : NULL;
    if (!stack || !cg) {
        if (error) *error = failure([NSString stringWithFormat:@"The system drew no icon for “%@”.", symbolName]);
        return nil;
    }
    if (render) *render = CGImageRetain(cg);

    NSMutableDictionary *out = [stack mutableCopy];
    out[@"symbolName"] = symbolName;
    // The symbol's outline: the graphic glyph's own path is the symbol inside its enclosure, its superclass's is the
    // symbol alone, in the pixels of the layer's bitmap (y up).
    SEL glyphSel = @selector(_graphicVariantVectorGlyphForGraphicSymbolDescriptor:resolvedRenderingMode:allowXOffsetFlip:shouldFlipSymbolImage:);
    Class base = NSClassFromString(@"CUINamedVectorGlyph");
    if ([symbol respondsToSelector:glyphSel] && base) {
        long mode = 0;
        BOOL flip = NO;
        id glyph = [symbol _graphicVariantVectorGlyphForGraphicSymbolDescriptor:descriptor resolvedRenderingMode:&mode allowXOffsetFlip:YES shouldFlipSymbolImage:&flip];
        CGPathRef (*basePath)(id, SEL) = (void *)class_getMethodImplementation(base, @selector(CGPath));
        if ([glyph isKindOfClass:base] && basePath) {
            CGPathRef path = basePath(glyph, @selector(CGPath));
            if (path && !CGPathIsEmpty(path)) out[@"symbolPath"] = (__bridge id)path;
        }
        out[@"renderingMode"] = @(mode);
        out[@"flipped"] = @(flip);
    }
    return out;
}

+ (nullable CGImageRef)renderType:(NSString *)type appearance:(GRGraphicAppearance)appearance points:(CGFloat)points {
    if ([self loadProblem]) return NULL;
    Class iconClass = NSClassFromString(@"ISTypeIcon"), descriptorClass = NSClassFromString(@"ISImageDescriptor");
    if (!iconClass || !descriptorClass) return NULL;
    NSObject *icon = [[iconClass alloc] initWithType:type];
    NSObject *descriptor = [[descriptorClass alloc] initWithSize:CGSizeMake(points, points) scale:2];
    // The same appearance and variant numbers as a graphic symbol descriptor's (Clear is variant 2, measured).
    GRApplyAppearance(descriptor, appearance);
    id image = [icon prepareImageForDescriptor:descriptor] ?: [icon imageForDescriptor:descriptor];
    CGImageRef cg = [image respondsToSelector:@selector(CGImage)] ? [image CGImage] : NULL;
    return cg ? CGImageRetain(cg) : NULL;
}

+ (nullable CGImageRef)renderApp:(NSURL *)url appearance:(GRGraphicAppearance)appearance rightToLeft:(BOOL)rightToLeft
                          points:(CGFloat)points {
    if ([self loadProblem]) return NULL;
    Class iconClass = NSClassFromString(@"ISIcon"), descriptorClass = NSClassFromString(@"ISImageDescriptor");
    if (!iconClass || !descriptorClass) return NULL;
    NSObject *icon = [[iconClass alloc] initWithURL:url];
    NSObject *descriptor = [[descriptorClass alloc] initWithSize:CGSizeMake(points, points) scale:2];
    GRApplyAppearance(descriptor, appearance);
    if ([descriptor respondsToSelector:@selector(setLanguageDirection:)]) [descriptor setLanguageDirection:rightToLeft ? 2 : 1];
    id image = [icon prepareImageForDescriptor:descriptor] ?: [icon imageForDescriptor:descriptor];
    CGImageRef cg = [image respondsToSelector:@selector(CGImage)] ? [image CGImage] : NULL;
    return cg ? CGImageRetain(cg) : NULL;
}

+ (nullable NSDictionary *)stackForDate:(NSDate *)date locale:(nullable NSString *)localeIdentifier format:(NSInteger)format
                             appearance:(GRGraphicAppearance)appearance points:(CGFloat)points
                                 render:(CGImageRef *)render error:(NSError **)error {
    if (render) *render = NULL;
    NSString *problem = [self loadProblem];
    if (problem) { if (error) *error = failure(problem); return nil; }
    static dispatch_once_t once;
    dispatch_once(&once, ^{ dlopen("/System/Library/PrivateFrameworks/CalendarUIKit.framework/CalendarUIKit", RTLD_NOW); });
    // The initializer is a category CalendarUIKit adds to ISIcon; [ISIcon alloc] gives IconServices' factory placeholder,
    // which does not have it (it builds a CUIKIcon).
    Class iconClass = NSClassFromString(@"ISIcon");
    if (!iconClass || !class_getInstanceMethod(iconClass, @selector(initWithDate:calendar:format:))) {
        if (error) *error = failure(@"CalendarUIKit's date icon is not available on this system.");
        return nil;
    }
    NSCalendar *calendar = [[NSCalendar currentCalendar] copy];
    if (localeIdentifier.length) calendar.locale = [NSLocale localeWithLocaleIdentifier:localeIdentifier];
    id icon = [(id)class_createInstance(iconClass, 0) initWithDate:date calendar:calendar format:format];
    NSObject *descriptor = [[NSClassFromString(@"ISImageDescriptor") alloc] initWithSize:CGSizeMake(points, points) scale:2];
    GRApplyAppearance(descriptor, appearance);

    if (captured) { CFRelease(captured); captured = NULL; }
    capturing = YES;
    id image = [icon prepareImageForDescriptor:descriptor] ?: [icon imageForDescriptor:descriptor];
    capturing = NO;
    NSDictionary *stack = captured ? CFBridgingRelease(captured) : nil;
    captured = NULL;
    CGImageRef cg = [image respondsToSelector:@selector(CGImage)] ? [image CGImage] : NULL;
    if (!stack || !cg) {
        if (error) *error = failure(@"The system drew no calendar icon for that date.");
        return nil;
    }
    if (render) *render = CGImageRetain(cg);
    return stack;
}

// The Clock dock tile (Clock.app's ClockDockTile.docktileplugin, macOS 27.2): -rotateClockHands reads the time and, for
// each of the hour and minute hands (+[ClockHand image]: HourHand and MinuteHand, 1024 px bitmaps in the plug-in's
// catalog), calls -getLayerGroupOfHand:withAngle: with the angle in radians clockwise from 12 (the hour hand's includes
// the minutes, the minute hand's the seconds). That rotates the bitmap and returns an ISIconLayerGroup (one element at
// 95 % opacity, white in Dark and Tinted, effects on; no specular, shadow style 1 at 0.125). It then draws an
// ISLayeredIcon of com.apple.application-icon.clock.base (CoreTypes' ClockBaseIcon: the dial; .arab and .deva for the
// other numerals) with those groups on top. The second hand (Clock's "show second hand" setting) is not part of it.
+ (nullable NSDictionary *)stackForClockHour:(double)hourAngle minute:(double)minuteAngle numerals:(nullable NSString *)numerals
                                  appearance:(GRGraphicAppearance)appearance points:(CGFloat)points
                                      render:(CGImageRef *)render error:(NSError **)error {
    if (render) *render = NULL;
    NSString *problem = [self loadProblem];
    if (problem) { if (error) *error = failure(problem); return nil; }
    static id tile;
    static NSArray *hands;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *plugin = [NSBundle bundleWithPath:@"/System/Applications/Clock.app/Contents/PlugIns/ClockDockTile.docktileplugin"];
        Class tileClass = [plugin load] ? NSClassFromString(@"ClockDockTile") : nil;
        if (!tileClass || !class_getInstanceMethod(tileClass, @selector(getLayerGroupOfHand:withAngle:))) return;
        tile = [[tileClass alloc] init];   // only reads the hand images; observing starts with -setDockTile:
        id hour = [[tile valueForKey:@"hourHand"] valueForKey:@"image"], minute = [[tile valueForKey:@"minuteHand"] valueForKey:@"image"];
        if (hour && minute) hands = @[hour, minute];
    });
    Class layered = NSClassFromString(@"ISLayeredIcon");
    if (!hands || !layered) {
        if (error) *error = failure(@"Clock's dock tile is not available on this system.");
        return nil;
    }
    NSArray *groups;
    @synchronized (tile) {
        groups = @[[tile getLayerGroupOfHand:hands[0] withAngle:hourAngle], [tile getLayerGroupOfHand:hands[1] withAngle:minuteAngle]];
    }
    NSString *type = @"com.apple.application-icon.clock.base";
    if (numerals.length) type = [type stringByAppendingFormat:@".%@", numerals];
    id icon = [[layered alloc] initWithTypeIdentifier:type layerGroups:groups];
    NSObject *descriptor = [[NSClassFromString(@"ISImageDescriptor") alloc] initWithSize:CGSizeMake(points, points) scale:2];
    GRApplyAppearance(descriptor, appearance);

    if (captured) { CFRelease(captured); captured = NULL; }
    capturing = YES;
    id image = [icon imageForDescriptor:descriptor];
    capturing = NO;
    NSDictionary *stack = captured ? CFBridgingRelease(captured) : nil;
    captured = NULL;
    CGImageRef cg = [image respondsToSelector:@selector(CGImage)] ? [image CGImage] : NULL;
    if (!stack || !cg) {
        if (error) *error = failure(@"The system drew no clock icon.");
        return nil;
    }
    if (render) *render = CGImageRetain(cg);
    return stack;
}

@end
