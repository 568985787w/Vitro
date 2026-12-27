extension MeasuredStack {
    /// `MeasuredStack`'s shaders, compiled twice: `colour` for Default and Dark, without it for Clear and Tinted, whose
    /// pictures are one grey. Both hold the same things in the same places; where a colour has red, green and blue, a grey
    /// has the white, its dark edge and its shade (or the first alone).
    ///
    /// In the pictures `info` and `weights` tell how they read (`Reading`): info.x what white reads as, info.y the
    /// kernel's own number, info.z 1 when the green channel holds the dark edges.
    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    constant bool colour [[function_constant(0)]];
    constexpr sampler flat(filter::linear, address::clamp_to_edge);
    constexpr sampler deep(filter::linear, mip_filter::linear, max_anisotropy(4), address::clamp_to_edge);
    typedef texture2d<float, access::read> In;
    typedef texture2d<float, access::write> Out;
    typedef texture2d<float> Tex;
    struct Plane { float4 x, y, origin, view; float veil; int mode, glass, look; float4 box; float fade; int cast; float filled; };
    constant int BENDS = 1, BLURS = 2, SPLITS = 4;   // Plane.look
    constant int MULTIPLIED = 1, ALONE = 2, ALONE_MULTIPLIED = 3, ALONE_OVER = 4;   // `Cast`

    // ---- Measuring

    static float grey(In t, uint2 p, float4 weights) { return dot(t.read(p).rgb, weights.rgb); }
    static float3 value(float4 c, float4 weights) { return colour ? c.rgb : float3(dot(c.rgb, weights.rgb), 0, 0); }
    static float3 value(In t, uint2 p, float4 weights) { return value(t.read(p), weights); }
    static float meanOf(float3 v) { return colour ? (v.r + v.g + v.b) / 3 : v.r; }
    // How much of a pixel a white shape covers, from what it reads as: Clear encodes it on a curve (measured at alpha
    // 0, 1/8 … 1), the others as it is.
    static float coverOf(float v, float4 info) {
        if (info.z == 0) return saturate(v / info.x);
        const float c[9] = { 0, 0.107, 0.293, 0.503, 0.678, 0.785, 0.834, 0.848, 0.851 };
        v = clamp(v / info.x * 0.851, 0.0, 0.851);
        for (int i = 1; i < 9; i++) if (v <= c[i]) return (float(i - 1) + (v - c[i - 1]) / (c[i] - c[i - 1])) / 8;
        return 1;
    }

    // Over white a strong highlight is cut at a little more than white, which reads as if it covered. Only dark edges do.
    static float covering(float cover, float3 white) { return colour ? cover * saturate((1.08 - max3(white.r, white.g, white.b)) / 0.08) : cover; }

    // A layer's parts. The renders, over nothing or black (0) and over white (1): as it is, its artwork alone, its glass
    // without the highlight, with it, with the shadow (no highlight), and its shape; its shadow alone where `cast` (a `Cast`)
    // asks for it. info.y: 1 for glass.
    kernel void measureParts(uint2 at [[thread_position_in_grid]], constant float4& info [[buffer(0)]], constant int& cast [[buffer(1)]], constant float4& w [[buffer(2)]],
        In own0 [[texture(0)]], In own1 [[texture(1)]], In art0 [[texture(2)]], In art1 [[texture(3)]], In quiet0 [[texture(4)]], In quiet1 [[texture(5)]],
        In bright0 [[texture(6)]], In bright1 [[texture(7)]], In shaded [[texture(8)]], In solid [[texture(9)]],
        Out fillOut [[texture(10)]], Out lightOut [[texture(11)]], Out marksOut [[texture(12)]], Out artOut [[texture(13)]],
        Out castOut [[texture(14)]], array<In, 7> shadows [[texture(15)]]) {
        float veil = info.x; bool glass = info.y > 0;
        uint2 p = clamp(at, uint2(1), uint2(own0.get_width() - 2, own0.get_height() - 2));   // the white picture leaves its corners out
        float3 own = value(own0, p, w), lit = value(bright0, p, w), art = value(art0, p, w), quiet = value(quiet0, p, w);
        // How much of the white each lets through.
        float k = saturate(meanOf(value(own1, p, w) - own) / veil), kArt = saturate(meanOf(value(art1, p, w) - art) / veil);
        float kQuiet = saturate(meanOf(value(quiet1, p, w) - quiet) / veil), kBright = saturate(meanOf(value(bright1, p, w) - lit) / veil);
        float lightCover = kQuiet > 0.02 ? covering(saturate(1 - kBright / kQuiet), value(bright1, p, w)) : 0;
        float3 fill = value(shaded, p, w) / veil, light = own / veil - fill * (1 - lightCover);
        // (Where a layer lets hardly anything through, its shadow under it neither shows nor can be told: noise.)
        float shadow = saturate(1 - k / max(kBright, 0.001)) * smoothstep(0.1, 0.4, kBright);
        float dark = 0, shade = 0;
        if (!colour) { light = max(light, 0.0); dark = bright0.read(p).g * info.z; shade = max(own0.read(p).g * info.z - dark, 0.0); }
        // Under a group that blends its shadow does show, and so does its colour.
        if (cast > 0) {
            // (Painted white an SVG loses its own transparency, and its shadow goes by that: its own colours tell, but where
            // they are too dark to show any.)
            float white = meanOf(value(shadows[1], p, w)), own = meanOf(value(shadows[4], p, w));
            float left = white > 0.01 ? meanOf(value(shadows[0], p, w)) / white : 1;
            if (own > 0.1 * veil) left = mix(left, meanOf(value(shadows[3], p, w)) / own, smoothstep(0.1, 0.3, own / veil));
            shadow = saturate((cast == ALONE ? 1 : 2) * (1 - left));
            if (cast >= ALONE && !colour) shade = shadows[2].read(p).g * info.z;
            if (cast != ALONE) castOut.write(float4(2 * (value(shadows[5], p, w) - value(shadows[6], p, w)) / veil, 0), at);
        }
        fillOut.write(float4(colour ? fill : float3(fill.r, dark, shade), 1 - kQuiet), at);
        lightOut.write(float4(light, lightCover), at);
        marksOut.write(float4(shadow, 1 - kArt, 0, glass ? coverOf(meanOf(value(solid, p, w)), info) : 0), at);
        artOut.write(float4(art / veil, 0), at);
    }

    // The part of the canvas a layer draws on.
    kernel void measureBox(uint2 p [[thread_position_in_grid]], device atomic_uint* box [[buffer(0)]], In a [[texture(0)]], In b [[texture(1)]], In c [[texture(2)]]) {
        float4 m = max(max(abs(a.read(p)), abs(b.read(p))), abs(c.read(p)) * float4(1, 1, 0, 1));
        if (max(max(m.x, m.y), max(m.z, m.w)) < 0.0015) return;
        atomic_fetch_min_explicit(&box[0], p.x, memory_order_relaxed);
        atomic_fetch_min_explicit(&box[1], p.y, memory_order_relaxed);
        atomic_fetch_max_explicit(&box[2], p.x, memory_order_relaxed);
        atomic_fetch_max_explicit(&box[3], p.y, memory_order_relaxed);
    }

    // The parts under another light: the highlight, and for a grey its dark edges and shade, which lie with the fill. The
    // renders may be smaller than the parts (`quick`), and so is the highlight then. box: the parts' place in the canvas.
    // info.y 1, quick: from two renders, over nothing or black (own0, bright0) and over white; a colour's with its shadow.
    // 2: the renders have no shadow, which was measured alone.
    static float2 onCanvasAt(uint2 at, Tex canvas, Out out, float4 box) {
        float2 px = 1.5 / float2(canvas.get_width(), canvas.get_height());
        return clamp(box.xy + (float2(at) + 0.5) / float2(out.get_width(), out.get_height()) * box.zw, px, 1 - px);
    }
    kernel void measureLight(uint2 at [[thread_position_in_grid]], constant float4& info [[buffer(0)]], constant float4& w [[buffer(2)]], constant float4& box [[buffer(3)]],
        Tex own0 [[texture(0)]], Tex bright0 [[texture(1)]], Tex bright1 [[texture(2)]], Tex fills [[texture(3)]], Out lightOut [[texture(4)]], Tex marks [[texture(5)]]) {
        constexpr sampler between(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float2 uv = onCanvasAt(at, own0, lightOut, box);
        float3 own = value(own0.sample(flat, uv), w), lit = value(bright0.sample(flat, uv), w);
        float2 here = (float2(at) + 0.5) / float2(lightOut.get_width(), lightOut.get_height()); float finer = log2(float(fills.get_width()) / lightOut.get_width());
        float4 f = fills.sample(between, here, level(finer));
        float3 fill = colour ? f.rgb : float3(f.r, 0, 0);
        float kQuiet = 1 - f.w, kBright = saturate(meanOf(value(bright1.sample(flat, uv), w) - lit) / info.x);
        // (With its shadow, which is told from what covers only where enough shows through, as in `measureParts`.)
        bool shaded = colour && info.y == 1;
        if (shaded) kBright /= max(1 - marks.sample(between, here, level(finer)).x, 0.001);
        float cover = kQuiet > 0.02 ? covering(saturate(1 - kBright / kQuiet), value(bright1.sample(flat, uv), w)) : 0;
        if (shaded) cover *= smoothstep(0.1, 0.4, kQuiet);
        float3 light = own / info.x - fill * (1 - cover);
        lightOut.write(float4(colour ? light : max(light, 0.0), cover), at);
    }
    kernel void measureEdges(uint2 at [[thread_position_in_grid]], constant float4& info [[buffer(0)]], constant float4& box [[buffer(3)]],
        Tex own0 [[texture(0)]], Tex bright0 [[texture(1)]], In fillIn [[texture(3)]], Out fillOut [[texture(4)]]) {
        float2 uv = onCanvasAt(at, own0, fillOut, box); float4 f = fillIn.read(at);
        f.y = bright0.sample(flat, uv).g * info.z;
        if (info.y == 0) f.z = max(own0.sample(flat, uv).g * info.z - f.y, 0.0);
        fillOut.write(f, at);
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
        map.write(float4(d / float2(low.get_width(), low.get_height()), 0, 1), p);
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

    // What the canvas shows more than the stack laid flat, where the canvas is opaque.
    kernel void measureRest(uint2 p [[thread_position_in_grid]], In flatStack [[texture(0)]], In canvas [[texture(1)]], Out out [[texture(2)]]) {
        float4 c = canvas.read(p); out.write(float4(c.a > 0.999 ? c.rgb - flatStack.read(p).rgb : float3(0), 0), p);
    }

    // Where System Glass changes what is behind it: three pictures and what the glass makes of them, a little wider.
    kernel void measureChange(uint2 p [[thread_position_in_grid]], array<In, 6> t [[texture(0)]], Out out [[texture(6)]]) {
        int2 last = int2(t[0].get_width(), t[0].get_height()) - 1; float most = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
            uint2 q = uint2(clamp(int2(p) + int2(x, y), int2(0), last));
            for (int n = 0; n < 3; n++) { float3 d = abs(t[n * 2 + 1].read(q).rgb - t[n * 2].read(q).rgb); most = max(most, max3(d.r, d.g, d.b)); }
        }
        out.write(float4(saturate((most - 0.004) / 0.03)), p);
    }

    // ---- What a glass shows, in its own plane

    // Where the view sees a point of the plane (shares of the canvas), as shares of the view.
    static float2 seenAt(float2 uv, constant Plane& u) { float3 q = u.x.xyz * uv.x + u.y.xyz * uv.y + u.origin.xyz; return q.xy / q.z * u.view.zw; }
    // The picture below as the plane has it behind it; for a blurring glass that bends too, bent. (red, blue: where a
    // glass that splits colours takes those from, `map` being green's.)
    kernel void gatherBelow(uint2 p [[thread_position_in_grid]], constant Plane& u [[buffer(0)]],
        Tex below [[texture(0)]], Out out [[texture(1)]], Tex map [[texture(2)]], Tex red [[texture(3)]], Tex blue [[texture(4)]]) {
        float2 size = float2(out.get_width(), out.get_height()); float4 s = 0;
        for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) {
            float2 uv = (float2(p) + (float2(x, y) + 0.5) / 4) / size, at = uv; float m = 1;
            if (u.look & BENDS) { float4 b = map.sample(flat, uv); m = b.z; at += b.xy; }
            if (m <= 0) continue;
            float3 c = below.sample(flat, seenAt(at, u)).rgb;
            if (u.look & SPLITS) {
                c.r = below.sample(flat, seenAt(uv + red.sample(flat, uv).xy, u)).r;
                c.b = below.sample(flat, seenAt(uv + blue.sample(flat, uv).xy, u)).b;
            }
            s += float4(c, 1) * m;
        }
        out.write(s / 16, p);
    }
    // info: the direction, the reach.
    kernel void blurBelow(uint2 p [[thread_position_in_grid]], constant int4& info [[buffer(0)]], constant float* k [[buffer(1)]], In in [[texture(0)]], Out out [[texture(1)]]) {
        float4 s = in.read(p) * k[0]; int2 last = int2(in.get_width(), in.get_height()) - 1;
        for (int i = 1; i <= info.z; i++)
            s += (in.read(uint2(clamp(int2(p) + info.xy * i, int2(0), last))) + in.read(uint2(clamp(int2(p) - info.xy * i, int2(0), last)))) * k[i];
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

    // What a pixel holds while a group is drawn. picture: the finished groups; w: the group's shadow. fills: the group's
    // fill and its cover. lights: its highlight and that one's cover. seen: the picture below as the group's glass shows
    // it; w: how much of the pixel is glass that has. (A grey's y and z: in picture and seen its dark edges and shade, in
    // fills those of the group.) From a group's first layer to its end picture.x is how much its artwork covers, and in a
    // colour y, z and w how much its shadow takes of each of the three. edge, in a colour: how dark the dark edges under
    // the group have made the picture (between groups that is in picture.w), y: the dark band around the group's glass,
    // z: the dark edges on it.
    struct S { float4 picture [[color(0)]]; float4 fills [[color(1)]]; float4 lights [[color(2)]]; float4 seen [[color(3)]]; float4 edge [[color(4)]]; };

    // A colour's dark edge, 0…1 dark: darker, down to below black, and more vivid. The renders over black and white show
    // only how dark (`bandOf`, from how much the light covers): they are cut at black, and have no colour.
    static float bandOf(float covers) { return clamp(covers / 0.3, 0.0, 1.0); }
    static float greyOf(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
    static float3 darkened(float3 c, float dark) { float y = greyOf(c); return (1 - 0.15 * dark) * y - 0.15 * dark + (1 + 0.25 * dark) * (c - y); }
    static float3 undarkened(float3 c, float dark) { float y = greyOf(c); return (y + 0.15 * dark) / (1 - 0.15 * dark) + (c - y) / (1 + 0.25 * dark); }
    // Highlights and dark edges make what they lie on more vivid, too: a quarter at full strength. Measured over black and white,
    // `light` has that for the layer's own fill only; this is what it lacks for `c`, the rest that lies there. dark: how dark its
    // edges are.
    static float3 livelier(float3 c, float3 light, float3 fill, float dark) {
        float bright = max((greyOf(light) + 0.15 * dark * (1 + greyOf(fill))) / 0.2, 0.0); return 0.25 * (bright + dark) * (c - greyOf(c));
    }

    // How much of a pixel lies on the canvas, inside the icon's shape.
    static float onCanvas(float2 uv) { float2 e = saturate(0.5 + min(uv, 1 - uv) / max(fwidth(uv), 1e-6)); return e.x * e.y; }
    static float inside(float2 uv, Tex shape) { return onCanvas(uv) * (is_null_texture(shape) ? 1 : shape.sample(deep, uv).a); }

    // The picture behind the icon.
    fragment S addStage(V v [[stage_in]], S s, In stage [[texture(0)]]) { S o = s; o.picture = float4(stage.read(uint2(v.p.xy)).rgb, 0); return o; }

    // The bottom plane: the icon's background, or in Tinted Dark the light on its plate.
    fragment S addBase(V v [[stage_in]], S s, constant float4& w [[buffer(0)]], Tex base [[texture(0)]], Tex shape [[texture(3)]]) {
        S o = s; float cut = inside(v.uv, shape);
        if (colour) { float4 c = base.sample(deep, v.uv) * cut; o.picture.rgb = c.rgb + (1 - c.a) * s.picture.rgb; }
        else o.picture.r = max(dot(base.sample(flat, v.uv).rgb, w.rgb), 0.0) * cut;
        return o;
    }

    fragment S beginGroup(V v [[stage_in]], S s, constant int& carries [[buffer(0)]], In below [[texture(4)]]) {
        float4 now = carries > 0 ? below.read(uint2(v.p.xy)) : s.picture;
        S o; o.fills = 0; o.lights = 0; o.seen = float4(now.rgb, 0); o.edge = float4(now.w, 0, 0, 0);
        o.picture = !colour ? float4(now.rgb, 0) : carries > 0 ? now : float4(now.r, 0, 0, 0); return o;
    }

    // (Colours above 1 or below 0 go in as they are and come out so: the renderer cuts them in the finished picture,
    // `drawn`. It cuts a group that adds its light and soft light before: `endGroup`, `addLayer`.)
    static float3 mixed(int mode, float3 b, float3 s) {
        switch (mode) {
        case 1: return min(b, s);
        case 2: return b * s;
        case 3: return b + s - 1;
        case 4: return max(b, s);
        case 5: return b + s - b * s;
        case 6: return b + s;
        case 7: return select(1 - 2 * (1 - b) * (1 - s), 2 * b * s, b <= 0.5);
        case 8: return select(1 - 2 * (1 - b) * (1 - s), 2 * b * s, s <= 0.5);
        case 9: return (1 - 2 * s) * b * b + 2 * s * b;
        default: return s;
        }
    }

    // The picture below through a glass that bends it. Where one pixel of the glass gathers many of the picture, 25 of them.
    static float3 bent(float2 uv, float2 dx, float2 dy, constant Plane& u, Tex below, Tex map) {
        float2 px = 1 / float2(map.get_width(), map.get_height()), q = uv + map.sample(flat, uv).xy;
        float2 gx = (map.sample(flat, uv + float2(px.x, 0)).xy - map.sample(flat, uv - float2(px.x, 0)).xy) / (2 * px.x);
        float2 gy = (map.sample(flat, uv + float2(0, px.y)).xy - map.sample(flat, uv - float2(0, px.y)).xy) / (2 * px.y);
        float steep = max(max(abs(gx.x), abs(gx.y)), max(abs(gy.x), abs(gy.y)));
        if (steep <= 0.5 || steep >= 24) return below.sample(flat, seenAt(q, u)).rgb;
        float3 s = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
            float2 r = (dx * x + dy * y) / 5;
            s += below.sample(flat, seenAt(q + r + gx * r.x + gy * r.y, u)).rgb;
        }
        return s / 25;
    }

    fragment S addLayer(V v [[stage_in]], S s, constant Plane& u [[buffer(0)]],
        Tex fills [[texture(0)]], Tex lights [[texture(1)]], Tex marks [[texture(2)]], Tex shape [[texture(3)]],
        Tex below [[texture(4)]], Tex map [[texture(5)]], Tex blurred [[texture(6)]], Tex artwork [[texture(7)]], Tex red [[texture(8)]], Tex blue [[texture(9)]], Tex tint [[texture(10)]]) {
        float2 at = (v.uv - u.box.xy) / u.box.zw; float4 a = fills.sample(deep, at), b = lights.sample(deep, at), m = marks.sample(deep, at);
        float3 artFill = u.mode != 0 ? artwork.sample(deep, at).rgb : float3(0);
        float2 dx = dfdx(v.uv), dy = dfdy(v.uv);
        float cut = inside(v.uv, shape) * u.fade;
        if (cut <= 0) return s;
        float3 takes = m.x, over = 0;
        if (colour && u.cast != 0 && u.cast != ALONE) {
            over = tint.sample(deep, at).rgb;
            if (u.cast != ALONE_OVER) takes = saturate(m.x - over);
            if (u.cast == MULTIPLIED) a.rgb -= (1 - a.w) * over;
        }
        takes *= cut; a *= cut; b *= cut; m *= cut; artFill *= cut;
        S o = s;

        // What the glass shows of the groups below.
        float glass = u.look > 0 ? m.w : 0;
        if (glass > 0.002 && s.seen.w < 1) {
            float3 here = below.sample(flat, v.p.xy * u.view.zw).rgb, shown = here;
            if (u.look & BLURS) { float4 f = blurred.sample(flat, v.uv); if (f.w > 1e-4) shown = f.rgb / f.w; }
            else {
                shown = bent(v.uv, dx, dy, u, below, map);
                if (u.look & SPLITS) { shown.r = bent(v.uv, dx, dy, u, below, red).r; shown.b = bent(v.uv, dx, dy, u, below, blue).b; }
            }
            o.seen.rgb += glass * (1 - s.seen.w) * (shown - here);
            o.seen.w = max(s.seen.w, glass);
        }
        // (The shadow that lies over it, at once: nothing keeps both how much it covers and its colour until the end.)
        if (colour && u.cast == ALONE_OVER) { o.seen.rgb = (1 - m.x) * o.seen.rgb + cut * over; takes = 0; }

        // Its fill over the group's fills so far.
        float art = m.y, cover = s.fills.w, covers = a.w + (1 - art) * cover; float3 under = s.fills.rgb, fill = a.rgb + (1 - art) * under;
        if ((u.mode == 3 || u.mode == 6) && cover > 0.001 && art > 0.001) {
            // Plus Darker and Plus Lighter add covers as well as colours, both up to what the group lets through (`most`). A
            // shape filled with a colour is that colour, added whole and then seen through the shape (`through`). A grey's
            // are cut at black and white, but not below what was there: where a glow ends, too little of it is left to tell
            // what its group lets through, and the light under it lost a line.
            float through = u.filled > 0 ? min(art / u.filled, 1.0) : cut, most = saturate(a.w / art);
            float4 own = a / through; float whole = min(own.w + cover, max(most, cover));
            float3 both = u.mode == 6 ? own.rgb + under : whole - (cover - under) - (own.w - own.rgb);
            if (!colour) both = u.mode == 6 ? min(both, max(most, under)) : max(both, 0.0);
            fill = mix(under, both, through); covers = mix(cover, whole, through);
        } else if (u.mode != 0 && cover > 0.001 && art > 0.001) {
            float3 own = artFill / art;
            fill += art * cover * (mixed(u.mode, under / cover, own) - (u.mode == 9 ? saturate(own) : own));
            if (u.mode == 9) fill = clamp(fill, 0.0, covers);
        }
        // Highlights and dark edges: over the fills; an upper glass hides those under it wherever it is.
        float k = u.glass ? 1 - u.fade * min(m.w / u.fade * 50, 1.0) : 1;
        if (!colour) fill = float3(max(fill.r, 0.0), max(a.y, k * under.y), 1 - (1 - a.z) * (1 - under.z));
        o.fills = float4(fill, covers);
        o.picture.x = art + (1 - art) * (cover > 0 ? s.picture.x : 0);
        if (u.glass && colour) {
            // The band around the glass is put on the finished group (`endGroup`); what is on the glass, and so on what it is
            // filled with, was measured there as it is. (Around it, what is below 0 is the shadow in the glass's colour.)
            float around = 1 - min(2 * m.w / u.fade, 1.0), filled = a.w + meanOf(a.rgb);
            float dark = filled > 0.01 ? (1 - around) * saturate(-meanOf(b.rgb) / (0.15 * filled)) : 0;
            o.edge.y = max(k * s.edge.y, bandOf(b.w) * around);
            o.edge.z = max(k * s.edge.z, dark);
            b = float4(mix(b.rgb, max(b.rgb, 0.0), around), b.w * (1 - around));
            b.rgb += livelier((1 - art) * under, b.rgb, a.rgb, dark);
        }
        if (u.glass) o.lights = b + k * s.lights;
        if (colour) o.picture.yzw = 1 - (1 - takes) * (1 - s.picture.yzw); else o.picture.w = 1 - (1 - m.x) * (1 - s.picture.w);
        return o;
    }

    // The group onto the picture. group: what white reads as, the blend mode, its opacity.
    // One that adds its light (Plus Lighter) is cut at white, after its opacity but before its translucency (`leaves`: how
    // much of it that leaves) lets what is below through.
    fragment S endGroup(V v [[stage_in]], S s, constant float4& group [[buffer(0)]]) {
        float veil = group.x, cover = s.fills.w, light = min(s.lights.w, 1.0), shadow = s.picture.w; int mode = int(group.y);
        float3 fill = veil * s.fills.rgb, below = s.seen.rgb * (1 - (colour ? s.picture.yzw : float3(shadow)));
        float leaves = min(cover / max(s.picture.x * group.z, 0.001), 1.0);
        float3 white = mode == 0 || cover < 0.001 ? fill + (1 - cover) * below
                     : mode == 6 ? below + clamp(fill, 0.0, leaves * max(1 - below, 0.0))
                     : (1 - cover) * below + cover * mixed(mode, below, fill / cover);
        if (mode == 9 && cover >= 0.001) white = saturate(white);
        white = white * (1 - light) + veil * s.lights.rgb + (colour ? livelier(white - fill, s.lights.rgb, fill, s.edge.z) : float3(0));
        if (colour) {   // A band around glass doesn't add to the dark edges under it: the darker of the two counts.
            float dark = 1 - (1 - s.edge.x * (1 - cover)) * (1 - s.edge.z), band = s.edge.y;
            if (band > dark) { white = darkened(undarkened(white, dark), band); dark = band; }
            S o = s; o.picture = float4(white, dark); return o;
        } else {
            float through = (1 - cover) * (1 - light) * (1 - shadow);
            float dark = through * s.seen.g, shade = 1 - (1 - s.fills.z) * (1 - through * s.seen.b);
            if (mode != 0 && cover >= 0.001) {   // darkness blends as a light would that is white where nothing is dark
                float3 lit = float3(1 - s.seen.g, (1 - s.fills.z) * (1 - s.seen.b), 0);
                lit = mode == 6 ? lit + min(cover, leaves * (1 - lit)) : (1 - cover) * lit + cover * mixed(mode, lit, float3(1));
                dark = (1 - light) * (1 - lit.x); shade = 1 - lit.y;
            }
            white = float3(max(white.r, 0.0), max(s.fills.y, dark), shade);
        }
        S o = s; o.picture = float4(white, 1); return o;
    }

    // What System Glass made of the picture below, where it changes it.
    fragment S addSystemGlass(V v [[stage_in]], S s, constant Plane& u [[buffer(0)]], Tex picture [[texture(0)]], Tex where [[texture(1)]]) {
        S o = s; o.picture.rgb = mix(s.picture.rgb, picture.sample(deep, v.uv).rgb, where.sample(flat, v.uv).r * onCanvas(v.uv) * u.fade); return o;
    }

    // A colour as the renderer's finished picture has it: cut in Display P3, at 0 and at a little more than white.
    static float3 linear(float3 c) { float3 a = abs(c); return sign(c) * select(powr((a + 0.055) / 1.055, 2.4), a / 12.92, a <= 0.04045); }
    static float3 encoded(float3 c) { float3 a = abs(c); return sign(c) * select(1.055 * powr(a, 1 / 2.4) - 0.055, a * 12.92, a <= 0.0031308); }
    static float3 drawn(float3 c) {
        const float3x3 toP3 = float3x3(float3(0.8224621, 0.0331942, 0.0170826), float3(0.1775380, 0.9668058, 0.0723974), float3(0, 0, 0.9105199));
        const float3x3 toRGB = float3x3(float3(1.2249402, -0.0420569, -0.0196376), float3(-0.2249402, 1.0420571, -0.0786361), float3(0, 0, 1.0982735));
        return encoded(toRGB * linear(clamp(encoded(toP3 * linear(c)), 0.0, 1.083)));
    }

    fragment S addRest(V v [[stage_in]], S s, constant float& strength [[buffer(0)]], Tex rest [[texture(0)]]) {
        S o = s; o.picture.rgb = drawn(s.picture.rgb) + rest.sample(flat, v.uv).rgb * strength * onCanvas(v.uv); return o;
    }

    // Clear and Tinted: the bottom plane, the glass plate, drawn over what the camera sees behind it. In Tinted Dark less
    // the light the picture has of it, so that the light blended back on gives the plate.
    fragment S addPlate(V v [[stage_in]], S s, constant float4& w [[buffer(0)]], constant float4& tint [[buffer(1)]],
        Tex plate [[texture(0)]], Tex light [[texture(1)]], Tex shape [[texture(3)]]) {
        S o = s; float4 c = plate.sample(deep, v.uv);
        if (!is_null_texture(light)) {
            float3 l = clamp(dot(light.sample(flat, v.uv).rgb, w.rgb) * inside(v.uv, shape) * tint.rgb, 0.0, 0.95);   // (as `addBase` drew it)
            c.rgb = c.a - (c.a - c.rgb) / (1 - l);
        }
        o.fills = c * onCanvas(v.uv); return o;
    }

    // An icon's content on what is behind it, as the system's icon layer blends it: in Tinted Dark, whose content is the
    // tinted colour itself, Core Animation's screenBlendMode, in the others its clearIconBlendMode. That one, measured off
    // screen (0.002 off at most): white is what is behind it, more vivid and much lighter; red tells how much of that, green
    // darkens. Left to Core Animation on the screen, the white followed the display's headroom, and on a display that shows
    // brighter than white it was up to a tenth lighter than the canvas's.
    static float3 blended(float3 b, float3 c, float4 tint) {
        if (tint.w > 0) return b + c.r * tint.rgb * (1 - b);
        float3 white = min(0.9 + 2 * b - 0.4 * dot(b, float3(0.2126, 0.7152, 0.0722)), 1.0859);
        return mix(b, white, c.r) - min(c.g + c.b, 1.0);
    }

    // As the view takes it: a colour that, over the stage, gives the picture. (Four times as opaque as it has to be: Core
    // Animation matches a colour to the display before it blends it, and a strong one that lets much of the stage through
    // came out off.) `whole`: with the stage, opaque, to fade in over another picture.
    fragment S finishView(V v [[stage_in]], S s, constant float4& stage [[buffer(0)]], constant float4& tint [[buffer(1)]], constant int& whole [[buffer(2)]], In in [[texture(0)]], In behind [[texture(1)]]) {
        uint2 p = uint2(v.p.xy); float3 c = in.read(p).rgb, b = is_null_texture(behind) ? stage.rgb : behind.read(p).rgb;
        if (!colour) c = blended(s.fills.rgb + (1 - s.fills.a) * b, c, tint);
        else if (any(abs(c - b) > 0.0005)) c = drawn(c);
        if (whole) { S o = s; o.picture = float4(c, 1); return o; }
        float3 darker = 1 - c / max(b, 0.0001), lighter = (c - b) / max(1 - b, 0.0001);
        float3 a = select(select(float3(0), lighter, c > b + 0.0005), darker, c < b - 0.0005);
        float cover = saturate(4 * max3(a.r, a.g, a.b));
        S o = s; o.picture = cover > 0 ? float4(c - (1 - cover) * b, cover) : float4(0); return o;
    }
    """
}
