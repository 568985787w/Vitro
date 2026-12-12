// GRMaps: records the render passes IconRendering encodes while finalizing a scene (GRMaps.h). Ported from the
// research spy (outputs/claude-pass-check/spy.m): the device, queue, command-buffer and render-encoder classes get
// recording methods; outside a finalize they only pass the call on.
#import "GRMaps.h"
#import <Metal/Metal.h>
#import <objc/runtime.h>

@interface GRCapturedPass ()
@property (nonatomic, readwrite) NSInteger index;
@property (nonatomic, readwrite) NSArray<NSNumber *> *inputs;
@property (nonatomic, readwrite) NSInteger output;
@property (nonatomic, readwrite) NSInteger width, height;
@property (nonatomic, readwrite) NSUInteger pixelFormat;
@property (nonatomic, readwrite, nullable) NSData *pixels;
@property (nonatomic, nullable) id<MTLTexture> snapshot; // a shared copy of the output, read once the GPU is done
@property (nonatomic, nullable) id<MTLCommandBuffer> buffer;
@property (nonatomic) NSMutableOrderedSet<NSNumber *> *reads;
@property (nonatomic, nullable) id<MTLTexture> target;
@end
@implementation GRCapturedPass
@end

@interface GRFinalizeRecord ()
@property (nonatomic, readwrite) CGSize pixelSize;
@property (nonatomic, readwrite) NSArray<NSString *> *groupTags;
@property (nonatomic, readwrite) NSArray<NSValue *> *groupBounds;
@property (nonatomic, readwrite) NSArray<NSNumber *> *groupHasGlass;
@property (nonatomic, readwrite) NSArray<GRCapturedPass *> *passes;
@property (nonatomic) NSMutableArray<GRCapturedPass *> *building;
@end
@implementation GRFinalizeRecord
@end

static NSMutableSet<NSString *> *gHooked;
static NSMapTable *gTextureIDs;   // texture → id (weak keys)
static NSMapTable *gEncoders;     // encoder → its pass, while it encodes
static NSInteger gNextTexture;
static NSMutableArray<GRFinalizeRecord *> *gRecords;
static GRFinalizeRecord *gCurrent;   // the latest finalize, while recording: it gets the passes until the next
static BOOL gRecording;
static __thread int tInside;         // our own encoders (the copies) are not passes
static id<MTLDevice> gDevice;
static NSObject *gLock;

static void hookMethod(Class cls, SEL sel, id block) {
    NSString *key = [NSString stringWithFormat:@"%s|%s", class_getName(cls), sel_getName(sel)];
    @synchronized (gLock) {
        if ([gHooked containsObject:key]) return;
        Method m = class_getInstanceMethod(cls, sel);
        if (!m) return;
        [gHooked addObject:key];
        IMP imp = imp_implementationWithBlock(block);
        if (!class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) method_setImplementation(m, imp);
    }
}
static IMP original(Class cls, SEL sel) { Method m = class_getInstanceMethod(cls, sel); return m ? method_getImplementation(m) : NULL; }

static NSNumber *textureID(id<MTLTexture> t) {
    if (!t) return @0;
    @synchronized (gLock) {
        NSNumber *n = [gTextureIDs objectForKey:t];
        if (!n) { n = @(++gNextTexture); [gTextureIDs setObject:n forKey:t]; }
        return n;
    }
}
static NSUInteger bytesPerPixel(MTLPixelFormat f) {
    switch (f) {
        case MTLPixelFormatRGBA16Float: return 8;
        case MTLPixelFormatBGRA8Unorm: return 4;
        case MTLPixelFormatRGB10A2Unorm: return 4;   // the glass maps at 256 px
        case MTLPixelFormatR8Unorm: return 1;
        default: return 0;   // structure only
    }
}
static GRCapturedPass *passOf(id encoder) { @synchronized (gLock) { return [gEncoders objectForKey:encoder]; } }

static void hookEncoder(id encoder) {
    Class c = [encoder class];
    SEL s1 = @selector(setFragmentTexture:atIndex:); IMP o1 = original(c, s1);
    if (o1) hookMethod(c, s1, ^(id self, id t, NSUInteger i) {
        GRCapturedPass *p = passOf(self);
        if (p && t) @synchronized (gLock) { [p.reads addObject:textureID(t)]; }
        ((void (*)(id, SEL, id, NSUInteger))o1)(self, s1, t, i);
    });
    SEL s2 = @selector(setFragmentTextures:withRange:); IMP o2 = original(c, s2);
    if (o2) hookMethod(c, s2, ^(id self, const id *ts, NSRange r) {
        GRCapturedPass *p = passOf(self);
        if (p) @synchronized (gLock) { for (NSUInteger k = 0; k < r.length; k++) if (ts[k]) [p.reads addObject:textureID(ts[k])]; }
        ((void (*)(id, SEL, const id *, NSRange))o2)(self, s2, ts, r);
    });
    SEL s3 = @selector(endEncoding); IMP o3 = original(c, s3);
    if (o3) hookMethod(c, s3, ^(id self) {
        ((void (*)(id, SEL))o3)(self, s3);
        GRCapturedPass *p = passOf(self);
        if (!p) return;
        @synchronized (gLock) { [gEncoders removeObjectForKey:self]; }
        id<MTLTexture> t = p.target;
        p.target = nil;
        if (!t || !bytesPerPixel(t.pixelFormat) || t.sampleCount > 1 || t.framebufferOnly || t.storageMode == MTLStorageModeMemoryless) return;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:t.pixelFormat width:t.width height:t.height mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> copy = [gDevice newTextureWithDescriptor:d];
        if (!copy) return;
        tInside++;
        id<MTLBlitCommandEncoder> blit = [p.buffer blitCommandEncoder];
        [blit copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(t.width, t.height, 1)
                    toTexture:copy destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        tInside--;
        p.snapshot = copy;
    });
}

static void hookCommandBuffer(id buffer) {
    if (!buffer) return;
    Class c = [buffer class];
    SEL s = @selector(renderCommandEncoderWithDescriptor:); IMP o = original(c, s);
    if (!o) return;
    hookMethod(c, s, ^id(id self, MTLRenderPassDescriptor *d) {
        id encoder = ((id (*)(id, SEL, id))o)(self, s, d);
        if (!encoder || tInside) return encoder;
        GRFinalizeRecord *record;
        @synchronized (gLock) { record = gRecording ? gCurrent : nil; }
        if (!record) return encoder;
        GRCapturedPass *p = [GRCapturedPass new];
        p.reads = [NSMutableOrderedSet orderedSet];
        p.buffer = self;
        MTLRenderPassColorAttachmentDescriptor *a = d.colorAttachments[0];
        id<MTLTexture> t = a.resolveTexture ?: a.texture;
        if (t) {
            p.target = t;
            p.output = textureID(t).integerValue;
            p.width = (NSInteger)t.width; p.height = (NSInteger)t.height; p.pixelFormat = t.pixelFormat;
        }
        @synchronized (gLock) {
            p.index = (NSInteger)record.building.count;
            [record.building addObject:p];
            [gEncoders setObject:p forKey:encoder];
        }
        hookEncoder(encoder);
        return encoder;
    });
}

static void hookQueue(id queue) {
    if (!queue) return;
    Class c = [queue class];
    SEL s1 = @selector(commandBuffer); IMP o1 = original(c, s1);
    if (o1) hookMethod(c, s1, ^id(id self) { id b = ((id (*)(id, SEL))o1)(self, s1); hookCommandBuffer(b); return b; });
    SEL s2 = @selector(commandBufferWithUnretainedReferences); IMP o2 = original(c, s2);
    if (o2) hookMethod(c, s2, ^id(id self) { id b = ((id (*)(id, SEL))o2)(self, s2); hookCommandBuffer(b); return b; });
    SEL s3 = @selector(commandBufferWithDescriptor:); IMP o3 = original(c, s3);
    if (o3) hookMethod(c, s3, ^id(id self, id d) { id b = ((id (*)(id, SEL, id))o3)(self, s3, d); hookCommandBuffer(b); return b; });
}

@implementation GRMaps

+ (NSString *)install {
    static NSString *problem;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLock = [NSObject new];
        gHooked = [NSMutableSet set];
        gTextureIDs = [NSMapTable weakToStrongObjectsMapTable];
        gEncoders = [NSMapTable strongToStrongObjectsMapTable];
        gRecords = [NSMutableArray array];
        gDevice = MTLCreateSystemDefaultDevice();
        if (!gDevice) { problem = @"no Metal device"; return; }
        Class c = [gDevice class];
        SEL s1 = @selector(newCommandQueue); IMP o1 = original(c, s1);
        hookMethod(c, s1, ^id(id self) { id q = ((id (*)(id, SEL))o1)(self, s1); hookQueue(q); return q; });
        SEL s2 = @selector(newCommandQueueWithMaxCommandBufferCount:); IMP o2 = original(c, s2);
        hookMethod(c, s2, ^id(id self, NSUInteger n) { id q = ((id (*)(id, SEL, NSUInteger))o2)(self, s2, n); hookQueue(q); return q; });
        SEL s3 = NSSelectorFromString(@"newCommandQueueWithDescriptor:"); IMP o3 = original(c, s3);
        if (o3) hookMethod(c, s3, ^id(id self, id d) { id q = ((id (*)(id, SEL, id))o3)(self, s3, d); hookQueue(q); return q; });
        // Queues made before this (the renderer's, if it already drew) share these classes: one of each hooks them all.
        id<MTLCommandQueue> queue = [gDevice newCommandQueue];
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        if (!buffer) problem = @"could not make a Metal command buffer";
        GRSetFinalizeObserver(^(GRScene *scene, BOOL before) {
            @synchronized (gLock) {
                if (!gRecording) return;
                if (before) {
                    GRFinalizeRecord *r = [GRFinalizeRecord new];
                    r.pixelSize = scene.pixelSize;
                    NSMutableArray *tags = [NSMutableArray array], *bounds = [NSMutableArray array], *glass = [NSMutableArray array];
                    for (GRGroup *g in scene.groups) {
                        [tags addObject:g.tag ?: @""];
                        CGRect u = CGRectNull;
                        BOOL any = NO;
                        for (GRLayer *l in g.layers) { u = CGRectUnion(u, l.frame); any = any || l.glass; }
                        [glass addObject:@(g.glass && any)];
                        [bounds addObject:[NSValue valueWithRect:NSRectFromCGRect(u)]];
                    }
                    r.groupTags = tags; r.groupBounds = bounds; r.groupHasGlass = glass;
                    r.building = [NSMutableArray array];
                    gCurrent = r;
                    [gRecords addObject:r];
                }
                // After: keep recording into it. The renderer computes some groups' maps only once it draws (measured:
                // Preview's four groups, one map inside the finalize), so passes count until the next finalize or stop.
            }
        });
    });
    return problem;
}

+ (void)start {
    @synchronized (gLock) { [gRecords removeAllObjects]; gCurrent = nil; gRecording = YES; }
}

+ (NSArray<GRFinalizeRecord *> *)stop {
    NSArray<GRFinalizeRecord *> *records;
    @synchronized (gLock) { gRecording = NO; gCurrent = nil; records = [gRecords copy]; [gRecords removeAllObjects]; }
    for (GRFinalizeRecord *r in records) {
        for (GRCapturedPass *p in r.building) {
            id<MTLCommandBuffer> b = p.buffer;
            p.buffer = nil;
            p.inputs = p.reads.array;
            id<MTLTexture> copy = p.snapshot;
            p.snapshot = nil;
            if (!copy || !b) continue;
            if (b.status < MTLCommandBufferStatusCommitted) continue;   // never sent: no pixels
            [b waitUntilCompleted];
            if (b.status != MTLCommandBufferStatusCompleted) continue;
            NSUInteger row = copy.width * bytesPerPixel(copy.pixelFormat);
            NSMutableData *data = [NSMutableData dataWithLength:row * copy.height];
            [copy getBytes:data.mutableBytes bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, copy.width, copy.height) mipmapLevel:0];
            p.pixels = data;
        }
        r.passes = [r.building copy];
        r.building = nil;
    }
    return records;
}

@end
