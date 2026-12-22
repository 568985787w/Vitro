extension MonoStack {
    /// `MonoStack`'s shaders. In the pictures `info` and `weights` tell how they read (`Reading`): info.x what white reads
    /// as, info.y the kernel's own number, info.z 1 when the green channel holds the dark edges.
    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    constexpr sampler flat(filter::linear, address::clamp_to_edge);
    constexpr sampler deep(filter::linear, mip_filter::linear, max_anisotropy(4), address::clamp_to_edge);
    typedef texture2d<float, access::read> In;
    typedef texture2d<float, access::write> Out;
    struct Plane { float4 x, y, origin, view; float veil; int mode, glass, look; float4 box; };

    // ---- Measuring

    static float grey(In t, uint2 p, float4 weights) { return dot(t.read(p).rgb, weights.rgb); }
    // How much of a pixel a white shape covers, from what it reads as: Clear encodes it on a curve (measured at alpha
    // 0, 1/8 … 1), Tinted Dark as it is.
    static float coverOf(float v, float4 info) {
        if (info.z == 0) return saturate(v / info.x);
        const float c[9] = { 0, 0.107, 0.293, 0.503, 0.678, 0.785, 0.834, 0.848, 0.851 };
        v = clamp(v / info.x * 0.851, 0.0, 0.851);
        for (int i = 1; i < 9; i++) if (v <= c[i]) return (float(i - 1) + (v - c[i - 1]) / (c[i] - c[i - 1])) / 8;
        return 1;
    }

    // A layer's parts. The renders, over nothing (0) and over white (1): as it is, its artwork alone, its glass without
    // the highlight, with it, with the shadow (no highlight), and its shape. info.y: 1 for glass.
    kernel void measureParts(uint2 at [[thread_position_in_grid]], constant float4& info [[buffer(0)]], constant float4& w [[buffer(2)]],
        In own0 [[texture(0)]], In own1 [[texture(1)]], In art0 [[texture(2)]], In art1 [[texture(3)]], In quiet0 [[texture(4)]], In quiet1 [[texture(5)]],
        In bright0 [[texture(6)]], In bright1 [[texture(7)]], In shaded [[texture(8)]], In solid [[texture(9)]],
        Out a [[texture(10)]], Out b [[texture(11)]], Out c [[texture(12)]]) {
        float veil = info.x; bool glass = info.y > 0;
        uint2 p = clamp(at, uint2(1), uint2(own0.get_width() - 2, own0.get_height() - 2));   // the white picture leaves the outermost pixels out
        float own = grey(own0, p, w), lit = grey(bright0, p, w), ownDark = own0.read(p).g * info.z, dark = bright0.read(p).g * info.z;
        // How much of the white each lets through.
        float k = saturate((grey(own1, p, w) - own) / veil), kArt = saturate((grey(art1, p, w) - grey(art0, p, w)) / veil);
        float kQuiet = saturate((grey(quiet1, p, w) - grey(quiet0, p, w)) / veil), kBright = saturate((grey(bright1, p, w) - lit) / veil);
        float art = 1 - kArt, artFill = min(grey(art0, p, w) / veil, art), opacity = art > 0.004 ? saturate((1 - kQuiet) / art) : 0;
        float fill = grey(shaded, p, w) / veil, lightCover = kQuiet > 0.02 ? saturate(1 - kBright / kQuiet) : 0;
        float light = max(own / veil - fill * (1 - lightCover), 0.0), shadow = kBright > 0.02 ? saturate(1 - k / kBright) : 0;
        float shape = glass ? saturate(grey(solid, p, w) / veil) : 0, glassCover = glass ? coverOf(grey(solid, p, w), info) : 0;
        a.write(float4(fill, 1 - kQuiet, art, artFill), at);
        b.write(float4(light, lightCover, shadow, dark), at);
        c.write(float4(max(ownDark - dark, 0.0), shape, opacity, glassCover), at);
    }

    // The part of the canvas a layer draws on.
    kernel void measureBox(uint2 p [[thread_position_in_grid]], device atomic_uint* box [[buffer(0)]], In a [[texture(0)]], In b [[texture(1)]], In c [[texture(2)]]) {
        float4 u = a.read(p), v = b.read(p), w = c.read(p);
        float most = max(max3(abs(u.x), u.y, u.z), max(max(max3(v.x, v.y, v.z), v.w), max3(w.x, w.y, w.w)));
        if (most < 0.0015) return;
        atomic_fetch_min_explicit(&box[0], p.x, memory_order_relaxed);
        atomic_fetch_min_explicit(&box[1], p.y, memory_order_relaxed);
        atomic_fetch_max_explicit(&box[2], p.x, memory_order_relaxed);
        atomic_fetch_max_explicit(&box[3], p.y, memory_order_relaxed);
    }

    // The parts under another light. info.y 1: from the glass over nothing alone (own and bright1 are the same picture
    // then), the highlight taken for a white of 1.2 over the fill, which gives its cover.
    kernel void measureLight(uint2 at [[thread_position_in_grid]], constant float4& info [[buffer(0)]], constant float4& w [[buffer(2)]], constant uint2& origin [[buffer(3)]],
        In own0 [[texture(0)]], In bright0 [[texture(1)]], In bright1 [[texture(2)]], In a [[texture(3)]], In b [[texture(4)]], In c [[texture(5)]],
        Out newB [[texture(6)]], Out newC [[texture(7)]]) {
        uint2 p = clamp(at + origin, uint2(1), uint2(own0.get_width() - 2, own0.get_height() - 2));
        float own = grey(own0, p, w), lit = grey(bright0, p, w), ownDark = own0.read(p).g * info.z, dark = bright0.read(p).g * info.z;
        float fill = a.read(at).x, kQuiet = 1 - a.read(at).y; float4 oldC = c.read(at);
        float cover = info.y > 0 ? saturate((lit / info.x - fill) / max(1.2 - fill, 0.05))
                                 : kQuiet > 0.02 ? saturate(1 - saturate((grey(bright1, p, w) - lit) / info.x) / kQuiet) : 0;
        newB.write(float4(max(own / info.x - fill * (1 - cover), 0.0), cover, b.read(at).z, dark), at);
        newC.write(float4(info.y > 0 ? oldC.x : max(ownDark - dark, 0.0), oldC.yzw), at);
    }

    // Where a glass takes each pixel from: the phases of the waves it shows (cosine and sine, across and down, for each
    // of info.y periods, the longest first), less the pixel's own.
    kernel void measureBend(uint2 p [[thread_position_in_grid]], constant float4& info [[buffer(0)]], constant float* period [[buffer(1)]], constant float4& w [[buffer(2)]],
        In low [[texture(0)]], In high [[texture(1)]], In solid [[texture(2)]], Out map [[texture(3)]], array<In, 24> wave [[texture(4)]]) {
        float dark = grey(low, p, w), range = grey(high, p, w) - dark;
        if (range < 0.01 || grey(solid, p, w) < 0.0005) { map.write(float4(0), p); return; }
        float2 at = float2(p) + 0.5, d = 0;
        for (int n = 0; n < int(info.y); n++) {
            float q = period[n]; float2 own = 2 * M_PI_F * at / q; float4 v;
            for (int m = 0; m < 4; m++) v[m] = (grey(wave[n * 4 + m], p, w) - dark) * 2 / range - 1;
            float2 re = float2(v.x * cos(own.x) + v.y * sin(own.x), v.z * cos(own.y) + v.w * sin(own.y));
            float2 im = float2(v.y * cos(own.x) - v.x * sin(own.x), v.w * cos(own.y) - v.z * sin(own.y));
            for (int c = 0; c < 2; c++) if (length(float2(re[c], im[c])) > 0.75) {
                float f = atan2(im[c], re[c]) / (2 * M_PI_F) * q;
                d[c] = f + round((d[c] - f) / q) * q;
            }
        }
        map.write(float4(d / float(low.get_width()), 0, 1), p);
    }
    // The offsets carried a little past the glass's edge (they are read between pixels), and how far in its inside is
    // (z: the blur gathers nothing from the 3 pixels along the edge).
    kernel void growBend(uint2 p [[thread_position_in_grid]], constant float4& info [[buffer(0)]], constant float4& w [[buffer(2)]],
        In in [[texture(0)]], Out out [[texture(1)]], In solid [[texture(2)]]) {
        int2 last = int2(in.get_width(), in.get_height()) - 1; float inside = 1;
        for (int y = -3; y <= 3; y++) for (int x = -3; x <= 3; x++) if (x * x + y * y <= 9) {
            int2 q = int2(p) + int2(x, y);
            if (any(q < 0) || any(q > last) || coverOf(grey(solid, uint2(q), w), info) <= 0.5) inside = 0;
        }
        float4 v = in.read(p);
        if (v.w < 0.5) {
            float3 s = 0;
            for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
                float4 c = in.read(uint2(clamp(int2(p) + int2(x, y), int2(0), last)));
                if (c.w > 0.5) s += float3(c.xy, 1) * exp(-float(x * x + y * y));
            }
            if (s.z > 0) v.xy = s.xy / s.z;
        }
        out.write(float4(v.xy, inside, v.w), p);
    }

    // The plate less its light, so that the light blended back on (screen) gives the plate.
    kernel void takeLight(uint2 p [[thread_position_in_grid]], constant float4& tint [[buffer(1)]], constant float4& w [[buffer(2)]],
        In plate [[texture(0)]], In light [[texture(1)]], Out out [[texture(2)]]) {
        float4 c = plate.read(p); float3 l = clamp(dot(light.read(p).rgb, w.rgb) * tint.rgb, 0.0, 0.95);
        out.write(float4(c.a - (c.a - c.rgb) / (1 - l), c.a), p);
    }

    // ---- What a blurring glass shows, in its own plane

    // Where the view sees a point of the plane (shares of the canvas), as shares of the view.
    static float2 seenAt(float2 uv, constant Plane& u) { float3 q = u.x.xyz * uv.x + u.y.xyz * uv.y + u.origin.xyz; return q.xy / q.z * u.view.zw; }
    kernel void gatherBelow(uint2 p [[thread_position_in_grid]], constant Plane& u [[buffer(0)]],
        texture2d<float> below [[texture(0)]], Out out [[texture(1)]], texture2d<float> map [[texture(2)]]) {
        float side = float(out.get_width()); float4 s = 0;
        for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) {
            float2 uv = (float2(p) + (float2(x, y) + 0.5) / 4) / side; float m = 1;
            if (u.look == 3) { float4 b = map.sample(flat, uv); m = b.z; uv += b.xy; }
            if (m > 0) s += float4(below.sample(flat, seenAt(uv, u)).rgb, 1) * m;
        }
        out.write(s / 16, p);
    }
    // info: the direction, the reach, the side.
    kernel void blurBelow(uint2 p [[thread_position_in_grid]], constant int4& info [[buffer(0)]], constant float* k [[buffer(1)]], In in [[texture(0)]], Out out [[texture(1)]]) {
        float4 s = in.read(p) * k[0];
        for (int i = 1; i <= info.z; i++)
            s += (in.read(uint2(clamp(int2(p) + info.xy * i, 0, info.w - 1))) + in.read(uint2(clamp(int2(p) - info.xy * i, 0, info.w - 1)))) * k[i];
        out.write(s, p);
    }

    // ---- A view

    struct V { float4 p [[position]]; float2 uv; };
    vertex V wholeView(uint i [[vertex_id]]) { V o; o.uv = float2((i << 1) & 2, i & 2); o.p = float4(o.uv * 2 - 1, 0, 1); return o; }
    // The part of the plane the layer draws on; at the canvas's own edges a little beyond, for their smoothing.
    vertex V planeView(uint i [[vertex_id]], constant Plane& u [[buffer(0)]]) {
        float2 c = u.box.xy + float2(i & 1, i >> 1) * u.box.zw;
        c = select(c, select(float2(-0.01), float2(1.01), c > 0.5), c <= 0.0 || c >= 0.9999);
        float3 q = u.x.xyz * c.x + u.y.xyz * c.y + u.origin.xyz;
        V o; o.p = float4(2 * q.x * u.view.z - q.z, q.z - 2 * q.y * u.view.w, 0, q.z); o.uv = c; return o;
    }

    // What a pixel holds while a group is drawn. picture: the finished groups (white, dark edges, shade). fills: the
    // group's fill, its cover, its highlight, that one's cover. edges: its shadow, dark edge, shade. seen: the picture
    // below as the group's glass shows it; w: how much of the pixel is glass that has.
    struct S { float4 picture [[color(0)]]; float4 fills [[color(1)]]; float4 edges [[color(2)]]; float4 seen [[color(3)]]; };

    // How much of a pixel lies on the canvas, inside the icon's shape.
    static float inside(float2 uv, texture2d<float> shape) {
        float2 e = saturate(0.5 + min(uv, 1 - uv) / max(fwidth(uv), 1e-6)); float s = is_null_texture(shape) ? 1 : shape.sample(deep, uv).a;
        return e.x * e.y * s;
    }

    fragment S addPlateLight(V v [[stage_in]], S s, constant float4& w [[buffer(0)]], texture2d<float> light [[texture(0)]], texture2d<float> shape [[texture(3)]]) {
        S o = s; o.picture.r = max(dot(light.sample(flat, v.uv).rgb, w.rgb), 0.0) * inside(v.uv, shape); return o;
    }

    fragment S beginGroup(V v [[stage_in]], S s, constant int& carries [[buffer(0)]], In below [[texture(4)]]) {
        S o; o.picture = carries > 0 ? below.read(uint2(v.p.xy)) : s.picture; o.fills = 0; o.edges = 0; o.seen = float4(o.picture.rgb, 0); return o;
    }

    static float mixed(int mode, float b, float s) {
        switch (mode) {
        case 1: return min(b, s);
        case 2: return b * s;
        case 3: return max(b + s - 1, 0.0);
        case 4: return max(b, s);
        case 5: return b + s - b * s;
        case 6: return min(b + s, 1.0);
        case 7: return b <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s);
        case 8: return s <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s);
        case 9: return (1 - 2 * s) * b * b + 2 * s * b;
        default: return s;
        }
    }

    fragment S addLayer(V v [[stage_in]], S s, constant Plane& u [[buffer(0)]],
        texture2d<float> ta [[texture(0)]], texture2d<float> tb [[texture(1)]], texture2d<float> tc [[texture(2)]], texture2d<float> shape [[texture(3)]],
        texture2d<float> below [[texture(4)]], texture2d<float> map [[texture(5)]], texture2d<float> blurred [[texture(6)]]) {
        float2 at = (v.uv - u.box.xy) / u.box.zw; float4 a = ta.sample(deep, at), b = tb.sample(deep, at), c = tc.sample(deep, at);
        float2 dx = dfdx(v.uv), dy = dfdy(v.uv);
        float cut = inside(v.uv, shape);
        if (cut <= 0) return s;
        a *= cut; b *= cut; c *= cut;
        S o = s;

        // What the glass shows of the groups below.
        float glass = u.look > 0 ? c.w : 0;
        if (glass > 0.002 && s.seen.w < 1) {
            float3 here = below.sample(flat, v.p.xy * u.view.zw).rgb, shown = here;
            if (u.look == 1) {
                float px = 1.0 / map.get_width(); float2 q = v.uv + map.sample(flat, v.uv).xy;
                float2 gx = (map.sample(flat, v.uv + float2(px, 0)).xy - map.sample(flat, v.uv - float2(px, 0)).xy) / (2 * px);
                float2 gy = (map.sample(flat, v.uv + float2(0, px)).xy - map.sample(flat, v.uv - float2(0, px)).xy) / (2 * px);
                float steep = max(max(abs(gx.x), abs(gx.y)), max(abs(gy.x), abs(gy.y)));
                if (steep > 0.5 && steep < 24) {   // one pixel of the glass gathers many of the picture
                    shown = 0;
                    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
                        float2 r = (dx * x + dy * y) / 5;
                        shown += below.sample(flat, seenAt(q + r + gx * r.x + gy * r.y, u)).rgb;
                    }
                    shown /= 25;
                } else shown = below.sample(flat, seenAt(q, u)).rgb;
            } else { float4 f = blurred.sample(flat, v.uv); if (f.w > 1e-4) shown = f.rgb / f.w; }
            o.seen.rgb += glass * (1 - s.seen.w) * (shown - here);
            o.seen.w = max(s.seen.w, glass);
        }

        // Its fill over the group's fills so far.
        float art = a.z, artFill = a.w, under = s.fills.x, cover = s.fills.y, fill = a.x + (1 - art) * under;
        if (u.mode != 0 && cover > 0.001 && art > 0.001)
            fill = u.mode == 6 ? min(under + a.x, max(c.z * cut, cover))
                               : fill + art * cover * (mixed(u.mode, min(under / cover, 1.0), min(artFill / art, 1.0)) - min(artFill / art, 1.0));
        o.fills.x = max(fill, 0.0);
        o.fills.y = a.y + (1 - art) * cover;

        // Highlights and dark edges: over the fills; an upper glass hides those under it wherever it is.
        if (u.glass) {
            float k = max(1 - c.y * 50, 0.0);
            o.fills.z = b.x + k * s.fills.z;
            o.fills.w = b.y + k * s.fills.w;
            o.edges.y = max(b.w, k * s.edges.y);
        } else o.edges.y = max(s.edges.y, b.w);
        o.edges.z = 1 - (1 - c.x) * (1 - s.edges.z);
        o.edges.x = 1 - (1 - b.z) * (1 - s.edges.x);
        return o;
    }

    // The group onto the picture. group: what white reads as, the blend mode.
    fragment S endGroup(V v [[stage_in]], S s, constant float4& group [[buffer(0)]]) {
        float veil = group.x, cover = s.fills.y, fill = veil * s.fills.x, light = min(s.fills.w, 1.0), below = s.seen.r * (1 - s.edges.x);
        int mode = int(group.y);
        float white = mode == 0 || cover < 0.001 ? fill + (1 - cover) * below
                    : mode == 6 ? min(below + fill, 1.0)
                    : (1 - cover) * below + cover * mixed(mode, below, min(fill / cover, 1.0));
        float through = (1 - cover) * (1 - light) * (1 - s.edges.x);
        S o = s;
        o.picture = float4(max(white * (1 - light) + veil * s.fills.z, 0.0), max(s.edges.y, through * s.seen.g), 1 - (1 - s.edges.z) * (1 - through * s.seen.b), 1);
        return o;
    }

    // As the system's blend takes it: white in red and all the dark in green, or the tinted colour itself.
    fragment float4 finishView(V v [[stage_in]], constant float4& tint [[buffer(0)]], In in [[texture(0)]]) {
        float4 c = in.read(uint2(v.p.xy));
        return tint.w > 0 ? float4(c.r * tint.rgb, 1) : float4(c.r, min(c.g + c.b, 1.0), 0, 1);
    }
    """
}
