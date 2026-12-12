#pragma once

#include <algorithm>
#include <cmath>
#include <set>
#include <simd/simd.h>

namespace ocean {
using simd::float3;
using simd::float4;
struct Frame {
    float4 eyeTime, rightTan, upAspect, forwardDt, sea, sun, grid;
};
static_assert(sizeof(Frame) == 112);
constexpr unsigned angles = 1024, rings = 560;
constexpr float degrees = 0.01745329252f;

class Camera {
    float yaw = 0.f, pitch = -.14f;
    float targetYaw = yaw, targetPitch = pitch, targetFov = 52.f;
    float elevation = .15f, azimuth = .328f;
    float3 velocity = {};
    std::set<char> held;

    int axis(char positive, char negative) const {
        return int(held.count(positive)) - int(held.count(negative));
    }
    void change(char key, float amount) {
        switch (key) {
            case '[': wind -= .04f * amount; break;
            case ']': wind += .04f * amount; break;
            case '-': amplitude -= .05f * amount; break;
            case '=': case '+': amplitude += .05f * amount; break;
            case ',': elevation -= .025f * amount; break;
            case '.': elevation += .025f * amount; break;
            case '<': azimuth -= .04f * amount; break;
            case '>': azimuth += .04f * amount; break;
        }
        wind = std::clamp(wind, 0.f, 1.f);
        amplitude = std::clamp(amplitude, .35f, 1.7f);
        elevation = std::clamp(elevation, .018f, 1.48f);
    }

public:
    float wind = .64f, amplitude = 1.f, height = 4.2f, x = 0.f, z = 0.f;
    float fov = targetFov, time = 0.f;
    bool paused = false, fast = false;

    bool adjusting() const {
        for (char k : held)
            if (k == '[' || k == ']' || k == '-' || k == '+' || k == '=' || k == 'q' || k == 'e')
                return true;
        return false;
    }
    void release() { held.clear(); velocity = {}; fast = false; }
    void drag(float dx, float dy) {
        targetYaw += dx * .003f * fov / 52.f;
        targetPitch = std::clamp(targetPitch + dy * .003f * fov / 52.f, -1.567f, 1.567f);
    }
    void zoom(float delta) { targetFov = std::clamp(targetFov - delta, 22.f, 86.f); }

    // Update the manual targets as well, so leaving a shot keeps its exact view.
    void aim(float yawDegrees, float pitchDegrees, float vfov, float sunAzimuth, float sunAltitude) {
        yaw = targetYaw = yawDegrees * degrees;
        pitch = targetPitch = pitchDegrees * degrees;
        fov = targetFov = vfov;
        azimuth = sunAzimuth * degrees;
        elevation = sunAltitude * degrees;
    }

    void key(char k, bool down) {
        if (!down) { held.erase(k); return; }
        if (!held.insert(k).second) return;
        switch (k) {
            case '0': *this = Camera{}; break;
            case '1': height = 1.35f; targetPitch = -.055f; targetFov = 58.f; break;
            case '2': height = 115.f; targetPitch = -1.04f; targetFov = 55.f; break;
            case '3':
                height = 3.8f;
                targetPitch = -.12f;
                azimuth = targetYaw + .16f;
                elevation = .082f;
                targetFov = 47.f;
                break;
            case ' ':
                paused = !paused;
                if (paused) {
                    // Keep the last displayed composition, even midway through a pan.
                    targetYaw = yaw;
                    targetPitch = pitch;
                    targetFov = fov;
                    velocity = {};
                }
                break;
            default: change(k, 1.f);
        }
        if (k >= '1' && k <= '3') velocity = {};
    }

    Frame advance(float dt, float width, float pixelsHigh) {
        const float turn = paused ? 1.f : 1.f - std::exp(-19.f * dt);
        yaw += (targetYaw - yaw) * turn;
        pitch += (targetPitch - pitch) * turn;
        fov += (targetFov - fov) * turn;
        for (char k : held) change(k, dt * 8.f);
        const float3 right = {std::cos(yaw), 0.f, std::sin(yaw)};
        const float3 ahead = {right.z, 0.f, -right.x};
        const float3 motion = ahead * float(axis('w','s')) + right * float(axis('d','a'))
                            + float3{0.f, float(axis('e','q')), 0.f};
        const float speed = std::min(90.f, 3.5f + height * .53f) * (fast ? 3.5f : 1.f);
        const float3 desired = motion * (speed / std::max(1.f, simd::length(motion)));
        if (paused) velocity = desired;
        else velocity += (desired - velocity) * (1.f - std::exp(-11.f * dt));
        x += velocity.x * dt;
        z += velocity.z * dt;
        height = std::clamp(height + velocity.y * dt, .82f, 1800.f);
        // The GPU adjusts the requested height for this frame's wave field.
        if (!paused) time += dt;
        return frame(paused ? 0.f : dt, width, pixelsHigh);
    }

    Frame frame(float waterDt, float width, float pixelsHigh) const {
        const float3 right = {std::cos(yaw), 0.f, std::sin(yaw)};
        const float3 ahead = {right.z, 0.f, -right.x};
        const float3 forward = ahead * std::cos(pitch) + float3{0.f, std::sin(pitch), 0.f};
        const float3 up = simd::cross(right, forward);
        const float3 light = {std::sin(azimuth)*std::cos(elevation), std::sin(elevation),
                              -std::cos(azimuth)*std::cos(elevation)};
        return {
            {x, height, z, time}, simd_make_float4(right, std::tan(.5f * fov * degrees)), simd_make_float4(up, width / pixelsHigh),
            simd_make_float4(forward, waterDt), {wind, amplitude, width, pixelsHigh}, simd_make_float4(light, 1.f),
            {float(angles), float(rings), .05f, 20000.f}
        };
    }
};
}
