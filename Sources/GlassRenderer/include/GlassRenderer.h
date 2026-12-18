// GlassRenderer: the only module that touches Apple's private IconRendering framework.
// Describe a scene in pixels (top-left origin), get back a rendered CGImage.
// Tested with IconRendering-120 / macOS 27; check +loadProblem after every system update.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "GRCatalog.h"
#import "GRGraphicIcon.h"

NS_ASSUME_NONNULL_BEGIN

@interface GRLayer : NSObject
/// Retained by hand (as GRScene's CF properties): declared `strong __attribute__((NSObject))`, ARC retained it on set
/// and never released it, so every image a layer was given stayed alive (measured: each new 1920×1080 background,
/// 16 MB plus the renderer's copies, for good).
@property (nonatomic, nullable) CGImageRef image;
@property (nonatomic) CGRect frame;   // pixels, origin at the top-left of the canvas
@property (nonatomic) double opacity;
@property (nonatomic) BOOL glass;
@property (nonatomic) int blendMode;   // CGBlendMode value; blends with layers below in the same group
/// Goes up when `image`'s pixels were drawn again in place (the engine reuses a layer's bitmap): kept renders, which go
/// by the image's identity, tell the versions apart.
@property (nonatomic) NSUInteger imageVersion;
/// An SVG to hand to the renderer as vector artwork (as Icon Composer does) instead of `image`; `frame` is then its
/// whole page. The renderer finds the edges from the vector shape: bitmaps get specks along inner edges (measured).
@property (nonatomic, copy, nullable) NSURL *svgURL;
/// Fill for an SVG layer: a colour, or a two-colour linear gradient (unit points over the drawn part, y down).
@property (nonatomic, nullable) CGColorRef fillColor;   // retained by hand, as `image`
@property (nonatomic, copy, nullable) NSArray *gradientColors;   // CGColorRef ×2, or ×1: an automatic gradient
@property (nonatomic) CGPoint gradientStart;
@property (nonatomic) CGPoint gradientEnd;
@end

/// Layers in one group fuse into a single piece of glass and share its material.
@interface GRGroup : NSObject
@property (nonatomic, copy) NSArray<GRLayer *> *layers;   // bottom to top
@property (nonatomic) BOOL glass;
@property (nonatomic) BOOL specular;            // highlights and dark edges
@property (nonatomic) NSInteger shadowStyle;    // 0 none, 2 chromatic, 3 neutral
@property (nonatomic) double shadowOpacity;
@property (nonatomic) double translucency;
@property (nonatomic) double blur;
@property (nonatomic) double refractionHeight;
@property (nonatomic) double refractionStrength;
@property (nonatomic) double opacity;
@property (nonatomic) int blendMode;            // CGBlendMode value; blends with the groups below
@property (nonatomic) BOOL individualLighting;  // Icon Composer Mode: Individual (YES) / Combined (NO)
@property (nonatomic) NSInteger specularPlacement; // 0 automatic, 1 inside, 2 outside (as a compiled icon's)
/// Who made the group (Vitro's group id); the renderer never sees it. GRMaps reports it with the group's maps.
@property (nonatomic, copy, nullable) NSString *tag;
@end

typedef NS_ENUM(NSInteger, GRMode) {
    GRModeColor = 0,
    GRModeClear = 1,   // Icon Composer's Clear (Light, or Dark with `dark`)
    GRModeTint = 2,    // Icon Composer's Tinted, in `tintColor` (Light, or Dark with `dark`)
};

typedef NS_OPTIONS(NSInteger, GRSteps) {
    GRStepsHighlights   = 0x20,
    GRStepsDarklights   = 0x40,
    GRStepsShadow       = 0x80,
    GRStepsTranslucency = 0x100,
    GRStepsGlass        = 0x200,   // refraction and blur: off renders as both at 0 (measured)
    GRStepsAll          = 0x7f8,   // everything except the icon plate, its rim and its mask
};

@interface GRScene : NSObject
@property (nonatomic) CGSize pixelSize;
@property (nonatomic, copy) NSArray<GRGroup *> *groups;   // bottom to top; at least one is required
@property (nonatomic) double lightAngle;      // radians
@property (nonatomic) double lightIntensity;
@property (nonatomic) BOOL dark;
@property (nonatomic) GRSteps steps;
@property (nonatomic) GRMode mode;
@property (nonatomic, nullable) CGColorRef tintColor;   // GRModeTint: any colour space; alpha = tint strength
@property (nonatomic) NSInteger designGeneration;   // 26 or 27; 0 renders with effects disabled
@property (nonatomic) NSInteger deviceClass;        // 0 = iPhone/Mac square icon, 5 = Apple Watch (round)
/// Render as an app icon: the composited icon render, which masks to the icon shape and draws its rim when the
/// steps include them (0x1 plate, 0x2 / 0x4 rim highlights and dark edges, 0x800 mask).
@property (nonatomic) BOOL icon;
/// An icon's background, drawn by the renderer as the icon plate, as Icon Composer compiles the icon's fill: one colour
/// with `plateSolid` (a named colour), one colour without (an automatic gradient: a one-colour gradient of type 0, the
/// renderer derives the second colour), or two (a linear gradient, top to bottom). nil = clear plate.
@property (nonatomic, copy, nullable) NSArray *plateColors;   // CGColorRef
@property (nonatomic) BOOL plateSolid;
/// Clear or Tinted icon (`icon`): what is behind it. Then the icon is drawn as the system shows it on the desktop: the
/// system's own glass plate (refracting and blurring this picture) under the icon layer, as Icon Composer's canvas
/// does, instead of the flat render's grey plate. NULL draws the flat render.
@property (nonatomic, nullable) CGImageRef backdrop;
/// Where `backdrop` lies, in scene pixels (top-left origin); it may reach past the canvas, for the plate's edges.
@property (nonatomic) CGRect backdropRect;
/// Clear or Tinted: the renderer's full-bleed image instead, the channel-encoded picture the system blends onto what is
/// behind an icon (Core Animation's `clearIconBlendMode`, which ICRIconLayer gives its content layer): black where
/// the icon leaves what is behind as it is. Takes precedence over `backdrop`.
@property (nonatomic) BOOL fullBleed;
/// Where the plate and the icon layer are composited over `backdrop` (NULL: extended sRGB), and the space of the image:
/// the window's. The Clear blend's look depends on it: blended in Display P3, as the window and the Dock blend an icon
/// on such a screen, it comes out paler than in extended sRGB (measured off screen: 10 grey levels on average).
@property (nonatomic, nullable) CGColorSpaceRef compositingSpace;
/// The desktop's drop shadow under the icon (0: none, as Icon Composer draws it). The renderer then shrinks the icon
/// to leave room for the shadow: this is its relative inset (`ICRGlobalConfiguration.relativeIconInset`).
@property (nonatomic) double shadowInset;
/// Only this part of the canvas (pixels, y down; empty: all of it): the icon is finalized for the whole canvas, so its
/// effects are sized as there, and RenderBox draws only this rectangle of it (`renderImageInRect:`). The image is this
/// part's size (the canvas zoomed in renders what it shows). Only when `GRRenderer.canRenderRegion`.
@property (nonatomic) CGRect region;
@end

@interface GRRenderer : NSObject
/// nil when the system renderer is usable; otherwise a message for the user. Loads the framework on first call.
+ (nullable NSString *)loadProblem;
/// e.g. "IconRendering-120 using hardware renderer". Software rendering looks different and should be rejected.
+ (NSString *)environmentInfo;
/// nil when Clear and Tinted can be drawn over a backdrop (GRScene.backdrop); otherwise why not (then the flat render).
+ (nullable NSString *)liveProblem;
/// Whether `GRScene.region` works here (RenderBox's drawing call found and replaced).
@property (class, readonly) BOOL canRenderRegion;
/// Extended-range sRGB image with HDR headroom, or NULL on failure. Safe to call from any one thread at a time.
+ (nullable CGImageRef)renderScene:(GRScene *)scene
                        finalizeMs:(nullable double *)finalizeMs
                          renderMs:(nullable double *)renderMs CF_RETURNS_RETAINED NS_SWIFT_NAME(render(_:finalizeMs:renderMs:));
/// Renders several live-backdrop scenes together with one Core Animation flush and one GPU fence (NSNull where one fails).
+ (NSArray *)renderScenes:(NSArray<GRScene *> *)scenes NS_SWIFT_NAME(render(_:));
/// Checks only: the 3D view's Clear/Tinted planes laid flat as its view lays them, drawn off screen with Core Animation:
/// `background` filling the frame, `plate` over it, then a layer of black with the planes over it (in order),
/// blended onto those with `filter`, the system's for the appearance (`clearIconBlendMode`, `screenBlendMode` in Tinted
/// Dark). Every surface fills the frame; extended sRGB throughout.
+ (nullable CGImageRef)compositeClearBackground:(CGColorRef)background plate:(nullable IOSurfaceRef)plate
                                          planes:(NSArray *)planes filter:(NSString *)filter size:(CGSize)size CF_RETURNS_RETAINED;
@end

@class CALayer;

/// A single-pass colour icon with fixed artwork. Render on one thread at a time.
@interface GRLightIcon : NSObject
+ (nullable instancetype)iconWithScene:(GRScene *)scene NS_SWIFT_NAME(init(scene:));
- (nullable CGImageRef)renderAtAngle:(double)angle intensity:(double)intensity CF_RETURNS_RETAINED NS_SWIFT_NAME(render(angle:intensity:));
@end

/// A Clear or Tinted icon as the system's own layers, for the screen: the glass plate over a background picture with the
/// icon layer over it, as the desktop draws an icon. The window server draws them; nothing is read back, so moving the
/// picture under a tile costs a layout, not a render (GRRenderer's live render draws two frames off screen and reads
/// them back, about 10 ms however small the icon).
@interface GRLiveTile : NSObject
/// `scene` as for GRRenderer (icon, Clear or Tinted); its pixel size is `points` × the screen's scale.
+ (nullable instancetype)tileWithScene:(GRScene *)scene points:(CGFloat)points;
/// points × points, top-left origin, to add to a layer tree.
@property (nonatomic, readonly) CALayer *layer;
/// The picture behind the tile and where it lies, in the tile's points (reaching past the tile, for the plate's edges).
- (void)setBackdrop:(CGImageRef)picture rect:(CGRect)rect;
/// For strongly minified preview thumbnails only. The icon and mask keep their original resolution.
- (void)setBackdrop:(CGImageRef)picture rect:(CGRect)rect movingThumbnail:(BOOL)movingThumbnail;
/// Another light (radians, as GRScene.lightAngle), drawn again in place: no new finalized icon.
- (void)setLightAngle:(double)angle intensity:(double)intensity;
@end

/// Calls into SwiftUI's private, resilient API (arm64; SwiftCall.S). `fn` a setter of a value passed by address on a
/// struct at `self` (the struct's address goes in x20).
void GRSwiftSetIndirect(const void *fn, void *self, const void *value);
/// `fn` a static func taking a Float and returning a resilient value into `out` (x8).
void GRSwiftStaticFloatIndirect(const void *fn, void *out, float a);

NS_ASSUME_NONNULL_END


#import "GRMaps.h"   // after GRScene and GRGroup, which it uses
