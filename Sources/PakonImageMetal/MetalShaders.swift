import Foundation

extension MetalEngine {
    static let mslSource: String = #"""
    #include <metal_stdlib>
    using namespace metal;

    kernel void decodeFlatFieldKernel(
        device ushort* rgb [[buffer(0)]],
        device const float* dark [[buffer(1)]],
        device const float* gain [[buffer(2)]],
        constant uint& width [[buffer(3)]],
        constant uint& count [[buffer(4)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= count) return;
        uint px = gid % width;
        uint p = gid * 3;
        uint colOff = px * 3;
        for (uint c = 0; c < 3; ++c) {
            float x = float(rgb[p + c]);
            x -= dark[colOff + c];
            x *= gain[colOff + c];
            x += 300.0f;
            x = clamp(x, 0.0f, 65535.0f);
            rgb[p + c] = ushort(x + 0.5f);
        }
    }

    struct RenderScpUniforms {
        uint w;
        uint h;
        uint tableN;
        uint flags;
        int fallCx;
        int fallCy;
        uint fallMaxIdx;
        float fallMax;
        float contrast;
        float pivot;
        float gain0; float gain1; float gain2;
        float off0; float off1; float off2;
        float user0; float user1; float user2;
        float _pad;
        float zoneLights; float zoneDarks;
        float zoneWhites; float zoneBlacks;
        float hi0; float hi1; float hi2;
        float sh0; float sh1; float sh2;
    };

    inline float smoothstep01MSL(float edge0, float invSpan, float x) {
        float t = clamp((x - edge0) * invSpan, 0.0f, 1.0f);
        return t * t * (3.0f - 2.0f * t);
    }

    inline float softHighlightStepMSL(float base, float delta) {
        if (delta <= 0.0f) return delta;
        const float knee = 3200.0f;
        const float ceilVal = 4095.0f;
        if (base + delta <= knee) return delta;
        float linearRoom = max(knee - base, 0.0f);
        float dLin = min(delta, linearRoom);
        float dOver = delta - dLin;
        float remH = max(ceilVal - (base + dLin), 0.0f);
        float dSoft = (dOver > 0.0f && remH > 0.0f) ? (remH * dOver) / (remH + dOver) : 0.0f;
        return dLin + dSoft;
    }

    inline float3 applyZoneAdjustMSL(
        float3 v,
        float zoneLights, float zoneDarks,
        float zoneWhites, float zoneBlacks,
        float hi0, float hi1, float hi2,
        float sh0, float sh1, float sh2)
    {
        float r0 = v.x, r1 = v.y, r2 = v.z;
        if (zoneLights != 0.0f || zoneDarks != 0.0f) {
            float n = (r0 + r1 + r2) * (1.0f / 3.0f);
            float wHi = zoneLights >= 0.0f
                ? smoothstep01MSL(1350.0f, 1.0f / 900.0f, n)
                : (0.40f * smoothstep01MSL(1300.0f, 1.0f / 900.0f, n) + 0.60f * smoothstep01MSL(1850.0f, 1.0f / 1500.0f, n));
            float wSh = 1.0f - smoothstep01MSL(850.0f, 1.0f / 900.0f, n);
            float dn = zoneLights * wHi + zoneDarks * wSh;
            float step = dn > 0.0f ? softHighlightStepMSL(max(r0, max(r1, r2)), dn) : dn;
            r0 = clamp(r0 + step, 0.0f, 4095.0f);
            r1 = clamp(r1 + step, 0.0f, 4095.0f);
            r2 = clamp(r2 + step, 0.0f, 4095.0f);
        }
        if (zoneWhites != 0.0f || zoneBlacks != 0.0f) {
            float nW = (r0 + r1 + r2) * (1.0f / 3.0f);
            float wWht = zoneWhites >= 0.0f
                ? smoothstep01MSL(1600.0f, 1.0f / 700.0f, nW)
                : (0.35f * smoothstep01MSL(1600.0f, 1.0f / 750.0f, nW) + 0.65f * smoothstep01MSL(2000.0f, 1.0f / 1300.0f, nW));
            float wBlk = 1.0f - smoothstep01MSL(750.0f, 1.0f / 650.0f, nW);
            float dnW = zoneWhites * wWht + zoneBlacks * wBlk;
            float stepW = dnW > 0.0f ? softHighlightStepMSL(max(r0, max(r1, r2)), dnW) : dnW;
            r0 = clamp(r0 + stepW, 0.0f, 4095.0f);
            r1 = clamp(r1 + stepW, 0.0f, 4095.0f);
            r2 = clamp(r2 + stepW, 0.0f, 4095.0f);
        }
        if (hi0 != 0.0f || hi1 != 0.0f || hi2 != 0.0f || sh0 != 0.0f || sh1 != 0.0f || sh2 != 0.0f) {
            float n2 = (r0 + r1 + r2) * (1.0f / 3.0f);
            float wHi = smoothstep01MSL(1350.0f, 1.0f / 900.0f, n2);
            float wSh = 1.0f - smoothstep01MSL(850.0f, 1.0f / 900.0f, n2);
            float wHiCol = wHi * (1.0f - 0.5f * smoothstep01MSL(2350.0f, 1.0f / 750.0f, n2));
            float wShCol = wSh * smoothstep01MSL(450.0f, 1.0f / 450.0f, n2);
            float d0 = hi0 * wHiCol + sh0 * wShCol;
            float d1 = hi1 * wHiCol + sh1 * wShCol;
            float d2 = hi2 * wHiCol + sh2 * wShCol;
            float s = 1.0f;
            if (d0 > 1e-6f && r0 + d0 > 3200.0f) { s = min(s, softHighlightStepMSL(r0, d0) / d0); }
            if (d1 > 1e-6f && r1 + d1 > 3200.0f) { s = min(s, softHighlightStepMSL(r1, d1) / d1); }
            if (d2 > 1e-6f && r2 + d2 > 3200.0f) { s = min(s, softHighlightStepMSL(r2, d2) / d2); }
            r0 = clamp(r0 + d0 * s, 0.0f, 4095.0f);
            r1 = clamp(r1 + d1 * s, 0.0f, 4095.0f);
            r2 = clamp(r2 + d2 * s, 0.0f, 4095.0f);
        }
        return float3(r0, r1, r2);
    }

    inline float poly3x10Full(constant float* k, float r, float g, float b) {
        return k[0]*r + k[1]*g + k[2]*b + k[3]*r*r + k[4]*g*g + k[5]*b*b + k[6]*r*g + k[7]*b*r + k[8]*g*b + k[9];
    }

    inline float poly3x10Linear(constant float* k, float r, float g, float b) {
        return k[0]*r + k[1]*g + k[2]*b + k[9];
    }

    inline float densityLutSample(float v, device const float* lut) {
        float x = clamp((v - 300.0f) * 0.25f, 1.0f, 16383.0f);
        return lut[uint(ushort(x))];
    }

    // Hardware filter::linear on Apple GPUs quantizes sub-texel weights to 8-bit fixed-point (~16 LSBs in 16-bit),
    // which violates strict <= 1 LSB CPU/GPU parity. Using texture3d<float, access::read> preserves 3D cache
    // swizzling and token-keyed texture caching while executing exact float32 trilinear interpolation.
    inline float4 sampleTable3D(texture3d<float, access::read> tbl, uint n, float r01, float g01, float b01) {
        float nf = float(n - 1);
        float fr = clamp(r01, 0.0f, 1.0f) * nf;
        float fg = clamp(g01, 0.0f, 1.0f) * nf;
        float fb = clamp(b01, 0.0f, 1.0f) * nf;
        uint ir = min(uint(int(fr)), n - 2);
        uint ig = min(uint(int(fg)), n - 2);
        uint ib = min(uint(int(fb)), n - 2);
        float wr = fr - float(ir);
        float wg = fg - float(ig);
        float wb = fb - float(ib);
        float4 c00 = mix(tbl.read(uint3(ib, ig,     ir    )), tbl.read(uint3(ib + 1, ig,     ir    )), wb);
        float4 c01 = mix(tbl.read(uint3(ib, ig + 1, ir    )), tbl.read(uint3(ib + 1, ig + 1, ir    )), wb);
        float4 c10 = mix(tbl.read(uint3(ib, ig,     ir + 1)), tbl.read(uint3(ib + 1, ig,     ir + 1)), wb);
        float4 c11 = mix(tbl.read(uint3(ib, ig + 1, ir + 1)), tbl.read(uint3(ib + 1, ig + 1, ir + 1)), wb);
        return mix(mix(c00, c01, wg), mix(c10, c11, wg), wr);
    }

    inline float4 sampleTable3DTetra(texture3d<float, access::read> tbl, uint n, float r01, float g01, float b01) {
        float nf = float(n - 1);
        float fr0 = clamp(r01, 0.0f, 1.0f) * nf;
        float fg0 = clamp(g01, 0.0f, 1.0f) * nf;
        float fb0 = clamp(b01, 0.0f, 1.0f) * nf;

        uint ir = min(uint(int(fr0)), n - 2);
        uint ig = min(uint(int(fg0)), n - 2);
        uint ib = min(uint(int(fb0)), n - 2);

        float fr = fr0 - float(ir);
        float fg = fg0 - float(ig);
        float fb = fb0 - float(ib);

        uint3 c0 = uint3(ib, ig, ir);
        uint3 c1, c2, c3;
        float w0, w1, w2;
        if (fr >= fg) {
            if (fg >= fb) {
                c1 = c0 + uint3(0, 0, 1); c2 = c1 + uint3(0, 1, 0); c3 = c2 + uint3(1, 0, 0);
                w0 = fr; w1 = fg; w2 = fb;
            } else if (fr >= fb) {
                c1 = c0 + uint3(0, 0, 1); c2 = c1 + uint3(1, 0, 0); c3 = c2 + uint3(0, 1, 0);
                w0 = fr; w1 = fb; w2 = fg;
            } else {
                c1 = c0 + uint3(1, 0, 0); c2 = c1 + uint3(0, 0, 1); c3 = c2 + uint3(0, 1, 0);
                w0 = fb; w1 = fr; w2 = fg;
            }
        } else {
            if (fr >= fb) {
                c1 = c0 + uint3(0, 1, 0); c2 = c1 + uint3(0, 0, 1); c3 = c2 + uint3(1, 0, 0);
                w0 = fg; w1 = fr; w2 = fb;
            } else if (fg >= fb) {
                c1 = c0 + uint3(0, 1, 0); c2 = c1 + uint3(1, 0, 0); c3 = c2 + uint3(0, 0, 1);
                w0 = fg; w1 = fb; w2 = fr;
            } else {
                c1 = c0 + uint3(1, 0, 0); c2 = c1 + uint3(0, 1, 0); c3 = c2 + uint3(0, 0, 1);
                w0 = fb; w1 = fg; w2 = fr;
            }
        }

        float4 p0 = tbl.read(c0);
        float4 p1 = tbl.read(c1);
        float4 p2 = tbl.read(c2);
        float4 p3 = tbl.read(c3);
        return p0 + (p1 - p0) * w0 + (p2 - p1) * w1 + (p3 - p2) * w2;
    }

    kernel void renderOemKernel(
        device ushort* rgb [[buffer(0)]],
        device const float* c41Lut [[buffer(1)]],
        texture3d<float, access::read> tblTex [[texture(0)]],
        device const float* scpBuf [[buffer(3)]],
        device const float* fallBuf [[buffer(4)]],
        device const float* toneBuf [[buffer(5)]],
        constant float* mat [[buffer(6)]],
        constant RenderScpUniforms& u [[buffer(7)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint p = (pos.y * u.w + pos.x) * 3;
        float d0 = densityLutSample(float(rgb[p]),     c41Lut);
        float d1 = densityLutSample(float(rgb[p + 1]), c41Lut);
        float d2 = densityLutSample(float(rgb[p + 2]), c41Lut);

        float r0, r1, r2;
        if ((u.flags & 64u) != 0u) {
            r0 = clamp(poly3x10Linear(mat,      d0, d1, d2), 0.0f, 4095.0f);
            r1 = clamp(poly3x10Linear(mat + 10, d0, d1, d2), 0.0f, 4095.0f);
            r2 = clamp(poly3x10Linear(mat + 20, d0, d1, d2), 0.0f, 4095.0f);
        } else {
            r0 = clamp(poly3x10Full(mat,      d0, d1, d2), 0.0f, 4095.0f);
            r1 = clamp(poly3x10Full(mat + 10, d0, d1, d2), 0.0f, 4095.0f);
            r2 = clamp(poly3x10Full(mat + 20, d0, d1, d2), 0.0f, 4095.0f);
        }

        if ((u.flags & 1u) != 0u) {
            int i0 = clamp(int(r0), 0, 4094);
            float f0 = r0 - float(i0);
            r0 = clamp(scpBuf[i0] + f0 * (scpBuf[i0 + 1] - scpBuf[i0]), 0.0f, 4095.0f);

            int i1 = clamp(int(r1), 0, 4094);
            float f1 = r1 - float(i1);
            r1 = clamp(scpBuf[4096 + i1] + f1 * (scpBuf[4096 + i1 + 1] - scpBuf[4096 + i1]), 0.0f, 4095.0f);

            int i2 = clamp(int(r2), 0, 4094);
            float f2 = r2 - float(i2);
            r2 = clamp(scpBuf[8192 + i2] + f2 * (scpBuf[8192 + i2 + 1] - scpBuf[8192 + i2]), 0.0f, 4095.0f);
        } else if ((u.flags & 2u) != 0u) {
            r0 = clamp(r0 * u.gain0 + u.off0, 0.0f, 4095.0f);
            r1 = clamp(r1 * u.gain1 + u.off1, 0.0f, 4095.0f);
            r2 = clamp(r2 * u.gain2 + u.off2, 0.0f, 4095.0f);
        }

        if ((u.flags & 4u) != 0u) {
            float dx = float(int(pos.x) - u.fallCx);
            float dy = float(int(pos.y) - u.fallCy);
            uint rad = uint(int(precise::sqrt(dx * dx + dy * dy)));
            float fVal = fallBuf[min(rad, u.fallMaxIdx)];
            r0 = min(r0 + fVal, u.fallMax);
            r1 = min(r1 + fVal, u.fallMax);
            r2 = min(r2 + fVal, u.fallMax);
        }

        if ((u.flags & 8u) != 0u) {
            float nv = (r0 + r1 + r2) * (1.0f / 3.0f);
            int i0 = clamp(int(nv), 0, 4094);
            float frac = nv - float(i0);
            float dn = toneBuf[i0] + frac * (toneBuf[i0 + 1] - toneBuf[i0]) - nv;
            r0 = clamp(r0 + dn, 0.0f, 4095.0f);
            r1 = clamp(r1 + dn, 0.0f, 4095.0f);
            r2 = clamp(r2 + dn, 0.0f, 4095.0f);
        }

        if (u.contrast != 0.0f) {
            float ck = u.contrast * 0.001f;
            r0 = clamp((r0 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r1 = clamp((r1 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r2 = clamp((r2 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
        }
        if ((u.flags & 16u) != 0u) {
            r0 = clamp(r0 + u.user0, 0.0f, 4095.0f);
            r1 = clamp(r1 + u.user1, 0.0f, 4095.0f);
            r2 = clamp(r2 + u.user2, 0.0f, 4095.0f);
        }
        if ((u.flags & 256u) != 0u) {
            float3 z = applyZoneAdjustMSL(float3(r0, r1, r2), u.zoneLights, u.zoneDarks, u.zoneWhites, u.zoneBlacks, u.hi0, u.hi1, u.hi2, u.sh0, u.sh1, u.sh2);
            r0 = z.x; r1 = z.y; r2 = z.z;
        }

        if ((u.flags & 32u) != 0u) {
            float m = (r0 + r1 + r2) * (1.0f / 3.0f);
            r0 = m; r1 = m; r2 = m;
        }

        const float inv4095 = 1.0f / 4095.0f;
        float4 acc = sampleTable3D(tblTex, u.tableN, r0 * inv4095, r1 * inv4095, r2 * inv4095);

        rgb[p]     = ushort(clamp(acc.x * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 1] = ushort(clamp(acc.y * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 2] = ushort(clamp(acc.z * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    inline float3 evalRpdBase(ushort3 px, device const float* c41Lut, constant float* mat, uint flags) {
        float d0 = densityLutSample(float(px.x), c41Lut);
        float d1 = densityLutSample(float(px.y), c41Lut);
        float d2 = densityLutSample(float(px.z), c41Lut);
        if ((flags & 64u) != 0u) {
            return float3(
                clamp(poly3x10Linear(mat,      d0, d1, d2), 0.0f, 4095.0f),
                clamp(poly3x10Linear(mat + 10, d0, d1, d2), 0.0f, 4095.0f),
                clamp(poly3x10Linear(mat + 20, d0, d1, d2), 0.0f, 4095.0f)
            );
        }
        return float3(
            clamp(poly3x10Full(mat,      d0, d1, d2), 0.0f, 4095.0f),
            clamp(poly3x10Full(mat + 10, d0, d1, d2), 0.0f, 4095.0f),
            clamp(poly3x10Full(mat + 20, d0, d1, d2), 0.0f, 4095.0f)
        );
    }

    inline float3 evalRpdPost(
        float3 base,
        uint2 pos,
        device const float* scpBuf,
        device const float* fallBuf,
        device const float* toneBuf,
        constant RenderScpUniforms& u)
    {
        float r0 = base.x, r1 = base.y, r2 = base.z;
        if ((u.flags & 1u) != 0u) {
            int i0 = clamp(int(r0), 0, 4094);
            float f0 = r0 - float(i0);
            r0 = clamp(scpBuf[i0] + f0 * (scpBuf[i0 + 1] - scpBuf[i0]), 0.0f, 4095.0f);

            int i1 = clamp(int(r1), 0, 4094);
            float f1 = r1 - float(i1);
            r1 = clamp(scpBuf[4096 + i1] + f1 * (scpBuf[4096 + i1 + 1] - scpBuf[4096 + i1]), 0.0f, 4095.0f);

            int i2 = clamp(int(r2), 0, 4094);
            float f2 = r2 - float(i2);
            r2 = clamp(scpBuf[8192 + i2] + f2 * (scpBuf[8192 + i2 + 1] - scpBuf[8192 + i2]), 0.0f, 4095.0f);
        } else if ((u.flags & 2u) != 0u) {
            r0 = clamp(r0 * u.gain0 + u.off0, 0.0f, 4095.0f);
            r1 = clamp(r1 * u.gain1 + u.off1, 0.0f, 4095.0f);
            r2 = clamp(r2 * u.gain2 + u.off2, 0.0f, 4095.0f);
        }
        if ((u.flags & 4u) != 0u) {
            float dx = float(int(pos.x) - u.fallCx);
            float dy = float(int(pos.y) - u.fallCy);
            uint rad = uint(int(precise::sqrt(dx * dx + dy * dy)));
            float fVal = fallBuf[min(rad, u.fallMaxIdx)];
            r0 = min(r0 + fVal, u.fallMax);
            r1 = min(r1 + fVal, u.fallMax);
            r2 = min(r2 + fVal, u.fallMax);
        }
        if ((u.flags & 8u) != 0u) {
            float nv = (r0 + r1 + r2) * (1.0f / 3.0f);
            int i0 = clamp(int(nv), 0, 4094);
            float frac = nv - float(i0);
            float dn = toneBuf[i0] + frac * (toneBuf[i0 + 1] - toneBuf[i0]) - nv;
            r0 = clamp(r0 + dn, 0.0f, 4095.0f);
            r1 = clamp(r1 + dn, 0.0f, 4095.0f);
            r2 = clamp(r2 + dn, 0.0f, 4095.0f);
        }
        if (u.contrast != 0.0f) {
            float ck = u.contrast * 0.001f;
            r0 = clamp((r0 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r1 = clamp((r1 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r2 = clamp((r2 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
        }
        if ((u.flags & 16u) != 0u) {
            r0 = clamp(r0 + u.user0, 0.0f, 4095.0f);
            r1 = clamp(r1 + u.user1, 0.0f, 4095.0f);
            r2 = clamp(r2 + u.user2, 0.0f, 4095.0f);
        }
        if ((u.flags & 256u) != 0u) {
            float3 z = applyZoneAdjustMSL(float3(r0, r1, r2), u.zoneLights, u.zoneDarks, u.zoneWhites, u.zoneBlacks, u.hi0, u.hi1, u.hi2, u.sh0, u.sh1, u.sh2);
            r0 = z.x; r1 = z.y; r2 = z.z;
        }
        return float3(r0, r1, r2);
    }

    inline float4 lookupTbl4(device const float4* tbl4, uint n, float v0, float v1, float v2) {
        float nf = float(n - 1);
        float fr = clamp(v0, 0.0f, 1.0f) * nf;
        float fg = clamp(v1, 0.0f, 1.0f) * nf;
        float fb = clamp(v2, 0.0f, 1.0f) * nf;
        uint ir = min(uint(int(fr)), n - 2);
        uint ig = min(uint(int(fg)), n - 2);
        uint ib = min(uint(int(fb)), n - 2);
        float wr1 = fr - float(ir);
        float wg1 = fg - float(ig);
        float wb1 = fb - float(ib);
        uint n2 = n * n;
        uint base = (ir * n + ig) * n + ib;
        uint baseG = base + n;
        uint baseR = base + n2;
        uint baseRG = baseR + n;
        float4 c00 = mix(tbl4[base],   tbl4[base + 1],   wb1);
        float4 c01 = mix(tbl4[baseG],  tbl4[baseG + 1],  wb1);
        float4 c10 = mix(tbl4[baseR],  tbl4[baseR + 1],  wb1);
        float4 c11 = mix(tbl4[baseRG], tbl4[baseRG + 1], wb1);
        return mix(mix(c00, c01, wg1), mix(c10, c11, wg1), wr1);
    }

    kernel void rpdBaseKernel(
        device const ushort* src [[buffer(0)]],
        device ushort* dst [[buffer(1)]],
        device const float* c41Lut [[buffer(2)]],
        constant float* mat [[buffer(3)]],
        constant RenderScpUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint p = (pos.y * u.w + pos.x) * 3u;
        float3 base = evalRpdBase(ushort3(src[p], src[p + 1u], src[p + 2u]), c41Lut, mat, u.flags);
        dst[p]      = ushort(clamp(base.x + 0.5f, 0.0f, 4095.0f));
        dst[p + 1u] = ushort(clamp(base.y + 0.5f, 0.0f, 4095.0f));
        dst[p + 2u] = ushort(clamp(base.z + 0.5f, 0.0f, 4095.0f));
    }

    kernel void rpdPostStageKernel(
        device const ushort* src [[buffer(0)]],
        device float4* dst [[buffer(1)]],
        device const float* c41Lut [[buffer(2)]],
        device const float* scpBuf [[buffer(3)]],
        device const float* fallBuf [[buffer(4)]],
        device const float* toneBuf [[buffer(5)]],
        constant float* mat [[buffer(6)]],
        constant RenderScpUniforms& u [[buffer(7)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        uint p = idx * 3u;
        float3 base = ((u.flags & 128u) != 0u)
            ? float3(float(src[p]), float(src[p + 1u]), float(src[p + 2u]))
            : evalRpdBase(ushort3(src[p], src[p + 1u], src[p + 2u]), c41Lut, mat, u.flags);
        float3 v = evalRpdPost(base, pos, scpBuf, fallBuf, toneBuf, u);
        dst[idx] = float4(v, 0.0f);
    }

    kernel void rpdPostStageF3Kernel(
        device const ushort* src [[buffer(0)]],
        device float* dst [[buffer(1)]],
        device const float* c41Lut [[buffer(2)]],
        device const float* scpBuf [[buffer(3)]],
        device const float* fallBuf [[buffer(4)]],
        device const float* toneBuf [[buffer(5)]],
        constant float* mat [[buffer(6)]],
        constant RenderScpUniforms& u [[buffer(7)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint p = (pos.y * u.w + pos.x) * 3u;
        float3 base = ((u.flags & 128u) != 0u)
            ? float3(float(src[p]), float(src[p + 1u]), float(src[p + 2u]))
            : evalRpdBase(ushort3(src[p], src[p + 1u], src[p + 2u]), c41Lut, mat, u.flags);
        float3 v = evalRpdPost(base, pos, scpBuf, fallBuf, toneBuf, u);
        dst[p]      = v.x;
        dst[p + 1u] = v.y;
        dst[p + 2u] = v.z;
    }

    kernel void rpdF3ToF4AdjKernel(
        device const float* src [[buffer(0)]],
        device float4* dst [[buffer(1)]],
        constant RenderScpUniforms& u [[buffer(2)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        uint p = idx * 3u;
        float r0 = src[p], r1 = src[p + 1u], r2 = src[p + 2u];
        if (u.contrast != 0.0f) {
            float ck = u.contrast * 0.001f;
            r0 = clamp((r0 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r1 = clamp((r1 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r2 = clamp((r2 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
        }
        if ((u.flags & 16u) != 0u) {
            r0 = clamp(r0 + u.user0, 0.0f, 4095.0f);
            r1 = clamp(r1 + u.user1, 0.0f, 4095.0f);
            r2 = clamp(r2 + u.user2, 0.0f, 4095.0f);
        }
        if ((u.flags & 256u) != 0u) {
            float3 z = applyZoneAdjustMSL(float3(r0, r1, r2), u.zoneLights, u.zoneDarks, u.zoneWhites, u.zoneBlacks, u.hi0, u.hi1, u.hi2, u.sh0, u.sh1, u.sh2);
            r0 = z.x; r1 = z.y; r2 = z.z;
        }
        dst[idx] = float4(r0, r1, r2, 0.0f);
    }

    struct UnsharpLutUniforms {
        uint w;
        uint h;
        uint tableN;
        uint grey;
        float sharp;
        float _pad0;
        float _pad1;
        float _pad2;
    };

    kernel void unsharpAndLutKernel(
        device const float4* rpd [[buffer(0)]],
        device ushort* outRgb [[buffer(1)]],
        texture3d<float, access::read> tblTex [[texture(0)]],
        constant UnsharpLutUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        float3 v;
        if (u.sharp != 0.0f) {
            threadgroup float4 tile[324]; // 18 x 18
            uint tid = lpos.y * 16u + lpos.x;
            int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
            int maxX = int(u.w) - 1;
            int maxY = int(u.h) - 1;
            for (uint i = tid; i < 324u; i += 256u) {
                int ty = int(i / 18u);
                int tx = int(i % 18u);
                int gy = clamp(origin.y + ty - 1, 0, maxY);
                int gx = clamp(origin.x + tx - 1, 0, maxX);
                tile[i] = rpd[uint(gy) * u.w + uint(gx)];
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            if (pos.x >= u.w || pos.y >= u.h) return;
            uint cy = lpos.y + 1u;
            uint cx = lpos.x + 1u;
            uint r0 = (cy - 1u) * 18u + cx;
            uint r1 = cy * 18u + cx;
            uint r2 = (cy + 1u) * 18u + cx;
            float3 vbL = 0.25f * tile[r0 - 1u].xyz + 0.5f * tile[r1 - 1u].xyz + 0.25f * tile[r2 - 1u].xyz;
            float3 vbC = 0.25f * tile[r0     ].xyz + 0.5f * tile[r1     ].xyz + 0.25f * tile[r2     ].xyz;
            float3 vbR = 0.25f * tile[r0 + 1u].xyz + 0.5f * tile[r1 + 1u].xyz + 0.25f * tile[r2 + 1u].xyz;
            float3 blur = 0.25f * vbL + 0.5f * vbC + 0.25f * vbR;
            float3 center = tile[r1].xyz;
            v = clamp(center + u.sharp * (center - blur), 0.0f, 4095.0f);
        } else {
            if (pos.x >= u.w || pos.y >= u.h) return;
            v = rpd[pos.y * u.w + pos.x].xyz;
        }
        if (u.grey != 0u) {
            float m = (v.x + v.y + v.z) * (1.0f / 3.0f);
            v = float3(m, m, m);
        }
        float4 acc = sampleTable3D(tblTex, u.tableN, v.x / 4095.0f, v.y / 4095.0f, v.z / 4095.0f);
        uint p = (pos.y * u.w + pos.x) * 3u;
        outRgb[p]      = ushort(clamp(acc.x * 65535.0f + 0.5f, 0.0f, 65535.0f));
        outRgb[p + 1u] = ushort(clamp(acc.y * 65535.0f + 0.5f, 0.0f, 65535.0f));
        outRgb[p + 2u] = ushort(clamp(acc.z * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    struct SlideUniforms {
        uint w;
        uint h;
        uint clutN;
        uint tblN;
        uint inNm1_0; uint inNm1_1; uint inNm1_2;
        uint outNm1_0; uint outNm1_1; uint outNm1_2;
        uint hasContrast;
        uint hasOff;
        float flare0; float flare1; float flare2;
        float ck;
        float pivot;
        float off0; float off1; float off2;
        uint hasZone;
        uint _padZone;
        float zoneLights; float zoneDarks;
        float zoneWhites; float zoneBlacks;
        float hi0; float hi1; float hi2;
        float sh0; float sh1; float sh2;
    };

    inline float densityExactSample(ushort raw, float flare, device const float* dLut) {
        if (flare == 0.0f) return dLut[raw];
        float v = float(raw) - flare;
        if (v <= 301.0f) return dLut[0];
        if (v < 400.0f) {
            float x = clamp((v - 300.0f) * 0.25f, 0.25f, 16383.0f);
            return 3500.0f * log10(16383.0f / x);
        }
        int idx = min(int(v), 65534);
        float frac = v - float(idx);
        return dLut[idx] + frac * (dLut[idx + 1] - dLut[idx]);
    }

    inline float interp1D(float x, device const float* lut, uint nm1) {
        float xc = clamp(x, 0.0f, 1.0f) * float(nm1);
        uint i = min(uint(int(xc)), nm1 > 0u ? nm1 - 1u : 0u);
        float f = xc - float(i);
        return lut[i] + f * (lut[min(i + 1u, nm1)] - lut[i]);
    }

    // Tonal zone and highlight/shadow color adjustments in 12-bit gamma-1.8 ROMM RGB (0..4095).
    // Kept in exact parity with `Slide.applyRommZoneAdjust` in `Slide.swift`.
    inline float3 applySlideZoneAdjustMSL(
        float3 v,
        float zoneLights, float zoneDarks,
        float zoneWhites, float zoneBlacks,
        float hi0, float hi1, float hi2,
        float sh0, float sh1, float sh2)
    {
        float r0 = v.x, r1 = v.y, r2 = v.z;
        if (zoneLights != 0.0f || zoneDarks != 0.0f) {
            float n = (r0 + r1 + r2) * (1.0f / 3.0f);
            float wHi = zoneLights >= 0.0f
                ? smoothstep01MSL(1750.0f, 1.0f / 1200.0f, n)
                : (0.40f * smoothstep01MSL(1750.0f, 1.0f / 1100.0f, n) + 0.60f * smoothstep01MSL(2300.0f, 1.0f / 1600.0f, n));
            float wSh = 1.0f - smoothstep01MSL(580.0f, 1.0f / 1170.0f, n);
            float dn = zoneLights * wHi + zoneDarks * wSh;
            r0 = clamp(r0 + dn, 0.0f, 4095.0f);
            r1 = clamp(r1 + dn, 0.0f, 4095.0f);
            r2 = clamp(r2 + dn, 0.0f, 4095.0f);
        }
        if (zoneWhites != 0.0f || zoneBlacks != 0.0f) {
            float nW = (r0 + r1 + r2) * (1.0f / 3.0f);
            float wWht = zoneWhites >= 0.0f
                ? smoothstep01MSL(2750.0f, 1.0f / 1100.0f, nW)
                : (0.35f * smoothstep01MSL(2750.0f, 1.0f / 1000.0f, nW) + 0.65f * smoothstep01MSL(3100.0f, 1.0f / 995.0f, nW));
            float wBlk = 1.0f - smoothstep01MSL(220.0f, 1.0f / 580.0f, nW);
            float dnW = zoneWhites * wWht + zoneBlacks * wBlk;
            r0 = clamp(r0 + dnW, 0.0f, 4095.0f);
            r1 = clamp(r1 + dnW, 0.0f, 4095.0f);
            r2 = clamp(r2 + dnW, 0.0f, 4095.0f);
        }
        if (hi0 != 0.0f || hi1 != 0.0f || hi2 != 0.0f || sh0 != 0.0f || sh1 != 0.0f || sh2 != 0.0f) {
            float n2 = (r0 + r1 + r2) * (1.0f / 3.0f);
            float wHiCol = smoothstep01MSL(2250.0f, 1.0f / 1150.0f, n2);
            float wShCol = (1.0f - smoothstep01MSL(580.0f, 1.0f / 1170.0f, n2))
                * smoothstep01MSL(220.0f, 1.0f / 360.0f, n2);
            r0 = clamp(r0 + hi0 * wHiCol + sh0 * wShCol, 0.0f, 4095.0f);
            r1 = clamp(r1 + hi1 * wHiCol + sh1 * wShCol, 0.0f, 4095.0f);
            r2 = clamp(r2 + hi2 * wHiCol + sh2 * wShCol, 0.0f, 4095.0f);
        }
        return float3(r0, r1, r2);
    }

    inline float3 evalSlideRomm(
        ushort3 px,
        device const float* dLut,
        device const float* in0,
        device const float* in1,
        device const float* in2,
        texture3d<float, access::read> clutTex,
        device const float* out0,
        device const float* out1,
        device const float* out2,
        constant float* mat,
        constant SlideUniforms& u)
    {
        float d0 = densityExactSample(px.x, u.flare0, dLut);
        float d1 = densityExactSample(px.y, u.flare1, dLut);
        float d2 = densityExactSample(px.z, u.flare2, dLut);
        float c0 = clamp(poly3x10Full(mat,      d0, d1, d2), 0.0f, 4095.0f);
        float c1 = clamp(poly3x10Full(mat + 10, d0, d1, d2), 0.0f, 4095.0f);
        float c2 = clamp(poly3x10Full(mat + 20, d0, d1, d2), 0.0f, 4095.0f);
        const float inv4095 = 1.0f / 4095.0f;
        float i0 = interp1D(c0 * inv4095, in0, u.inNm1_0);
        float i1 = interp1D(c1 * inv4095, in1, u.inNm1_1);
        float i2 = interp1D(c2 * inv4095, in2, u.inNm1_2);
        float4 m = sampleTable3D(clutTex, u.clutN, i0, i1, i2);
        float r0 = interp1D(m.x, out0, u.outNm1_0) * 4095.0f;
        float r1 = interp1D(m.y, out1, u.outNm1_1) * 4095.0f;
        float r2 = interp1D(m.z, out2, u.outNm1_2) * 4095.0f;
        if (u.hasContrast != 0u) {
            r0 = clamp((r0 - u.pivot) * u.ck + u.pivot, 0.0f, 4095.0f);
            r1 = clamp((r1 - u.pivot) * u.ck + u.pivot, 0.0f, 4095.0f);
            r2 = clamp((r2 - u.pivot) * u.ck + u.pivot, 0.0f, 4095.0f);
        }
        if (u.hasOff != 0u) {
            r0 = clamp(r0 + u.off0, 0.0f, 4095.0f);
            r1 = clamp(r1 + u.off1, 0.0f, 4095.0f);
            r2 = clamp(r2 + u.off2, 0.0f, 4095.0f);
        }
        if (u.hasZone != 0u) {
            float3 z = applySlideZoneAdjustMSL(float3(r0, r1, r2), u.zoneLights, u.zoneDarks, u.zoneWhites, u.zoneBlacks, u.hi0, u.hi1, u.hi2, u.sh0, u.sh1, u.sh2);
            r0 = z.x; r1 = z.y; r2 = z.z;
        }
        return float3(r0, r1, r2);
    }

    kernel void renderSlideKernel(
        device ushort* rgb [[buffer(0)]],
        device const float* dLut [[buffer(1)]],
        device const float* in0 [[buffer(2)]],
        device const float* in1 [[buffer(3)]],
        device const float* in2 [[buffer(4)]],
        texture3d<float, access::read> clutTex [[texture(0)]],
        device const float* out0 [[buffer(6)]],
        device const float* out1 [[buffer(7)]],
        device const float* out2 [[buffer(8)]],
        texture3d<float, access::read> tblTex [[texture(1)]],
        constant float* mat [[buffer(10)]],
        constant SlideUniforms& u [[buffer(11)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint p = (pos.y * u.w + pos.x) * 3u;
        float3 r = evalSlideRomm(ushort3(rgb[p], rgb[p + 1u], rgb[p + 2u]), dLut, in0, in1, in2, clutTex, out0, out1, out2, mat, u);
        const float inv4095 = 1.0f / 4095.0f;
        float4 acc = sampleTable3D(tblTex, u.tblN, r.x * inv4095, r.y * inv4095, r.z * inv4095);
        rgb[p]      = ushort(clamp(acc.x * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 1u] = ushort(clamp(acc.y * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 2u] = ushort(clamp(acc.z * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    kernel void renderSlideToF4Kernel(
        device const ushort* rgb [[buffer(0)]],
        device const float* dLut [[buffer(1)]],
        device const float* in0 [[buffer(2)]],
        device const float* in1 [[buffer(3)]],
        device const float* in2 [[buffer(4)]],
        texture3d<float, access::read> clutTex [[texture(0)]],
        device const float* out0 [[buffer(6)]],
        device const float* out1 [[buffer(7)]],
        device const float* out2 [[buffer(8)]],
        device float4* dst [[buffer(9)]],
        constant float* mat [[buffer(10)]],
        constant SlideUniforms& u [[buffer(11)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        uint p = idx * 3u;
        float3 r = evalSlideRomm(ushort3(rgb[p], rgb[p + 1u], rgb[p + 2u]), dLut, in0, in1, in2, clutTex, out0, out1, out2, mat, u);
        dst[idx] = float4(r, 0.0f);
    }

    inline float4 lookupTetra4(device const float4* p, uint n, float r01, float g01, float b01) {
        float nf = float(n - 1);
        float fr0 = clamp(r01, 0.0f, 1.0f) * nf;
        float fg0 = clamp(g01, 0.0f, 1.0f) * nf;
        float fb0 = clamp(b01, 0.0f, 1.0f) * nf;

        uint ir = min(uint(int(fr0)), n - 2);
        uint ig = min(uint(int(fg0)), n - 2);
        uint ib = min(uint(int(fb0)), n - 2);

        float fr = fr0 - float(ir);
        float fg = fg0 - float(ig);
        float fb = fb0 - float(ib);

        uint sR = n * n;
        uint sG = n;
        uint e0 = (ir * n + ig) * n + ib;

        uint e1, e2, e3;
        float w0, w1, w2;
        if (fr >= fg) {
            if (fg >= fb) {
                e1 = e0 + sR; e2 = e1 + sG; e3 = e2 + 1;
                w0 = fr; w1 = fg; w2 = fb;
            } else if (fr >= fb) {
                e1 = e0 + sR; e2 = e1 + 1; e3 = e2 + sG;
                w0 = fr; w1 = fb; w2 = fg;
            } else {
                e1 = e0 + 1; e2 = e1 + sR; e3 = e2 + sG;
                w0 = fb; w1 = fr; w2 = fg;
            }
        } else {
            if (fr >= fb) {
                e1 = e0 + sG; e2 = e1 + sR; e3 = e2 + 1;
                w0 = fg; w1 = fr; w2 = fb;
            } else if (fg >= fb) {
                e1 = e0 + sG; e2 = e1 + 1; e3 = e2 + sR;
                w0 = fg; w1 = fb; w2 = fr;
            } else {
                e1 = e0 + 1; e2 = e1 + sG; e3 = e2 + sR;
                w0 = fb; w1 = fg; w2 = fr;
            }
        }

        float4 p0 = p[e0];
        float4 p1 = p[e1];
        float4 p2 = p[e2];
        float4 p3 = p[e3];
        return p0 + (p1 - p0) * w0 + (p2 - p1) * w1 + (p3 - p2) * w2;
    }

    kernel void applyLut3DKernel(
        device ushort* rgb [[buffer(0)]],
        texture3d<float, access::read> tblTex [[texture(0)]],
        constant uint2& params [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= params.x) return;
        uint p = gid * 3u;
        const float inv65535 = 1.0f / 65535.0f;
        float4 acc = sampleTable3DTetra(tblTex, params.y, float(rgb[p]) * inv65535, float(rgb[p + 1u]) * inv65535, float(rgb[p + 2u]) * inv65535);
        rgb[p]      = ushort(clamp(acc.x * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 1u] = ushort(clamp(acc.y * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 2u] = ushort(clamp(acc.z * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    struct NraUniforms {
        uint w;
        uint h;
    };

    inline void nraAccumTap(int3 v, int3 lo, int3 hi, thread uint3& sum, thread uint3& cnt) {
        bool3 m = (v > lo) & (v < hi);
        sum += select(uint3(0u), uint3(v), m);
        cnt += select(uint3(0u), uint3(1u), m);
    }

    kernel void nraStarKernel(
        device const ushort* src [[buffer(0)]],
        device ushort* dst [[buffer(1)]],
        device const short* sigma [[buffer(2)]],
        constant uint* recip [[buffer(3)]],
        constant NraUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup ushort4 tile[676]; // 26 x 26 (16x16 + radius 5 halo)
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
        int maxX = int(u.w) - 1;
        int maxY = int(u.h) - 1;

        for (uint i = tid; i < 676u; i += 256u) {
            int ty = int(i / 26u);
            int tx = int(i % 26u);
            int gy = clamp(origin.y + ty - 5, 0, maxY);
            int gx = clamp(origin.x + tx - 5, 0, maxX);
            uint p = (uint(gy) * u.w + uint(gx)) * 3u;
            tile[i] = ushort4(src[p], src[p + 1u], src[p + 2u], 0);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        uint cy = lpos.y + 5u;
        uint cx = lpos.x + 5u;
        ushort4 center = tile[cy * 26u + cx];
        uint outP = (pos.y * u.w + pos.x) * 3u;

        int3 c = int3(center.xyz);
        int3 s = int3(
            int(sigma[min(c.x, 4095)]),
            int(sigma[4096 + min(c.y, 4095)]),
            int(sigma[8192 + min(c.z, 4095)])
        );
        if (s.x == 0 && s.y == 0 && s.z == 0) {
            dst[outP]      = center.x;
            dst[outP + 1u] = center.y;
            dst[outP + 2u] = center.z;
            return;
        }

        int3 lo = c - s;
        int3 hi = c + s;
        uint3 sum = uint3(c);
        uint3 cnt = uint3(0u);

        for (int d = 1; d <= 5; ++d) {
            uint rowUp = uint(int(cy) - d) * 26u;
            uint rowMid = cy * 26u;
            uint rowDn = uint(int(cy) + d) * 26u;
            uint colL = uint(int(cx) - d);
            uint colR = uint(int(cx) + d);

            nraAccumTap(int3(tile[rowUp  + colL].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowUp  + cx  ].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowUp  + colR].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowMid + colL].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowMid + colR].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowDn  + colL].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowDn  + cx  ].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowDn  + colR].xyz), lo, hi, sum, cnt);
        }

        dst[outP]      = (s.x == 0) ? center.x : ushort((ulong(sum.x) * 4UL * ulong(recip[cnt.x])) >> 32);
        dst[outP + 1u] = (s.y == 0) ? center.y : ushort((ulong(sum.y) * 4UL * ulong(recip[cnt.y])) >> 32);
        dst[outP + 2u] = (s.z == 0) ? center.z : ushort((ulong(sum.z) * 4UL * ulong(recip[cnt.z])) >> 32);
    }

    struct EbpUniforms {
        uint count;
        uint hasKnee;
        uint shrink;
        float off0; float off1; float off2;
        float s0; float s1; float s2;
        float l2; float h2; float tl; float th; float k1; float k2;
        float p;
        float gamma;
    };

    inline float goStep(float v, float off, float s, constant EbpUniforms& u) {
        float y1 = (v - off) * s * 16.0f;
        float y = y1;
        if (u.hasKnee != 0) {
            if (y1 < u.l2) y = y1 * (u.l2 != 0.0f ? u.tl / u.l2 : 1.0f);
            else if (y1 <= u.h2) y = u.tl + (y1 - u.l2) * u.k1;
            else y = u.th + (y1 - u.h2) * u.k2;
        }
        return clamp(y / 16.0f, 0.0f, 255.0f);
    }

    kernel void ebpGainGammaKernel(
        device float* pr [[buffer(0)]],
        device float* pg [[buffer(1)]],
        device float* pb [[buffer(2)]],
        constant EbpUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        float r = goStep(pr[gid], u.off0, u.s0, u);
        float g = goStep(pg[gid], u.off1, u.s1, u);
        float b = goStep(pb[gid], u.off2, u.s2, u);
        float l = max((r + g + b) / 3.0f, 0.0f);
        float ln = 255.0f * pow(l / 255.0f, u.gamma);
        float slope = pow(max(l, 1.0f) / (255.0f * u.p), u.gamma - 1.0f) * pow(u.p, u.gamma) * u.gamma;
        if (!isfinite(slope)) slope = 1.0f;
        float gk = ((slope - 1.0f) * 0.5f + 1.0f) / u.p;
        float ch0 = (r - l) * gk, ch1 = (g - l) * gk, ch2 = (b - l) * gk;
        if (u.shrink != 0) {
            ch0 -= 0.5f * clamp(ch0, -1.0f, 1.0f);
            ch1 -= 0.5f * clamp(ch1, -1.0f, 1.0f);
            ch2 -= 0.5f * clamp(ch2, -1.0f, 1.0f);
        }
        pr[gid] = clamp(ln + ch0, 0.0f, 255.0f);
        pg[gid] = clamp(ln + ch1, 0.0f, 255.0f);
        pb[gid] = clamp(ln + ch2, 0.0f, 255.0f);
    }

    inline float iceDensity(float v) {
        return log2(v + 1.0f) * (65535.0f / 16.0f);
    }
    inline float iceFromDensity(float d) {
        return clamp(exp2(d * (16.0f / 65535.0f)) - 1.0f, 0.0f, 65535.0f);
    }

    struct IceGateUniforms {
        uint count;
        float c;
        float den;
        float theta;
    };

    kernel void iceDensityGateF32Kernel(
        device const float* rgb [[buffer(0)]],
        device const float* ir [[buffer(1)]],
        device float4* lvPL3 [[buffer(2)]],
        constant IceGateUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        uint p = 3u * gid;
        float dr = iceDensity(rgb[p]);
        float dg = iceDensity(rgb[p + 1u]);
        float db = iceDensity(rgb[p + 2u]);
        float di = iceDensity(ir[gid]);
        float g = (di - u.c * dr) / u.den - u.theta;
        lvPL3[gid] = float4(g, dr, dg, db);
    }

    kernel void iceDensityGateU16Kernel(
        device const ushort* rgb [[buffer(0)]],
        device const ushort* ir [[buffer(1)]],
        device float4* lvPL3 [[buffer(2)]],
        constant IceGateUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        uint p = 3u * gid;
        float r = clamp(float(rgb[p])      - 300.0f, 0.0f, 65535.0f);
        float g0 = clamp(float(rgb[p + 1u]) - 300.0f, 0.0f, 65535.0f);
        float b = clamp(float(rgb[p + 2u]) - 300.0f, 0.0f, 65535.0f);
        float dr = iceDensity(r);
        float dg = iceDensity(g0);
        float db = iceDensity(b);
        float di = iceDensity(float(ir[gid]));
        float g = (di - u.c * dr) / u.den - u.theta;
        lvPL3[gid] = float4(g, dr, dg, db);
    }

    struct IceConfUniforms {
        uint w;
        uint h;
        uint min3;
        uint colExtraLen;
        float rampBias;
        float rampS;
    };

    kernel void iceConfidenceAndWeightKernel(
        device const float4* lvPL3 [[buffer(0)]],
        device const float* colExtra [[buffer(1)]],
        device float* wOut [[buffer(2)]],
        device float4* wPackOut [[buffer(3)]],
        constant IceConfUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        float4 cur;
        float m;
        if (u.min3 != 0u) {
            threadgroup float tileG[324]; // 18 x 18
            uint tid = lpos.y * 16u + lpos.x;
            int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
            int maxY = int(u.h) - 1;
            int maxX = int(u.w) - 1;
            for (uint i = tid; i < 324u; i += 256u) {
                int ty = int(i / 18u);
                int tx = int(i % 18u);
                int gy = clamp(origin.y + ty - 1, 0, maxY);
                int gx = clamp(origin.x + tx - 1, 0, maxX);
                tileG[i] = lvPL3[uint(gy) * u.w + uint(gx)].x;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            if (pos.x >= u.w || pos.y >= u.h) return;
            uint cy = lpos.y + 1u;
            uint cx = lpos.x + 1u;
            uint r0 = (cy - 1u) * 18u + cx;
            uint r1 = cy * 18u + cx;
            uint r2 = (cy + 1u) * 18u + cx;
            float m0 = min(tileG[r0 - 1u], min(tileG[r0], tileG[r0 + 1u]));
            float m1 = min(tileG[r1 - 1u], min(tileG[r1], tileG[r1 + 1u]));
            float m2 = min(tileG[r2 - 1u], min(tileG[r2], tileG[r2 + 1u]));
            m = min(m0, min(m1, m2));
            cur = lvPL3[pos.y * u.w + pos.x];
        } else {
            if (pos.x >= u.w || pos.y >= u.h) return;
            cur = lvPL3[pos.y * u.w + pos.x];
            m = cur.x;
        }
        uint idx = pos.y * u.w + pos.x;
        float extra = (pos.x < u.colExtraLen) ? colExtra[pos.x] : 0.0f;
        float wv = clamp(1.0f + (u.rampBias - (m + extra)) * u.rampS, 0.02f, 1.0f);
        wOut[idx] = wv;
        wPackOut[idx] = wv * cur;
    }

    struct IceMaskUniforms {
        uint w;
        uint h;
        float phi;
    };

    kernel void iceDecideMaskKernel(
        device const float4* lvPL3 [[buffer(0)]],
        device const float* wIn [[buffer(1)]],
        device uchar* maskOut [[buffer(2)]],
        constant IceMaskUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup uchar tileDark[576]; // 24 x 24 (16x16 + radius 4 halo)
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
        int maxY = int(u.h) - 1;
        int maxX = int(u.w) - 1;
        for (uint i = tid; i < 576u; i += 256u) {
            int ty = int(i / 24u);
            int tx = int(i % 24u);
            int gy = clamp(origin.y + ty - 4, 0, maxY);
            int gx = clamp(origin.x + tx - 4, 0, maxX);
            tileDark[i] = (lvPL3[uint(gy) * u.w + uint(gx)].x < u.phi) ? 1 : 0;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        if (!(wIn[idx] < 1.0f)) {
            maskOut[idx] = 0;
            return;
        }
        // Mirror ICE.borderMargin(size:) = max(8, size * 3 / 100) so interior scratches >= 9 px heal on GPU.
        uint marginX = max(8u, (u.w * 3u) / 100u);
        uint marginY = max(8u, (u.h * 3u) / 100u);
        bool inRowMargin = (u.h <= marginY) || (pos.y < marginY) || (pos.y >= u.h - marginY);
        bool inColMargin = (u.w <= marginX) || (pos.x < marginX) || (pos.x >= u.w - marginX);
        if (!inRowMargin && !inColMargin) {
            maskOut[idx] = 1;
            return;
        }
        uint cy = lpos.y + 4u;
        uint cx = lpos.x + 4u;
        bool rowA = inRowMargin, rowB = inRowMargin, colC = inColMargin, colD = inColMargin;
        uint offA = (cy - 4u) * 24u;
        uint offB = (cy + 4u) * 24u;
        uint colOffC = cx - 4u;
        uint colOffD = cx + 4u;
        for (int d = -4; d <= 4; ++d) {
            if (!tileDark[offA + uint(int(cx) + d)]) rowA = false;
            if (!tileDark[offB + uint(int(cx) + d)]) rowB = false;
            if (!tileDark[uint(int(cy) + d) * 24u + colOffC]) colC = false;
            if (!tileDark[uint(int(cy) + d) * 24u + colOffD]) colD = false;
        }
        maskOut[idx] = (rowA || rowB || colC || colD) ? 0 : 1;
    }

    struct IceDimUniforms {
        uint w;
        uint h;
    };

    kernel void iceLevel0Kernel(
        device const float* wIn [[buffer(0)]],
        device const float4* wPackIn [[buffer(1)]],
        device float4* lvPL0Out [[buffer(2)]],
        constant IceDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup float tW[576];   // 24 x 24
        threadgroup float4 t4[576];
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
        int maxX = int(u.w) - 1;

        for (uint i = tid; i < 576u; i += 256u) {
            int ty = int(i / 24u);
            int tx = int(i % 24u);
            int gy = origin.y + ty - 4;
            int gx = clamp(origin.x + tx - 4, 0, maxX);
            if (gy < 0 || gy >= int(u.h)) {
                tW[i] = 0.0f;
                t4[i] = float4(0.0f);
            } else {
                uint idx = uint(gy) * u.w + uint(gx);
                tW[i] = wIn[idx];
                t4[i] = wPackIn[idx];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        int cy = int(lpos.y) + 4;
        int cx = int(lpos.x) + 4;
        const int halfSpan[9] = { 2, 3, 4, 4, 4, 4, 4, 3, 2 };
        float accW = 0.0f;
        float4 acc4 = float4(0.0f);
        for (int s = 0; s < 9; ++s) {
            int hs = halfSpan[s];
            uint rowBase = uint(cy + s - 4) * 24u;
            for (int dx = -hs; dx <= hs; ++dx) {
                uint k = rowBase + uint(cx + dx);
                accW += tW[k];
                acc4 += t4[k];
            }
        }
        const float scale = 1.0f / 69.0f;
        float cw = accW * scale;
        float inv = (cw > 0.0f) ? (1.0f / max(cw, 1e-30f)) : 0.0f;
        lvPL0Out[pos.y * u.w + pos.x] = (acc4 * scale) * inv;
    }

    kernel void iceLevel1Kernel(
        device const float* wIn [[buffer(0)]],
        device const float4* wPackIn [[buffer(1)]],
        device float* c1Out [[buffer(2)]],
        device float4* lvPL1Out [[buffer(3)]],
        constant IceDimUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup float tW[400];   // 20 x 20
        threadgroup float4 t4[400];
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
        int maxX = int(u.w) - 1;

        for (uint i = tid; i < 400u; i += 256u) {
            int ty = int(i / 20u);
            int tx = int(i % 20u);
            int gy = origin.y + ty - 2;
            int gx = clamp(origin.x + tx - 2, 0, maxX);
            if (gy < 0 || gy >= int(u.h)) {
                tW[i] = 0.0f;
                t4[i] = float4(0.0f);
            } else {
                uint idx = uint(gy) * u.w + uint(gx);
                tW[i] = wIn[idx];
                t4[i] = wPackIn[idx];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        int cy = int(lpos.y) + 2;
        int cx = int(lpos.x) + 2;
        const int halfSpan[5] = { 1, 2, 2, 2, 1 };
        float accW = 0.0f;
        float4 acc4 = float4(0.0f);
        for (int s = 0; s < 5; ++s) {
            int hs = halfSpan[s];
            uint rowBase = uint(cy + s - 2) * 20u;
            for (int dx = -hs; dx <= hs; ++dx) {
                uint k = rowBase + uint(cx + dx);
                accW += tW[k];
                acc4 += t4[k];
            }
        }
        const float scale = 1.0f / 21.0f;
        float cw = accW * scale;
        float inv = (cw > 0.0f) ? (1.0f / max(cw, 1e-30f)) : 0.0f;
        uint outIdx = pos.y * u.w + pos.x;
        c1Out[outIdx] = cw;
        lvPL1Out[outIdx] = (acc4 * scale) * inv;
    }

    kernel void iceLevel2TentKernel(
        device const float* wIn [[buffer(0)]],
        device const float4* wPackIn [[buffer(1)]],
        device float* c2Out [[buffer(2)]],
        device float4* lvPL2Out [[buffer(3)]],
        constant IceDimUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup float tW[324];   // 18 x 18
        threadgroup float4 t4[324];
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));

        for (uint i = tid; i < 324u; i += 256u) {
            int ty = int(i / 18u);
            int tx = int(i % 18u);
            int gy = origin.y + ty - 1;
            int gx = origin.x + tx - 1;
            if (gy < 0 || gy >= int(u.h) || gx < 0 || gx >= int(u.w)) {
                tW[i] = 0.0f;
                t4[i] = float4(0.0f);
            } else {
                uint idx = uint(gy) * u.w + uint(gx);
                tW[i] = wIn[idx];
                t4[i] = wPackIn[idx];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        uint cy = lpos.y + 1u;
        uint cx = lpos.x + 1u;
        uint r0 = (cy - 1u) * 18u + cx;
        uint r1 = cy * 18u + cx;
        uint r2 = (cy + 1u) * 18u + cx;

        float accW = (tW[r0 - 1u] + 2.0f * tW[r0] + tW[r0 + 1u])
                   + 2.0f * (tW[r1 - 1u] + 2.0f * tW[r1] + tW[r1 + 1u])
                   + (tW[r2 - 1u] + 2.0f * tW[r2] + tW[r2 + 1u]);
        float4 acc4 = (t4[r0 - 1u] + 2.0f * t4[r0] + t4[r0 + 1u])
                    + 2.0f * (t4[r1 - 1u] + 2.0f * t4[r1] + t4[r1 + 1u])
                    + (t4[r2 - 1u] + 2.0f * t4[r2] + t4[r2 + 1u]);

        const float scale = 1.0f / 16.0f;
        float cw = accW * scale;
        float inv = (cw > 0.0f) ? (1.0f / max(cw, 1e-30f)) : 0.0f;
        uint outIdx = pos.y * u.w + pos.x;
        c2Out[outIdx] = cw;
        lvPL2Out[outIdx] = (acc4 * scale) * inv;
    }

    struct IceRebuildUniforms {
        uint w;
        uint h;
        uint crossBeta;
        uint writeDone;
        float irRef;
        float etaLo;
        float etaHi;
    };

    inline float mix13Uniform(ulong idx, uint ch) {
        ulong x = (idx << 2) | ulong(ch);
        x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9UL;
        x = (x ^ (x >> 27)) * 0x94D049BB133111EBUL;
        return float((x ^ (x >> 31)) & 0xFFFFFFUL) / float(1u << 24);
    }

    inline void accumBandCross(
        device const float4* lvPL0,
        device const float4* lvPL1,
        device const float4* lvPL2,
        device const float4* lvPL3,
        uint nIdx,
        thread float3& loV,
        thread float3& hiV)
    {
        float p0 = lvPL0[nIdx].x;
        float p1 = lvPL1[nIdx].x;
        float p2 = lvPL2[nIdx].x;
        float p3 = lvPL3[nIdx].x;
        float3 b = float3(p1 - p0, p2 - p1, p3 - p2);
        loV = min(loV, b);
        hiV = max(hiV, b);
    }

    inline bool iceIsWideDefect(uint2 pos, uint w, uint h, device const uchar* mask) {
        uint rowOff = pos.y * w;
        uint runH = 1u;
        for (uint d = 1u; d <= 7u; ++d) {
            if (d > pos.x || mask[rowOff + (pos.x - d)] == 0) break;
            runH += 1u;
        }
        for (uint d = 1u; d <= 7u; ++d) {
            uint nx = pos.x + d;
            if (nx >= w || mask[rowOff + nx] == 0) break;
            runH += 1u;
        }
        if (runH > 7u) return true;

        uint runV = 1u;
        for (uint d = 1u; d <= 7u; ++d) {
            if (d > pos.y || mask[(pos.y - d) * w + pos.x] == 0) break;
            runV += 1u;
        }
        for (uint d = 1u; d <= 7u; ++d) {
            uint ny = pos.y + d;
            if (ny >= h || mask[ny * w + pos.x] == 0) break;
            runV += 1u;
        }
        return runV > 7u;
    }

    inline bool iceWideFillDensity(
        uint2 pos,
        uint w,
        uint h,
        device const uchar* mask,
        device const float* c3,
        device const float4* lvPL3,
        thread float3& outBase)
    {
        float wSum = 0.0f;
        float3 vSum = float3(0.0f);
        uint rowOff = pos.y * w;
        const uint maxD = 64u;

        // Left
        for (uint d = 1u; d <= maxD; ++d) {
            if (d > pos.x) break;
            uint ni = rowOff + (pos.x - d);
            if (mask[ni] == 0 && c3[ni] >= 1.0f) {
                float wt = 1.0f / float(d);
                wSum += wt;
                vSum += wt * lvPL3[ni].yzw;
                break;
            }
        }
        // Right
        for (uint d = 1u; d <= maxD; ++d) {
            uint nx = pos.x + d;
            if (nx >= w) break;
            uint ni = rowOff + nx;
            if (mask[ni] == 0 && c3[ni] >= 1.0f) {
                float wt = 1.0f / float(d);
                wSum += wt;
                vSum += wt * lvPL3[ni].yzw;
                break;
            }
        }
        // Up
        for (uint d = 1u; d <= maxD; ++d) {
            if (d > pos.y) break;
            uint ni = (pos.y - d) * w + pos.x;
            if (mask[ni] == 0 && c3[ni] >= 1.0f) {
                float wt = 1.0f / float(d);
                wSum += wt;
                vSum += wt * lvPL3[ni].yzw;
                break;
            }
        }
        // Down
        for (uint d = 1u; d <= maxD; ++d) {
            uint ny = pos.y + d;
            if (ny >= h) break;
            uint ni = ny * w + pos.x;
            if (mask[ni] == 0 && c3[ni] >= 1.0f) {
                float wt = 1.0f / float(d);
                wSum += wt;
                vSum += wt * lvPL3[ni].yzw;
                break;
            }
        }
        if (wSum > 0.0f) {
            outBase = vSum / wSum;
            return true;
        }
        return false;
    }

    inline float iceApplyDither(float a, ulong idx, uint ch, float etaLo, float etaHi, float alpha) {
        float dith = 0.0f;
        if (a > etaLo && a < etaHi) {
            float span = etaHi - etaLo;
            float env = 4.0f / (span * span) * (a - etaLo) * (etaHi - a);
            float d = env * (mix13Uniform(idx, ch) - 0.5f) * alpha * a;
            if (a + d > etaLo && a + d < etaHi) dith = d;
        }
        return a + dith;
    }

    inline bool iceRebuildCompute(
        uint idx,
        uint2 pos,
        device const uchar* mask,
        device const float* c1,
        device const float* c2,
        device const float* c3,
        device const float4* lvPL0,
        device const float4* lvPL1,
        device const float4* lvPL2,
        device const float4* lvPL3,
        constant IceRebuildUniforms& u,
        thread float3& outDensity)
    {
        const float ALPHA[3] = { 0.015f, 0.015f, 0.025f };
        float4 pl0 = lvPL0[idx];
        float4 pl3 = lvPL3[idx];

        float rebuilt[3];
        if (iceIsWideDefect(pos, u.w, u.h, mask)) {
            float3 baseD;
            if (!iceWideFillDensity(pos, u.w, u.h, mask, c3, lvPL3, baseD)) {
                baseD = pl0.yzw + 1.1f * (u.irRef - pl0.x);
            }
            float baseArr[3] = { baseD.x, baseD.y, baseD.z };
            for (uint ch = 0u; ch < 3u; ++ch) {
                rebuilt[ch] = iceApplyDither(baseArr[ch], ulong(idx), ch, u.etaLo, u.etaHi, ALPHA[ch]);
            }
        } else {
            float4 pl1 = lvPL1[idx];
            float4 pl2 = lvPL2[idx];

            float3 bC = float3(pl1.x - pl0.x, pl2.x - pl1.x, pl3.x - pl2.x);
            float3 loV = bC;
            float3 hiV = bC;
            if (u.crossBeta != 0u) {
                if (pos.x > 0u)        accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx - 1u, loV, hiV);
                if (pos.x + 1u < u.w)  accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx + 1u, loV, hiV);
                if (pos.y > 0u)        accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx - u.w, loV, hiV);
                if (pos.y + 1u < u.h)  accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx + u.w, loV, hiV);
            }

            const float A_hi[3][3] = { {1.210f, 1.170f, 1.040f}, {1.230f, 1.140f, 0.930f}, {1.130f, 1.080f, 0.970f} };
            const float A_lo[3][3] = { {1.090f, 1.080f, 0.960f}, {1.130f, 1.050f, 0.840f}, {1.040f, 1.020f, 0.890f} };

            float c3v = c3[idx];
            float conf[3] = { min(2.0f * c1[idx], 1.0f), c2[idx], c3v * c3v };
            float losv[3] = { loV.x, loV.y, loV.z };
            float hisv[3] = { hiV.x, hiV.y, hiV.z };
            float L0[3] = { pl0.y, pl0.z, pl0.w };
            float L1[3] = { pl1.y, pl1.z, pl1.w };
            float L2[3] = { pl2.y, pl2.z, pl2.w };
            float L3[3] = { pl3.y, pl3.z, pl3.w };

            for (uint ch = 0u; ch < 3u; ++ch) {
                float a = L0[ch] + 1.1f * (u.irRef - pl0.x);
                float diffs[3] = {
                    (L1[ch] - L0[ch]) * 1.25f,
                    (L2[ch] - L1[ch]) * 1.25f,
                    (L3[ch] - L2[ch]) * 1.25f
                };
                for (uint l = 0u; l < 3u; ++l) {
                    float hv = hisv[l];
                    float lv = losv[l];
                    float alo = (hv < 0.0f) ? A_hi[ch][l] : A_lo[ch][l];
                    float ahi = (hv < 0.0f) ? A_lo[ch][l] : A_hi[ch][l];
                    float loT = alo * lv;
                    float hiT = ahi * hv;
                    float dd = diffs[l];
                    float r = (dd < loT) ? (dd - loT) : ((dd > hiT) ? (dd - hiT) : 0.0f);
                    a += r * conf[l];
                }
                rebuilt[ch] = iceApplyDither(a, ulong(idx), ch, u.etaLo, u.etaHi, ALPHA[ch]);
            }
        }
        if (rebuilt[0] > 0.0f && rebuilt[1] > 0.0f && rebuilt[2] > 0.0f) {
            outDensity = float3(max(rebuilt[0], pl3.y), max(rebuilt[1], pl3.z), max(rebuilt[2], pl3.w));
            return true;
        }
        return false;
    }

    kernel void iceRebuildF32Kernel(
        device float* outRgb [[buffer(0)]],
        device uchar* outDone [[buffer(1)]],
        device const uchar* mask [[buffer(2)]],
        device const float* c1 [[buffer(3)]],
        device const float* c2 [[buffer(4)]],
        device const float* c3 [[buffer(5)]],
        device const float4* lvPL0 [[buffer(6)]],
        device const float4* lvPL1 [[buffer(7)]],
        device const float4* lvPL2 [[buffer(8)]],
        device const float4* lvPL3 [[buffer(9)]],
        constant IceRebuildUniforms& u [[buffer(10)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        if (mask[idx] == 0) {
            if (u.writeDone != 0u) outDone[idx] = 0;
            return;
        }
        float3 dFinal;
        if (iceRebuildCompute(idx, pos, mask, c1, c2, c3, lvPL0, lvPL1, lvPL2, lvPL3, u, dFinal)) {
            uint p = 3u * idx;
            outRgb[p]      = max(iceFromDensity(dFinal.x), outRgb[p]);
            outRgb[p + 1u] = max(iceFromDensity(dFinal.y), outRgb[p + 1u]);
            outRgb[p + 2u] = max(iceFromDensity(dFinal.z), outRgb[p + 2u]);
            if (u.writeDone != 0u) outDone[idx] = 1;
        } else {
            if (u.writeDone != 0u) outDone[idx] = 0;
        }
    }

    kernel void iceRebuildU16Kernel(
        device ushort* outRgb [[buffer(0)]],
        device uchar* outDone [[buffer(1)]],
        device const uchar* mask [[buffer(2)]],
        device const float* c1 [[buffer(3)]],
        device const float* c2 [[buffer(4)]],
        device const float* c3 [[buffer(5)]],
        device const float4* lvPL0 [[buffer(6)]],
        device const float4* lvPL1 [[buffer(7)]],
        device const float4* lvPL2 [[buffer(8)]],
        device const float4* lvPL3 [[buffer(9)]],
        constant IceRebuildUniforms& u [[buffer(10)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        uint p = 3u * idx;
        if (mask[idx] != 0) {
            float3 dFinal;
            if (iceRebuildCompute(idx, pos, mask, c1, c2, c3, lvPL0, lvPL1, lvPL2, lvPL3, u, dFinal)) {
                float orig0 = clamp(float(outRgb[p])      - 300.0f, 0.0f, 65535.0f);
                float orig1 = clamp(float(outRgb[p + 1u]) - 300.0f, 0.0f, 65535.0f);
                float orig2 = clamp(float(outRgb[p + 2u]) - 300.0f, 0.0f, 65535.0f);
                float v0 = max(iceFromDensity(dFinal.x), orig0);
                float v1 = max(iceFromDensity(dFinal.y), orig1);
                float v2 = max(iceFromDensity(dFinal.z), orig2);
                outRgb[p]      = ushort(clamp(v0 + 300.0f + 0.5f, 0.0f, 65535.0f));
                outRgb[p + 1u] = ushort(clamp(v1 + 300.0f + 0.5f, 0.0f, 65535.0f));
                outRgb[p + 2u] = ushort(clamp(v2 + 300.0f + 0.5f, 0.0f, 65535.0f));
                if (u.writeDone != 0u) outDone[idx] = 1;
                return;
            }
        }
        if (outRgb[p]      < 300) outRgb[p]      = 300;
        if (outRgb[p + 1u] < 300) outRgb[p + 1u] = 300;
        if (outRgb[p + 2u] < 300) outRgb[p + 2u] = 300;
        if (u.writeDone != 0u) outDone[idx] = 0;
    }

    // MARK: - CLAHE (L*-only 8x8 tile local contrast enhancement on sRGB U16)

    struct ClaheUniforms {
        uint w;
        uint h;
        float strength;
        float clipLimit;
    };

    inline float claheSrgbToLin(float s) {
        float v = clamp(s, 0.0f, 1.0f);
        return (v <= 0.04045f) ? (v * (1.0f / 12.92f)) : pow((v + 0.055f) * (1.0f / 1.055f), 2.4f);
    }

    inline float claheLinToSrgb(float lin) {
        float v = clamp(lin, 0.0f, 1.0f);
        return (v <= 0.0031308f) ? (12.92f * v) : (1.055f * pow(v, 1.0f / 2.4f) - 0.055f);
    }

    inline float claheLabF(float t) {
        return (t > 0.00885645168f) ? pow(t, 1.0f / 3.0f) : (7.787037037f * t + (16.0f / 116.0f));
    }

    inline float claheLabFInv(float t) {
        const float thresh = 6.0f / 29.0f;
        const float k = 3.0f * (6.0f / 29.0f) * (6.0f / 29.0f);
        return (t > thresh) ? (t * t * t) : (k * (t - (4.0f / 29.0f)));
    }

    inline float claheLabLFromY(float y) {
        return 116.0f * claheLabF(max(y, 0.0f)) - 16.0f;
    }

    inline float3 claheLinearSrgbToLab(float3 rgb) {
        float x = (rgb.x * 0.4124564f + rgb.y * 0.3575761f + rgb.z * 0.1804375f) * (1.0f / 0.95047f);
        float y =  rgb.x * 0.2126729f + rgb.y * 0.7151522f + rgb.z * 0.0721750f;
        float z = (rgb.x * 0.0193339f + rgb.y * 0.1191920f + rgb.z * 0.9503041f) * (1.0f / 1.08883f);
        float fx = claheLabF(max(x, 0.0f));
        float fy = claheLabF(max(y, 0.0f));
        float fz = claheLabF(max(z, 0.0f));
        return float3(116.0f * fy - 16.0f, 500.0f * (fx - fy), 200.0f * (fy - fz));
    }

    inline float3 claheLabToLinearSrgb(float3 lab) {
        float fy = (lab.x + 16.0f) * (1.0f / 116.0f);
        float fx = fy + lab.y * (1.0f / 500.0f);
        float fz = fy - lab.z * (1.0f / 200.0f);
        float x = 0.95047f * claheLabFInv(fx);
        float y = claheLabFInv(fy);
        float z = 1.08883f * claheLabFInv(fz);
        float r =  3.2404542f * x - 1.5371385f * y - 0.4985314f * z;
        float g = -0.9692660f * x + 1.8760108f * y + 0.0415560f * z;
        float b =  0.0556434f * x - 0.2040259f * y + 1.0572252f * z;
        return clamp(float3(r, g, b), 0.0f, 1.0f);
    }

    kernel void claheHistKernel(
        device const ushort* rgb [[buffer(0)]],
        device uint* histograms [[buffer(1)]],
        constant ClaheUniforms& u [[buffer(2)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        uint2 tid [[thread_position_in_threadgroup]])
    {
        threadgroup atomic_uint localHist[256];
        uint lid = tid.y * 16u + tid.x;
        atomic_store_explicit(&localHist[lid], 0u, memory_order_relaxed);
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint tsx = (u.w + 7u) / 8u;
        uint tsy = (u.h + 7u) / 8u;
        uint xStart = tgPos.x * tsx;
        uint yStart = tgPos.y * tsy;
        uint xEnd = min(xStart + tsx, u.w);
        uint yEnd = min(yStart + tsy, u.h);
        const float inv65535 = 1.0f / 65535.0f;

        for (uint y = yStart + tid.y; y < yEnd; y += 16u) {
            uint rowBase = y * u.w;
            for (uint x = xStart + tid.x; x < xEnd; x += 16u) {
                uint p = (rowBase + x) * 3u;
                float r = claheSrgbToLin(float(rgb[p])      * inv65535);
                float g = claheSrgbToLin(float(rgb[p + 1u]) * inv65535);
                float b = claheSrgbToLin(float(rgb[p + 2u]) * inv65535);
                float yLum = r * 0.2126729f + g * 0.7151522f + b * 0.0721750f;
                float l = claheLabLFromY(yLum);
                uint bin = uint(clamp(l * (255.0f / 100.0f), 0.0f, 255.0f));
                atomic_fetch_add_explicit(&localHist[bin], 1u, memory_order_relaxed);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint tileIdx = tgPos.y * 8u + tgPos.x;
        histograms[tileIdx * 256u + lid] = atomic_load_explicit(&localHist[lid], memory_order_relaxed);
    }

    kernel void claheCdfKernel(
        device const uint* histograms [[buffer(0)]],
        device float* cdfs [[buffer(1)]],
        constant ClaheUniforms& u [[buffer(2)]],
        uint tileIdx [[thread_position_in_grid]])
    {
        if (tileIdx >= 64u) return;
        uint offset = tileIdx * 256u;
        uint total = 0u;
        for (uint i = 0u; i < 256u; ++i) {
            total += histograms[offset + i];
        }
        if (total == 0u) {
            for (uint i = 0u; i < 256u; ++i) {
                cdfs[offset + i] = float(i + 1u) * (1.0f / 256.0f);
            }
            return;
        }
        uint limit = max(1u, uint(u.clipLimit * float(total) * (1.0f / 256.0f)));
        uint excess = 0u;
        for (uint i = 0u; i < 256u; ++i) {
            uint count = histograms[offset + i];
            if (count > limit) {
                excess += (count - limit);
            }
        }
        uint inc = excess / 256u;
        uint rem = excess % 256u;
        uint run = 0u;
        float invTotal = 1.0f / float(total);
        for (uint i = 0u; i < 256u; ++i) {
            uint count = min(histograms[offset + i], limit) + inc + (i < rem ? 1u : 0u);
            run += count;
            cdfs[offset + i] = float(run) * invTotal;
        }
    }

    inline float claheSampleTileCdf(device const float* cdfs, uint tx, uint ty, uint bin, float bFrac) {
        uint base = (ty * 8u + tx) * 256u;
        float cPrev = (bin == 0u) ? 0.0f : cdfs[base + bin - 1u];
        float cCurr = cdfs[base + bin];
        return cPrev + (cCurr - cPrev) * bFrac;
    }

    kernel void claheApplyKernel(
        device ushort* rgb [[buffer(0)]],
        device const float* cdfs [[buffer(1)]],
        constant ClaheUniforms& u [[buffer(2)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint p = (pos.y * u.w + pos.x) * 3u;
        const float inv65535 = 1.0f / 65535.0f;
        float3 lin = float3(
            claheSrgbToLin(float(rgb[p])      * inv65535),
            claheSrgbToLin(float(rgb[p + 1u]) * inv65535),
            claheSrgbToLin(float(rgb[p + 2u]) * inv65535)
        );
        float3 lab = claheLinearSrgbToLab(lin);
        float binF = clamp(lab.x * (256.0f / 100.0f), 0.0f, 256.0f);
        uint bin = min(uint(binF), 255u);
        float bFrac = binF - float(bin);

        float txPos = (float(pos.x) / float(u.w)) * 8.0f - 0.5f;
        float tyPos = (float(pos.y) / float(u.h)) * 8.0f - 0.5f;
        float txFl = floor(txPos);
        float tyFl = floor(tyPos);
        float rx = txPos - txFl;
        float ry = tyPos - tyFl;
        float fx = rx * rx * (3.0f - 2.0f * rx);
        float fy = ry * ry * (3.0f - 2.0f * ry);

        uint x0 = uint(max(int(txFl), 0));
        uint x1 = uint(min(int(txFl) + 1, 7));
        uint y0 = uint(max(int(tyFl), 0));
        uint y1 = uint(min(int(tyFl) + 1, 7));

        float v00 = claheSampleTileCdf(cdfs, x0, y0, bin, bFrac);
        float v10 = claheSampleTileCdf(cdfs, x1, y0, bin, bFrac);
        float v01 = claheSampleTileCdf(cdfs, x0, y1, bin, bFrac);
        float v11 = claheSampleTileCdf(cdfs, x1, y1, bin, bFrac);
        float cdfL = mix(mix(v00, v10, fx), mix(v01, v11, fx), fy);
        float lNew = clamp(mix(lab.x, cdfL * 100.0f, u.strength), 0.0f, 100.0f);

        float3 linOut = claheLabToLinearSrgb(float3(lNew, lab.y, lab.z));
        rgb[p]      = ushort(clamp(claheLinToSrgb(linOut.x) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 1u] = ushort(clamp(claheLinToSrgb(linOut.y) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 2u] = ushort(clamp(claheLinToSrgb(linOut.z) * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    // MARK: - Balanced Film Sharpness (RL Deconv + Dye-Cloud Chroma) & Fast Local Laplacian

    struct FilmDimUniforms {
        uint w;
        uint h;
        uint radius;
        uint pad0;
    };

    struct FilmRlUniforms {
        uint w;
        uint h;
        float damping;
        float thr2;
        float maxOver;
        float chromaAmt;
        float maxOverC;
        float pad0;
    };

    struct FilmPyrDimUniforms {
        uint sw;
        uint sh;
        uint dw;
        uint dh;
    };

    struct FilmLapUniforms {
        uint w;
        uint h;
        uint k;
        uint numLevels;
        float strength;
        float invTwoSigmaR2;
        float fineWeight;
        float gk;
    };

    inline float filmSmoothstep(float e0, float e1, float x) {
        float denom = e1 - e0;
        if (fabs(denom) <= 1e-12f) return x >= e1 ? 1.0f : 0.0f;
        float t = clamp((x - e0) / denom, 0.0f, 1.0f);
        return t * t * (3.0f - 2.0f * t);
    }

    inline float3 filmLinearSrgbToOklab(float3 rgb) {
        float l = 0.4122214708f * rgb.x + 0.5363325363f * rgb.y + 0.0514459929f * rgb.z;
        float m = 0.2119034982f * rgb.x + 0.6806995451f * rgb.y + 0.1073969566f * rgb.z;
        float s = 0.0883024619f * rgb.x + 0.2817188376f * rgb.y + 0.6299787005f * rgb.z;
        float l_ = (l > 0.0f) ? pow(l, 1.0f / 3.0f) : 0.0f;
        float m_ = (m > 0.0f) ? pow(m, 1.0f / 3.0f) : 0.0f;
        float s_ = (s > 0.0f) ? pow(s, 1.0f / 3.0f) : 0.0f;
        return float3(
            0.2104542553f * l_ + 0.7936177850f * m_ - 0.0040720468f * s_,
            1.9779984951f * l_ - 2.4285922050f * m_ + 0.4505937099f * s_,
            0.0259040371f * l_ + 0.7827717662f * m_ - 0.8086757660f * s_
        );
    }

    inline float4 filmEvalOklabLinear(float Lc, float a, float b) {
        float l_ = Lc + 0.3963377774f * a + 0.2158037573f * b;
        float m_ = Lc - 0.1055613458f * a - 0.0638541728f * b;
        float s_ = Lc - 0.0894841775f * a - 1.2914855480f * b;
        float l = l_ * l_ * l_;
        float m = m_ * m_ * m_;
        float s = s_ * s_ * s_;
        float r  = +4.0767416621f * l - 3.3077115913f * m + 0.2309699292f * s;
        float g  = -1.2684380046f * l + 2.6097574011f * m - 0.3413193965f * s;
        float bl = -0.0041960863f * l - 0.7034186147f * m + 1.7076147010f * s;
        return float4(r, g, bl, min(l_, min(m_, s_)));
    }

    inline float3 filmOklabToLinearSrgbGamutSafe(float L, float a, float b) {
        float Lc = clamp(L, 0.0f, 1.0f);
        if (Lc <= 0.0f) return float3(0.0f);
        if (Lc >= 1.0f) return float3(1.0f);

        float4 full = filmEvalOklabLinear(Lc, a, b);
        if (full.w >= 0.0f &&
            full.x >= 0.0f && full.x <= 1.0f &&
            full.y >= 0.0f && full.y <= 1.0f &&
            full.z >= 0.0f && full.z <= 1.0f) {
            return full.xyz;
        }

        float dl = +0.3963377774f * a + 0.2158037573f * b;
        float dm = -0.1055613458f * a - 0.0638541728f * b;
        float ds = -0.0894841775f * a - 1.2914855480f * b;
        float hi = 1.0f;
        if (dl < 0.0f) hi = min(hi, -Lc / dl);
        if (dm < 0.0f) hi = min(hi, -Lc / dm);
        if (ds < 0.0f) hi = min(hi, -Lc / ds);
        hi = clamp(hi, 0.0f, 1.0f);

        float lo = 0.0f;
        float gray = Lc * Lc * Lc;
        float3 best = float3(gray, gray, gray);
        for (int iter = 0; iter < 10; ++iter) {
            float mid = 0.5f * (lo + hi);
            float4 c = filmEvalOklabLinear(Lc, a * mid, b * mid);
            if (c.w >= 0.0f &&
                c.x >= 0.0f && c.x <= 1.0f &&
                c.y >= 0.0f && c.y <= 1.0f &&
                c.z >= 0.0f && c.z <= 1.0f) {
                lo = mid;
                best = c.xyz;
            } else {
                hi = mid;
            }
        }
        return clamp(best, 0.0f, 1.0f);
    }

    kernel void filmSeparableBlurHKernel(
        device const float* src [[buffer(0)]],
        device float* dst [[buffer(1)]],
        device const float* weights [[buffer(2)]],
        constant FilmDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        int r = int(u.radius);
        int maxX = int(u.w) - 1;
        uint rowBase = pos.y * u.w;
        float acc = 0.0f;
        for (int d = -r; d <= r; ++d) {
            int sx = clamp(int(pos.x) + d, 0, maxX);
            acc += src[rowBase + uint(sx)] * weights[d + r];
        }
        dst[rowBase + pos.x] = acc;
    }

    kernel void filmSeparableBlurVKernel(
        device const float* src [[buffer(0)]],
        device float* dst [[buffer(1)]],
        device const float* weights [[buffer(2)]],
        constant FilmDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        int r = int(u.radius);
        int maxY = int(u.h) - 1;
        float acc = 0.0f;
        for (int d = -r; d <= r; ++d) {
            int sy = clamp(int(pos.y) + d, 0, maxY);
            acc += src[uint(sy) * u.w + pos.x] * weights[d + r];
        }
        dst[pos.y * u.w + pos.x] = acc;
    }

    kernel void filmRlExtractKernel(
        device const ushort* rgb [[buffer(0)]],
        device float4* linRgbY [[buffer(1)]],
        device float* sqrtY [[buffer(2)]],
        constant FilmDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        uint off = idx * 3u;
        const float inv65535 = 1.0f / 65535.0f;
        float r = claheSrgbToLin(float(rgb[off])      * inv65535);
        float g = claheSrgbToLin(float(rgb[off + 1u]) * inv65535);
        float b = claheSrgbToLin(float(rgb[off + 2u]) * inv65535);
        float lum = 0.2126729f * r + 0.7151522f * g + 0.0721750f * b;
        linRgbY[idx] = float4(r, g, b, max(lum, 1e-4f));
        sqrtY[idx] = sqrt(max(lum, 0.0f));
    }

    kernel void filmRlAbsDiffKernel(
        device const float* sqrtY [[buffer(0)]],
        device const float* blurSqrt [[buffer(1)]],
        device float* rawEnergy [[buffer(2)]],
        constant FilmDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        rawEnergy[idx] = fabs(sqrtY[idx] - blurSqrt[idx]);
    }

    kernel void filmRlMaskBoundsKernel(
        device const float4* linRgbY [[buffer(0)]],
        device const float* sqrtY [[buffer(1)]],
        device const float* smoothEnergy [[buffer(2)]],
        device float* maskOut [[buffer(3)]],
        device float* loBoundOut [[buffer(4)]],
        device float* hiBoundOut [[buffer(5)]],
        device float* uInitOut [[buffer(6)]],
        constant FilmRlUniforms& u [[buffer(7)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        int ix = int(pos.x), iy = int(pos.y);
        int maxX = int(u.w) - 1, maxY = int(u.h) - 1;

        float e = smoothEnergy[idx];
        float e2 = e * e;
        float mContrast = e2 / (e2 + u.thr2);
        float sVal = sqrtY[idx];
        float mTone = filmSmoothstep(0.04f, 0.14f, sVal) * filmSmoothstep(0.995f, 0.92f, sVal);
        maskOut[idx] = mContrast * mTone;

        float c = linRgbY[idx].w;
        float lo3 = c, hi3 = c;
        for (int dy = -1; dy <= 1; ++dy) {
            uint rOff = uint(clamp(iy + dy, 0, maxY)) * u.w;
            for (int dx = -1; dx <= 1; ++dx) {
                float v = linRgbY[rOff + uint(clamp(ix + dx, 0, maxX))].w;
                lo3 = min(lo3, v);
                hi3 = max(hi3, v);
            }
        }
        float lo5 = lo3, hi5 = hi3;
        for (int dy = -2; dy <= 2; ++dy) {
            uint rOff = uint(clamp(iy + dy, 0, maxY)) * u.w;
            for (int dx = -2; dx <= 2; ++dx) {
                if (dy >= -1 && dy <= 1 && dx >= -1 && dx <= 1) continue;
                float v = linRgbY[rOff + uint(clamp(ix + dx, 0, maxX))].w;
                lo5 = min(lo5, v);
                hi5 = max(hi5, v);
            }
        }
        float edgeFrac = filmSmoothstep(0.06f, 0.22f, sqrt(hi5) - sqrt(lo5));
        float allowS = u.maxOver * (1.0f - edgeFrac);
        float bLo = max(sqrt(lo3) - allowS, 0.0f);
        float bHi = min(sqrt(hi3) + allowS, 1.0f);
        float loB = max(1e-4f, bLo * bLo);
        loBoundOut[idx] = loB;
        hiBoundOut[idx] = max(loB, min(1.0f, bHi * bHi));
        uInitOut[idx] = c;
    }

    kernel void filmRlRatioKernel(
        device const float4* linRgbY [[buffer(0)]],
        device const float* est [[buffer(1)]],
        device float* ratio [[buffer(2)]],
        constant FilmDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        ratio[idx] = linRgbY[idx].w / max(est[idx], 1e-4f);
    }

    kernel void filmRlUpdateKernel(
        device float* uBuf [[buffer(0)]],
        device const float* corr [[buffer(1)]],
        device const float* maskBuf [[buffer(2)]],
        device const float* loBound [[buffer(3)]],
        device const float* hiBound [[buffer(4)]],
        constant FilmRlUniforms& u [[buffer(5)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float delta = u.damping * maskBuf[idx] * (corr[idx] - 1.0f);
        float step = clamp(1.0f + delta, 0.5f, 1.8f);
        uBuf[idx] = clamp(uBuf[idx] * step, loBound[idx], hiBound[idx]);
    }

    inline float3 filmScaleRgbHighlightSafe(float4 origY, float yNew) {
        float scale = yNew / origY.w;
        float3 rgb = origY.xyz * scale;
        float mx = max(rgb.x, max(rgb.y, rgb.z));
        if (mx > 1.0f) {
            float yClamp = min(yNew, 1.0f);
            float t = (mx > yClamp) ? (1.0f - yClamp) / (mx - yClamp) : 0.0f;
            rgb = yClamp + t * (rgb - yClamp);
        }
        return clamp(rgb, 0.0f, 1.0f);
    }

    kernel void filmRlWriteSrgbKernel(
        device const float4* linRgbY [[buffer(0)]],
        device const float* uBuf [[buffer(1)]],
        device ushort* rgbOut [[buffer(2)]],
        constant FilmDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float3 lin = filmScaleRgbHighlightSafe(linRgbY[idx], uBuf[idx]);
        uint off = idx * 3u;
        rgbOut[off]      = ushort(clamp(claheLinToSrgb(lin.x) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[off + 1u] = ushort(clamp(claheLinToSrgb(lin.y) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[off + 2u] = ushort(clamp(claheLinToSrgb(lin.z) * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    kernel void filmRlToOklabKernel(
        device const float4* linRgbY [[buffer(0)]],
        device const float* uBuf [[buffer(1)]],
        device float* LOut [[buffer(2)]],
        device float* aOut [[buffer(3)]],
        device float* bOut [[buffer(4)]],
        constant FilmDimUniforms& u [[buffer(5)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float3 lin = filmScaleRgbHighlightSafe(linRgbY[idx], uBuf[idx]);
        float3 lab = filmLinearSrgbToOklab(lin);
        LOut[idx] = lab.x;
        aOut[idx] = lab.y;
        bOut[idx] = lab.z;
    }

    kernel void filmDyeChromaApplyKernel(
        device const float* LBuf [[buffer(0)]],
        device const float* aBuf [[buffer(1)]],
        device const float* bBuf [[buffer(2)]],
        device const float* aBlur [[buffer(3)]],
        device const float* bBlur [[buffer(4)]],
        device ushort* rgbOut [[buffer(5)]],
        constant FilmRlUniforms& u [[buffer(6)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        int ix = int(pos.x), iy = int(pos.y);
        int maxX = int(u.w) - 1, maxY = int(u.h) - 1;

        float cL = LBuf[idx], cA = aBuf[idx], cB = bBuf[idx];
        float loL5 = cL, hiL5 = cL;
        float loA5 = cA, hiA5 = cA;
        float loB5 = cB, hiB5 = cB;
        float loA3 = cA, hiA3 = cA;
        float loB3 = cB, hiB3 = cB;
        for (int dy = -2; dy <= 2; ++dy) {
            uint rOff = uint(clamp(iy + dy, 0, maxY)) * u.w;
            bool in3Y = (dy >= -1 && dy <= 1);
            for (int dx = -2; dx <= 2; ++dx) {
                uint j = rOff + uint(clamp(ix + dx, 0, maxX));
                float vl = LBuf[j], va = aBuf[j], vb = bBuf[j];
                loL5 = min(loL5, vl); hiL5 = max(hiL5, vl);
                loA5 = min(loA5, va); hiA5 = max(hiA5, va);
                loB5 = min(loB5, vb); hiB5 = max(hiB5, vb);
                if (in3Y && dx >= -1 && dx <= 1) {
                    loA3 = min(loA3, va); hiA3 = max(hiA3, va);
                    loB3 = min(loB3, vb); hiB3 = max(hiB3, vb);
                }
            }
        }
        float wLumaEdge = 1.0f - filmSmoothstep(0.06f, 0.20f, hiL5 - loL5);
        float wChromaEdge = 1.0f - filmSmoothstep(0.035f, 0.11f, max(hiA5 - loA5, hiB5 - loB5));
        float wEdge = wLumaEdge * wChromaEdge;
        float taper = filmSmoothstep(0.18f, 0.35f, cL) * filmSmoothstep(0.99f, 0.90f, cL);
        float gain = u.chromaAmt * wEdge * taper;

        float outA = cA, outB = cB;
        if (gain > 1e-4f) {
            float allowC = u.maxOverC * wEdge;
            outA = clamp(cA + gain * (cA - aBlur[idx]), loA3 - allowC, hiA3 + allowC);
            outB = clamp(cB + gain * (cB - bBlur[idx]), loB3 - allowC, hiB3 + allowC);
        }
        float3 lin = filmOklabToLinearSrgbGamutSafe(cL, outA, outB);
        uint off = idx * 3u;
        rgbOut[off]      = ushort(clamp(claheLinToSrgb(lin.x) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[off + 1u] = ushort(clamp(claheLinToSrgb(lin.y) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[off + 2u] = ushort(clamp(claheLinToSrgb(lin.z) * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    kernel void filmSrgbToOklabKernel(
        device const ushort* rgb [[buffer(0)]],
        device float* LOut [[buffer(1)]],
        device float* aOut [[buffer(2)]],
        device float* bOut [[buffer(3)]],
        constant FilmDimUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        uint off = idx * 3u;
        const float inv65535 = 1.0f / 65535.0f;
        float3 lin = float3(
            claheSrgbToLin(float(rgb[off])      * inv65535),
            claheSrgbToLin(float(rgb[off + 1u]) * inv65535),
            claheSrgbToLin(float(rgb[off + 2u]) * inv65535)
        );
        float3 lab = filmLinearSrgbToOklab(lin);
        LOut[idx] = lab.x;
        aOut[idx] = lab.y;
        bOut[idx] = lab.z;
    }

    kernel void filmPyrDownHKernel(
        device const float* src [[buffer(0)]],
        device float* tmp [[buffer(1)]],
        constant FilmPyrDimUniforms& u [[buffer(2)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.dw || pos.y >= u.sh) return;
        int maxX = int(u.sw) - 1;
        int cx = int(pos.x) * 2;
        uint sRow = pos.y * u.sw;
        float v = 0.0625f * src[sRow + uint(clamp(cx - 2, 0, maxX))]
                + 0.25f   * src[sRow + uint(clamp(cx - 1, 0, maxX))]
                + 0.375f  * src[sRow + uint(clamp(cx,     0, maxX))]
                + 0.25f   * src[sRow + uint(clamp(cx + 1, 0, maxX))]
                + 0.0625f * src[sRow + uint(clamp(cx + 2, 0, maxX))];
        tmp[pos.y * u.dw + pos.x] = v;
    }

    kernel void filmPyrDownVKernel(
        device const float* tmp [[buffer(0)]],
        device float* dst [[buffer(1)]],
        constant FilmPyrDimUniforms& u [[buffer(2)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.dw || pos.y >= u.dh) return;
        int maxY = int(u.sh) - 1;
        int cy = int(pos.y) * 2;
        float v = 0.0625f * tmp[uint(clamp(cy - 2, 0, maxY)) * u.dw + pos.x]
                + 0.25f   * tmp[uint(clamp(cy - 1, 0, maxY)) * u.dw + pos.x]
                + 0.375f  * tmp[uint(clamp(cy,     0, maxY)) * u.dw + pos.x]
                + 0.25f   * tmp[uint(clamp(cy + 1, 0, maxY)) * u.dw + pos.x]
                + 0.0625f * tmp[uint(clamp(cy + 2, 0, maxY)) * u.dw + pos.x];
        dst[pos.y * u.dw + pos.x] = v;
    }

    kernel void filmPyrUpHKernel(
        device const float* src [[buffer(0)]],
        device float* tmp [[buffer(1)]],
        constant FilmPyrDimUniforms& u [[buffer(2)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.dw || pos.y >= u.sh) return;
        int maxX = int(u.sw) - 1;
        int hx = int(pos.x >> 1u);
        uint sRow = pos.y * u.sw;
        float v;
        if ((pos.x & 1u) == 0u) {
            int xm = max(hx - 1, 0);
            int xc = min(hx, maxX);
            int xp = min(hx + 1, maxX);
            v = 0.125f * src[sRow + uint(xm)] + 0.75f * src[sRow + uint(xc)] + 0.125f * src[sRow + uint(xp)];
        } else {
            int xc = min(hx, maxX);
            int xp = min(hx + 1, maxX);
            v = 0.5f * src[sRow + uint(xc)] + 0.5f * src[sRow + uint(xp)];
        }
        tmp[pos.y * u.dw + pos.x] = v;
    }

    kernel void filmPyrUpVKernel(
        device const float* tmp [[buffer(0)]],
        device float* dst [[buffer(1)]],
        constant FilmPyrDimUniforms& u [[buffer(2)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.dw || pos.y >= u.dh) return;
        int maxY = int(u.sh) - 1;
        int hy = int(pos.y >> 1u);
        float v;
        if ((pos.y & 1u) == 0u) {
            int ym = max(hy - 1, 0);
            int yc = min(hy, maxY);
            int yp = min(hy + 1, maxY);
            v = 0.125f * tmp[uint(ym) * u.dw + pos.x] + 0.75f * tmp[uint(yc) * u.dw + pos.x] + 0.125f * tmp[uint(yp) * u.dw + pos.x];
        } else {
            int yc = min(hy, maxY);
            int yp = min(hy + 1, maxY);
            v = 0.5f * tmp[uint(yc) * u.dw + pos.x] + 0.5f * tmp[uint(yp) * u.dw + pos.x];
        }
        dst[pos.y * u.dw + pos.x] = v;
    }

    kernel void filmLapRemapKernel(
        device const float* LBuf [[buffer(0)]],
        device float* remapped [[buffer(1)]],
        constant FilmLapUniforms& u [[buffer(2)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float v = LBuf[idx];
        float d = v - u.gk;
        float boost = u.strength * d * exp(-d * d * u.invTwoSigmaR2);
        float taper = filmSmoothstep(0.03f, 0.15f, v) * filmSmoothstep(0.99f, 0.88f, v);
        remapped[idx] = v + boost * taper;
    }

    kernel void filmLapAccumKernel(
        device const float* gaussL [[buffer(0)]],
        device const float* remapCur [[buffer(1)]],
        device const float* remapUp [[buffer(2)]],
        device float* outLap [[buffer(3)]],
        constant FilmLapUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float kScale = float(u.numLevels - 1u);
        float p = clamp(gaussL[idx], 0.0f, 1.0f) * kScale;
        uint k0 = min(uint(p), u.numLevels - 2u);
        float frac = p - float(k0);
        float w = (u.k == k0) ? (1.0f - frac) : ((u.k == k0 + 1u) ? frac : 0.0f);
        float lr = remapCur[idx] - remapUp[idx];
        if (u.k == 0u) {
            outLap[idx] = w * lr;
        } else if (w > 0.0f) {
            outLap[idx] += w * lr;
        }
    }

    kernel void filmLapBlendFineKernel(
        device const float* gaussL0 [[buffer(0)]],
        device const float* gaussUp1 [[buffer(1)]],
        device float* outLap0 [[buffer(2)]],
        constant FilmLapUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float baseLap0 = gaussL0[idx] - gaussUp1[idx];
        if (u.fineWeight <= 0.0f) {
            outLap0[idx] = baseLap0;
        } else {
            outLap0[idx] = baseLap0 * (1.0f - u.fineWeight) + outLap0[idx] * u.fineWeight;
        }
    }

    kernel void filmPyrAddKernel(
        device const float* up [[buffer(0)]],
        device const float* lap [[buffer(1)]],
        device float* dst [[buffer(2)]],
        constant FilmDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        dst[idx] = up[idx] + lap[idx];
    }

    kernel void filmOklabToSrgbKernel(
        device const float* LBuf [[buffer(0)]],
        device const float* aBuf [[buffer(1)]],
        device const float* bBuf [[buffer(2)]],
        device ushort* rgbOut [[buffer(3)]],
        constant FilmDimUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float3 lin = filmOklabToLinearSrgbGamutSafe(LBuf[idx], aBuf[idx], bBuf[idx]);
        uint off = idx * 3u;
        rgbOut[off]      = ushort(clamp(claheLinToSrgb(lin.x) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[off + 1u] = ushort(clamp(claheLinToSrgb(lin.y) * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[off + 2u] = ushort(clamp(claheLinToSrgb(lin.z) * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    // MARK: - Fuji Frontier (FDIA) 16-bit Float Pipeline Kernels

    struct FrontierChainUniforms {
        uint count;
        uint aLen;
        uint bLen;
        uint flags; // bit0: hasMid, bit1: hasFe, bit2: hasPostM
        float x23;
        float mid0;
        float mid1;
        float mid2;
        float feM[9];
        float feG[3];
        float postM[9];
        float _pad;
    };

    inline float frontierLutSample(device const float* lut, uint len, float v) {
        if (isnan(v)) return v;
        float hi = float(len - 1u);
        float vc = clamp(v, 0.0f, hi);
        uint i = min(uint(vc), len - 1u);
        float frac = vc - float(i);
        float t0 = lut[i];
        if (i + 1u < len) {
            return fma(lut[i + 1u] - t0, frac, t0);
        }
        return t0;
    }

    inline float3 frontierMatmul3(float3 x, constant float* m) {
        return float3(
            fma(x.z, m[2], fma(x.y, m[1], x.x * m[0])),
            fma(x.z, m[5], fma(x.y, m[4], x.x * m[3])),
            fma(x.z, m[8], fma(x.y, m[7], x.x * m[6]))
        );
    }

    kernel void frontierChainKernel(
        device const float* post [[buffer(0)]],
        device const float* aLut [[buffer(1)]],
        device const float* bLut [[buffer(2)]],
        device float* x10 [[buffer(3)]],
        constant FrontierChainUniforms& u [[buffer(4)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        uint b = gid * 3u;
        float3 v = float3(post[b], post[b + 1u], post[b + 2u]);
        if ((u.flags & 1u) != 0u) {
            float3 mid = float3(u.mid0, u.mid1, u.mid2);
            v = clamp(mid + u.x23 * (v - mid), 0.0f, 4095.0f);
        }
        if ((u.flags & 2u) != 0u) {
            v = frontierMatmul3(v, u.feM);
            v = clamp(v * float3(u.feG[0], u.feG[1], u.feG[2]), 0.0f, 4095.0f);
        }
        uint aLen = u.aLen;
        v.x = frontierLutSample(aLut, aLen, v.x);
        v.y = frontierLutSample(aLut + aLen, aLen, v.y);
        v.z = frontierLutSample(aLut + 2u * aLen, aLen, v.z);
        if ((u.flags & 4u) != 0u) {
            v = frontierMatmul3(v, u.postM);
        }
        v = clamp(v, 0.0f, 4095.0f);
        uint bLen = u.bLen;
        x10[b]      = frontierLutSample(bLut, bLen, v.x);
        x10[b + 1u] = frontierLutSample(bLut + bLen, bLen, v.y);
        x10[b + 2u] = frontierLutSample(bLut + 2u * bLen, bLen, v.z);
    }

    struct FrontierHtUniforms {
        uint w;
        uint h;
        uint extN;
        float p;
        float g;
        float initS;
        float w0;
        float w1;
        float w2;
        uint taLen;
    };

    kernel void frontierHtLumaKernel(
        device const float* x10 [[buffer(0)]],
        device float* y [[buffer(1)]],
        constant FrontierHtUniforms& u [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        uint n = u.w * u.h;
        if (gid >= n) return;
        uint b = gid * 3u;
        y[gid] = (u.w0 * x10[b] + u.w1 * x10[b + 1u] + u.w2 * x10[b + 2u]) * (1.0f / 128.0f);
    }

    kernel void frontierHtIirHKernel(
        device const float* yIn [[buffer(0)]],
        device float* extBuf [[buffer(1)]],
        device float* yOut [[buffer(2)]],
        constant FrontierHtUniforms& u [[buffer(3)]],
        uint row [[thread_position_in_grid]])
    {
        if (row >= u.h) return;
        uint w = u.w;
        uint extW = w + u.extN;
        uint inOff = row * w;
        uint extOff = row * extW;
        float p = u.p;
        float g = u.g;
        float initS = u.initS;

        float s = yIn[inOff] * initS;
        for (uint c = 0u; c < w; ++c) {
            s = s * p + yIn[inOff + c];
            extBuf[extOff + c] = s * g;
        }
        float lastVal = yIn[inOff + w - 1u];
        for (uint k = 0u; k < u.extN; ++k) {
            s = s * p + lastVal;
            extBuf[extOff + w + k] = s * g;
        }
        s = extBuf[extOff + extW - 1u] * initS;
        for (int c = int(extW) - 1; c >= 0; --c) {
            s = s * p + extBuf[extOff + uint(c)];
            if (uint(c) < w) {
                yOut[inOff + uint(c)] = s * g;
            }
        }
    }

    kernel void frontierHtIirVKernel(
        device const float* yIn [[buffer(0)]],
        device float* extBuf [[buffer(1)]],
        device float* yOut [[buffer(2)]],
        constant FrontierHtUniforms& u [[buffer(3)]],
        uint col [[thread_position_in_grid]])
    {
        if (col >= u.w) return;
        uint w = u.w;
        uint h = u.h;
        uint extH = h + u.extN;
        float p = u.p;
        float g = u.g;
        float initS = u.initS;

        float s = yIn[col] * initS;
        for (uint r = 0u; r < h; ++r) {
            s = s * p + yIn[r * w + col];
            extBuf[r * w + col] = s * g;
        }
        float lastVal = yIn[(h - 1u) * w + col];
        for (uint k = 0u; k < u.extN; ++k) {
            s = s * p + lastVal;
            extBuf[(h + k) * w + col] = s * g;
        }
        s = extBuf[(extH - 1u) * w + col] * initS;
        for (int r = int(extH) - 1; r >= 0; --r) {
            s = s * p + extBuf[uint(r) * w + col];
            if (uint(r) < h) {
                yOut[uint(r) * w + col] = s * g;
            }
        }
    }

    kernel void frontierHtApplyKernel(
        device float* x10 [[buffer(0)]],
        device const float* y1 [[buffer(1)]],
        device const float* y2 [[buffer(2)]],
        device const float* taLut [[buffer(3)]],
        constant FrontierHtUniforms& u [[buffer(4)]],
        uint gid [[thread_position_in_grid]])
    {
        uint n = u.w * u.h;
        if (gid >= n) return;
        float y1v = y1[gid];
        float d = y1v - y2[gid];
        float t = clamp(d, -511.0f, 511.0f);
        float z = clamp(y1v - t, 0.0f, 1023.0f);
        float corr = frontierLutSample(taLut, u.taLen, z) * 0.25f;
        uint b = gid * 3u;
        x10[b]      = clamp(x10[b]      + corr, 0.0f, 1023.0f);
        x10[b + 1u] = clamp(x10[b + 1u] + corr, 0.0f, 1023.0f);
        x10[b + 2u] = clamp(x10[b + 2u] + corr, 0.0f, 1023.0f);
    }

    struct FrontierSharpUniforms {
        uint w;
        uint h;
        float w9_0;
        float w9_1;
        float w9_2;
        float w9_3;
        float w9_4;
        float w3_0;
        float w3_1;
        float clipLo;
        float clipHi;
        uint qLutLen;
    };

    kernel void frontierSharpLpf9VKernel(
        device const float* x10 [[buffer(0)]],
        device float* tmpP [[buffer(1)]],
        constant FrontierSharpUniforms& u [[buffer(2)]],
        uint3 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h || pos.z >= 3u) return;
        uint w = u.w, h = u.h, c = pos.z;
        uint n = w * h;
        uint idx = pos.y * w + pos.x;
        float val;
        if (h > 8u && pos.y >= 4u && pos.y < h - 4u) {
            uint r = pos.y, col = pos.x;
            float x0  = x10[idx * 3u + c];
            float xm1 = x10[((r - 1u) * w + col) * 3u + c];
            float xp1 = x10[((r + 1u) * w + col) * 3u + c];
            float xm2 = x10[((r - 2u) * w + col) * 3u + c];
            float xp2 = x10[((r + 2u) * w + col) * 3u + c];
            float xm3 = x10[((r - 3u) * w + col) * 3u + c];
            float xp3 = x10[((r + 3u) * w + col) * 3u + c];
            float xm4 = x10[((r - 4u) * w + col) * 3u + c];
            float xp4 = x10[((r + 4u) * w + col) * 3u + c];
            val = (x0 * u.w9_0
                + (xm1 + xp1) * u.w9_1
                + (xm2 + xp2) * u.w9_2
                + (xm3 + xp3) * u.w9_3
                + (xm4 + xp4) * u.w9_4) * (1.0f / 256.0f);
        } else {
            val = x10[idx * 3u + c];
        }
        tmpP[c * n + idx] = val;
    }

    kernel void frontierSharpLpf9HKernel(
        device const float* x10 [[buffer(0)]],
        device const float* tmpP [[buffer(1)]],
        device float* lp9P [[buffer(2)]],
        device float* hp9P [[buffer(3)]],
        constant FrontierSharpUniforms& u [[buffer(4)]],
        uint3 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h || pos.z >= 3u) return;
        uint w = u.w, h = u.h, c = pos.z;
        uint n = w * h;
        uint idx = pos.y * w + pos.x;
        uint pIdx = c * n + idx;
        float lp;
        if (w > 8u && h > 4u && pos.y >= 2u && pos.y < h - 2u && pos.x >= 4u && pos.x < w - 4u) {
            lp = (tmpP[pIdx] * u.w9_0
                + (tmpP[pIdx - 1u] + tmpP[pIdx + 1u]) * u.w9_1
                + (tmpP[pIdx - 2u] + tmpP[pIdx + 2u]) * u.w9_2
                + (tmpP[pIdx - 3u] + tmpP[pIdx + 3u]) * u.w9_3
                + (tmpP[pIdx - 4u] + tmpP[pIdx + 4u]) * u.w9_4) * (1.0f / 256.0f);
        } else {
            lp = tmpP[pIdx];
        }
        lp9P[pIdx] = lp;
        hp9P[pIdx] = x10[idx * 3u + c] - lp;
    }

    kernel void frontierSharpLpf3HKernel(
        device const float* x10 [[buffer(0)]],
        device float* tmpP [[buffer(1)]],
        constant FrontierSharpUniforms& u [[buffer(2)]],
        uint3 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h || pos.z >= 3u) return;
        uint w = u.w, h = u.h, c = pos.z;
        uint n = w * h;
        uint idx = pos.y * w + pos.x;
        float val;
        if (w > 8u && pos.x >= 4u && pos.x < w - 4u) {
            float x0 = x10[idx * 3u + c];
            float xm = x10[(idx - 1u) * 3u + c];
            float xp = x10[(idx + 1u) * 3u + c];
            val = u.w3_0 * x0 + u.w3_1 * (xm + xp);
        } else {
            val = x10[idx * 3u + c];
        }
        tmpP[c * n + idx] = val;
    }

    kernel void frontierSharpLpf3VKernel(
        device const float* x10 [[buffer(0)]],
        device const float* tmpP [[buffer(1)]],
        device float* hp3P [[buffer(2)]],
        constant FrontierSharpUniforms& u [[buffer(3)]],
        uint3 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h || pos.z >= 3u) return;
        uint w = u.w, h = u.h, c = pos.z;
        uint n = w * h;
        uint idx = pos.y * w + pos.x;
        uint pIdx = c * n + idx;
        float lp3;
        if (h > 2u && w > 8u && pos.y >= 1u && pos.y < h - 1u && pos.x >= 4u && pos.x < w - 4u) {
            lp3 = (u.w3_0 * tmpP[pIdx] + u.w3_1 * (tmpP[pIdx - w] + tmpP[pIdx + w])) * (1.0f / 16.0f);
        } else {
            lp3 = tmpP[pIdx];
        }
        hp3P[pIdx] = x10[idx * 3u + c] - lp3;
    }

    kernel void frontierSharpClassifyKernel(
        device const float* hp9P [[buffer(0)]],
        device const uchar* qLut [[buffer(1)]],
        device const uchar* dirLut [[buffer(2)]],
        device uchar* oriP [[buffer(3)]],
        constant FrontierSharpUniforms& u [[buffer(4)]],
        uint3 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h || pos.z >= 3u) return;
        uint w = u.w, h = u.h, c = pos.z;
        uint n = w * h;
        uint idx = pos.y * w + pos.x;
        uint pBase = c * n;
        if (!(h > 4u && w > 6u && pos.y >= 2u && pos.y < h - 2u && pos.x >= 3u && pos.x < w - 3u)) {
            oriP[pBase + idx] = 0;
            return;
        }
        int gy = 0;
        int gx = 0;
        for (int dc = -2; dc <= 2; ++dc) {
            uint col = uint(int(pos.x) + dc);
            int rm2 = int(rint(hp9P[pBase + (pos.y - 2u) * w + col]));
            int rm1 = int(rint(hp9P[pBase + (pos.y - 1u) * w + col]));
            int r0  = int(rint(hp9P[pBase + pos.y * w + col]));
            int rp1 = int(rint(hp9P[pBase + (pos.y + 1u) * w + col]));
            int rp2 = int(rint(hp9P[pBase + (pos.y + 2u) * w + col]));
            int t2 = rm2 + rm1;
            int b2 = rp1 + rp2;
            gy += (t2 - b2);
            if (dc > 0) {
                gx += (t2 + r0 + b2);
            } else if (dc < 0) {
                gx -= (t2 + r0 + b2);
            }
        }
        int last = int(u.qLutLen) - 1;
        int iy = clamp(((gy * 0x3333) >> 17) + 0x3ff, 0, last);
        int ix = clamp(((gx * 0x3333) >> 17) + 0x3ff, 0, last);
        oriP[pBase + idx] = dirLut[uint(qLut[iy]) * 55u + uint(qLut[ix])];
    }

    kernel void frontierSharpYmixKernel(
        device const float* x10In [[buffer(0)]],
        device const float* lp9P [[buffer(1)]],
        device const float* hp9P [[buffer(2)]],
        device const float* hp3P [[buffer(3)]],
        device const uchar* oriP [[buffer(4)]],
        device const int* tapOffsets [[buffer(5)]],
        device const float* thC [[buffer(6)]],
        device const float* thY [[buffer(7)]],
        device const float* ymMed [[buffer(8)]],
        device const float* ymFin [[buffer(9)]],
        device const float* gMed [[buffer(10)]],
        device const float* gFin [[buffer(11)]],
        device float* x10Out [[buffer(12)]],
        constant FrontierSharpUniforms& u [[buffer(13)]],
        uint3 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h || pos.z >= 3u) return;
        uint w = u.w, h = u.h, c = pos.z;
        uint n = w * h;
        uint idx = pos.y * w + pos.x;
        if (pos.y < 4u || pos.y >= h - 4u || pos.x < 4u || pos.x >= w - 4u) {
            x10Out[idx * 3u + c] = x10In[idx * 3u + c];
            return;
        }
        uint pBase = c * n;
        uint o = uint(oriP[pBase + idx]);
        uint o10 = o * 10u;
        uint b0 = 0u * 80u + o10;
        uint b1 = 1u * 80u + o10;
        uint b2 = 2u * 80u + o10;
        uint b3 = 3u * 80u + o10;
        uint dxYBase = 4u * 80u;
        uint dyYBase = 5u * 80u;

        float ap = 0.0f;
        float an = 0.0f;
        float et = 0.0f;
        int r = int(pos.y);
        int col = int(pos.x);
        for (uint k = 0u; k < 10u; ++k) {
            uint apIdx = uint(r + tapOffsets[b1 + k]) * w + uint(col + tapOffsets[b0 + k]);
            uint anIdx = uint(r + tapOffsets[b3 + k]) * w + uint(col + tapOffsets[b2 + k]);
            uint tyIdx = uint(r + tapOffsets[dyYBase + k]) * w + uint(col + tapOffsets[dxYBase + k]);
            ap += hp9P[pBase + apIdx];
            an += hp9P[pBase + anIdx];
            float y9t = (hp9P[tyIdx] + 2.0f * hp9P[n + tyIdx] + hp9P[2u * n + tyIdx]) * 0.25f;
            et += fabs(y9t);
        }
        float eDir = fabs(ap - an);
        float l9 = lp9P[pBase + idx];
        float orig = x10In[idx * 3u + c];
        float h3 = hp3P[pBase + idx];
        float q = l9 * 0.25f;
        float i5 = clamp(eDir - frontierLutSample(thC + c * 256u, 256u, q), 0.0f, 511.0f);
        float i6 = clamp(max(et - frontierLutSample(thY, 256u, q), i5), 0.0f, 511.0f);
        float wf = frontierLutSample(ymFin, 512u, i5);
        float wm = frontierLutSample(ymMed, 512u, i5);
        float yh9 = (hp9P[idx] + 2.0f * hp9P[n + idx] + hp9P[2u * n + idx]) * 0.25f;
        float yh3 = (hp3P[idx] + 2.0f * hp3P[n + idx] + hp3P[2u * n + idx]) * 0.25f;
        float gf = frontierLutSample(gFin + c * 512u, 512u, i6);
        float gm = frontierLutSample(gMed + c * 512u, 512u, i6);
        float fine = clamp((gf * (1.0f / 16.0f)) * ((yh3 * (64.0f - wf) + wf * h3) * (1.0f / 64.0f)), u.clipLo, u.clipHi);
        float med = (gm * (1.0f / 64.0f)) * (((yh9 - yh3) * (64.0f - wm) + wm * ((orig - h3) - l9)) * (1.0f / 64.0f));
        x10Out[idx * 3u + c] = clamp(l9 + h3 + med + fine, 0.0f, 1023.0f);
    }

    struct FrontierFinishUniforms {
        uint count;
        uint hasCm;
        uint c3dN1;
        uint outN1;
        float c3dOutmax;
        float outOutmax;
        uint writeU8;
        uint writeU16;
        float cm[9];
        float _pad[3];
    };

    inline uint frontierAxisIdx(float v) {
        if (isnan(v) || v <= 0.0f) return 0u;
        if (v >= 1023.0f) return 1023u;
        return uint(int(trunc(v)));
    }

    inline float3 evalFrontierCube(
        float3 p,
        device const float* kp,
        device const int* idxp,
        device const float* basep,
        device const float* invp,
        uint n1,
        float outmax)
    {
        uint j0 = frontierAxisIdx(p.x);
        uint j1 = 1024u + frontierAxisIdx(p.y);
        uint j2 = 2048u + frontierAxisIdx(p.z);

        uint i0 = uint(idxp[j0]);
        uint i1 = uint(idxp[j1]);
        uint i2 = uint(idxp[j2]);

        float w0 = min((p.x - basep[j0]) * invp[j0], 1.0f);
        float w1 = min((p.y - basep[j1]) * invp[j1], 1.0f);
        float w2 = min((p.z - basep[j2]) * invp[j2], 1.0f);

        float b0 = 1.0f;
        float b1 = w0;
        float b2 = w1;
        float b3 = w2;
        float b4 = w0 * w1;
        float b5 = w1 * w2;
        float b6 = w0 * w2;
        float b7 = w0 * w1 * w2;

        uint rowOff = ((i0 * n1 + i1) * n1 + i2) * 24u;
        device const float* row = kp + rowOff;

        float3 acc = float3(0.0f);
        acc = fma(float3(row[0],  row[1],  row[2]),  b0, acc);
        acc = fma(float3(row[3],  row[4],  row[5]),  b1, acc);
        acc = fma(float3(row[6],  row[7],  row[8]),  b2, acc);
        acc = fma(float3(row[9],  row[10], row[11]), b3, acc);
        acc = fma(float3(row[12], row[13], row[14]), b4, acc);
        acc = fma(float3(row[15], row[16], row[17]), b5, acc);
        acc = fma(float3(row[18], row[19], row[20]), b6, acc);
        acc = fma(float3(row[21], row[22], row[23]), b7, acc);
        return clamp(acc, 0.0f, outmax);
    }

    kernel void frontierFinishKernel(
        device const float* x10 [[buffer(0)]],
        device const float* stLut [[buffer(1)]],
        device const float* c3dK [[buffer(2)]],
        device const int* c3dIdx [[buffer(3)]],
        device const float* c3dBase [[buffer(4)]],
        device const float* c3dInv [[buffer(5)]],
        device const float* outK [[buffer(6)]],
        device const int* outIdx [[buffer(7)]],
        device const float* outBase [[buffer(8)]],
        device const float* outInv [[buffer(9)]],
        device uchar* outU8 [[buffer(10)]],
        device ushort* outU16 [[buffer(11)]],
        constant FrontierFinishUniforms& u [[buffer(12)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        uint b = gid * 3u;
        float3 t = float3(
            frontierLutSample(stLut, 1024u, x10[b]),
            frontierLutSample(stLut + 1024u, 1024u, x10[b + 1u]),
            frontierLutSample(stLut + 2048u, 1024u, x10[b + 2u])
        );
        if (u.hasCm != 0u) {
            t = frontierMatmul3(t, u.cm);
        }
        t = clamp(t, 0.0f, 1023.0f);
        float3 a = evalFrontierCube(t, c3dK, c3dIdx, c3dBase, c3dInv, u.c3dN1, u.c3dOutmax);
        a = clamp(a, 0.0f, 1023.0f);
        float3 fin = evalFrontierCube(a, outK, outIdx, outBase, outInv, u.outN1, u.outOutmax);
        float3 clamped = select(clamp(fin, 0.0f, 255.0f), float3(0.0f), isnan(fin));
        if (u.writeU8 != 0u) {
            outU8[b]      = uchar(round(clamped.x));
            outU8[b + 1u] = uchar(round(clamped.y));
            outU8[b + 2u] = uchar(round(clamped.z));
        }
        if (u.writeU16 != 0u) {
            outU16[b]      = ushort(rint(clamped.x * 257.0f));
            outU16[b + 1u] = ushort(rint(clamped.y * 257.0f));
            outU16[b + 2u] = ushort(rint(clamped.z * 257.0f));
        }
    }
    """#
}
