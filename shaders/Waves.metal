// Lagrangian coordinates (x,z) in metres. All modes have an integer number
// of cycles per tile. The consecutive bands meet at wavelengths 5 m and 67 cm.
constant float wvPeriod[3] = {320.0f, 43.0f, 5.7f};
constant float2 wvWind = float2(0.447214f, 0.894427f);
constant float wvTau = 6.28318530718f;

// At the spectral peak there are few distinct lattice sites. Pick these
// directly so rounding to the lattice cannot erase the crossing swell.
constant short2 wvSwell[24] = {
    {-2,3}, {-1,3}, {0,3}, {1,3}, {2,3}, {3,3}, {3,2}, {4,2},
    {-3,4}, {-2,4}, {-1,4}, {0,4}, {1,4}, {2,4}, {3,4}, {4,4},
    {-3,5}, {-2,5}, {-1,5}, {0,5}, {1,5}, {2,5}, {3,5}, {4,5}
};

inline float wvRandom(uint key) {
    key ^= key >> 16;
    key *= 0x7feb352du;
    key ^= key >> 15;
    key *= 0x846ca68bu;
    return float(key ^ (key >> 16)) * 2.32830643654e-10f;
}

struct wvMode {
    float4 phase;  // angular wave vector in texels, temporal phase
    float4 odd;    // horizontal displacement and height gradient
    float4 even;   // symmetric compression tensor xx, zz, xz and height
};

inline wvMode wvSpectrum(uint i, uint band, float t, float wind, float height) {
    uint seed = (i + 237u * band + 13u) * 9u;
    float2 n;
    float rms;
    float gain = mix(0.08f, 1.0f, wind / 0.64f);
    if (band == 0 && i < 24) {
        n = float2(wvSwell[i]);
        rms = 0.047f * sqrt(2.0f / 24.0f);
        // Old swell persists after the wind drops.
        gain = mix(0.35f, 1.0f, wind / 0.64f);
    } else {
        // Stratify log k. Constant slope variance per octave gives a k^-3
        // tail in the radial height spectrum. Short waves spread more widely.
        float first = band == 0 ? 24.0f : 0.0f;
        float count = band == 0 ? 168.0f : 128.0f;
        float u = (float(i) - first + wvRandom(seed)) / count;
        float radius = exp2(mix(band == 0 ? 2.62f : 3.10f, 6.0f, u));
        float spread = 0.44f + 0.18f * (float(band) + u);
        float jitter = wvRandom(seed+1) + wvRandom(seed+2) + wvRandom(seed+3) - 1.5f;
        float azimuth = 0.464f + 2.0f * spread * jitter;
        n = round(radius * float2(sin(azimuth), cos(azimuth)));
        rms = (band == 0 ? 0.145f : (band == 1 ? 0.111f : 0.096f)) * sqrt(2.0f / count);
    }
    float2 d = normalize(n);
    float k = length(n) * (wvTau / wvPeriod[band]);
    float omega = sqrt(k * (9.81f + 0.000074f * k*k));
    // Reduce long runs in blocks. Each block retains the fractional turn
    // of every mode, so there is no common time loop or periodic restart.
    float blocks = floor(t / 16.0f);
    float turns = blocks * fract(omega * (16.0f / wvTau));
    float phi = wvTau * (wvRandom(seed+4) - fract(turns)) - omega * (t - 16.0f*blocks);
    float steepness = rms * (0.45f + wvRandom(seed+5)) * gain * height;
    float a = steepness / k;
    wvMode mode;
    mode.phase = float4((wvTau / 512.0f) * n, phi, 0.0f);
    mode.odd = float4(-a*d, -steepness*d);
    mode.even = float4(steepness * d * d, steepness * d.x*d.y, a);
    return mode;
}

kernel void waves(constant Frame& frame [[buffer(0)]],
                  texture2d_array<float, access::sample> oldD [[texture(0)]],
                  texture2d_array<float, access::sample> oldN [[texture(1)]],
                  texture2d_array<float, access::write> outD [[texture(2)]],
                  texture2d_array<float, access::write> outN [[texture(3)]],
                  uint3 gid [[thread_position_in_grid]],
                  uint lane [[thread_index_in_threadgroup]]) {
    uint band = gid.z;
    float wind = frame.sea.x;
    float height = frame.sea.y;
    float dt = frame.forwardDt.w;
    float2 texel = float2(gid.xy) + 0.5f;
    uint count = band == 0 ? 192u : 128u;

    // 8 x 8 threads share a spectrum. Only the phase varies across the tile.
    threadgroup wvMode modes[192];
    for (uint i = lane; i < count; i += 64)
        modes[i] = wvSpectrum(i, band, frame.eyeTime.w, wind, height);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float4 odd = 0, even = 0;
    for (uint i = 0; i < count; ++i) {
        float angle = dot(texel, modes[i].phase.xy) + modes[i].phase.z;
        float c;
        float s = fast::sincos(angle, c);
        odd += s * modes[i].odd;
        even += c * modes[i].even;
    }

    // Modulate horizontal motion separately so storm waves break locally
    // without folding the entire surface back over itself.
    float power = height * mix(0.08f, 1.0f, wind / 0.64f);
    float chop = (band == 0 ? 1.84f : (band == 1 ? 1.40f : 0.88f))
               / (1.0f + 0.79f * max(0.0f, power - 1.0f));
    float3 displacement = float3(odd.x*chop, even.w, odd.y*chop);
    float3 compression = even.xyz * chop;
    float pinch = 0.5f * (compression.x + compression.y)
                + length(float2(0.5f * (compression.x - compression.y), compression.z));

    // Transform the height gradient through the inverse horizontal Jacobian.
    // Keep a finite normal at actual overturns, even in half-float storage.
    float2 diag = 1.0f - compression.xy + max(0.0f, pinch - 0.81f);
    float off = compression.z;
    float2 slope = (diag.yx * odd.zw + off * odd.wz) / (diag.x*diag.y - off*off);

    float fresh = 0.0f, residual = 0.0f, crest = 0.0f;
    if (band != 2) {
        bool swell = band == 0;
        // The leading face aerates first. Subsequent foam is carried with
        // the moving water particles, with a little additional wind drift.
        float front = pinch - 0.42f * dot(odd.zw, wvWind);
        float start = swell ? 0.46f : 0.285f;
        fresh = smoothstep(start, start + (swell ? 0.21f : 0.16f), front)
              * (swell ? 1.0f : 0.44f);
        crest = smoothstep(0.04f, swell ? 0.66f : 0.40f,
                           pinch + even.w * (swell ? 0.13f : 0.92f))
              * (swell ? 1.0f : 0.29f);
        if (dt < 0.0f) {
            residual = 0.36f * fresh;
        } else {
            constexpr sampler repeatLinear(coord::normalized, address::repeat, filter::linear);
            float2 uv = texel / 512.0f;
            float2 drift = wvWind * wind * (swell ? 0.31f : 0.12f);
            float2 source = uv - drift * (dt / wvPeriod[band]);
            float history = oldD.sample(repeatLinear, source, band, level(0)).w;
            float previous = oldN.sample(repeatLinear, source, band, level(0)).z;
            float birth = (swell ? 1.25f : 2.4f) * (fresh + previous);
            float rate = birth + (swell ? 0.64f : 1.9f);
            residual = mix(history, birth / rate, 1.0f - exp(-dt * rate));
        }
    }
    outD.write(float4(displacement, residual), gid.xy, band);
    outN.write(float4(slope, fresh, crest), gid.xy, band);
}

inline float3 wvDisplacement(texture2d_array<float> field, float2 p) {
    constexpr sampler linearRepeat(coord::normalized, address::repeat, filter::linear);
    float3 d = 0;
    for (uint i = 0; i < 3; ++i)
        d += field.sample(linearRepeat, p / wvPeriod[i], i, level(0)).xyz;
    return d;
}

inline float wvSurfaceHeight(texture2d_array<float> field, float2 target) {
    // Invert p + D.xz(p) = eye.xz. Damping keeps the iteration stable in
    // strongly divergent troughs.
    float2 p = target;
    for (uint i = 0; i < 32; ++i) {
        float2 delta = (target - p) - wvDisplacement(field, p).xz;
        if (dot(delta, delta) < 1e-8f) break;
        p += 0.9f * delta;
    }
    return wvDisplacement(field, p).y;
}

// A single thread updates the actual uniforms used by both rendering stages.
// Motion is independent of the simulation clock, so a paused sea is navigable.
kernel void probe(device Frame& frame [[buffer(0)]],
                  device float& surface [[buffer(1)]],
                  device float4& history [[buffer(2)]],
                  constant float& cameraDt [[buffer(3)]],
                  texture2d_array<float> field [[texture(0)]]) {
    float2 position = frame.eyeTime.xz;
    float requested = frame.eyeTime.y;
    float water = wvSurfaceHeight(field, position);
    float floorY = water + 0.72f;
    float desired = requested + water * saturate((6.0f - requested) * 0.25f);
    float eye = desired;
    if (cameraDt > 0.0f) {
        float dt = max(cameraDt, 0.0001f);
        eye = mix(history.z, desired, 1.0f - exp(-9.0f * dt));
        if (requested < 6.0f) {
            // Lead a fast approach by up to 0.3 s. Each future sample allows
            // another 15 cm of climb, so an abrupt crest lifts us gradually.
            float2 travel = (position - history.xy) / dt;
            if (frame.forwardDt.w > 0.0f) travel -= 3.4f * wvWind;
            float2 step = travel * (1.0f / 30.0f);
            for (int i = 1; i <= 9; ++i) {
                float next = wvSurfaceHeight(field, position + step * float(i));
                eye = max(eye, next + 0.72f - float(i) * 0.15f);
            }
            eye = clamp(eye, history.z - 5.0f * dt, history.z + 11.5f * dt);
        }
    }
    frame.eyeTime.y = max(eye, floorY);
    history = float4(position, frame.eyeTime.y, 0.0f);
    surface = water;
}
