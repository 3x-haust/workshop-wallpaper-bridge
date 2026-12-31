/// The pictures between two wallpapers. `was` is the old wallpaper, `next` the new one, and `u.progress` runs evenly from 0 to 1.
/// Each transition has a fragment function named after its case; bricks and glass also move pieces of the old picture (see `TransitionPieces`).
enum WallpaperTransitionShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms { float2 size; float progress; float unused; };
    struct Place { float4 position [[position]]; float2 uv; };
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);

    #define PICTURE(name) fragment float4 name(Place in [[stage_in]], constant Uniforms &u [[buffer(0)]], \\
        texture2d<float> was [[texture(0)]], texture2d<float> next [[texture(1)]])
    #define OLD(at) was.sample(smooth, at).rgb
    #define NEW(at) next.sample(smooth, at).rgb

    vertex Place screen(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        Place out;
        out.position = float4(p * 2 - 1, 0, 1);
        out.uv = float2(p.x, 1 - p.y);
        return out;
    }

    // MARK: Helpers

    static float hash(float2 p) {
        float3 q = fract(float3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }
    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1), f.x), f.y);
    }
    /// Noise that meets itself after `period` steps along x, for going round a circle.
    static float ringNoise(float2 p, float period) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        float a = fmod(i.x + period, period), b = fmod(a + 1, period);
        return mix(mix(hash(float2(a, i.y)), hash(float2(b, i.y)), f.x), mix(hash(float2(a, i.y + 1)), hash(float2(b, i.y + 1)), f.x), f.y);
    }
    static float cloud(float2 p, int octaves) {
        float sum = 0, weight = 0.5, total = 0;
        for (int i = 0; i < octaves; i++) {
            sum += noise(p) * weight;
            total += weight;
            weight *= 0.5;
            p = float2(p.x * 1.6 - p.y * 1.2, p.x * 1.2 + p.y * 1.6) + 17.3;
        }
        return sum / total;
    }
    /// Bright, thin, wandering veins.
    static float veins(float2 p, int octaves) {
        float sum = 0, weight = 0.5;
        for (int i = 0; i < octaves; i++) {
            float ridge = 1 - abs(noise(p) * 2 - 1);
            sum += pow(ridge, 6.0) * weight;
            weight *= 0.55;
            p = float2(p.x * 1.6 - p.y * 1.2, p.x * 1.2 + p.y * 1.6) + 9.1;
        }
        return sum;
    }
    static float2 turn(float2 p, float angle) {
        float s = sin(angle), c = cos(angle);
        return float2(p.x * c - p.y * s, p.x * s + p.y * c);
    }
    /// From the middle of the screen, in widths of the screen.
    static float2 middle(float2 uv, float2 size) { return (uv - 0.5) * float2(1, size.y / size.x); }
    static float2 back(float2 q, float2 size) { return q * float2(1, size.x / size.y) + 0.5; }
    /// A part whose turn comes at `place` (0 to 1) appears within `softness` of the whole time.
    static float turnOf(float place, float softness, float progress) {
        float start = place * (1 - softness);
        return smoothstep(start, start + softness, progress);
    }
    static float4 opaque(float3 color) { return float4(saturate(color), 1); }

    // MARK: Fades

    PICTURE(fade) { return opaque(mix(OLD(in.uv), NEW(in.uv), u.progress)); }

    PICTURE(fadeThroughBlack) {
        float p = u.progress * 2;
        return opaque(p < 1 ? OLD(in.uv) * (1 - p) : NEW(in.uv) * (p - 1));
    }

    PICTURE(mosaic) {
        float cell = u.size.x / 90;
        float m = turnOf(hash(floor(in.uv * u.size / cell) + 3), 0.3, u.progress);
        return opaque(mix(OLD(in.uv), NEW(in.uv), m));
    }

    PICTURE(diffuse) {
        float cell = max(1.0, u.size.x / 640);
        float m = turnOf(hash(floor(in.uv * u.size / cell) + 11), 0.3, u.progress);
        return opaque(mix(OLD(in.uv), NEW(in.uv), m));
    }

    PICTURE(fadeHorizontal) {
        return opaque(mix(OLD(in.uv), NEW(in.uv), smoothstep(0.0, 0.65, u.progress * 1.65 - in.uv.x)));
    }

    PICTURE(fadeVertical) {
        return opaque(mix(OLD(in.uv), NEW(in.uv), smoothstep(0.0, 0.5, u.progress * 1.5 - in.uv.y)));
    }

    PICTURE(lines) {
        float m = turnOf(hash(float2(floor(in.uv.y * 100), 7)), 0.2, u.progress);
        return opaque(mix(OLD(in.uv), NEW(in.uv), m));
    }

    PICTURE(zoom) {
        float2 q = in.uv - 0.5;
        float3 old = 0;
        for (int i = 0; i < 16; i++) { old += OLD(q * (1 - u.progress * 0.16 * (i + 0.5) / 16) + 0.5); }
        return opaque(mix(old / 16, NEW(in.uv), u.progress));
    }

    PICTURE(pixelate) {
        float cell = max(1.0, 0.036 * u.progress * u.progress * u.size.x);
        float2 corner = floor(in.uv * u.size / cell) * cell;
        float3 old = 0;
        if (cell < 1.5) { old = OLD(in.uv); }
        else {
            for (int y = 0; y < 4; y++) { for (int x = 0; x < 4; x++) { old += OLD((corner + (float2(x, y) + 0.5) * cell / 4) / u.size); } }
            old /= 16;
        }
        return opaque(mix(old, NEW(in.uv), smoothstep(0.7, 0.98, u.progress)));
    }

    // MARK: Moving the old picture away

    PICTURE(slideHorizontal) { return opaque(in.uv.x < u.progress ? NEW(in.uv) : OLD(in.uv - float2(u.progress, 0))); }
    PICTURE(slideVertical) { return opaque(in.uv.y < u.progress ? NEW(in.uv) : OLD(in.uv - float2(0, u.progress))); }

    PICTURE(door) {
        float gap = u.progress <= 0 ? 0 : u.progress * 0.85 + 0.01, x = in.uv.x - 0.5, side = sign(x);
        if (abs(x) > gap) { return opaque(OLD(in.uv - float2(side * gap, 0))); }
        // The doors shade what is behind them until they are well away.
        float light = saturate((gap - abs(x)) * 2.2 + saturate(u.progress - 0.15) * 0.9);
        return opaque(NEW(in.uv) * mix(0.45, 1.0, smoothstep(0.0, 1.0, light)));
    }

    PICTURE(zipper) {
        float depth = u.progress * 3.15 - 0.38 - in.uv.y;
        float open = depth <= 0 ? 0 : 0.29 * pow(depth, 2.4) + 0.0015;
        float x = in.uv.x - 0.5, side = x < 0 ? -1 : 1;
        if (abs(x) >= open) { return opaque(OLD(in.uv - float2(side * open, 0))); }
        float light = smoothstep(0.0, 0.32, open - abs(x));
        return opaque(NEW(in.uv) * mix(0.45, 1.0, light));
    }

    PICTURE(drops) {
        float x = in.uv.x, p = u.progress;
        float column = 0.6 * noise(float2(x * 52, 3)) + 0.4 * noise(float2(x * 17, 9));
        float fall = max(0.0, 9.6 * p * p * p + (column - 0.5) * 0.72 * smoothstep(0.03, 0.22, p));
        float2 at = in.uv - float2(0, fall);
        if (at.y >= 0) { return opaque(OLD(at)); }
        float trail = saturate(1 + at.y / min(0.3, fall + 0.001)) * (1 - smoothstep(0.55, 0.68, p));
        return opaque(mix(NEW(in.uv), OLD(float2(x, 0.004)) * 0.3, trail * mix(0.55, 1.0, smoothstep(0.8, 1.0, trail))));
    }

    PICTURE(blackHole) {
        float2 q = middle(in.uv, u.size);
        float p = u.progress, d = length(q);
        float hole = 0.027 * smoothstep(0.15, 0.6, p) * (1 - smoothstep(0.84, 1.0, p));
        float pull = 0.37 * max(0.0, p - 0.27) + 0.9 * pow(max(0.0, p - 0.5), 2.0) + 0.006 * smoothstep(0.14, 0.3, p);
        float2 from = turn(q * (1 + pull / pow(length(q * float2(1, 1.5)) + 0.1, 2.0)), -pull * 0.08 / pow(d + 0.05, 2.0));
        float2 at = back(from, u.size);
        float edge = 1.0 / u.size.y;
        bool isOld = all(at >= 0) && all(at <= 1) && p < 0.85;
        float3 color = isOld ? OLD(at) : NEW(in.uv);
        return opaque(color * smoothstep(hole - edge, hole + edge, d + (hole < 0.0005 ? 1 : 0)));
    }

    // MARK: Shapes

    static float circleOf(float2 q, float2 size, float progress) {
        float reach = length(float2(0.5, 0.5 * size.y / size.x)), softness = 0.05;
        return 1 - smoothstep(0.0, softness, length(q) - progress * (reach + softness) + softness);
    }

    PICTURE(circle) { return opaque(mix(OLD(in.uv), NEW(in.uv), circleOf(middle(in.uv, u.size), u.size, u.progress))); }

    PICTURE(swirl) {
        float2 q = middle(in.uv, u.size);
        float radius = u.progress * 0.62 - 0.03, away = max(0.0, length(q) - radius);
        float angle = 19 * max(0.0, u.progress - 0.14) * exp(-away * 21);
        return opaque(mix(OLD(back(turn(q, angle), u.size)), NEW(in.uv), circleOf(q, u.size, u.progress)));
    }

    PICTURE(wipe) {
        float2 q = in.uv - 0.5;
        float place = fract(atan2(q.x, -q.y) / (2 * M_PI_F) + 1);
        return opaque(mix(OLD(in.uv), NEW(in.uv), 1 - smoothstep(u.progress * 1.025 - 0.025, u.progress * 1.025, place)));
    }

    /// Where clouds and fire begin (0) and end (1): a few large patches with frayed edges.
    static float patches(float2 q) { return saturate((cloud(q * 5 + float2(5.2, 1.3), 7) + length(q - float2(0.1, -0.02)) * 0.3 - 0.27) / 0.63); }

    /// Fast at first, slow in the middle: values at every tenth of the time.
    static float paced(constant float *steps, float progress) {
        float at = saturate(progress) * 10;
        int index = min(9, int(at));
        return mix(steps[index], steps[index + 1], at - index);
    }
    constant float cloudSteps[11] = { 0, 0.31, 0.46, 0.545, 0.592, 0.625, 0.665, 0.70, 0.75, 0.85, 1 };
    constant float fireSteps[11] = { 0, 0.24, 0.45, 0.595, 0.685, 0.745, 0.795, 0.86, 0.93, 1.0, 1.1 };

    PICTURE(clouds) {
        float place = patches(middle(in.uv, u.size));
        return opaque(mix(OLD(in.uv), NEW(in.uv), turnOf(place, 0.2, paced(cloudSteps, u.progress))));
    }

    PICTURE(burntPaper) {
        float2 q = middle(in.uv, u.size);
        float place = patches(q), fine = cloud(q * 40, 3);
        float burnt = paced(fireSteps, u.progress) - place;
        // Paper, char, a glowing rim, then smoke over the new picture.
        float3 old = OLD(in.uv) * smoothstep(-0.005, -0.06 - 0.05 * fine, burnt);
        float smoke = (1 - smoothstep(0.03, 0.2, burnt - 0.05 * fine)) * (1 - smoothstep(0.86, 0.98, u.progress));
        float3 fresh = mix(NEW(in.uv), NEW(in.uv) * 0.42 + float3(0.06, 0.05, 0.05), smoke * 0.85);
        float glow = smoothstep(0.0, 0.004, burnt) * (1 - smoothstep(0.008, 0.02 + 0.03 * fine, burnt));
        float3 ember = mix(float3(0.95, 0.25, 0.02), float3(1.0, 0.6, 0.28), smoothstep(0.3, 0.7, fine)) * mix(1.0, 0.8, u.progress);
        return opaque(mix(burnt < 0 ? old : fresh, ember, glow * (1 - smoothstep(0.94, 0.98, u.progress))));
    }

    PICTURE(paint) {
        float p = u.progress, x = in.uv.x;
        float2 q = middle(in.uv, u.size);
        float rough = cloud(q * float2(38, 46), 4) - 0.5, wide = cloud(q * 14, 3) - 0.5;
        float y = in.uv.y + rough * 0.13;
        float lean = (in.uv.y - 0.2) * 0.12 + rough * 0.22 + wide * 0.1;
        // Three strokes of a wide brush: right, back, and right again.
        float first = smoothstep(0.08, 0.26, p) * 1.3 - 0.15, second = smoothstep(0.39, 0.61, p) * 1.3 - 0.15, third = smoothstep(0.76, 0.97, p) * 1.3 - 0.15;
        float m = 0;
        if (y < 0.4 + 0.17 * x && x + lean < first) { m = 1; }
        if (y < 0.95 - 0.27 * x && 1 - x + lean < second) { m = 1; }
        if (x + lean < third) { m = 1; }
        return opaque(m > 0 ? NEW(in.uv) : OLD(in.uv));
    }

    // MARK: Screens, ice and bubbles

    PICTURE(crt) {
        float p = u.progress;
        float2 uv = in.uv;
        if (p > 0.66) {
            float spark = exp(-pow(abs(uv.x - 0.5) / 0.05, 2.0)) * exp(-abs(uv.y - 0.5) * 260) * (1 - smoothstep(0.66, 0.78, p));
            return opaque(NEW(uv) * smoothstep(0.66, 1.0, p) + float3(0.62, 0.68, 0.8) * spark);
        }
        // The picture loses its hold, falls to a line, and the line to a point.
        float roll = p < 0.05 ? 0 : 0.14 + 0.4 * smoothstep(0.12, 0.18, p) - 0.04 * sin(p * 90) * step(p, 0.13);
        float tall = mix(0.5, 0.005, pow(smoothstep(0.2, 0.31, p), 0.7)), y = (uv.y - 0.5) / (2 * tall);
        float blur = smoothstep(0.14, 0.25, p) * 0.12, split = smoothstep(0.07, 0.22, p) * 0.03;
        float3 color = 0;
        if (abs(y) < 0.5) {
            float row = fract(y + 0.5 + roll);
            for (int i = 0; i < 24; i++) {
                float x = uv.x + ((i + 0.5) / 24 - 0.5) * 2 * blur;
                color += float3(OLD(float2(x - split, row)).r, OLD(float2(x, row)).g, OLD(float2(x + split, row)).b);
            }
            color = mix(color / 24, float3(0.75, 0.8, 0.8), 0.5 * smoothstep(0.18, 0.34, p));
            color *= 1 - smoothstep(0.39, 0.5, p) * 0.45;
        }
        float reach = mix(1.4, 0.008, pow(smoothstep(0.195, 0.43, p), 0.3));
        float glow = exp(-pow(max(0.0, abs(uv.y - 0.5) - tall) / reach, 1.3));
        float grain = 1 - 0.3 * smoothstep(0.3, 0.4, p) * hash(floor(uv * u.size / 2) + floor(p * 200));
        color += abs(y) < 0.5 ? 0 : float3(0.26, 0.28, 0.34) * glow * grain * smoothstep(0.17, 0.2, p) * 1.05;
        float width = mix(1.4, 0.06, smoothstep(0.46, 0.64, p));
        return opaque(color * exp(-pow(abs(uv.x - 0.5) / width, 4.0)));
    }

    PICTURE(ice) {
        float p = u.progress;
        float2 q = middle(in.uv, u.size);
        float out = length(q * float2(1, 1.3)) / 0.55;
        float rough = (cloud(q * 7 + 5, 6) - 0.5) * 0.9 + (veins(q * 9 + 2, 4) - 0.25) * 0.35;
        float open = mix(-0.3, 1.8, smoothstep(0.6, 0.9, p));
        if (out + rough < open && p > 0.6) { return opaque(NEW(in.uv)); }
        float front = p < 0.32 ? mix(1.3, 0.72, saturate((p - 0.03) / 0.29)) : mix(0.72, -0.5, saturate((p - 0.32) / 0.08));
        if (out + rough < front) { return opaque(OLD(in.uv)); }
        float vein = pow(veins(q * 5 + cloud(q * 14, 4) * 1.1, 3) * 1.25, 1.7), body = cloud(q * 10 + 3, 5), sparkle = smoothstep(0.42, 0.66, p);
        float2 bend = (float2(cloud(q * 60, 3), cloud(q * 60 + 31, 3)) - 0.5) * 0.03;
        float3 under = OLD(in.uv + bend);
        float3 color = under * 0.7 + float3(0.2, 0.2, 0.33) * (0.08 + 0.72 * saturate(out)) * (0.35 + 0.75 * body);
        color += float3(0.24, 0.24, 0.4) * vein * (0.12 + 0.75 * saturate(out));
        // Light runs over the surface before it breaks.
        float2 g = q * float2(1, 2.4);
        float glint = pow(veins(g * 22 + p * 1.5, 3), 1.6) * smoothstep(0.3, 0.8, noise(q * 70 + p * 14)) * 1.5;
        color += float3(0.85, 0.87, 1.0) * glint * sparkle * (0.12 + 0.5 * saturate(out));
        color *= 1 + 0.55 * sparkle * saturate(out);
        return opaque(color);
    }

    PICTURE(boiling) {
        float p = u.progress;
        float2 q = middle(in.uv, u.size), shift = 0;
        float light = 0, rough = cloud(q * 26, 4) - 0.5;
        const int count = 26;
        for (int i = 0; i < count; i++) {
            float2 c = float2(hash(float2(i, 1.7)), hash(float2(i, 5.3)));
            c = middle(fract(c + float2(i * 0.618, i * 0.382)) * 1.04 - 0.02, u.size);
            float start = 0.04 + 0.74 * pow((i + 0.5) / count, 0.8), age = (p - start) / 0.24;
            if (age <= 0) { continue; }
            float full = 0.055 + 0.08 * hash(float2(i, 9.1)) + 0.13 * max(0.0, p - 0.69) / 0.2;
            float radius = full * (0.6 + 0.4 * smoothstep(0.0, 1.2, age));
            float2 away = q - c;
            // Swelling first, then a mouth that opens to a round hole.
            float open = smoothstep(0.45, 1.25, age), flat = mix(3.2, 1.0, smoothstep(0.0, 0.8, open));
            float d = length(away * float2(1, flat)) + rough * 0.05 * (1 - open);
            float hole = radius * smoothstep(0.0, 0.35, open);
            if (open > 0 && d < hole) { return opaque(NEW(in.uv)); }
            float r = length(away) / radius, swell = smoothstep(0.0, 0.5, age) * exp(-pow(max(0.0, r - 0.75) * 1.7, 2.0));
            float2 direction = away / max(length(away), 1e-4);
            shift -= direction * swell * radius * 0.28;
            float rim = exp(-abs(r - 1.05) * 6) * swell;
            light += (-direction.y * 0.75 + direction.x * 0.15) * rim * (0.5 + open);
        }
        float3 color = OLD(back(q + shift, u.size));
        return opaque(color * (1 + clamp(light, -0.85f, 1.1f)) + max(0.0, light - 0.7) * 0.7);
    }

    PICTURE(bullet) {
        float p = u.progress;
        float2 centre = middle(float2(0.55, 0.655), u.size), q = middle(in.uv, u.size) - centre;
        if (p < 0.05) { return opaque(OLD(in.uv)); }
        // The pane swings from the hit, then the eye flies through the hole.
        float since = p - 0.05, swing = 0.19 * (1 - exp(-since * 9)) + 0.03 * sin(since * 22) * exp(-since * 7);
        float near = exp(40 * pow(max(0.0, p - 0.5), 3.0));
        float2 g = turn(q, -swing) / (near * (1 + 0.12 * (1 - exp(-since * 9))));
        float r = length(g), angle = atan2(g.y, g.x) / (2 * M_PI_F) + 0.5;
        float pixel = 1.0 / (u.size.x * near);
        float ring = ringNoise(float2(angle * 7, 3), 7);
        float hole = 0.0092 * (0.75 + 0.5 * ring);
        // Splinters thrown out from the hole, each bending and catching the light in its own way.
        float depth = log(max(r, 1e-4));
        float ray = ringNoise(float2(angle * 72, depth * 0.7), 72), broad = ringNoise(float2(angle * 22, depth * 2.2 + 7), 22);
        float reach = 0.02 + 0.055 * broad + 0.1 * pow(ray, 2.5);
        float strength = 1 - smoothstep(reach * 0.45, reach, r), core = 1 - smoothstep(0.012, 0.055, r);
        float facet = ringNoise(float2(angle * 48 + ringNoise(float2(angle * 14, depth * 4), 14) * 1.4, depth * 3), 48);
        float fold = ringNoise(float2(angle * 54, depth * 2.6 + 20), 54);
        float2 bend = turn(float2(facet - 0.5, fold - 0.5), angle * 6.28) * 0.09 * strength;
        float2 tilt = float2(ringNoise(float2(angle * 12, 40), 12) - 0.5) * 0.02 * (1 - smoothstep(0.0, 0.35, r));
        float2 at = g + centre + bend + tilt;
        float split = 0.008 * strength;
        float3 old = float3(OLD(back(at - split, u.size)).r, OLD(back(at, u.size)).g, OLD(back(at + split, u.size)).b);
        float white = strength * (smoothstep(0.42, 0.72, facet) + 0.75 * core * smoothstep(0.2, 0.55, fold));
        float left = smoothstep(-0.002, -0.014, g.x) * smoothstep(0.55, 0.7, ringNoise(float2(angle * 60, depth * 7), 60)) * core * 1.2;
        float3 color = old + white * float3(0.95, 0.97, 1.0);
        color += (fold - 0.5) * 0.9 * core * float3(0.7, -0.35, 0.35);
        color = mix(color, old * float3(0.0, 0.42, 0.34), saturate(left));
        float dark = smoothstep(0.74, 0.8, ringNoise(float2(angle * 72, depth * 3 + 3), 72)) * strength;
        color = mix(color, color * 0.25, dark * (1 - core));
        color += exp(-r * 13) * float3(0.55, 0.7, 0.45) * smoothstep(0.05, 0.06, p) * (1 - smoothstep(0.06, 0.12, p));
        float m = 1 - smoothstep(hole - pixel, hole * 1.12 + pixel, r);
        color *= mix(1.0, 0.25, 1 - smoothstep(hole, hole * 1.5, r));
        return opaque(mix(color, NEW(in.uv), m));
    }

    // MARK: Pieces of the old picture over the new one

    struct Piece { float4 position; float2 uv; float2 rim; float4 look; };
    struct PiecePlace { float4 position [[position]]; float2 uv; float2 rim; float4 look; };

    PICTURE(bricks) { return opaque(NEW(in.uv)); }
    PICTURE(glass) { return opaque(NEW(in.uv)); }

    vertex PiecePlace piece(uint id [[vertex_id]], const device Piece *pieces [[buffer(0)]]) {
        PiecePlace out;
        out.position = pieces[id].position;
        out.uv = pieces[id].uv;
        out.rim = pieces[id].rim;
        out.look = pieces[id].look;
        return out;
    }

    /// look: brightness, glint, what the edge adds, how far the colours part. rim: distance to the edge and the edge's width.
    fragment float4 pieceColor(PiecePlace in [[stage_in]], texture2d<float> was [[texture(0)]]) {
        float2 split = float2(in.look.w, 0);
        float3 color = float3(OLD(in.uv - split).r, OLD(in.uv).g, OLD(in.uv + split).b);
        float edge = in.rim.y > 0 ? 1 - smoothstep(in.rim.y * 0.6, in.rim.y, in.rim.x) : 0;
        color = color * in.look.x + in.look.y;
        return opaque(in.look.z >= 0 ? color + edge * in.look.z : color * (1 + edge * in.look.z));
    }
    """
}
