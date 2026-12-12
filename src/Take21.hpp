#pragma once

#include "Camera.hpp"
#include <array>
#include <iterator>

namespace ocean {
class Take21 {
    // Times are relative to the start of the take. All angles are in degrees.
    inline static constexpr float viewKeys[][4] = {
#include "../shots/Reference21.inc"
    };
    inline static constexpr float seaKeys[][9] = {
#include "../shots/Sea21.inc"
    };

    template<size_t Rows, size_t Columns>
    static auto sample(const float (&keys)[Rows][Columns], float seconds) {
        static_assert(Rows >= 2);
        const auto next = std::upper_bound(std::begin(keys) + 1, std::end(keys) - 1, seconds,
            [](float t, const auto &key) { return t < key[0]; });
        const auto &a = next[-1], &b = *next;
        const float u = std::clamp((seconds - a[0]) / (b[0] - a[0]), 0.f, 1.f);
        std::array<float, Columns - 1> values;
        for (size_t i = 1; i < Columns; ++i) values[i - 1] = a[i] + (b[i] - a[i]) * u;
        return values;
    }

    enum class State { manual, starting, playing, held };
    State state = State::manual;
    double origin = 0;

    static void seek(Camera &camera, float t) {
        const auto [yaw, pitch, vfov] = sample(viewKeys, t);
        const auto [x, y, z, wind, wave, azimuth, altitude, waterTime] = sample(seaKeys, t);
        camera.aim(yaw, pitch, vfov, azimuth, altitude);
        camera.x = x;
        camera.height = y;
        camera.z = z;
        camera.wind = wind;
        camera.amplitude = wave;
        camera.time = waterTime;
    }
public:
    static constexpr int duration = 21, defaultFps = 60;

    void start(Camera &camera) {
        camera.release();
        camera.paused = false;
        seek(camera, 0.f);
        state = State::starting;
    }
    void manual(Camera &camera, bool space = false) {
        // Space toggles the existing pause state in Camera::key.
        if (state == State::held && !space) camera.paused = false;
        state = State::manual;
    }

    Frame advance(Camera &camera, double now, float dt, float width, float height,
                  int fps = defaultFps) {
        if (state == State::manual) return camera.advance(dt, width, height);
        if (state == State::held) return camera.frame(0.f, width, height);

        const bool first = state == State::starting;
        if (first) origin = now;
        // Sample [0,21) with the first image at time zero, including on replay.
        const double last = duration - 1.0 / fps;
        const double elapsed = now - origin;
        const float previous = camera.time;
        seek(camera, float(std::min(elapsed, last)));
        const float waterDt = first ? 1.f / defaultFps : std::max(0.f, camera.time - previous);
        camera.paused = elapsed >= last - 1e-9;
        state = camera.paused ? State::held : State::playing;
        return camera.frame(waterDt, width, height);
    }
};
}
