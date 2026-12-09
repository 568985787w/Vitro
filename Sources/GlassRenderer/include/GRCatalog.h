// GRCatalog: reads compiled Icon Composer icons back out of an asset catalog (Assets.car) with CoreUI's private
// CUICatalog. Plain values out; IconImport.swift turns them into an icon.json. Measured on macOS 27 (CoreUI-1011).
#import <Foundation/Foundation.h>
#import "GRGraphicIcon.h"
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface GRCatalog : NSObject
/// nil (and `error`) when CoreUI cannot open the file.
- (nullable instancetype)initWithURL:(NSURL *)url error:(NSError **)error;
/// The appearances the catalog was compiled with: NSAppearanceNameAqua / UIAppearanceLight, …DarkAqua / UIAppearanceDark,
/// ISAppearanceTintable, plus NSAppearanceNameSystem / UIAppearanceAny (which hold no icon stack).
@property (nonatomic, readonly) NSArray<NSString *> *appearanceNames;
/// The localizations the catalog holds artwork for, as it names them ("ja", "zh_CN", "zh_TW"…), sorted; empty for most.
/// Dictionary has 9 (one layer of its icon differs), Font Book 19.
@property (nonatomic, readonly) NSArray<NSString *> *localizations;
/// Names of the layered (Icon Composer) icons in the catalog, sorted.
- (NSArray<NSString *> *)iconStackNames;
/// Whether the stack is a watchOS icon's (filed under the watch idiom: a round icon on the 1088 pt watch canvas).
- (BOOL)isWatchStack:(NSString *)name;
/// One appearance's compiled icon, nil when the catalog has none for it:
///   size: [w, h]; background: fill;
///   groups (bottom to top): name, opacity, blendMode (CGBlendMode), blur, individualLighting, shadowStyle (0 none,
///     2 chromatic, 3 neutral), shadowOpacity, specular, specularPlacement (0 automatic, 1 inside, 2 outside),
///     translucency, refractionStrength, refractionHeight, layers;
///   layers (bottom to top): name (the asset's), frame [x, y, w, h] (canvas points, y down), opacity, blendMode, glass,
///     blur, fill (absent: the artwork's own colours), and svg (NSData) or image (CGImage);
///   fill: name, then color (CGColor), or gradientType (0: one colour, the renderer derives the other), colors, stops,
///     start and end ([x, y], unit points, y down).
- (nullable NSDictionary *)iconStack:(NSString *)name appearance:(NSString *)appearance;
/// The same, with the artwork of one of `localizations` (nil: the catalog's default). CoreUI's locale argument matches the
/// language only (zh_TW gave zh_CN's art), so this selects the catalog's own localization by name.
- (nullable NSDictionary *)iconStack:(NSString *)name appearance:(NSString *)appearance localization:(nullable NSString *)localization;
/// The largest flat image of a non-layered app icon, for apps built before Icon Composer.
- (nullable CGImageRef)flatIcon:(NSString *)name CF_RETURNS_RETAINED;
/// The system's own render of a stack: the catalog's stack for `appearance` (ISAppearanceTintable for Clear, where the
/// catalog has it) finalized by IconRendering and drawn `pixels` square, the plate filling the image (no margin or
/// shadow). deviceClass: 7 is what IconServices passes on macOS, 0 for iOS. NULL when it cannot be drawn.
- (nullable CGImageRef)renderStack:(NSString *)name dark:(BOOL)dark clear:(BOOL)clear pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass CF_RETURNS_RETAINED;
/// The same for any of the six appearances (Tinted with GRGraphicIcon's tint colour).
- (nullable CGImageRef)renderStack:(NSString *)name appearance:(GRGraphicAppearance)appearance pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass CF_RETURNS_RETAINED;
/// The same in design generation 26 or 27 (the renderer's Liquid Glass of iOS 26 or iOS 27).
- (nullable CGImageRef)renderStack:(NSString *)name appearance:(GRGraphicAppearance)appearance pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass generation:(NSInteger)generation CF_RETURNS_RETAINED;
/// The same in one of `localizations` (nil: the default).
- (nullable CGImageRef)renderStack:(NSString *)name dark:(BOOL)dark clear:(BOOL)clear pixels:(CGFloat)pixels
                       deviceClass:(NSInteger)deviceClass localization:(nullable NSString *)localization CF_RETURNS_RETAINED;
@end

/// A CUINamedIconLayerStack as plain values, in the format of -iconStack:appearance:.
NSDictionary *GRStackDictionary(id stack);

/// Every colour an SVG paints shapes with, as Icon Composer reads them for Dark (IconComposerFoundation walks the
/// document with CoreSVG): each shape's fill and stroke as CoreSVG resolves them (inherited from groups, `style`
/// included, whatever their opacity or whether they show), a gradient's stops; `none` and `currentColor` give none,
/// nor do the document's own defaults. nil when CoreSVG cannot read it.
NSArray *_Nullable GRSVGPaintColors(NSData *svg);

NS_ASSUME_NONNULL_END
