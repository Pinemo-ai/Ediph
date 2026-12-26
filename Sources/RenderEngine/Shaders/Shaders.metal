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
    float4 fx3;            // x videocassetta, y retino, z bagliore, w luce filtrante
    float4 fx4;            // x caleidoscopio, y specchio, z lente, w onde
    float4 fx5;            // x neon, y posterizza, z termico, w pellicola antica
    float4 fx6;            // x zoom, y tremolio, z stroboscopio, w miniatura
    float4 key;            // colore da rendere trasparente, w tolleranza (0 = spento)
    float4 key2;           // x morbidezza, y riflesso, z tubo catodico, w due colori
    float4 pick;           // x tinta, y ampiezza, z quantità (un colore solo), w riflesso d'acqua
    float4 skin;           // x levigatura, y luce sul viso, z colorito, w metodo di fusione
};
static_assert(sizeof(LayerUniforms) == 320, "layout diverso da Swift");

struct TransitionUniforms {
    float4 params;         // x avanzamento 0...1, y tempo (s), z proporzioni (larghezza/altezza)
    uint4 kind;            // x: posizione in Transition.Kind.allCases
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

/// Fuori dall'immagine si specchia: niente bordi neri durante zoom e spostamenti.
static float2 mirror(float2 p) {
    return 1.0 - abs(1.0 - fmod(abs(p), float2(2.0)));
}

/// Rumore morbido 0...1.
static float noise2(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1.0, 0.0)), f.x),
               mix(hash(i + float2(0.0, 1.0)), hash(i + float2(1.0, 1.0)), f.x), f.y);
}

static float cloud(float2 p) {
    return noise2(p) * 0.55 + noise2(p * 2.3 + 11.0) * 0.3 + noise2(p * 5.1 + 23.0) * 0.15;
}

static float lumaOf(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

static float2 turn(float2 p, float a) {
    float s = sin(a), k = cos(a);
    return float2(p.x * k - p.y * s, p.x * s + p.y * k);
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

/// Effetti che spostano i punti dell'immagine: si decide prima da dove leggere.
static float2 warp(float2 uv, constant LayerUniforms& u) {
    float time = u.options.w, aspect = u.fx2.z;
    float2 q = uv - 0.5;
    if (u.key2.z > 0.0) { q *= 1.0 + u.key2.z * 0.22 * dot(q, q); }                 // schermo bombato
    if (u.fx6.x > 0.0) { q *= 1.0 - 0.4 * u.fx6.x; }
    if (u.fx6.y > 0.0) {
        // Ingrandisce appena: i bordi restano coperti mentre l'inquadratura trema.
        float t = time * 9.0;
        q = q * (1.0 - 0.08 * u.fx6.y)
          + (float2(noise2(float2(t, 1.0)), noise2(float2(t, 7.0))) - 0.5) * 0.07 * u.fx6.y;
        q = turn(q, (noise2(float2(t, 13.0)) - 0.5) * 0.06 * u.fx6.y);
    }
    if (u.fx4.z > 0.0) { q *= 1.0 - 1.1 * u.fx4.z * max(0.5 - dot(q, q), 0.0); }
    if (u.fx4.x > 0.0) {
        float slice = 6.2831853 / (3.0 + floor(u.fx4.x * 9.0));
        float2 w = float2(q.x * aspect, q.y);
        float a = atan2(w.y, w.x) + time * 0.15;
        a = abs(a - slice * floor(a / slice) - slice * 0.5);
        q = float2(cos(a) / aspect, sin(a)) * length(w);
    }
    float2 p = q + 0.5;
    if (u.fx4.y > 0.0) { p.x = mix(0.05, 0.5, u.fx4.y) + (0.5 - abs(p.x - 0.5)); }
    if (u.fx4.w > 0.0) {
        p += float2(sin(p.y * 16.0 + time * 3.0), cos(p.x * 12.0 + time * 2.3)) * 0.025 * u.fx4.w;
    }
    if (u.pick.w > 0.0) {
        float line = 1.0 - 0.5 * u.pick.w;                                          // dove comincia l'acqua
        if (p.y > line) {
            float depth = (p.y - line) / max(1.0 - line, 0.01);
            p.x += sin(p.y * 130.0 + time * 4.0) * 0.006 * (0.3 + depth);
            p.y = 2.0 * line - p.y + sin(p.y * 60.0 - time * 3.0) * 0.004;
        }
    }
    if (u.fx3.x > 0.0) {
        float tick = floor(time * 15.0);
        p.x += (hash(float2(floor(p.y * 220.0), tick)) - 0.5) * 0.008 * u.fx3.x;
        float tear = fract(p.y * 0.7 - time * 0.21);                                // fascia disturbata che scende
        p.x += smoothstep(0.94, 1.0, tear) * (hash(float2(floor(p.y * 90.0), tick + 3.0)) - 0.3) * 0.12 * u.fx3.x;
    }
    return mirror(p);
}

/// Toglie il colore scelto (telo verde o blu) e il suo riflesso sul soggetto. Restituisce l'opacità.
static float applyKey(thread float3& c, constant LayerUniforms& u) {
    if (u.key.w <= 0.0) { return 1.0; }
    float3 k = u.key.xyz;
    // Solo la tinta conta: ombre e pieghe del telo cambiano la luminosità, non il colore.
    float yc = lumaOf(c), yk = lumaOf(k);
    float2 a = float2(c.z - yc, c.x - yc) / (0.15 + yc), b = float2(k.z - yk, k.x - yk) / (0.15 + yk);
    float alpha = smoothstep(u.key.w, u.key.w + 0.02 + u.key2.x * 0.5, length(a - b));
    if (k.y > k.z) { c.y = mix(c.y, min(c.y, max(c.x, c.z)), u.key2.y); }
    else { c.z = mix(c.z, min(c.z, max(c.x, c.y)), u.key2.y); }
    return alpha;
}

/// Effetti che guardano solo il colore del punto: funzionano anche sui livelli di regolazione.
static float3 applyLook(float3 c, float2 uv, float2 canvas, constant LayerUniforms& u) {
    float time = u.options.w, luma = lumaOf(c);
    if (u.pick.z > 0.0) {
        // Un colore solo: il resto passa in bianco e nero.
        float high = max(c.x, max(c.y, c.z)), low = min(c.x, min(c.y, c.z)), range = high - low;
        float h = 0.0;
        if (range > 0.001) {
            if (high == c.x) { h = (c.y - c.z) / range; }
            else if (high == c.y) { h = (c.z - c.x) / range + 2.0; }
            else { h = (c.x - c.y) / range + 4.0; }
            h = fract(h / 6.0 + 1.0);
        }
        float d = abs(h - u.pick.x);
        d = min(d, 1.0 - d);
        float keep = (1.0 - smoothstep(u.pick.y, u.pick.y + 0.04, d)) * smoothstep(0.08, 0.2, range);
        c = mix(c, float3(luma), u.pick.z * (1.0 - keep));
    }
    if (u.key2.w > 0.0) {
        float3 two = mix(float3(0.13, 0.05, 0.35), float3(1.0, 0.72, 0.42), smoothstep(0.05, 0.9, luma));
        c = mix(c, two, u.key2.w);
    }
    if (u.fx5.y > 0.0) {
        float steps = mix(12.0, 3.0, u.fx5.y);
        c = mix(c, floor(saturate(c) * steps + 0.5) / steps, saturate(u.fx5.y * 4.0));
    }
    if (u.fx5.z > 0.0) {
        float3 heat = saturate(float3(luma * 3.0 - 1.0, 1.0 - abs(luma * 2.4 - 1.5), 1.0 - abs(luma * 3.0 - 0.7)));
        c = mix(c, heat, u.fx5.z);
    }
    if (u.fx3.y > 0.0) {
        // Retino da stampa: punti ruotati di 45 gradi, più grandi dove l'immagine è scura.
        float2 cell = turn(float2(uv.x * u.fx2.z, uv.y), 0.785) * mix(150.0, 55.0, u.fx3.y);
        float dot2 = length(fract(cell) - 0.5);
        float ink = smoothstep(0.02, 0.14, dot2 - 0.72 * sqrt(saturate(1.0 - luma)) + 0.06);
        c = mix(c, mix(c * 0.25, float3(0.97, 0.95, 0.9), ink), saturate(u.fx3.y * 3.0));
    }
    if (u.fx5.w > 0.0) {
        float tick = floor(time * 16.0);
        float3 sepia = float3(luma * 1.08 + 0.06, luma * 0.92 + 0.03, luma * 0.68);
        float scratch = step(0.988, hash(float2(floor(uv.x * 260.0), floor(tick / 3.0)))) * step(0.3, hash(float2(uv.x, tick)));
        float dust = step(0.9985, hash(floor(uv * float2(110.0, 160.0)) + tick));
        sepia = sepia * (0.9 + 0.12 * hash(float2(tick, 5.0))) + scratch * 0.22 - dust * 0.5;
        c = mix(c, sepia, u.fx5.w);
    }
    if (u.fx3.w > 0.0) {
        float drift = cloud(float2(uv.x * 1.2 + time * 0.12, uv.y * 1.1 - time * 0.07));
        float edge = (1.0 - smoothstep(0.0, 0.75, uv.x + 0.35 * (drift - 0.5))) + 0.6 * smoothstep(0.65, 1.1, uv.x + 0.3 * drift);
        float3 leak = float3(1.0, 0.42, 0.12) * edge * smoothstep(0.25, 0.75, drift);
        c = 1.0 - (1.0 - saturate(c)) * (1.0 - saturate(leak * u.fx3.w));
    }
    if (u.fx3.x > 0.0) {
        float tick = floor(time * 24.0);
        float lines = 0.92 + 0.08 * sin(uv.y * 1500.0);
        float3 tape = mix(float3(luma), c, 1.15) * lines + (hash(floor(canvas * float2(300.0, 500.0)) + tick) - 0.5) * 0.12;
        c = mix(c, tape + float3(0.02, 0.0, 0.04), u.fx3.x);
    }
    if (u.key2.z > 0.0) {
        float line = 0.72 + 0.28 * sin(uv.y * 1100.0);
        float cell = fract(uv.x * 240.0) * 3.0;
        float3 grille = float3(cell < 1.0 ? 1.25 : 0.8, cell >= 1.0 && cell < 2.0 ? 1.25 : 0.8, cell >= 2.0 ? 1.25 : 0.8);
        float2 rim = abs(uv - 0.5) * 2.0;
        c = mix(c, c * grille * line * 1.35 * (1.0 - 0.6 * smoothstep(0.8, 1.05, max(rim.x, rim.y))), u.key2.z);
    }
    if (u.fx6.z > 0.0) {
        // Al massimo tre lampi al secondo: oltre diventa pericoloso per chi soffre di epilessia fotosensibile.
        c = mix(c, float3(1.0), u.fx6.z * (1.0 - smoothstep(0.0, 0.25, fract(time * 2.5))) * 0.85);
    }
    if (u.pick.w > 0.0 && uv.y > 1.0 - 0.5 * u.pick.w) { c = c * float3(0.62, 0.74, 0.85); }
    return c;
}

/// Colore in alfa premoltiplicato, con sfocatura, nitidezza e separazione dei canali.
static float4 readSource(texture2d<float> tex, float2 uv, constant LayerUniforms& u) {
    float2 square = float2(1.0, u.fx2.z);               // compensa le proporzioni del sorgente
    // Miniatura: a fuoco solo una fascia centrale, come in un plastico fotografato da vicino.
    float soft = u.fx2.x + u.fx6.w * 0.45 * smoothstep(0.1, 0.45, abs(uv.y - 0.5));
    if (soft > 0.0) {
        // Disco ad angolo aureo: 32 letture ben distribuite, senza una seconda passata.
        float4 sum = float4(0.0);
        for (int i = 0; i < 32; i++) {
            float r = sqrt((float(i) + 0.5) / 32.0) * 0.06 * soft;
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
    if (u.fx5.x > 0.0) {
        // Neon: restano i contorni, accesi con il colore vicino.
        float2 t = float2(0.0022, 0.0022 * u.fx2.z);
        float3 gx = tex.sample(linearSampler, uv + float2(t.x, 0.0)).xyz - tex.sample(linearSampler, uv - float2(t.x, 0.0)).xyz;
        float3 gy = tex.sample(linearSampler, uv + float2(0.0, t.y)).xyz - tex.sample(linearSampler, uv - float2(0.0, t.y)).xyz;
        float edge = smoothstep(0.05, 0.4, length(gx) + length(gy));
        float3 hue = 0.5 + 0.5 * cos(6.2831853 * (uv.x * 0.6 + uv.y * 0.4 + u.options.w * 0.1 + float3(0.0, 0.33, 0.67)));
        c = float4(mix(c.xyz, (c.xyz * 0.12 + edge * (hue * 0.9 + 0.35)) * c.w, u.fx5.x), c.w);
    }
    if (u.fx.z + u.fx3.x > 0.0) {
        float2 off = float2(0.02 * u.fx.z + 0.006 * u.fx3.x, 0.0);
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
/// Bagliore: le luci si spandono intorno. 24 letture, solo quando serve.
static float3 glow(texture2d<float> tex, float2 uv, constant LayerUniforms& u) {
    float3 sum = float3(0.0);
    for (int i = 0; i < 24; i++) {
        float r = sqrt((float(i) + 0.5) / 24.0) * 0.09;
        float a = float(i) * 2.399963;
        float3 c = tex.sample(linearSampler, uv + float2(cos(a), sin(a) * u.fx2.z) * r).xyz;
        sum += c * smoothstep(0.45, 0.9, lumaOf(c));
    }
    return sum / 24.0;
}

/// Quanto un colore somiglia a pelle, 0...1. Guarda solo la tinta: vale dalla carnagione più chiara alla più scura.
static float skinness(float3 c) {
    float y = lumaOf(c);
    float2 t = float2(c.z - y, c.x - y) / (0.08 + y);
    float2 d = (t - float2(-0.30, 0.27)) / float2(0.30, 0.24);
    return (1.0 - smoothstep(0.5, 1.15, length(d))) * smoothstep(0.03, 0.12, y);
}

/// Ritocco della pelle. Leviga macchie e ombre ma rimette la trama fine: il viso non diventa di plastica.
/// Occhi, labbra, capelli e contorni restano nitidi perché i colori lontani non entrano nella media.
static float3 retouch(texture2d<float> tex, float2 uv, float3 c, constant LayerUniforms& u) {
    float amount = skinness(c);
    if (u.skin.x > 0.0) {
        float3 wide = c, fine = c;
        float weight = 1.0, near = 1.0;
        for (int i = 0; i < 24; i++) {
            float r = sqrt((float(i) + 0.5) / 24.0), a = float(i) * 2.399963;
            float3 s = tex.sample(linearSampler, uv + float2(cos(a), sin(a) * u.fx2.z) * r * 0.028).xyz;
            float3 d = s - c;
            float w = exp(-dot(d, d) * 16.0) * skinness(s);
            wide += s * w;
            weight += w;
            if (i < 6) { fine += s * w; near += w; }
        }
        // Un brufolo ha una tinta sua: se intorno è pelle, si corregge anche lui.
        amount = max(amount, smoothstep(0.15, 0.5, (weight - 1.0) / 24.0));
        wide /= weight;
        fine /= near;
        // La trama è la differenza tra il punto e i vicinissimi; quella forte è una macchia e non si rimette.
        float3 smooth = wide + clamp(c - fine, float3(-0.02), float3(0.02)) * 0.7;
        c = mix(c, smooth, u.skin.x * amount);
    }
    if (amount <= 0.0) { return c; }
    c = mix(c, 1.0 - (1.0 - saturate(c)) * (1.0 - saturate(c) * 0.55), u.skin.y * amount);
    c *= mix(float3(1.0), float3(1.05, 0.995, 0.95), u.skin.z * amount);
    return c;
}

static float4 sampleLayer(texture2d<float> tex, texture3d<float> cube, texture2d<float> matte,
                          constant LayerUniforms& u, float2 canvas) {
    float2 uv = (u.canvasToUV * float3(canvas, 1.0)).xy;
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { return float4(0.0); }
    float2 at = warp(uv, u);
    if (u.fx.w > 0.0) {
        float2 cells = float2(1.0, 1.0 / u.fx2.z) * mix(160.0, 12.0, u.fx.w);
        at = (floor(at * cells) + 0.5) / cells;
    }
    float4 c = readSource(tex, at, u);
    float3 rgb = c.w > 0.0 ? c.xyz / c.w : c.xyz;       // i testi arrivano premoltiplicati
    if (u.skin.x + u.skin.y + abs(u.skin.z) > 0.0) { rgb = retouch(tex, at, rgb, u); }
    float keyed = applyKey(rgb, u);
    if (u.fx3.z > 0.0) { rgb = 1.0 - (1.0 - saturate(rgb)) * (1.0 - saturate(glow(tex, at, u) * 1.8 * u.fx3.z)); }
    rgb = applyCube(applyGrade(rgb, u), cube, u);
    rgb = applyFinish(applyLook(rgb, uv, canvas, u), uv, canvas, u);
    float alpha = c.w * keyed * u.options.x * maskCoverage(uv, u);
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

/// Metodi di fusione. `s` è il livello, `b` ciò che sta sotto.
static float3 blendColors(float3 b, float3 s, int mode) {
    switch (mode) {
    case 1: return b * s;                                                       // moltiplica
    case 2: return 1.0 - (1.0 - b) * (1.0 - s);                                 // schermo
    case 3: return mix(2.0 * b * s, 1.0 - 2.0 * (1.0 - b) * (1.0 - s), step(float3(0.5), b));        // sovrapponi
    case 4: return b + s;                                                       // somma
    case 5: return (1.0 - 2.0 * s) * b * b + 2.0 * s * b;                       // luce soffusa
    case 6: return abs(b - s);                                                  // differenza
    case 7: return min(b, s);                                                   // scurisci
    case 8: return max(b, s);                                                   // schiarisci
    case 9: return s + (lumaOf(b) - lumaOf(s));                                 // colore
    case 10: return b + (lumaOf(s) - lumaOf(b));                                // luminosità
    default: return s;
    }
}

/// Livello con metodo di fusione: rilegge il pixel già disegnato, come i livelli di regolazione.
fragment float4 blend_fragment(VertexOut in [[stage_in]],
                               float4 below [[color(0)]],
                               texture2d<float> tex [[texture(0)]],
                               texture3d<float> cube [[texture(1)]],
                               texture2d<float> matte [[texture(2)]],
                               constant LayerUniforms& u [[buffer(0)]]) {
    float4 top = sampleLayer(tex, cube, matte, u, in.canvas);
    if (top.w <= 0.0) { return below; }
    float3 mixed = saturate(blendColors(below.xyz, top.xyz / top.w, int(u.skin.w + 0.5)));
    return float4(mix(below.xyz, mixed, top.w), max(below.w, top.w));
}

/// Livello di regolazione: legge il pixel già disegnato direttamente dalla memoria del
/// tile (programmable blending), quindi senza una passata né una texture in più.
fragment float4 adjustment_fragment(VertexOut in [[stage_in]],
                                    float4 below [[color(0)]],
                                    texture3d<float> cube [[texture(1)]],
                                    constant LayerUniforms& u [[buffer(0)]]) {
    float3 graded = applyCube(applyGrade(below.xyz, u), cube, u);
    graded = saturate(applyFinish(applyLook(graded, in.canvas, in.canvas, u), in.canvas, in.canvas, u));
    return float4(mix(below.xyz, graded, u.options.x), below.w);
}

// ---------------------------------------------------------------- Transizioni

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

/// Punto di una faccia piana ruotata attorno all'asse verticale, vista in prospettiva.
/// Restituisce coordinate 0...1 in xy; z vale 0 quando il raggio non la incontra.
static float3 face(float2 p, float angle, float offset) {
    float2 s = p * 2.0 - 1.0;
    float eye = offset + 2.0;                           // la faccia frontale riempie lo schermo
    float2 n = float2(-sin(angle), cos(angle));
    float k = (offset - eye * n.y) / (s.x * n.x - 2.0 * n.y - 0.00001);
    float x = s.x * k * cos(angle) + (eye - 2.0 * k) * sin(angle);
    float y = s.y * k;
    float inside = k > 0.0 && abs(x) <= 1.0001 && abs(y) <= 1.0001 ? 1.0 : 0.0;
    return float3(saturate(x * 0.5 + 0.5), saturate(y * 0.5 + 0.5), inside);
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
    float progress = saturate(t.params.x), time = t.params.y, aspect = t.params.z;
    float eased = smoothstep(0.0, 1.0, progress);
    float peak = 1.0 - abs(progress * 2.0 - 1.0);       // 0 -> 1 -> 0: massimo a metà
    float2 c = p - 0.5;
    float2 ring = float2(c.x * aspect, c.y);           // senza deformare i cerchi
    float corner = length(float2(0.5 * aspect, 0.5));
    // Punti da cui leggere le due scene, quota della seconda, luce aggiunta e ombra:
    // quasi tutte le transizioni si descrivono così, con due sole letture alla fine.
    float2 pa = p, pb = p;
    float w = progress, shade = 1.0;
    float3 light = float3(0.0);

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
        float4 from = glitch(fromTex, cubeA, matteA, a, p, peak, time);
        float4 to = glitch(toTex, cubeB, matteB, b, p, peak, time);
        return mix(from, to, useTo);
    }
    case 3: pa.x += eased; pb.x -= 1.0 - eased; w = p.x < 1.0 - eased ? 0.0 : 1.0; break;
    case 4: pa.x -= eased; pb.x += 1.0 - eased; w = p.x > eased ? 0.0 : 1.0; break;
    case 5: pa.y += eased; pb.y -= 1.0 - eased; w = p.y < 1.0 - eased ? 0.0 : 1.0; break;
    case 6: pa.y -= eased; pb.y += 1.0 - eased; w = p.y > eased ? 0.0 : 1.0; break;
    case 7: w = 1.0 - smoothstep(eased * 1.1 - 0.1, eased * 1.1, p.x); break;
    case 8: w = 1.0 - smoothstep(eased * 1.1 - 0.1, eased * 1.1, (p.x + p.y) * 0.5); break;
    case 9: {                                            // lancetta
        float angle = fract(atan2(ring.x, -ring.y) / 6.2831853 + 1.0);
        w = 1.0 - smoothstep(progress * 1.02 - 0.02, progress * 1.02, angle);
        break;
    }
    case 10: w = 1.0 - smoothstep(eased * 1.08 - 0.08, eased * 1.08, length(ring) / corner); break;
    case 11: w = step(fract(p.x * 9.0), saturate(progress * 1.6 - p.x * 0.6)); break;
    case 12: {                                           // scacchiera
        float2 cell = floor(p * float2(8.0 * aspect, 8.0));
        w = smoothstep(0.0, 0.2, progress * 1.2 - hash(cell + 4.0));
        break;
    }
    case 13: shade = abs(progress * 2.0 - 1.0); w = step(0.5, progress); break;
    case 14: light = float3(peak * peak); w = smoothstep(0.4, 0.6, progress); break;
    case 15: case 30: {                                  // panoramica a frusta, rullo di pellicola
        float2 axis = t.kind.x == 15 ? float2(1.0, 0.0) : float2(0.0, 1.0);
        float turns = t.kind.x == 15 ? 2.0 : 3.0, move = eased * turns;
        float4 sum = float4(0.0);
        for (int i = 0; i < 14; i++) {
            float k = move + ((float(i) + hash(p * 517.0)) / 14.0 - 0.5) * 0.45 * peak;
            float2 q = p + axis * k;
            float along = dot(q, axis);
            float2 at = q - axis * floor(along);
            sum += along < turns * 0.5 ? sampleLayer(fromTex, cubeA, matteA, a, at) : sampleLayer(toTex, cubeB, matteB, b, at);
        }
        return sum / 14.0;
    }
    case 16: {                                           // vortice
        float grow = 1.0 - 0.35 * peak;
        float2 qa = turn(ring, eased * 3.1415927 * (1.0 - 0.4 * length(ring))) * grow;
        float2 qb = turn(ring, (eased - 1.0) * 3.1415927 * (1.0 - 0.4 * length(ring))) * grow;
        pa = mirror(float2(qa.x / aspect, qa.y) + 0.5);
        pb = mirror(float2(qb.x / aspect, qb.y) + 0.5);
        w = smoothstep(0.4, 0.6, progress);
        break;
    }
    case 17: {                                           // cubo
        float angle = eased * 1.5707963;
        float3 fa = face(p, angle, 1.0), fb = face(p, angle - 1.5707963, 1.0);
        pa = float2(fa.x, fa.y);
        pb = float2(fb.x, fb.y);
        w = fb.z > 0.5 && (fa.z < 0.5 || progress > 0.5) ? 1.0 : 0.0;
        shade = fa.z + fb.z > 0.5 ? 1.0 - 0.5 * (w > 0.5 ? 1.0 - sin(angle) : 1.0 - cos(angle)) : 0.0;
        break;
    }
    case 18: {                                           // carta che si gira
        float angle = eased * 3.1415927;
        float3 f = progress < 0.5 ? face(p, angle, 0.0) : face(p, angle - 3.1415927, 0.0);
        pa = float2(f.x, f.y);
        pb = pa;
        w = step(0.5, progress);
        shade = f.z * (0.45 + 0.55 * abs(cos(angle)));
        break;
    }
    case 19: {                                           // goccia
        float d = length(ring);
        float2 push = c / max(d, 0.001) * sin(d * 45.0 - progress * 22.0) * 0.035 * peak;
        pa = mirror(p + push);
        pb = pa;
        w = smoothstep(0.0, 0.35, progress * 1.35 - d / corner);
        break;
    }
    case 20: {                                           // pixel
        float2 cells = float2(aspect, 1.0) * mix(260.0, 9.0, sqrt(peak));
        if (peak > 0.0) { pa = (floor(p * cells) + 0.5) / cells; }
        pb = pa;
        w = step(0.5, progress);
        break;
    }
    case 21: {                                           // carta che brucia
        float n = saturate((cloud(float2(p.x * aspect, p.y) * 5.0) - 0.2) / 0.6) * 0.8 + p.y * 0.2;
        float edge = progress * 1.3 - 0.15 - n;
        w = smoothstep(-0.005, 0.005, edge);
        float ember = smoothstep(-0.09, 0.0, edge) * (1.0 - w);
        shade = 1.0 - 0.85 * ember;
        light = float3(1.0, 0.45, 0.1) * smoothstep(-0.035, 0.0, edge) * (1.0 - smoothstep(0.0, 0.02, edge)) * 1.3;
        break;
    }
    case 22: {                                           // inchiostro nell'acqua
        float2 q = float2(p.x * aspect, p.y) * 3.0;
        float n = saturate((cloud(q + cloud(q + progress * 0.8) * 1.6) - 0.2) / 0.6) * 0.7 + (length(ring) / corner) * 0.3;
        w = smoothstep(-0.12, 0.12, progress * 1.24 - 0.12 - n);
        break;
    }
    case 23: {                                           // luce filtrante
        float n = cloud(float2(p.x * 1.3 - progress * 1.4, p.y * 0.9));
        float band = 1.0 - smoothstep(0.0, 0.55, abs(p.x + 0.4 * (n - 0.5) - (progress * 2.0 - 0.5)));
        light = (float3(1.0, 0.5, 0.15) * band + float3(1.0, 0.85, 0.6) * band * band) * smoothstep(0.0, 0.25, peak);
        w = smoothstep(0.35, 0.65, progress);
        break;
    }
    case 24: {                                           // colori che si separano
        float2 off = float2(0.12, 0.03) * peak;
        float4 r = mix(sampleLayer(fromTex, cubeA, matteA, a, mirror(p + off)), sampleLayer(toTex, cubeB, matteB, b, mirror(p + off)), smoothstep(0.2, 0.6, progress));
        float4 g = mix(sampleLayer(fromTex, cubeA, matteA, a, p), sampleLayer(toTex, cubeB, matteB, b, p), smoothstep(0.3, 0.7, progress));
        float4 v = mix(sampleLayer(fromTex, cubeA, matteA, a, mirror(p - off)), sampleLayer(toTex, cubeB, matteB, b, mirror(p - off)), smoothstep(0.4, 0.8, progress));
        return float4(r.x, g.y, v.z, max(g.w, max(r.w, v.w)));
    }
    case 25: {                                           // fuori fuoco
        float4 from = float4(0.0), to = float4(0.0);
        for (int i = 0; i < 28; i++) {
            float r = sqrt((float(i) + 0.5) / 28.0) * 0.07 * peak, k = float(i) * 2.399963;
            float2 q = mirror(p + float2(cos(k) / aspect, sin(k)) * r);
            from += sampleLayer(fromTex, cubeA, matteA, a, q);
            to += sampleLayer(toTex, cubeB, matteB, b, q);
        }
        return mix(from, to, smoothstep(0.35, 0.65, progress)) / 28.0;
    }
    case 26: {                                           // fusione di luce: cedono prima i punti chiari, colando verso il basso
        float4 here = sampleLayer(fromTex, cubeA, matteA, a, p);
        float n = cloud(float2(p.x * aspect * 14.0, 2.0));
        pa = mirror(p - float2(0.0, eased * eased * (0.2 + 0.8 * n) * 0.6));
        w = smoothstep(0.0, 0.3, progress * 1.6 - (1.0 - lumaOf(here.xyz)) - 0.3 * n);
        w = progress >= 1.0 ? 1.0 : w;
        light = float3(1.0, 0.8, 0.5) * w * (1.0 - w) * 1.2;
        break;
    }
    case 27: {                                           // porte
        float side = c.x < 0.0 ? 1.0 : -1.0;
        pa.x += side * eased * 0.5;
        w = abs(c.x) < eased * 0.5 ? 1.0 : 0.0;
        pb = 0.5 + c * (1.0 + 0.25 * (1.0 - eased));
        pb = mirror(pb);
        shade = mix(1.0, 0.4 + 0.6 * eased, w);
        break;
    }
    case 28: {                                           // caleidoscopio
        float slice = 1.0471976;
        float k = atan2(ring.y, ring.x) + eased * 2.0;
        k = abs(k - slice * floor(k / slice) - slice * 0.5);
        float2 q = float2(cos(k) / aspect, sin(k)) * length(ring) + 0.5;
        pa = mirror(mix(p, q, smoothstep(0.0, 0.35, peak)));
        pb = pa;
        w = smoothstep(0.35, 0.65, progress);
        break;
    }
    case 29: {                                           // liquido: ogni scena si deforma secondo la luce dell'altra
        float la = lumaOf(sampleLayer(fromTex, cubeA, matteA, a, p).xyz), lb = lumaOf(sampleLayer(toTex, cubeB, matteB, b, p).xyz);
        pa = mirror(p + float2(lb - 0.5, 0.5 - lb) * 0.45 * eased);
        pb = mirror(p - float2(la - 0.5, 0.5 - la) * 0.45 * (1.0 - eased));
        w = eased;
        break;
    }
    case 31: {                                           // scossa
        float tick = floor(time * 24.0);
        float2 off = (float2(hash(float2(tick, 1.0)), hash(float2(tick, 2.0))) - 0.5) * 0.16 * peak;
        pa = mirror(0.5 + c * (1.0 - 0.12 * peak) + off);
        pb = pa;
        w = step(0.5, progress);
        light = float3(0.5 * smoothstep(0.75, 1.0, peak));
        break;
    }
    case 32: {                                           // cuore
        float2 q = float2(abs(ring.x), -ring.y + 0.02) / max(eased * 2.6 * corner, 0.0001);
        float d = q.y + 0.25 - sqrt(max(q.x, 0.0)) * 0.55;
        w = progress >= 1.0 ? 1.0 : (progress <= 0.0 ? 0.0 : 1.0 - smoothstep(0.24, 0.25, length(float2(q.x, d))));
        break;
    }
    case 33: {                                           // elastico
        float pull = 1.0 + 7.0 * peak * peak;
        pa = float2(p.x, 0.5 + c.y / pull);
        pb = float2(0.5 + c.x / pull, p.y);
        w = smoothstep(0.42, 0.58, progress);
        break;
    }
    case 34: {                                           // strisce alternate
        float way = fract(p.y * 6.0) < 0.5 ? 1.0 : -1.0;
        float x = way > 0.0 ? p.x : 1.0 - p.x;
        pa.x += way * eased;
        pb.x -= way * (1.0 - eased);
        w = x < 1.0 - eased ? 0.0 : 1.0;
        break;
    }
    case 35: {                                           // scambio di colori: prima arrivano le tinte, poi le forme
        float4 from = sampleLayer(fromTex, cubeA, matteA, a, p), to = sampleLayer(toTex, cubeB, matteB, b, p);
        float shape = smoothstep(0.45, 1.0, progress), tint = smoothstep(0.0, 0.55, progress);
        float y = mix(lumaOf(from.xyz), lumaOf(to.xyz), shape);
        float3 ca = from.xyz - lumaOf(from.xyz), cb = to.xyz - lumaOf(to.xyz);
        return float4(saturate(mix(ca, cb, tint) + y), mix(from.w, to.w, progress));
    }
    default: break;
    }
    float4 from = w < 1.0 ? sampleLayer(fromTex, cubeA, matteA, a, pa) : float4(0.0);
    float4 to = w > 0.0 ? sampleLayer(toTex, cubeB, matteB, b, pb) : float4(0.0);
    float4 out = mix(from, to, w);
    float3 lit = saturate(out.xyz * shade + light * out.w);
    return float4(lit, out.w);
}
