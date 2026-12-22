// Ported from Vorssaint (Services/Audio/MixerRender.swift and BoostLimiter.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

#include "NotchTuneAudioTap.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct NTMixer {
    // Written by other threads, read once per callback.
    _Atomic(float) gain;
    _Atomic(float) compensation;
    _Atomic(bool) suspended;
    _Atomic(uint64_t) cycles;
    _Atomic(uint64_t) signalCycles;

    // Fixed once made.
    uint32_t tapChannels;
    uint32_t leftChannel;
    uint32_t rightChannel;
    uint32_t channelCapacity;
    float release;

    // The audio thread's own.
    float appliedGain;
    bool hasAppliedGain;
    bool boosts;

    float *delay;
    uint32_t position;
    uint32_t filledFrames;
    uint32_t activeChannels;
    float limiterGain;
    float limiterTarget;
    double attackGain;
    double attackStep;
    uint32_t attackFrames;
    uint32_t holdFrames;
};

static void resetLimiter(NTMixer *mixer, uint32_t channels) {
    memset(mixer->delay, 0, sizeof(float) * NT_MIXER_LOOKAHEAD * mixer->channelCapacity);
    mixer->position = 0;
    mixer->filledFrames = 0;
    mixer->activeChannels = channels;
    mixer->limiterGain = 1;
    mixer->limiterTarget = 1;
    mixer->attackGain = 1;
    mixer->attackStep = 0;
    mixer->attackFrames = 0;
    mixer->holdFrames = 0;
}

NTMixer *nt_mixer_create(
    uint32_t tapChannels, uint32_t outputChannels, uint32_t leftChannel, uint32_t rightChannel, double sampleRate
) {
    if (tapChannels == 0 || tapChannels > 2 || outputChannels > 256) return NULL;
    NTMixer *mixer = calloc(1, sizeof(NTMixer));
    if (!mixer) return NULL;
    atomic_init(&mixer->gain, 1.0f);
    atomic_init(&mixer->compensation, 1.0f);
    atomic_init(&mixer->suspended, false);
    atomic_init(&mixer->cycles, 0);
    atomic_init(&mixer->signalCycles, 0);
    mixer->tapChannels = tapChannels;
    mixer->leftChannel = leftChannel;
    mixer->rightChannel = rightChannel;
    mixer->channelCapacity = outputChannels < 2 ? 2 : outputChannels;
    // The gain comes back over about 160 ms after a peak, whatever the rate:
    // speech and music breathe instead of pumping.
    double rate = isfinite(sampleRate) && sampleRate >= 8000 ? sampleRate : 48000;
    mixer->release = (float)exp(-1000.0 / (rate * 160.0));
    mixer->delay = malloc(sizeof(float) * NT_MIXER_LOOKAHEAD * mixer->channelCapacity);
    if (!mixer->delay) {
        free(mixer);
        return NULL;
    }
    resetLimiter(mixer, 0);
    return mixer;
}

void nt_mixer_destroy(NTMixer *mixer) {
    if (!mixer) return;
    free(mixer->delay);
    free(mixer);
}

void nt_mixer_set_gain(NTMixer *mixer, float gain) {
    if (!isfinite(gain)) gain = 1;
    if (gain < 0) gain = 0;
    if (gain > NT_MIXER_MAXIMUM_GAIN) gain = NT_MIXER_MAXIMUM_GAIN;
    atomic_store_explicit(&mixer->gain, gain, memory_order_relaxed);
}

float nt_mixer_gain(NTMixer *mixer) {
    return atomic_load_explicit(&mixer->gain, memory_order_relaxed);
}

void nt_mixer_set_compensation(NTMixer *mixer, float compensation) {
    if (!isfinite(compensation) || compensation < 1) compensation = 1;
    if (compensation > 4) compensation = 4;
    atomic_store_explicit(&mixer->compensation, compensation, memory_order_relaxed);
}

void nt_mixer_set_suspended(NTMixer *mixer, bool suspended) {
    atomic_store_explicit(&mixer->suspended, suspended, memory_order_relaxed);
}

uint64_t nt_mixer_cycles(NTMixer *mixer) {
    return atomic_load_explicit(&mixer->cycles, memory_order_relaxed);
}

uint64_t nt_mixer_signal_cycles(NTMixer *mixer) {
    return atomic_load_explicit(&mixer->signalCycles, memory_order_relaxed);
}

static uint32_t framesIn(const AudioBuffer *buffer) {
    if (buffer->mNumberChannels == 0) return 0;
    return buffer->mDataByteSize / (uint32_t)(sizeof(float) * buffer->mNumberChannels);
}

/// The output buffer arrives dirty: whatever isn't written plays back as a
/// scrap of older audio.
static void silence(AudioBufferList *output) {
    for (uint32_t index = 0; index < output->mNumberBuffers; index++) {
        AudioBuffer *buffer = &output->mBuffers[index];
        if (buffer->mData) memset(buffer->mData, 0, buffer->mDataByteSize);
    }
}

/// An aggregate lists what its device records first and the tap last, so on
/// a headset buffer zero is the microphone. The tap is the last buffer with
/// its shape. An empty one is still the tap: looking further back could play
/// a live microphone out loud.
static const AudioBuffer *tapBuffer(const NTMixer *mixer, const AudioBufferList *input) {
    if (!input) return NULL;
    for (uint32_t index = input->mNumberBuffers; index > 0; index--) {
        const AudioBuffer *buffer = &input->mBuffers[index - 1];
        if (buffer->mNumberChannels == mixer->tapChannels) return buffer->mData ? buffer : NULL;
    }
    return NULL;
}

/// The most frames every usable output buffer can take, and how many
/// channels they hold together.
static uint32_t outputFrames(const AudioBufferList *output, uint32_t *channels) {
    uint32_t frames = UINT32_MAX, total = 0;
    for (uint32_t index = 0; index < output->mNumberBuffers; index++) {
        const AudioBuffer *buffer = &output->mBuffers[index];
        if (!buffer->mData || buffer->mNumberChannels == 0) continue;
        uint32_t count = framesIn(buffer);
        if (count < frames) frames = count;
        total += buffer->mNumberChannels;
    }
    *channels = total;
    return total == 0 ? 0 : frames;
}

/// Puts the tap on the output's stereo pair, sliding from the last block's
/// gain to `gain` so a drag never steps the waveform. `output` is silent
/// already. Returns the frames written.
static uint32_t mix(NTMixer *mixer, const AudioBuffer *tap, AudioBufferList *output, uint32_t capacity,
                    uint32_t channels, float gain, bool *heard) {
    const float *samples = tap->mData;
    uint32_t stride = tap->mNumberChannels;
    uint32_t frames = framesIn(tap);
    if (frames > capacity) frames = capacity;
    if (frames == 0) return 0;

    float start = mixer->hasAppliedGain ? mixer->appliedGain : gain;
    float step = (gain - start) / (float)frames;
    float peak = 0;
    for (uint32_t index = 0; index < frames * stride; index++) {
        float magnitude = fabsf(samples[index]);
        if (magnitude > peak) peak = magnitude;
    }
    *heard = peak > 0;

    uint32_t left = mixer->leftChannel, right = mixer->rightChannel;
    if (left >= channels || right >= channels) {
        left = 0;
        right = channels > 1 ? 1 : 0;
    }
    uint32_t first = 0;
    for (uint32_t index = 0; index < output->mNumberBuffers; index++) {
        AudioBuffer *buffer = &output->mBuffers[index];
        if (!buffer->mData || buffer->mNumberChannels == 0) continue;
        uint32_t width = buffer->mNumberChannels;
        for (uint32_t channel = 0; channel < width; channel++) {
            uint32_t global = first + channel;
            float *destination = (float *)buffer->mData + channel;
            if (channels == 1 && stride == 2) {
                // One channel to play with (a headset in a call): fold both
                // sides into it.
                for (uint32_t frame = 0; frame < frames; frame++) {
                    float level = start + step * (float)(frame + 1);
                    destination[frame * width] = (samples[frame * 2] + samples[frame * 2 + 1]) * 0.5f * level;
                }
            } else if (global == left || global == right) {
                uint32_t source = global == right && stride == 2 ? 1 : 0;
                for (uint32_t frame = 0; frame < frames; frame++) {
                    float level = start + step * (float)(frame + 1);
                    destination[frame * width] = samples[frame * stride + source] * level;
                }
            }
        }
        first += width;
    }
    mixer->appliedGain = gain;
    mixer->hasAppliedGain = true;
    return frames;
}

static float limitingGain(float peak, float ceiling) {
    if (!(peak > ceiling)) return 1;
    float gain = ceiling / peak;
    // Never one representable sample above the ceiling.
    return gain * peak > ceiling ? nextafterf(gain, 0) : gain;
}

/// A look-ahead peak limiter: when a boosted peak wouldn't fit, the whole
/// signal is turned down by just enough before it arrives, which the ear
/// takes for loudness where clipping would crackle. Every channel shares one
/// gain, so the stereo image stays put.
static void limit(NTMixer *mixer, AudioBufferList *output, uint32_t frames, uint32_t channels) {
    if (channels != mixer->activeChannels) resetLimiter(mixer, channels);

    // Unboosted audio passes as the app made it.
    const float ceiling = mixer->boosts ? NT_MIXER_CEILING : 1.0f;
    const float release = mixer->release;
    for (uint32_t frame = 0; frame < frames; frame++) {
        float *delayed = mixer->delay + (size_t)mixer->position * mixer->channelCapacity;
        float peak = 0;
        for (uint32_t index = 0; index < output->mNumberBuffers; index++) {
            const AudioBuffer *buffer = &output->mBuffers[index];
            if (!buffer->mData || buffer->mNumberChannels == 0) continue;
            float *samples = (float *)buffer->mData + (size_t)frame * buffer->mNumberChannels;
            for (uint32_t channel = 0; channel < buffer->mNumberChannels; channel++) {
                // A broken sample plays as silence, not as a full-scale pop.
                if (!isfinite(samples[channel])) samples[channel] = 0;
                float magnitude = fabsf(samples[channel]);
                if (magnitude > peak) peak = magnitude;
            }
        }

        float required = limitingGain(peak, ceiling);
        bool isOver = required < 1;
        if (required < mixer->limiterTarget) {
            mixer->limiterTarget = required;
            if (mixer->attackFrames == 0) mixer->attackGain = mixer->limiterGain;
            double step = ((double)mixer->limiterTarget - mixer->attackGain) / NT_MIXER_LOOKAHEAD;
            // A steeper ramp already under way keeps an earlier peak's deadline.
            mixer->attackStep = mixer->attackFrames > 0 && mixer->attackStep < step ? mixer->attackStep : step;
            mixer->attackFrames = NT_MIXER_LOOKAHEAD;
        }
        if (isOver) mixer->holdFrames = NT_MIXER_LOOKAHEAD;

        if (mixer->attackFrames > 0) {
            mixer->attackGain += mixer->attackStep;
            mixer->limiterGain = (float)mixer->attackGain;
            mixer->attackFrames -= 1;
            if (mixer->attackFrames == 0 || mixer->limiterGain <= mixer->limiterTarget) {
                mixer->limiterGain = mixer->limiterTarget;
                mixer->attackFrames = 0;
            }
        } else if (isOver) {
            // The held peak is still in the delay line.
        } else if (mixer->holdFrames > 0) {
            mixer->holdFrames -= 1;
        } else if (mixer->limiterGain < 1) {
            mixer->limiterGain = 1 + (mixer->limiterGain - 1) * release;
            // Rounding would otherwise stall it just short of 1.
            if (1 - mixer->limiterGain < 5e-4f) mixer->limiterGain = 1;
            mixer->limiterTarget = mixer->limiterGain;
        }

        bool isFilled = mixer->filledFrames >= NT_MIXER_LOOKAHEAD;
        uint32_t slot = 0;
        for (uint32_t index = 0; index < output->mNumberBuffers; index++) {
            const AudioBuffer *buffer = &output->mBuffers[index];
            if (!buffer->mData || buffer->mNumberChannels == 0) continue;
            float *samples = (float *)buffer->mData + (size_t)frame * buffer->mNumberChannels;
            for (uint32_t channel = 0; channel < buffer->mNumberChannels; channel++) {
                float next = samples[channel];
                samples[channel] = isFilled ? delayed[slot] * mixer->limiterGain : 0;
                delayed[slot] = next;
                slot += 1;
            }
        }
        mixer->position = mixer->position + 1 == NT_MIXER_LOOKAHEAD ? 0 : mixer->position + 1;
        if (!isFilled) mixer->filledFrames += 1;
    }
}

void nt_mixer_render(NTMixer *mixer, const AudioBufferList *input, AudioBufferList *output) {
    silence(output);
    if (atomic_load_explicit(&mixer->suspended, memory_order_relaxed)) {
        // Forget the old format's audio rather than play it into the new one.
        mixer->hasAppliedGain = false;
        mixer->activeChannels = 0;
        return;
    }
    uint32_t channels = 0;
    uint32_t frames = outputFrames(output, &channels);
    // Wider than the output this was made for: its format changed and the
    // notice is on its way. Staying silent without counting a cycle lets the
    // watchdog step in should the notice never come.
    if (frames == 0 || channels > mixer->channelCapacity) return;

    const AudioBuffer *tap = tapBuffer(mixer, input);
    uint32_t written = 0;
    bool heard = false;
    if (tap) {
        float gain = atomic_load_explicit(&mixer->gain, memory_order_relaxed)
            * atomic_load_explicit(&mixer->compensation, memory_order_relaxed);
        mixer->boosts = gain > 1;
        written = mix(mixer, tap, output, frames, channels, gain, &heard);
    }
    // After a gap there is nothing to slide from: resume at the current gain.
    if (written == 0) mixer->hasAppliedGain = false;
    // The delay line moves on through a gap too, or audio still in it would
    // be cut off now and replayed late.
    limit(mixer, output, frames, channels);
    if (written > 0) {
        atomic_fetch_add_explicit(&mixer->cycles, 1, memory_order_relaxed);
        if (heard) atomic_fetch_add_explicit(&mixer->signalCycles, 1, memory_order_relaxed);
    }
}

OSStatus nt_mixer_io_proc(
    AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
    AudioBufferList *output, const AudioTimeStamp *outputTime, void *client
) {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    if (client) nt_mixer_render((NTMixer *)client, input, output);
    return noErr;
}

void nt_use_only_tap_input(AudioObjectID device, AudioDeviceIOProcID callback) {
    AudioObjectPropertyAddress address = {
        kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain
    };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(device, &address, 0, NULL, &size) != noErr) return;
    if (size < sizeof(AudioHardwareIOProcStreamUsage)) return;
    AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
    if (!usage) return;
    usage->mIOProc = (void *)callback;
    if (AudioObjectGetPropertyData(device, &address, 0, NULL, &size, usage) == noErr && usage->mNumberStreams > 1) {
        for (UInt32 index = 0; index + 1 < usage->mNumberStreams; index++) usage->mStreamIsOn[index] = 0;
        AudioObjectSetPropertyData(device, &address, 0, NULL, size, usage);
    }
    free(usage);
}
