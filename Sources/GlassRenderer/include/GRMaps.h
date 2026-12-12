// GRMaps: the renderer's own glass maps, read off the GPU while a scene is finalized (vitro maps).
// While finalizing, IconRendering draws each glass group's distance field into a half-float texture: height (0.5 on
// the shape's edge), the direction into the shape, and an edge-colour blur for the coloured shadow. Nothing hands
// them out, so this records the render passes Metal is given and copies their outputs. Research tooling: it swaps
// Metal's methods for the whole process, so only the `vitro maps` process installs it, never the app.
#import <Foundation/Foundation.h>
#import "GlassRenderer.h"

NS_ASSUME_NONNULL_BEGIN

/// One render pass: the textures it read and the one it wrote (its first colour attachment).
@interface GRCapturedPass : NSObject
@property (nonatomic, readonly) NSInteger index;          // in the order encoded, from 0 within the finalize
@property (nonatomic, readonly) NSArray<NSNumber *> *inputs;   // texture ids read by the fragment stage
@property (nonatomic, readonly) NSInteger output;         // texture id written; 0: none
@property (nonatomic, readonly) NSInteger width, height;
@property (nonatomic, readonly) NSUInteger pixelFormat;   // MTLPixelFormat
/// The written pixels, tightly packed rows; only for RGBA16Float (115), RGB10A2Unorm (90), BGRA8Unorm (80) and
/// R8Unorm (10) outputs.
@property (nonatomic, readonly, nullable) NSData *pixels;
@end

/// One scene the renderer finalized while recording, with the passes drawn from then until the next finalize (or
/// `stop`): some groups' maps are only computed when the icon is first drawn.
@interface GRFinalizeRecord : NSObject
@property (nonatomic, readonly) CGSize pixelSize;
@property (nonatomic, readonly) NSArray<NSString *> *groupTags;   // per scene group, bottom to top; "" for none
@property (nonatomic, readonly) NSArray<NSValue *> *groupBounds;  // CGRect: the union of the group's layer frames
/// Per scene group: whether it has glass to map (the group's and at least one layer's Liquid Glass on). The
/// renderer computes maps only for those (measured: Preview's three groups of glass-off layers get none).
@property (nonatomic, readonly) NSArray<NSNumber *> *groupHasGlass;
@property (nonatomic, readonly) NSArray<GRCapturedPass *> *passes;
@end

@interface GRMaps : NSObject
/// Swaps in the recording methods. Call before anything in the process renders. nil when done; otherwise why not.
+ (nullable NSString *)install;
/// Records every finalize until `stop`.
+ (void)start;
+ (NSArray<GRFinalizeRecord *> *)stop;
@end

/// GlassRenderer.m calls `observer` before (YES) and after (NO) each finalize.
void GRSetFinalizeObserver(void (^_Nullable observer)(GRScene *scene, BOOL before));

NS_ASSUME_NONNULL_END
