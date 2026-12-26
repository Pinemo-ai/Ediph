#include <metal_stdlib>
using namespace metal;

// Le due strutture devono restare identiche a quelle in ShaderTypes.swift.
struct LayerUniforms {
    float3x3 canvasToUV;   // canvas (0...1) -> coordinate del sorgente
    float4 lift;           // rgb
    float4 gammaRGB;       // rgb
    float4 gain;           // rgb
    float4 tone;           // x esposizione, y contrasto, z saturazione, w temperatura
    float4 options;        // x opacità, y usa cubo colore, z usa maschera persona, w tempo
    float4 fx;             // x vignettatura, y grana, z separazione rgb, w pixel
    float4 fx2;            // x sfocatura, y nitidezza, z proporzioni sorgente, w forma maschera
    float4 mask;           // centro e semilati, in coordinate del sorgente
    float4 mask2;          // x sfumatura, y inverti, z rotazione
};
static_assert(sizeof(LayerUniforms) == 192, "layout diverso da Swift");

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
    // Uno stop raddoppia la luce, non il valore codificato: 2.2 è la gamma del video SDR.
    c *= exp2(u.tone.x / 2.2);
    c *= float3(1.0 + 0.15 * u.tone.w, 1.0, 1.0 - 0.15 * u.tone.w);
    c = (c - 0.5) * u.tone.y + 0.5;
    float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = mix(float3(luma), c, u.tone.z);
    // Lift agisce sulle ombre, gain sulle luci, gamma sui mezzitoni.
    c = u.gain.xyz * (c + u.lift.xyz * (1.0 - c));
    return pow(max(c, float3(0.0)), 1.0 / u.gammaRGB.xyz);
}

static float hash(float2 p) {
    return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
}

/// Curve, HSL e LUT in una sola lettura (cubo 33 per lato).
static float3 applyCube(float3 c, texture3d<float> cube, constant LayerUniforms& u) {
    if (u.options.y < 0.5) { return c; }
    return cube.sample(linearSampler, saturate(c) * (32.0 / 33.0) + 0.5 / 33.0).xyz;
}

/// Vignettatura e grana: ultimi passaggi, dopo il colore.
static float3 applyFinish(float3 c, float2 uv, float2 canvas, constant LayerUniforms& u) {
    if (u.fx.x != 0.0) {
        float d = length((uv - 0.5) * 1.414);
        c *= 1.0 - u.fx.x * smoothstep(0.35, 1.05, d);
    }
    if (u.fx.y > 0.0) {
        float tick = floor(u.options.w * 24.0);
        c += (hash(floor(canvas * 900.0) + tick * 1.37) - 0.5) * 0.35 * u.fx.y;
    }
    return c;
}

/// Colore in alfa premoltiplicato, con sfocatura, nitidezza e separazione dei canali.
static float4 readSource(texture2d<float> tex, float2 uv, constant LayerUniforms& u) {
    float2 square = float2(1.0, u.fx2.z);               // compensa le proporzioni del sorgente
    if (u.fx2.x > 0.0) {
        // Disco ad angolo aureo: 32 letture ben distribuite, senza una seconda passata.
        float4 sum = float4(0.0);
        for (int i = 0; i < 32; i++) {
            float r = sqrt((float(i) + 0.5) / 32.0) * 0.06 * u.fx2.x;
            float a = float(i) * 2.399963;
            sum += tex.sample(linearSampler, uv + float2(cos(a), sin(a)) * r * square);
        }
        return sum / 32.0;
    }
    float4 c = tex.sample(linearSampler, uv);
    if (u.fx2.y > 0.0) {
        float2 t = 1.0 / float2(float(tex.get_width()), float(tex.get_height()));
        float4 around = tex.sample(linearSampler, uv + float2(t.x, 0.0)) + tex.sample(linearSampler, uv - float2(t.x, 0.0))
                      + tex.sample(linearSampler, uv + float2(0.0, t.y)) + tex.sample(linearSampler, uv - float2(0.0, t.y));
        c = float4(c.xyz + (c.xyz * 4.0 - around.xyz) * u.fx2.y * 0.6, c.w);
    }
    if (u.fx.z > 0.0) {
        float2 off = float2(0.02 * u.fx.z, 0.0);
        c.x = tex.sample(linearSampler, uv + off).x;
        c.z = tex.sample(linearSampler, uv - off).z;
    }
    return c;
}

/// Quanto un punto è dentro la maschera (0...1), con bordo sfumato.
static float maskCoverage(float2 uv, constant LayerUniforms& u) {
    if (u.fx2.w < 0.5) { return 1.0; }
    float2 p = (uv - u.mask.xy) / float2(1.0, u.fx2.z);
    float s = sin(-u.mask2.z), k = cos(-u.mask2.z);
    p = float2(p.x * k - p.y * s, p.x * s + p.y * k);
    float2 h = max(u.mask.zw / float2(1.0, u.fx2.z), float2(0.001));
    float d;
    if (u.fx2.w < 1.5) {
        float2 q = abs(p) - h;                          // rettangolo
        d = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0);
    } else {
        d = (length(p / h) - 1.0) * min(h.x, h.y);      // ellisse
    }
    float soft = max(u.mask2.x * 0.3, 0.002);
    float inside = 1.0 - smoothstep(-soft, soft, d);
    return u.mask2.y > 0.5 ? 1.0 - inside : inside;
}

/// Legge un livello in un punto del canvas, con tutti i suoi effetti. Fuori dal contenuto
/// è trasparente. Il risultato è in alfa premoltiplicato, come richiede il blending.
static float4 sampleLayer(texture2d<float> tex, texture3d<float> cube, texture2d<float> matte,
                          constant LayerUniforms& u, float2 canvas) {
    float2 uv = (u.canvasToUV * float3(canvas, 1.0)).xy;
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { return float4(0.0); }
    float2 at = uv;
    if (u.fx.w > 0.0) {
        float2 cells = float2(1.0, 1.0 / u.fx2.z) * mix(160.0, 12.0, u.fx.w);
        at = (floor(uv * cells) + 0.5) / cells;
    }
    float4 c = readSource(tex, at, u);
    float3 rgb = c.w > 0.0 ? c.xyz / c.w : c.xyz;       // i testi arrivano premoltiplicati
    rgb = applyCube(applyGrade(rgb, u), cube, u);
    rgb = applyFinish(rgb, uv, canvas, u);
    float alpha = c.w * u.options.x * maskCoverage(uv, u);
    if (u.options.z > 0.5) { alpha *= smoothstep(0.15, 0.85, matte.sample(linearSampler, uv).x); }
    return float4(saturate(rgb) * alpha, alpha);
}

fragment float4 layer_fragment(VertexOut in [[stage_in]],
                               texture2d<float> tex [[texture(0)]],
                               texture3d<float> cube [[texture(1)]],
                               texture2d<float> matte [[texture(2)]],
                               constant LayerUniforms& u [[buffer(0)]]) {
    return sampleLayer(tex, cube, matte, u, in.canvas);
}

/// Livello di regolazione: legge il pixel già disegnato direttamente dalla memoria del
/// tile (programmable blending), quindi senza una passata né una texture in più.
fragment float4 adjustment_fragment(VertexOut in [[stage_in]],
                                    float4 below [[color(0)]],
                                    texture3d<float> cube [[texture(1)]],
                                    constant LayerUniforms& u [[buffer(0)]]) {
    float3 graded = applyCube(applyGrade(below.xyz, u), cube, u);
    graded = saturate(applyFinish(graded, in.canvas, in.canvas, u));
    return float4(mix(below.xyz, graded, u.options.x), below.w);
}

// ---------------------------------------------------------------- Transizioni

/// Fuori dal canvas l'immagine si specchia: niente bordi neri durante zoom e spostamenti.
static float2 mirror(float2 p) {
    return 1.0 - abs(1.0 - abs(p));
}

/// Sfocatura radiale: 12 letture lungo la direzione che va verso il centro.
static float4 radialBlur(texture2d<float> tex, texture3d<float> cube, texture2d<float> matte,
                         constant LayerUniforms& u, float2 p,
                         float zoom, float strength, float noise) {
    float2 dir = p - 0.5;
    float4 sum = float4(0.0);
    for (int i = 0; i < 12; i++) {
        float k = (float(i) + noise) / 12.0;            // il rumore nasconde le bande
        sum += sampleLayer(tex, cube, matte, u, mirror(0.5 + dir * zoom * (1.0 - strength * k)));
    }
    return sum / 12.0;
}

/// Glitch: fasce orizzontali spostate e canali rosso/blu separati.
static float4 glitch(texture2d<float> tex, texture3d<float> cube, texture2d<float> matte,
                         constant LayerUniforms& u, float2 p, float amount, float time) {
    float tick = floor(time * 18.0);                    // scatti a 18 Hz, non fluidi
    float band = floor(p.y * 28.0);
    float jump = step(1.0 - 0.55 * amount, hash(float2(band, tick)));
    float shift = (hash(float2(band + 7.0, tick)) - 0.5) * 0.35 * amount * jump;
    float split = 0.018 * amount;
    float2 q = float2(p.x + shift, p.y);
    float4 mid = sampleLayer(tex, cube, matte, u, mirror(q));
    float r = sampleLayer(tex, cube, matte, u, mirror(q + float2(split, 0.0))).x;
    float b = sampleLayer(tex, cube, matte, u, mirror(q - float2(split, 0.0))).z;
    return float4(r, mid.y, b, max(mid.w, max(r, b)));
}

fragment float4 transition_fragment(VertexOut in [[stage_in]],
                                    texture2d<float> fromTex [[texture(0)]],
                                    texture2d<float> toTex [[texture(1)]],
                                    texture3d<float> cubeA [[texture(2)]],
                                    texture3d<float> cubeB [[texture(3)]],
                                    texture2d<float> matteA [[texture(4)]],
                                    texture2d<float> matteB [[texture(5)]],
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
        float4 from = radialBlur(fromTex, cubeA, matteA, a, p, 1.0 - 0.45 * eased, 0.35 * peak, noise);
        float4 to = radialBlur(toTex, cubeB, matteB, b, p, 1.0 + 0.45 * (1.0 - eased), 0.35 * peak, noise);
        return mix(from, to, smoothstep(0.35, 0.65, progress));
    }
    case 2: {
        // Il passaggio avviene a fasce, non tutto insieme.
        float order = hash(float2(floor(p.y * 14.0), 3.0));
        float useTo = step(order * 0.6 + 0.2, progress);
        float4 from = glitch(fromTex, cubeA, matteA, a, p, peak, t.params.y);
        float4 to = glitch(toTex, cubeB, matteB, b, p, peak, t.params.y);
        return mix(from, to, useTo);
    }
    case 3:
        return p.x < 1.0 - eased ? sampleLayer(fromTex, cubeA, matteA, a, p + float2(eased, 0.0))
                                 : sampleLayer(toTex, cubeB, matteB, b, p - float2(1.0 - eased, 0.0));
    default:
        return mix(sampleLayer(fromTex, cubeA, matteA, a, p), sampleLayer(toTex, cubeB, matteB, b, p), progress);
    }
}
