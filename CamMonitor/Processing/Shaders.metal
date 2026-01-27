#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 position;
    float2 texCoord;
};

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct Uniforms {
    bool focusPeakingEnabled;
    float4 focusPeakingColor;
    float focusPeakingSensitivity;
    bool zebraEnabled;
    float zebraThresholdWarning;
    float zebraThresholdClip;
};

// Vertex shader - renders full-screen quad
vertex VertexOut vertexShader(uint vertexID [[vertex_id]],
                              constant float4 *vertices [[buffer(0)]]) {
    VertexOut out;
    float4 vtx = vertices[vertexID];
    out.position = float4(vtx.xy, 0.0, 1.0);
    out.texCoord = vtx.zw;
    return out;
}

// Calculate luminance from RGB
float luminance(float3 color) {
    return dot(color, float3(0.299, 0.587, 0.114));
}

// Sobel edge detection for focus peaking
float sobelEdge(texture2d<float> tex, sampler s, float2 uv, float2 texelSize) {
    float3 tl = tex.sample(s, uv + float2(-texelSize.x, -texelSize.y)).rgb;
    float3 tm = tex.sample(s, uv + float2(0, -texelSize.y)).rgb;
    float3 tr = tex.sample(s, uv + float2(texelSize.x, -texelSize.y)).rgb;
    float3 ml = tex.sample(s, uv + float2(-texelSize.x, 0)).rgb;
    float3 mr = tex.sample(s, uv + float2(texelSize.x, 0)).rgb;
    float3 bl = tex.sample(s, uv + float2(-texelSize.x, texelSize.y)).rgb;
    float3 bm = tex.sample(s, uv + float2(0, texelSize.y)).rgb;
    float3 br = tex.sample(s, uv + float2(texelSize.x, texelSize.y)).rgb;

    // Convert to luminance
    float ltl = luminance(tl), ltm = luminance(tm), ltr = luminance(tr);
    float lml = luminance(ml), lmr = luminance(mr);
    float lbl = luminance(bl), lbm = luminance(bm), lbr = luminance(br);

    // Sobel operators
    float gx = -ltl - 2.0 * lml - lbl + ltr + 2.0 * lmr + lbr;
    float gy = -ltl - 2.0 * ltm - ltr + lbl + 2.0 * lbm + lbr;

    return sqrt(gx * gx + gy * gy);
}

// Generate zebra stripe pattern
float zebraPattern(float2 position, float time) {
    float stripe = sin((position.x + position.y) * 20.0);
    return step(0.0, stripe);
}

// Fragment shader with all effects
fragment float4 fragmentShader(VertexOut in [[stage_in]],
                               texture2d<float> inputTexture [[texture(0)]],
                               sampler texSampler [[sampler(0)]],
                               constant Uniforms &uniforms [[buffer(0)]],
                               constant float2 &textureSize [[buffer(1)]]) {
    float4 color = inputTexture.sample(texSampler, in.texCoord);
    float2 texelSize = 1.0 / textureSize;

    // Focus peaking
    if (uniforms.focusPeakingEnabled) {
        float edge = sobelEdge(inputTexture, texSampler, in.texCoord, texelSize);
        float threshold = (1.0 - uniforms.focusPeakingSensitivity) * 0.5;

        if (edge > threshold) {
            float intensity = smoothstep(threshold, threshold + 0.1, edge);
            color.rgb = mix(color.rgb, uniforms.focusPeakingColor.rgb, intensity * 0.8);
        }
    }

    // Zebra stripes for overexposure
    if (uniforms.zebraEnabled) {
        float lum = luminance(color.rgb);
        float2 screenPos = in.texCoord * textureSize;

        if (lum >= uniforms.zebraThresholdClip) {
            // Clipped - cross-hatch pattern
            float pattern1 = zebraPattern(screenPos, 0.0);
            float pattern2 = zebraPattern(float2(screenPos.x, -screenPos.y), 0.0);
            float crossHatch = max(pattern1, pattern2);
            color.rgb = mix(color.rgb, float3(1.0, 0.0, 0.0), crossHatch * 0.7);
        } else if (lum >= uniforms.zebraThresholdWarning) {
            // Warning - single stripe pattern
            float pattern = zebraPattern(screenPos, 0.0);
            color.rgb = mix(color.rgb, float3(1.0, 1.0, 0.0), pattern * 0.5);
        }
    }

    return color;
}
