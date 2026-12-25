#include <metal_stdlib>
using namespace metal;

// Le due strutture devono restare identiche a quelle in ShaderTypes.swift.
struct LayerUniforms {
    float3x3 canvasToUV;   // canvas (0...1) -> coordinate del sorgente
    float4 lift;           // rgb
    float4 gammaRGB;       // rgb
    float4 gain;           // rgb
    float4 tone;           // x esposizione, y contrasto, z saturazione, w temperatura
    float4 options;        // x opacità
};
static_assert(sizeof(LayerUniforms) == 128, "layout diverso da Swift");

struct TransitionUniforms {
    float4 params;         // x avanzamento 0...1, y tempo (s), z proporzioni (larghezza/altezza)
    uint4 kind;            // x: 0 dissolvenza, 1 zoom blur, 2 glitch, 3 scorrimento
};
static_assert(sizeof(TransitionUniforms) == 32, "layout diverso da Swift");

struct VertexOut {
    float4 position [[position]];
    float2 canvas;
};

// Un solo triangolo che copre lo schermo: nessun vertex buffer.
vertex VertexOut fullscreen_vertex(uint id [[vertex_id]]) {
    float2 p = float2(float((id << 1) & 2), float(id & 2));
    VertexOut out;
    out.position = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    out.canvas = p;
    return out;
}

constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

// ---------------------------------------------------------------- Colore

static float3 applyGrade(float3 c, constant LayerUniforms& u) {
    c *= exp2(u.tone.x);
    c *= float3(1.0 + 0.15 * u.tone.w, 1.0, 1.0 - 0.15 * u.tone.w);
    c = (c - 0.5) * u.tone.y + 0.5;
    float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = mix(float3(luma), c, u.tone.z);
    // Lift agisce sulle ombre, gain sulle luci, gamma sui mezzitoni.
    c = u.gain.xyz * (c + u.lift.xyz * (1.0 - c));
    return pow(max(c, float3(0.0)), 1.0 / u.gammaRGB.xyz);
}

/// Legge un livello in un punto del canvas. Fuori dal video è trasparente.
/// Il risultato è in alfa premoltiplicato, come richiede il blending.
static float4 sampleLayer(texture2d<float> tex, constant LayerUniforms& u, float2 canvas) {
    float2 uv = (u.canvasToUV * float3(canvas, 1.0)).xy;
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { return float4(0.0); }
    float4 c = tex.sample(linearSampler, uv);
    float alpha = c.w * u.options.x;
    return float4(saturate(applyGrade(c.xyz, u)) * alpha, alpha);
}

fragment float4 layer_fragment(VertexOut in [[stage_in]],
                               texture2d<float> tex [[texture(0)]],
                               constant LayerUniforms& u [[buffer(0)]]) {
    return sampleLayer(tex, u, in.canvas);
}

/// Livello di regolazione: legge il pixel già disegnato direttamente dalla memoria del
/// tile (programmable blending), quindi senza una passata né una texture in più.
fragment float4 adjustment_fragment(VertexOut in [[stage_in]],
                                    float4 below [[color(0)]],
                                    constant LayerUniforms& u [[buffer(0)]]) {
    float3 graded = saturate(applyGrade(below.xyz, u));
    return float4(mix(below.xyz, graded, u.options.x), below.w);
}

// ---------------------------------------------------------------- Transizioni

static float hash(float2 p) {
    return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
}

/// Fuori dal canvas l'immagine si specchia: niente bordi neri durante zoom e spostamenti.
static float2 mirror(float2 p) {
    return 1.0 - abs(1.0 - abs(p));
}

/// Sfocatura radiale: 12 letture lungo la direzione che va verso il centro.
static float4 radialBlur(texture2d<float> tex, constant LayerUniforms& u, float2 p,
                         float zoom, float strength, float noise) {
    float2 dir = p - 0.5;
    float4 sum = float4(0.0);
    for (int i = 0; i < 12; i++) {
        float k = (float(i) + noise) / 12.0;            // il rumore nasconde le bande
        sum += sampleLayer(tex, u, mirror(0.5 + dir * zoom * (1.0 - strength * k)));
    }
    return sum / 12.0;
}

/// Glitch: fasce orizzontali spostate e canali rosso/blu separati.
static float4 glitch(texture2d<float> tex, constant LayerUniforms& u, float2 p, float amount, float time) {
    float tick = floor(time * 18.0);                    // scatti a 18 Hz, non fluidi
    float band = floor(p.y * 28.0);
    float jump = step(1.0 - 0.55 * amount, hash(float2(band, tick)));
    float shift = (hash(float2(band + 7.0, tick)) - 0.5) * 0.35 * amount * jump;
    float split = 0.018 * amount;
    float2 q = float2(p.x + shift, p.y);
    float4 mid = sampleLayer(tex, u, mirror(q));
    float r = sampleLayer(tex, u, mirror(q + float2(split, 0.0))).x;
    float b = sampleLayer(tex, u, mirror(q - float2(split, 0.0))).z;
    return float4(r, mid.y, b, max(mid.w, max(r, b)));
}

fragment float4 transition_fragment(VertexOut in [[stage_in]],
                                    texture2d<float> fromTex [[texture(0)]],
                                    texture2d<float> toTex [[texture(1)]],
                                    constant LayerUniforms& a [[buffer(0)]],
                                    constant LayerUniforms& b [[buffer(1)]],
                                    constant TransitionUniforms& t [[buffer(2)]]) {
    float2 p = in.canvas;
    float progress = saturate(t.params.x);
    float eased = smoothstep(0.0, 1.0, progress);
    float peak = 1.0 - abs(progress * 2.0 - 1.0);       // 0 -> 1 -> 0: massimo a metà

    switch (t.kind.x) {
    case 1: {
        float noise = hash(p * 913.0);
        float4 from = radialBlur(fromTex, a, p, 1.0 - 0.45 * eased, 0.35 * peak, noise);
        float4 to = radialBlur(toTex, b, p, 1.0 + 0.45 * (1.0 - eased), 0.35 * peak, noise);
        return mix(from, to, smoothstep(0.35, 0.65, progress));
    }
    case 2: {
        // Il passaggio avviene a fasce, non tutto insieme.
        float order = hash(float2(floor(p.y * 14.0), 3.0));
        float useTo = step(order * 0.6 + 0.2, progress);
        float4 from = glitch(fromTex, a, p, peak, t.params.y);
        float4 to = glitch(toTex, b, p, peak, t.params.y);
        return mix(from, to, useTo);
    }
    case 3:
        return p.x < 1.0 - eased ? sampleLayer(fromTex, a, p + float2(eased, 0.0))
                                 : sampleLayer(toTex, b, p - float2(1.0 - eased, 0.0));
    default:
        return mix(sampleLayer(fromTex, a, p), sampleLayer(toTex, b, p), progress);
    }
}
