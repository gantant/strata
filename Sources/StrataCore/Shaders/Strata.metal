#include <metal_stdlib>
using namespace metal;

// Layout-identical mirror: Sources/StrataCore/Render/ShaderTypes.swift.
struct Uniforms {
    float2 resolution;   // 0
    float  time;         // 8
    float  aspect;       // 12
    float  zoom;         // 16
    float  grain;        // 20
    float  vignette;     // 24
    float  detail;       // 28
    float  glow;         // 32
    float  deepBlack;    // 36
    int    colorCount;   // 40
    int    nodeMode;     // 44
    float  reactBass;    // 48
    float  reactLevel;   // 52
    float  reactBeat;    // 56
    float  reactHue;     // 60
    float4 bandsLo;      // 64
    float4 bandsHi;      // 80
    float4 wave0;        // 96
    float4 wave1;        // 112
    float4 wave2;        // 128
    float4 wave3;        // 144
    float  reactSpread;  // 160
    float  reactSharp;   // 164
    float  reactTreble;  // 168
    float  pad;          // 172
};                       // stride 176

// Layout-identical mirror: LyricUniforms in ShaderTypes.swift.
struct LyricUniforms {
    float4 rect[14];     // 0    word box in the text texture: x0, x1, y0, y1
    float4 anim[14];     // 224  reveal, opacity, spare, spare
    int    count;        // 448
    float  strength;     // 452
    float  pad0;         // 456
    float  pad1;         // 460
};                       // stride 464

constexpr sampler lyricSampler(filter::linear, address::clamp_to_edge);

// MARK: - Hashing

static float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float2 hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

// MARK: - Noise

// Gradient noise on a square lattice. Range is roughly [-1, 1].
static float gnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = dot(hash22(i + float2(0.0, 0.0)) * 2.0 - 1.0, f - float2(0.0, 0.0));
    float b = dot(hash22(i + float2(1.0, 0.0)) * 2.0 - 1.0, f - float2(1.0, 0.0));
    float c = dot(hash22(i + float2(0.0, 1.0)) * 2.0 - 1.0, f - float2(0.0, 1.0));
    float d = dot(hash22(i + float2(1.0, 1.0)) * 2.0 - 1.0, f - float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 1.55;
}

// Four octaves with a gentle gain: smooth, cloth-like, no high-frequency grit.
static float fbm(float2 p) {
    float sum = 0.0;
    float amp = 0.62;
    float2x2 rot = float2x2(0.80, 0.60, -0.60, 0.80);
    for (int i = 0; i < 4; ++i) {
        sum += amp * gnoise(p);
        p = rot * p * 2.03 + 13.7;
        amp *= 0.46;
    }
    return sum;
}

// MARK: - Color

static float3 palette(constant float4 *c, int n, float t) {
    t = saturate(t) * float(n - 1);
    int i = min(int(floor(t)), n - 2);
    float f = smoothstep(0.0, 1.0, t - float(i));
    return mix(c[i].rgb, c[i + 1].rgb, f);
}

// The color of one node of the mass.
//
// A palette is a smooth ramp, so a node takes a tone inside it. Album art gives
// a set of separate colors instead, so a node takes one whole color from that
// set: no two nodes share one, and none is a lighter or darker copy of a mean.
static float3 nodeColor(constant float4 *c, int n, int i, int nodeMode) {
    if (nodeMode != 0 && n > 2) {
        // One whole color per node, in turn. The colors are already in wheel
        // order, so neighbours differ, and every color of the cover is used
        // before one comes round again.
        int span = n - 1;
        return c[1 + (i % span)].rgb;
    }
    float tone = mix(0.24, 0.88, fract(float(i) * 0.37 + 0.11));
    return palette(c, n, tone).rgb;
}

// Turns every hue by `angle` radians. Smooth and cyclic, so a slowly changing
// angle never shows a seam.
static float3 hueTurn(float3 c, float angle) {
    const float3 axis = float3(0.57735027);
    float ca = cos(angle);
    float sa = sin(angle);
    return c * ca + cross(axis, c) * sa + axis * dot(axis, c) * (1.0 - ca);
}

static float3 linearToSRGB(float3 c) {
    c = saturate(c);
    return select(1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= 0.0031308);
}

// MARK: - Music

// One of the eight spectrum bands, low to high, 0...1.
static float bandAt(constant Uniforms &u, int i) {
    if (i < 4) { return u.bandsLo[i]; }
    return u.bandsHi[i - 4];
}

// One of the sixteen loudness values of the waveform, oldest first.
static float waveSample(constant Uniforms &u, int i) {
    int k = i >> 2;
    float4 v = u.wave0;
    if (k == 1) { v = u.wave1; }
    else if (k == 2) { v = u.wave2; }
    else if (k == 3) { v = u.wave3; }
    return v[i & 3];
}

// The waveform around the ring, with smooth joins between the samples.
static float waveAt(constant Uniforms &u, float position) {
    float t = fract(position) * 16.0;
    int i0 = int(floor(t)) & 15;
    int i1 = (i0 + 1) & 15;
    return mix(waveSample(u, i0), waveSample(u, i1), fract(t));
}

// MARK: - Bloom
// A drifting gradient mesh with depth: seven soft color centres, lightly
// textured by noise, over the darkest stop of the palette.
//
// Motion: every centre is the sum of three circles, each at a constant speed
// with an incommensurate frequency, its own radius and its own phase. The sum
// never repeats, so the mass keeps changing shape, and it never turns back on
// itself sharply, because a sum of smooth circles has smooth velocity.

static float3 bloom(float2 p, constant Uniforms &u, constant float4 *c) {
    float t = u.time * 0.22;
    // High mids sharpen the nodes: the same mass, with a tighter edge.
    float sharp = mix(1.2, 4.6, u.detail) * (1.0 + 0.40 * u.reactSharp);
    float3 acc = float3(0.0);
    float wsum = 0.0;

    for (int i = 0; i < 7; ++i) {
        float fi = float(i);
        float spread = 0.62 + 0.38 * fract(fi * 0.6180339 + 0.11);
        float2 center = float2(0.0);
        center += 0.46 * float2(cos(t * 0.31 + fi * 2.11), sin(t * 0.26 + fi * 1.73));
        center += 0.25 * float2(cos(t * 0.54 + fi * 4.31), sin(t * 0.61 + fi * 3.17));
        center += 0.11 * float2(cos(t * 0.89 + fi * 1.13), sin(t * 0.97 + fi * 5.27));
        center *= spread;
        // Low mids push every node out, and each node also answers its own
        // band, so the mesh ripples with the sound instead of only swelling.
        center *= 1.0 + 0.10 * u.reactSpread + 0.18 * bandAt(u, i);
        center *= float2(u.aspect * 0.85, 0.85);
        float2 d = p - center;
        float weight = exp(-dot(d, d) * sharp);
        acc += nodeColor(c, u.colorCount, i, u.nodeMode) * weight;
        wsum += weight;
    }
    acc /= max(wsum, 0.0001);
    float textureField = saturate(0.5 + 0.5 * fbm(p * 0.75 + t * 0.12));
    acc *= mix(1.0, 0.72 + 0.56 * textureField, 0.55);

    // Music lifts the light. It turns the hues of a palette, but leaves album
    // colors alone: turning them made a red cover look orange and purple.
    if (u.nodeMode == 0) {
        acc = hueTurn(acc, u.reactHue * 0.8);
    }
    acc *= 1.0 + 0.24 * u.reactLevel;
    float3 deep = u.nodeMode != 0 ? c[0].rgb : palette(c, u.colorCount, 0.04);
    float3 col = mix(deep, acc, 0.94);
    col += deep * 0.40 * smoothstep(-1.0, 0.6, p.y);
    col = col / (1.0 + col * 0.30);
    col += pow(saturate(dot(acc, float3(0.33))), 3.0) * u.glow
           * (0.30 + 0.35 * u.reactLevel + 0.25 * u.reactTreble);
    return col;
}

// MARK: - Stages

struct VSOut {
    float4 position [[position]];
};

vertex VSOut strata_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VSOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment float4 strata_fragment(VSOut in [[stage_in]],
                                constant Uniforms &u [[buffer(0)]],
                                constant float4 *colors [[buffer(1)]],
                                constant LyricUniforms &lyrics [[buffer(2)]],
                                texture2d<float> lyricMask [[texture(0)]]) {
    float2 frag = in.position.xy;
    float2 uv = frag / u.resolution;
    // Viewport y grows downward; flip so +y is up. The short side of the frame
    // always spans [-1, 1], so any window shape keeps the same pattern size.
    float fit = u.aspect < 1.0 ? 1.0 / u.aspect : 1.0;
    float2 p = (uv - 0.5) * float2(u.aspect, -1.0) * 2.0 * fit * u.zoom;
    // A beat swells the mass: the view pulls in, smoothly, then eases back out.
    p *= 1.0 - 0.13 * u.reactBeat - 0.04 * u.reactBass;

    // The waveform: the last 1.3 s of loudness as a ripple around the mass. The
    // loud parts push out and the quiet parts pull in, so the outline of the
    // mass carries the shape of what is playing. It shows only with music.
    float2 q = (uv - 0.5) * float2(u.aspect, -1.0) * 2.0;
    float ang = atan2(q.y, q.x) * 0.15915494 + 0.5;
    float wave = waveAt(u, ang);
    float presence = saturate(u.reactLevel);
    p *= 1.0 - 0.14 * presence * (wave - 0.5);

    float3 col = bloom(p, u, colors);

    // Lyrics are carved into the mass: each word cuts a hollow out of the
    // color and light. A lit rim and a bright chisel edge sweep along the word
    // as it appears.
    if (lyrics.count > 0) {
        float halfW = min(1.08, 0.66 * u.aspect);
        float halfH = halfW * (400.0 / 1280.0);
        float2 t = float2(q.x / (2.0 * halfW) + 0.5, 0.5 - q.y / (2.0 * halfH));
        if (t.x > 0.0 && t.x < 1.0 && t.y > 0.0 && t.y < 1.0) {
            float mask = lyricMask.sample(lyricSampler, t).r;
            int wi = -1;
            float localX = 0.0;
            float reveal = 1.0;
            float fade = 0.0;
            for (int i = 0; i < lyrics.count; ++i) {
                float4 r = lyrics.rect[i];
                if (t.x >= r.x && t.x <= r.y && t.y >= r.z && t.y <= r.w) {
                    localX = (t.x - r.x) / max(r.y - r.x, 1e-4);
                    reveal = lyrics.anim[i].x;
                    fade = lyrics.anim[i].y;
                    wi = i;
                    break;
                }
            }
            if (wi >= 0 && fade > 0.001) {
                float front = reveal * 1.10;
                float cut = smoothstep(0.0, 0.10, front - localX);
                float carved = mask * cut * fade;
                if (carved > 0.001) {
                    // Bevel: light from the upper left. The inner edge on the
                    // upper left falls into shadow, the lower right catches it.
                    float2 px = float2(2.0 / 1280.0, 2.0 / 400.0);
                    float mNW = lyricMask.sample(lyricSampler, t - px).r;
                    float mSE = lyricMask.sample(lyricSampler, t + px).r;
                    float lit = saturate(mNW - mSE);
                    float shade = saturate(mSE - mNW);

                    float3 deepColor = u.nodeMode != 0 ? colors[0].rgb
                                                       : palette(colors, u.colorCount, 0.04);
                    float3 hollow = deepColor * 0.45 + 0.004;
                    col = mix(col, hollow, carved * 0.94);
                    col *= 1.0 - 0.26 * shade * carved;

                    float3 rimColor = u.nodeMode != 0 ? colors[1].rgb
                                                      : palette(colors, u.colorCount, 0.80);
                    col += rimColor * (0.32 * lit * carved);

                    // The chisel edge: a thin bright line at the carving front.
                    float edge = exp(-pow((localX - (front - 0.06)) / 0.045, 2.0));
                    float glint = mask * edge * fade
                                  * smoothstep(0.0, 0.04, reveal)
                                  * (1.0 - smoothstep(0.88, 1.0, reveal));
                    col += rimColor * (1.10 * glint);
                }
            }
        }
    }

    // Vignette and bloom happen in linear light.
    float2 d = (uv - 0.5) * float2(u.aspect, 1.0) * 2.0;
    float r = length(d) / length(float2(u.aspect, 1.0));
    col *= 1.0 - u.vignette * smoothstep(0.42, 1.18, r) * 0.92;

    float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
    col += smoothstep(0.55, 1.2, luma) * u.glow * 0.14 * col;

    // Deep black: crush the darkest tones to true zero so a mini-LED panel can
    // switch those pixels off.
    if (u.deepBlack > 0.001) {
        float floorLevel = 0.014 * u.deepBlack;
        col = max(col - floorLevel, float3(0.0)) / max(1.0 - floorLevel, 0.0001);
        col = pow(col, float3(1.0 + 0.22 * u.deepBlack));
    }

    float3 display = linearToSRGB(col);

    // Film grain and dither live in display space.
    float2 gseed = frag + 133.91;
    float grain = hash12(gseed) + hash12(gseed * 1.37 + 71.3) - 1.0;
    display += grain * u.grain * 0.075;
    display += (hash12(frag * 0.913 + 3.7) - 0.5) / 255.0;

    return float4(saturate(display), 1.0);
}
