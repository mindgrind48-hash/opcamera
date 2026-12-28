#include <metal_stdlib>
using namespace metal;

// MARK: - Helpers

static inline float agLuma(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline float agHash21(float2 p) {
    p = fract(p * float2(123.34f, 456.21f));
    p += dot(p, p + 45.32f);
    return fract(p.x * p.y);
}

// AGMetalRenderer's CIContext stores pixels in extended-linear Display P3.
static inline float3 agLinearDisplayP3ToSRGB(float3 linearP3) {
    float3 linearSRGB = float3(
        1.224745266f * linearP3.r - 0.224904365f * linearP3.g,
       -0.042057996f * linearP3.r + 1.042081006f * linearP3.g - 0.000079000f * linearP3.b,
       -0.019642282f * linearP3.r - 0.078654917f * linearP3.g + 1.098537199f * linearP3.b
    );
    linearSRGB = max(linearSRGB, float3(0.0f));
    float3 low = linearSRGB * 12.92f;
    float3 high = 1.055f * pow(linearSRGB, float3(1.0f / 2.4f)) - 0.055f;
    return clamp(select(high, low, linearSRGB <= float3(0.0031308f)), 0.0f, 1.0f);
}

static inline float agSkinProbability(float3 linearP3) {
    float3 rgb = agLinearDisplayP3ToSRGB(linearP3);
    float r = clamp(rgb.r, 0.0f, 1.0f) * 255.0f;
    float g = clamp(rgb.g, 0.0f, 1.0f) * 255.0f;
    float b = clamp(rgb.b, 0.0f, 1.0f) * 255.0f;
    float y  =  0.299f * r + 0.587f * g + 0.114f * b;
    float cb = 128.0f - 0.168736f * r - 0.331264f * g + 0.5f * b;
    float cr = 128.0f + 0.5f * r - 0.418688f * g - 0.081312f * b;
    float cbW = smoothstep(70.0f, 86.0f, cb) * (1.0f - smoothstep(122.0f, 138.0f, cb));
    float crW = smoothstep(127.0f, 139.0f, cr) * (1.0f - smoothstep(170.0f, 186.0f, cr));
    float lumW = smoothstep(22.0f, 55.0f, y);
    return clamp(cbW * crW * lumW, 0.0f, 1.0f);
}

// MARK: - 1. Focus Peaking (Sobel Edge Overlay)

struct AGOverlayParams {
    float peakingEnabled;
    float peakingThreshold;
    float zebraEnabled;
    float zebraThreshold;
    float clippingEnabled;
    float phase;
};

kernel void agFocusPeakingAndZebra(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant AGOverlayParams &params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float4 base = inTex.read(gid);
    float3 color = base.rgb;
    float lum = agLuma(color);

    // Sobel focus peaking
    if (params.peakingEnabled > 0.5f && gid.x > 0 && gid.y > 0 && gid.x + 1 < w && gid.y + 1 < h) {
        float tl = agLuma(inTex.read(uint2(gid.x - 1, gid.y - 1)).rgb);
        float tc = agLuma(inTex.read(uint2(gid.x,     gid.y - 1)).rgb);
        float tr = agLuma(inTex.read(uint2(gid.x + 1, gid.y - 1)).rgb);
        float ml = agLuma(inTex.read(uint2(gid.x - 1, gid.y)).rgb);
        float mr = agLuma(inTex.read(uint2(gid.x + 1, gid.y)).rgb);
        float bl = agLuma(inTex.read(uint2(gid.x - 1, gid.y + 1)).rgb);
        float bc = agLuma(inTex.read(uint2(gid.x,     gid.y + 1)).rgb);
        float br = agLuma(inTex.read(uint2(gid.x + 1, gid.y + 1)).rgb);
        float gx = -tl - 2.0f * ml - bl + tr + 2.0f * mr + br;
        float gy = -tl - 2.0f * tc - tr + bl + 2.0f * bc + br;
        float grad = sqrt(gx * gx + gy * gy);
        if (grad > params.peakingThreshold) {
            float alpha = clamp((grad - params.peakingThreshold) * 3.0f, 0.0f, 0.9f);
            color = mix(color, float3(0.96f, 0.72f, 0.28f), alpha);
        }
    }

    // Zebra stripes on overexposure
    if (params.zebraEnabled > 0.5f && lum >= params.zebraThreshold) {
        float stripe = fmod(float(gid.x + gid.y) + params.phase * 12.0f, 16.0f);
        if (stripe < 6.0f) {
            color = mix(color, float3(1.0f, 0.30f, 0.25f), 0.58f);
        }
    }

    // Highlight / shadow clipping warning tint
    if (params.clippingEnabled > 0.5f) {
        if (lum >= 0.985f) {
            color = mix(color, float3(1.0f, 0.16f, 0.16f), 0.65f);
        } else if (lum <= 0.015f) {
            color = mix(color, float3(0.18f, 0.55f, 1.0f), 0.65f);
        }
    }

    outTex.write(float4(color, base.a), gid);
}

// MARK: - 2. Filmic Tone Mapping & Dynamic Range Enhancer

struct AGToneParams {
    float shoulderStrength;
    float shadowLift;
    float highlightRecover;
    float midtoneContrast;
};

kernel void agFilmicToneMap(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant AGToneParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    float4 px = inTex.read(gid);
    float3 c = max(px.rgb, float3(0.0f));
    float luma = agLuma(c);

    // Filmic ACES-inspired highlight roll-off (colour-preserving ratio)
    float3 aces = clamp((c * (2.51f * c + 0.03f)) / (c * (2.43f * c + 0.59f) + 0.14f), 0.0f, 1.0f);
    c = mix(clamp(c, 0.0f, 1.0f), aces, clamp(p.shoulderStrength, 0.0f, 1.0f));

    // Shadow recovery curve weighted smoothly toward dark pixels
    float shadowMask = pow(clamp(1.0f - luma, 0.0f, 1.0f), 2.1f);
    c += c * (p.shadowLift * shadowMask * 0.85f) + float3(p.shadowLift * shadowMask * 0.045f);

    // Highlight compression preserving saturation
    float hiMask = smoothstep(0.55f, 1.0f, luma);
    c = mix(c, c * (1.0f - 0.24f * p.highlightRecover), hiMask);

    // Subtle midtone S-curve contrast
    c = clamp((c - 0.5f) * (1.0f + p.midtoneContrast * 0.35f) + 0.5f, 0.0f, 1.0f);

    outTex.write(float4(c, px.a), gid);
}

// MARK: - 3. Bilateral Frequency-Separation Skin Smoother (Pore-Preserving)

struct AGSkinParams {
    float smoothStrength;    // 0...1
    float textureRetention;  // 0...1 (higher = keep pores/detail)
    float rednessCorrection; // 0...1
    float warmth;            // -1...1
};

kernel void agBilateralSkinSmooth(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::read> maskTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant AGSkinParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float4 center = inTex.read(gid);
    // The final Core Image composite applies the feathered mask once. Use its
    // support here as a binary gate to avoid squaring soft mask alpha.
    float maskVal = step(0.02f, maskTex.read(gid).r);
    float skinWeight = maskVal * agSkinProbability(center.rgb);
    if (skinWeight < 0.02f || (p.smoothStrength < 0.005f && p.rednessCorrection < 0.005f && abs(p.warmth) < 0.005f)) {
        outTex.write(center, gid);
        return;
    }

    float3 sum = float3(0.0f);
    float wSum = 0.0f;
    int radius = 3;
    float sigmaColor = 0.085f + 0.04f * p.smoothStrength;
    float invSigmaC = 1.0f / (2.0f * sigmaColor * sigmaColor);

    for (int dy = -radius; dy <= radius; dy++) {
        int sy = clamp(int(gid.y) + dy * 2, 0, int(h) - 1);
        for (int dx = -radius; dx <= radius; dx++) {
            int sx = clamp(int(gid.x) + dx * 2, 0, int(w) - 1);
            float3 s = inTex.read(uint2(sx, sy)).rgb;
            float3 diff = s - center.rgb;
            float rangeW = exp(-dot(diff, diff) * invSigmaC);
            float spatialW = exp(-float(dx * dx + dy * dy) * 0.14f);
            float ww = rangeW * spatialW;
            sum += s * ww;
            wSum += ww;
        }
    }

    float3 lowFreq = sum / max(wSum, 1e-5f);
    float3 highFreq = center.rgb - lowFreq;
    float3 blended = lowFreq + highFreq * clamp(p.textureRetention, 0.0f, 1.0f);
    float3 result = mix(center.rgb, blended, clamp(skinWeight * p.smoothStrength, 0.0f, 0.92f));

    // Gentle redness evening (reduces localized excess R-G variance in skin)
    if (p.rednessCorrection > 0.005f) {
        float redExcess = max(0.0f, result.r - max(result.g, result.b) * 1.18f);
        result.r -= redExcess * p.rednessCorrection * skinWeight * 0.55f;
        result.g += redExcess * p.rednessCorrection * skinWeight * 0.12f;
    }

    // Subtle skin warmth balance
    if (abs(p.warmth) > 0.005f) {
        result.r += p.warmth * skinWeight * 0.035f;
        result.b -= p.warmth * skinWeight * 0.025f;
    }

    // Keep extended-linear highlight headroom; clamping here would destroy HDR detail.
    outTex.write(float4(result, center.a), gid);
}

// MARK: - 4. Procedural Film Grain & Halation

struct AGGrainParams {
    float strength;
    float size;
    float chroma;
    float halation;
    float fade;
    float seed;
};

kernel void agFilmGrainAndHalation(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant AGGrainParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float4 px = inTex.read(gid);
    float3 c = px.rgb;

    // Warm halation bleed around bright highlights
    if (p.halation > 0.005f) {
        float3 halo = float3(0.0f);
        int r = 2;
        for (int dy = -r; dy <= r; dy++) {
            int sy = clamp(int(gid.y) + dy * 3, 0, int(h) - 1);
            for (int dx = -r; dx <= r; dx++) {
                int sx = clamp(int(gid.x) + dx * 3, 0, int(w) - 1);
                float3 n = inTex.read(uint2(sx, sy)).rgb;
                float excess = smoothstep(0.76f, 1.0f, agLuma(n));
                halo += n * excess;
            }
        }
        halo /= 25.0f;
        c += halo * float3(1.0f, 0.38f, 0.16f) * p.halation * 0.55f;
    }

    // Film fade (lifted blacks)
    if (p.fade > 0.005f) {
        float lift = p.fade * 0.12f;
        c = lift + c * (1.0f - lift * 0.85f);
    }

    // Organic luminance-weighted grain
    if (p.strength > 0.005f) {
        float2 cell = floor(float2(gid) / max(p.size, 0.5f));
        float gL = (agHash21(cell + p.seed) + agHash21(cell * 1.7f + p.seed + 3.1f) - 1.0f);
        float gR = agHash21(cell + float2(17.3f, 9.1f) + p.seed) - 0.5f;
        float gB = agHash21(cell + float2(4.7f, 23.9f) + p.seed) - 0.5f;
        float lum = agLuma(c);
        float midWeight = 4.0f * lum * (1.0f - lum) + 0.25f;
        float amp = p.strength * 0.085f * midWeight;
        c += float3(gL + gR * p.chroma, gL, gL + gB * p.chroma) * amp;
    }

    outTex.write(float4(clamp(c, 0.0f, 1.0f), px.a), gid);
}

// MARK: - 5. Long Exposure Temporal Accumulator

struct AGStackParams {
    uint frameIndex;
    uint mode; // 0 = mean (water/cloud/motion), 1 = max (light trails/traffic), 2 = running dampened blend (crowd)
};

kernel void agLongExposureAccumulate(
    texture2d<float, access::read> accTex [[texture(0)]],
    texture2d<float, access::read> frameTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant AGStackParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    float4 cur = frameTex.read(gid);
    if (p.frameIndex == 0) {
        outTex.write(cur, gid);
        return;
    }
    float4 acc = accTex.read(gid);
    float4 res;
    if (p.mode == 1) {
        // Light trails: preserve brightest luminance peaks
        float accL = agLuma(acc.rgb);
        float curL = agLuma(cur.rgb);
        res = (curL > accL) ? cur : acc;
    } else if (p.mode == 2) {
        // Crowd resistance: reject transient outliers far from running average
        float diff = length(cur.rgb - acc.rgb);
        float alpha = (diff > 0.22f) ? 0.02f : (1.0f / float(p.frameIndex + 1));
        res = mix(acc, cur, alpha);
    } else {
        float w = 1.0f / float(p.frameIndex + 1);
        res = mix(acc, cur, w);
    }
    outTex.write(res, gid);
}

// MARK: - 6. GCam Dual Exposure (Independent Highlights & Shadows, Colour-Preserving)

struct IGDualExposureParams {
    float highlights; // -1...1 (+ boosts, - recovers)
    float shadows;    // -1...1 (+ lifts, - deepens)
};

kernel void igGCamDualExposure(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant IGDualExposureParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    float4 px = inTex.read(gid);
    float3 c = max(px.rgb, float3(0.0f));
    float luma = max(agLuma(c), 1e-4f);

    float shadowMask = pow(clamp(1.0f - luma, 0.0f, 1.0f), 1.85f);
    float highlightMask = smoothstep(0.42f, 0.98f, luma);

    // Apply proportional EV-like luminance gain so skin & hue ratios remain natural
    float shadowGain = exp2(p.shadows * 1.15f * shadowMask);
    float highlightGain = exp2(p.highlights * 0.95f * highlightMask);
    float targetLuma = clamp(luma * shadowGain * highlightGain, 0.0f, 1.0f);
    float ratio = targetLuma / luma;

    float3 out = clamp(c * ratio, 0.0f, 1.0f);
    // Gentle soft shoulder to prevent harsh clipping when boosting highlights
    if (p.highlights > 0.05f) {
        float3 knee = (out * (2.51f * out + 0.03f)) / (out * (2.43f * out + 0.59f) + 0.14f);
        out = mix(out, clamp(knee, 0.0f, 1.0f), smoothstep(0.75f, 1.0f, agLuma(out)) * 0.45f);
    }
    outTex.write(float4(out, px.a), gid);
}

// MARK: - 7. GCam GPU HDR+ Multi-Frame Merge (Ghost-Rejected, 16-bit Half-Float)

struct IGHDRMergeParams {
    float weightSum;
    float ghostThreshold;
    float wellExposedSigma;
    float isFirstFrame;
};

kernel void igGCamHDRMerge(
    texture2d<float, access::read> refTex [[texture(0)]],
    texture2d<float, access::read> frameTex [[texture(1)]],
    texture2d<float, access::read> accColorTex [[texture(2)]],
    texture2d<float, access::read> accWeightTex [[texture(3)]],
    texture2d<float, access::write> outColorTex [[texture(4)]],
    texture2d<float, access::write> outWeightTex [[texture(5)]],
    constant IGHDRMergeParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outColorTex.get_width() || gid.y >= outColorTex.get_height()) return;
    float3 refC = refTex.read(gid).rgb;
    float3 curC = frameTex.read(gid).rgb;

    // Mertens well-exposedness + local contrast surrogate
    float sigma2 = max(2.0f * p.wellExposedSigma * p.wellExposedSigma, 1e-4f);
    float3 d = curC - float3(0.5f);
    float wExp = exp(-(d.r * d.r + d.g * d.g + d.b * d.b) / (3.0f * sigma2));

    // Motion / ghost rejection against reference exposure (normalized chroma-aware distance)
    float refL = max(agLuma(refC), 0.05f);
    float curL = max(agLuma(curC), 0.05f);
    float3 refNorm = refC / refL;
    float3 curNorm = curC / curL;
    float dist = length(curNorm - refNorm) * 0.65f + abs(curL - refL) * 0.35f;
    float ghostW = 1.0f - smoothstep(p.ghostThreshold * 0.65f, p.ghostThreshold * 1.65f, dist);

    // Reference frame always retains baseline floor so clipped/crushed regions recover smoothly
    float w = max(wExp * mix(0.05f, 1.0f, ghostW), 0.015f);

    float3 prevC = (p.isFirstFrame > 0.5f) ? float3(0.0f) : accColorTex.read(gid).rgb;
    float prevW = (p.isFirstFrame > 0.5f) ? 0.0f : accWeightTex.read(gid).r;

    outColorTex.write(float4(prevC + curC * w, 1.0f), gid);
    outWeightTex.write(float4(prevW + w, 0.0f, 0.0f, 1.0f), gid);
}

kernel void igGCamHDRNormalize(
    texture2d<float, access::read> accColorTex [[texture(0)]],
    texture2d<float, access::read> accWeightTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    float3 sumC = accColorTex.read(gid).rgb;
    float sumW = max(accWeightTex.read(gid).r, 1e-5f);
    outTex.write(float4(max(sumC / sumW, float3(0.0f)), 1.0f), gid);
}

// MARK: - 8. Night Sight Chroma-First Denoise (Preserves Luminance Detail)

struct IGChromaDenoiseParams {
    float strength; // 0...1
};

kernel void igChromaDenoise(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant IGChromaDenoiseParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float4 center = inTex.read(gid);
    float centerL = agLuma(center.rgb);
    float3 centerChroma = center.rgb - float3(centerL);

    if (p.strength < 0.005f) {
        outTex.write(center, gid);
        return;
    }

    float3 chromaSum = float3(0.0f);
    float wSum = 0.0f;
    int r = 2;
    for (int dy = -r; dy <= r; dy++) {
        int sy = clamp(int(gid.y) + dy * 2, 0, int(h) - 1);
        for (int dx = -r; dx <= r; dx++) {
            int sx = clamp(int(gid.x) + dx * 2, 0, int(w) - 1);
            float3 s = inTex.read(uint2(sx, sy)).rgb;
            float sL = agLuma(s);
            float lumDiff = sL - centerL;
            float ew = exp(-(lumDiff * lumDiff) * 28.0f);
            chromaSum += (s - float3(sL)) * ew;
            wSum += ew;
        }
    }

    float3 smoothChroma = chromaSum / max(wSum, 1e-5f);
    float3 finalChroma = mix(centerChroma, smoothChroma, clamp(p.strength * 0.85f, 0.0f, 0.90f));
    outTex.write(float4(clamp(float3(centerL) + finalChroma, 0.0f, 1.0f), center.a), gid);
}

// MARK: - 9. GCam Action Pan (Directional Background Motion Blur Around Subject)

struct IGActionPanParams {
    float strength;    // 0...1
    float angleRad;    // pan direction in radians
};

kernel void igActionPanBlur(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::read> personMaskTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant IGActionPanParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float4 base = inTex.read(gid);
    float fgMask = clamp(personMaskTex.read(gid).r, 0.0f, 1.0f);
    // Subject stays crisp; background receives directional motion streaks
    float bgWeight = (1.0f - fgMask) * clamp(p.strength, 0.0f, 1.0f);
    if (bgWeight < 0.02f) {
        outTex.write(base, gid);
        return;
    }

    float2 dir = float2(cos(p.angleRad), sin(p.angleRad));
    float maxStep = 6.0f + p.strength * 28.0f;
    float3 acc = float3(0.0f);
    float wSum = 0.0f;
    for (int i = -6; i <= 6; i++) {
        float t = float(i) / 6.0f;
        int sx = clamp(int(round(float(gid.x) + dir.x * t * maxStep)), 0, int(w) - 1);
        int sy = clamp(int(round(float(gid.y) + dir.y * t * maxStep)), 0, int(h) - 1);
        float sampleFg = clamp(personMaskTex.read(uint2(sx, sy)).r, 0.0f, 1.0f);
        float sw = (1.0f - sampleFg * 0.85f) * (1.0f - 0.35f * abs(t));
        acc += inTex.read(uint2(sx, sy)).rgb * sw;
        wSum += sw;
    }
    float3 blurred = acc / max(wSum, 1e-5f);
    outTex.write(float4(mix(base.rgb, blurred, bgWeight), base.a), gid);
}


// MARK: - Photon HDR: clean-room Bayer RAW bracket merge

struct AGPhotonBayerMergeParams {
    uint width;
    uint height;
    uint frameCount;
    uint cfaPattern;
    uint rowBytes0;
    uint rowBytes1;
    uint rowBytes2;
    uint rowBytes3;
    uint rowBytes4;
    int shiftX0;
    int shiftX1;
    int shiftX2;
    int shiftX3;
    int shiftX4;
    int shiftY0;
    int shiftY1;
    int shiftY2;
    int shiftY3;
    int shiftY4;
    float exposureScale0;
    float exposureScale1;
    float exposureScale2;
    float exposureScale3;
    float exposureScale4;
    uint referenceIndex;
    float blackLevel;
    float whiteLevel;
    float blackLevelRed;
    float blackLevelGreen;
    float blackLevelBlue;
    float whiteLevelRed;
    float whiteLevelGreen;
    float whiteLevelBlue;
    float ghostThreshold;
};

static inline uint agPhotonRowBytes(uint index, constant AGPhotonBayerMergeParams &p) {
    switch (index) {
        case 0: return p.rowBytes0;
        case 1: return p.rowBytes1;
        case 2: return p.rowBytes2;
        case 3: return p.rowBytes3;
        default: return p.rowBytes4;
    }
}

static inline int agPhotonShiftX(uint index, constant AGPhotonBayerMergeParams &p) {
    switch (index) {
        case 0: return p.shiftX0;
        case 1: return p.shiftX1;
        case 2: return p.shiftX2;
        case 3: return p.shiftX3;
        default: return p.shiftX4;
    }
}

static inline int agPhotonShiftY(uint index, constant AGPhotonBayerMergeParams &p) {
    switch (index) {
        case 0: return p.shiftY0;
        case 1: return p.shiftY1;
        case 2: return p.shiftY2;
        case 3: return p.shiftY3;
        default: return p.shiftY4;
    }
}

static inline float agPhotonExposureScale(uint index, constant AGPhotonBayerMergeParams &p) {
    switch (index) {
        case 0: return p.exposureScale0;
        case 1: return p.exposureScale1;
        case 2: return p.exposureScale2;
        case 3: return p.exposureScale3;
        default: return p.exposureScale4;
    }
}

static inline float agPhotonRawAt(
    device const ushort *source,
    uint rowBytes,
    int x,
    int y,
    constant AGPhotonBayerMergeParams &p
) {
    int sx = clamp(x, 0, int(p.width) - 1);
    int sy = clamp(y, 0, int(p.height) - 1);
    uint wordIndex = uint(sy) * (rowBytes / 2u) + uint(sx);
    return float(source[wordIndex] & 0x3FFFu);
}

static inline uint agPhotonMergeCFAColour(int x, int y, uint pattern) {
    uint px = uint(x & 1);
    uint py = uint(y & 1);
    if (pattern == 0u) {
        if (py == 0u) return px == 0u ? 0u : 1u;
        return px == 0u ? 1u : 2u;
    }
    if (pattern == 1u) {
        if (py == 0u) return px == 0u ? 2u : 1u;
        return px == 0u ? 1u : 0u;
    }
    if (pattern == 2u) {
        if (py == 0u) return px == 0u ? 1u : 0u;
        return px == 0u ? 2u : 1u;
    }
    if (py == 0u) return px == 0u ? 1u : 2u;
    return px == 0u ? 0u : 1u;
}

static inline float agPhotonFrameAt(
    uint index,
    int x,
    int y,
    constant AGPhotonBayerMergeParams &p,
    device const ushort *f0,
    device const ushort *f1,
    device const ushort *f2,
    device const ushort *f3,
    device const ushort *f4
) {
    int rawShiftX = agPhotonShiftX(index, p);
    int rawShiftY = agPhotonShiftY(index, p);
    int evenShiftX = rawShiftX - (rawShiftX & 1);
    int evenShiftY = rawShiftY - (rawShiftY & 1);
    int parityX = x & 1;
    int parityY = y & 1;
    int maxX = ((int(p.width) - 1) & ~1) | parityX;
    if (maxX >= int(p.width)) maxX -= 2;
    int maxY = ((int(p.height) - 1) & ~1) | parityY;
    if (maxY >= int(p.height)) maxY -= 2;
    int sx = clamp(x + evenShiftX, parityX, max(parityX, maxX));
    int sy = clamp(y + evenShiftY, parityY, max(parityY, maxY));
    uint rowBytes = agPhotonRowBytes(index, p);
    float raw = 0.0f;
    switch (index) {
        case 0: raw = agPhotonRawAt(f0, rowBytes, sx, sy, p); break;
        case 1: raw = agPhotonRawAt(f1, rowBytes, sx, sy, p); break;
        case 2: raw = agPhotonRawAt(f2, rowBytes, sx, sy, p); break;
        case 3: raw = agPhotonRawAt(f3, rowBytes, sx, sy, p); break;
        default: raw = agPhotonRawAt(f4, rowBytes, sx, sy, p); break;
    }
    uint colour = agPhotonMergeCFAColour(sx, sy, p.cfaPattern);
    float black = colour == 0u ? p.blackLevelRed : (colour == 1u ? p.blackLevelGreen : p.blackLevelBlue);
    float white = colour == 0u ? p.whiteLevelRed : (colour == 1u ? p.whiteLevelGreen : p.whiteLevelBlue);
    float denominator = max(white - black, 1.0f);
    return clamp((raw - black) / denominator, 0.0f, 1.0f);
}

kernel void agPhotonBayerMerge(
    device const ushort *frame0 [[buffer(0)]],
    device const ushort *frame1 [[buffer(1)]],
    device const ushort *frame2 [[buffer(2)]],
    device const ushort *frame3 [[buffer(3)]],
    device const ushort *frame4 [[buffer(4)]],
    texture2d<half, access::write> merged [[texture(0)]],
    constant AGPhotonBayerMergeParams &p [[buffer(5)]],
    device atomic_uint *ghostRejectionCounter [[buffer(6)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    int x = int(gid.x);
    int y = int(gid.y);
    float reference = agPhotonFrameAt(p.referenceIndex, x, y, p, frame0, frame1, frame2, frame3, frame4);
    float referenceScale = agPhotonExposureScale(p.referenceIndex, p);
    float referenceRadiance = reference * referenceScale;

    float sum = 0.0f;
    float sumWeight = 0.0f;
    for (uint index = 0; index < p.frameCount; ++index) {
        float sensorValue = agPhotonFrameAt(index, x, y, p, frame0, frame1, frame2, frame3, frame4);
        float scale = max(agPhotonExposureScale(index, p), 0.0001f);
        float radiance = sensorValue * scale;

        // Reject samples near the black floor or saturation, where sensor information is weak.
        float shadowConfidence = smoothstep(0.0008f, 0.035f, sensorValue);
        float highlightConfidence = 1.0f - smoothstep(0.86f, 0.985f, sensorValue);
        float sensorConfidence = shadowConfidence * highlightConfidence;

        // Approximate shot-noise variance after exposure normalization. Longer exposures
        // contribute more strongly when the sample remains below the saturation shoulder.
        float variance = max(sensorValue * scale * scale, 0.0005f);
        float weight = sensorConfidence / variance;

        if (index != p.referenceIndex && reference > 0.025f && reference < 0.965f) {
            float difference = abs(radiance - referenceRadiance);
            float threshold = p.ghostThreshold * max(referenceRadiance, 0.12f);
            if (difference > threshold) {
                atomic_fetch_add_explicit(ghostRejectionCounter, 1u, memory_order_relaxed);
                weight *= 0.015f;
            }
        }

        if (isfinite(weight) && isfinite(radiance) && weight > 0.0f) {
            sum += radiance * weight;
            sumWeight += weight;
        }
    }

    float mergedValue = sumWeight > 1e-6f ? sum / sumWeight : referenceRadiance;
    if (!isfinite(mergedValue) || mergedValue < 0.0f) mergedValue = max(referenceRadiance, 0.0f);
    merged.write(half4(half(mergedValue), half(0.0f), half(0.0f), half(1.0f)), gid);
}

struct AGPhotonBayerDemosaicParams {
    uint width;
    uint height;
    uint cfaPattern;
    float highlightCeiling;
    float whiteBalanceR;
    float whiteBalanceG;
    float whiteBalanceB;
    float matrix00;
    float matrix01;
    float matrix02;
    float matrix10;
    float matrix11;
    float matrix12;
    float matrix20;
    float matrix21;
    float matrix22;
};

static inline uint agPhotonCFAColour(int x, int y, uint pattern) {
    uint px = uint((x % 2 + 2) % 2);
    uint py = uint((y % 2 + 2) % 2);
    if (pattern == 0u) { // RGGB
        if (py == 0u) return px == 0u ? 0u : 1u;
        return px == 0u ? 1u : 2u;
    }
    if (pattern == 1u) { // BGGR
        if (py == 0u) return px == 0u ? 2u : 1u;
        return px == 0u ? 1u : 0u;
    }
    if (pattern == 2u) { // GRBG
        if (py == 0u) return px == 0u ? 1u : 0u;
        return px == 0u ? 2u : 1u;
    }
    // GBRG
    if (py == 0u) return px == 0u ? 1u : 2u;
    return px == 0u ? 0u : 1u;
}

static inline float agPhotonBayerRead(
    texture2d<half, access::read> bayer,
    int x,
    int y
) {
    int sx = clamp(x, 0, int(bayer.get_width()) - 1);
    int sy = clamp(y, 0, int(bayer.get_height()) - 1);
    return float(bayer.read(uint2(uint(sx), uint(sy))).r);
}

kernel void agPhotonBayerDemosaic(
    texture2d<half, access::read> bayer [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    constant AGPhotonBayerDemosaicParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    int x = int(gid.x);
    int y = int(gid.y);
    float center = agPhotonBayerRead(bayer, x, y);
    float left = agPhotonBayerRead(bayer, x - 1, y);
    float right = agPhotonBayerRead(bayer, x + 1, y);
    float up = agPhotonBayerRead(bayer, x, y - 1);
    float down = agPhotonBayerRead(bayer, x, y + 1);
    float upperLeft = agPhotonBayerRead(bayer, x - 1, y - 1);
    float upperRight = agPhotonBayerRead(bayer, x + 1, y - 1);
    float lowerLeft = agPhotonBayerRead(bayer, x - 1, y + 1);
    float lowerRight = agPhotonBayerRead(bayer, x + 1, y + 1);
    float farLeft = agPhotonBayerRead(bayer, x - 2, y);
    float farRight = agPhotonBayerRead(bayer, x + 2, y);
    float farUp = agPhotonBayerRead(bayer, x, y - 2);
    float farDown = agPhotonBayerRead(bayer, x, y + 2);

    uint site = agPhotonCFAColour(x, y, p.cfaPattern);
    float red = center;
    float green = center;
    float blue = center;

    if (site == 0u || site == 2u) {
        // Hamilton-Adams edge-directed green interpolation at red/blue photosites.
        float greenHorizontal = 0.5f * (left + right) + 0.25f * (2.0f * center - farLeft - farRight);
        float greenVertical = 0.5f * (up + down) + 0.25f * (2.0f * center - farUp - farDown);
        float gradientHorizontal = abs(left - right) + abs(2.0f * center - farLeft - farRight);
        float gradientVertical = abs(up - down) + abs(2.0f * center - farUp - farDown);
        green = gradientHorizontal < gradientVertical
            ? greenHorizontal
            : (gradientVertical < gradientHorizontal
                ? greenVertical
                : 0.5f * (greenHorizontal + greenVertical));
        if (site == 0u) {
            red = center;
            blue = 0.25f * (upperLeft + upperRight + lowerLeft + lowerRight);
        } else {
            blue = center;
            red = 0.25f * (upperLeft + upperRight + lowerLeft + lowerRight);
        }
    } else {
        // Edge-aware color-difference interpolation at green photosites.
        green = center;
        bool redIsHorizontal =
            agPhotonCFAColour(x - 1, y, p.cfaPattern) == 0u ||
            agPhotonCFAColour(x + 1, y, p.cfaPattern) == 0u;
        if (redIsHorizontal) {
            red = 0.5f * (left + right) + 0.25f * (2.0f * center - farLeft - farRight);
            blue = 0.5f * (up + down) + 0.25f * (2.0f * center - farUp - farDown);
        } else {
            red = 0.5f * (up + down) + 0.25f * (2.0f * center - farUp - farDown);
            blue = 0.5f * (left + right) + 0.25f * (2.0f * center - farLeft - farRight);
        }
    }

    float rawPeak = max(red, max(green, blue));
    float3 cameraRGB = float3(
        max(red * p.whiteBalanceR, 0.0f),
        max(green * p.whiteBalanceG, 0.0f),
        max(blue * p.whiteBalanceB, 0.0f)
    );
    if (p.highlightCeiling > 0.1f) {
        float satBlend = smoothstep(p.highlightCeiling * 0.85f, p.highlightCeiling * 0.99f, rawPeak);
        if (satBlend > 0.001f) {
            float neutralHi = max(cameraRGB.g, min(cameraRGB.r, cameraRGB.b));
            cameraRGB = mix(cameraRGB, float3(neutralHi), satBlend);
        }
    }
    float3 displayP3 = float3(
        p.matrix00 * cameraRGB.r + p.matrix01 * cameraRGB.g + p.matrix02 * cameraRGB.b,
        p.matrix10 * cameraRGB.r + p.matrix11 * cameraRGB.g + p.matrix12 * cameraRGB.b,
        p.matrix20 * cameraRGB.r + p.matrix21 * cameraRGB.g + p.matrix22 * cameraRGB.b
    );
    if (!all(isfinite(displayP3))) displayP3 = cameraRGB;
    displayP3 = max(displayP3, float3(0.0f));
    output.write(half4(half3(displayP3), half(1.0f)), gid);
}


// MARK: - 10. GCam Night Sight Adaptive Exposure Lift & Filmic Tone Compression

struct IGNightSightParams {
    float gain;
    float shadowLift;
    float highlightRoll;
    float contrast;
};

kernel void igNightSightEnhance(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant IGNightSightParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    float4 px = inTex.read(gid);
    float3 c = max(px.rgb, float3(0.0f));

    // Adaptive exposure lift in linear working space
    c *= max(p.gain, 1.0f);

    // Shadow-weighted recovery preserving true black floor
    float lum = agLuma(c);
    float shadowRegion = smoothstep(0.002f, 0.03f, lum) * pow(clamp(1.0f - clamp(lum, 0.0f, 1.0f), 0.0f, 1.0f), 1.65f);
    c *= (1.0f + p.shadowLift * shadowRegion * 1.45f);

    // Colour-preserving luminance filmic shoulder so night lights do not blow out
    float boostedLum = max(agLuma(c), 1e-5f);
    float acesLum = (boostedLum * (2.51f * boostedLum + 0.03f)) / (boostedLum * (2.43f * boostedLum + 0.59f) + 0.14f);
    float mappedLum = mix(min(boostedLum, 1.0f), clamp(acesLum, 0.0f, 1.0f), clamp(p.highlightRoll, 0.0f, 1.0f));
    c = max(c * (mappedLum / boostedLum), float3(0.0f));

    // Subtle chroma & contrast polish
    float outL = agLuma(c);
    c = mix(float3(outL), c, 1.08f);
    c = max(c - float3(0.004f), float3(0.0f)) * (1.0f + p.contrast * 0.25f);
    outTex.write(float4(max(c, float3(0.0f)), px.a), gid);
}

// MARK: - 11. Halo-Free Guided Premultiplied Portrait Bokeh

struct AGPortraitBokehParams {
    float maxRadius;
    float edgeFeather;
    float refineStrength;
    float reserved;
};

kernel void agPortraitPremultipliedBokeh(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::read> maskTex [[texture(1)]],
    texture2d<float, access::write> outTex [[texture(2)]],
    constant AGPortraitBokehParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float4 center = inTex.read(gid);
    float rawFg = clamp(maskTex.read(gid).r, 0.0f, 1.0f);

    // Joint bilateral mask refinement guided by full-res merged RGB
    float refinedFg = rawFg;
    if (p.refineStrength > 0.01f && rawFg > 0.02f && rawFg < 0.98f) {
        float mSum = 0.0f;
        float wSum = 0.0f;
        for (int dy = -2; dy <= 2; dy++) {
            int sy = clamp(int(gid.y) + dy * 2, 0, int(h) - 1);
            for (int dx = -2; dx <= 2; dx++) {
                int sx = clamp(int(gid.x) + dx * 2, 0, int(w) - 1);
                float3 sc = inTex.read(uint2(sx, sy)).rgb;
                float sm = clamp(maskTex.read(uint2(sx, sy)).r, 0.0f, 1.0f);
                float3 cd = sc - center.rgb;
                float cw = exp(-dot(cd, cd) * 42.0f) * exp(-float(dx * dx + dy * dy) * 0.25f);
                mSum += sm * cw;
                wSum += cw;
            }
        }
        refinedFg = mix(rawFg, mSum / max(wSum, 1e-5f), clamp(p.refineStrength, 0.0f, 1.0f));
    }

    float fgAlpha = smoothstep(0.18f, 0.86f, refinedFg);
    if (fgAlpha >= 0.995f || p.maxRadius < 0.5f) {
        outTex.write(center, gid);
        return;
    }

    // Premultiplied Vogel-spiral disc bokeh: foreground samples carry zero weight in background blur
    float3 bgSum = float3(0.0f);
    float bgWeightSum = 0.0f;
    const int tapCount = 32;
    const float goldenAngle = 2.39996323f;
    for (int i = 0; i < tapCount; i++) {
        float rNorm = sqrt((float(i) + 0.5f) / float(tapCount));
        float theta = float(i) * goldenAngle;
        float radius = rNorm * p.maxRadius;
        int sx = clamp(int(round(float(gid.x) + cos(theta) * radius)), 0, int(w) - 1);
        int sy = clamp(int(round(float(gid.y) + sin(theta) * radius)), 0, int(h) - 1);
        float sFg = clamp(maskTex.read(uint2(sx, sy)).r, 0.0f, 1.0f);
        float sBg = 1.0f - smoothstep(0.12f, 0.65f, sFg);
        float tapW = sBg * sBg;
        if (tapW > 1e-4f) {
            bgSum += inTex.read(uint2(sx, sy)).rgb * tapW;
            bgWeightSum += tapW;
        }
    }

    float3 blurredBg = (bgWeightSum > 0.01f) ? (bgSum / bgWeightSum) : center.rgb;
    float3 finalRGB = mix(blurredBg, center.rgb, fgAlpha);
    outTex.write(float4(finalRGB, center.a), gid);
}
