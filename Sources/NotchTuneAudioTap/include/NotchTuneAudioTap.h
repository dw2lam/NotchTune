// Ported from Vorssaint (Sources/CoreAudioTapCompat, Services/Audio/MixerRender.swift and
// BoostLimiter.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.
//
// The volume mixer's audio-thread half, in C so the callback never touches
// the Swift runtime: no allocation, no locks, no reference counting.

#ifndef NOTCHTUNE_AUDIO_TAP_H
#define NOTCHTUNE_AUDIO_TAP_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loudest sample let out while boosting, about half a decibel under full scale.
#define NT_MIXER_CEILING 0.944f
/// How many frames the limiter looks ahead, which is also its delay.
#define NT_MIXER_LOOKAHEAD 256
/// The gain the top of the slider plays (200% squared).
#define NT_MIXER_MAXIMUM_GAIN 4.0f

/// One tapped app's audio path. Everything it needs is allocated by
/// `nt_mixer_create`, before the callback starts.
typedef struct NTMixer NTMixer;

/// `leftChannel` and `rightChannel` count from 0 over all of the output's
/// channels: where a stereo app plays on this device.
NTMixer *_Nullable nt_mixer_create(
    uint32_t tapChannels, uint32_t outputChannels, uint32_t leftChannel, uint32_t rightChannel, double sampleRate
);
/// Only once the callback can't run again.
void nt_mixer_destroy(NTMixer *_Nullable mixer);

/// The rest may be called from any thread while audio plays.
void nt_mixer_set_gain(NTMixer *_Nonnull mixer, float gain);
float nt_mixer_gain(NTMixer *_Nonnull mixer);
/// Gives back what the system's stereo mixdown takes on wide outputs.
void nt_mixer_set_compensation(NTMixer *_Nonnull mixer, float compensation);
/// Plays silence while a changed format is checked: the samples may not be
/// what they were. Coming back starts from an empty delay line.
void nt_mixer_set_suspended(NTMixer *_Nonnull mixer, bool suspended);
/// How many callbacks have played the tap. One that stops counting while its
/// app plays is only muting that app.
uint64_t nt_mixer_cycles(NTMixer *_Nonnull mixer);
/// How many of those carried anything but digital silence.
uint64_t nt_mixer_signal_cycles(NTMixer *_Nonnull mixer);

/// One callback's work. Every output byte is written, whatever arrives.
void nt_mixer_render(NTMixer *_Nonnull mixer, const AudioBufferList *_Nullable input, AudioBufferList *_Nonnull output);

/// The `AudioDeviceIOProc`; `client` is the mixer.
OSStatus nt_mixer_io_proc(
    AudioObjectID device, const AudioTimeStamp *_Nonnull now,
    const AudioBufferList *_Nonnull input, const AudioTimeStamp *_Nonnull inputTime,
    AudioBufferList *_Nonnull output, const AudioTimeStamp *_Nonnull outputTime, void *_Nullable client
);

/// Turns off every input but the last for this callback. An aggregate lists
/// what its device records first and the tap last; without this, adjusting an
/// app on a headset would switch the headset's microphone on.
void nt_use_only_tap_input(AudioObjectID device, AudioDeviceIOProcID _Nonnull callback);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A private stereo tap of `processes` that mutes them on their own output
/// only while it is being read. Private taps go away with this process, so
/// the apps play normally again if NotchTune dies. Returns the tap's UID.
///
/// The class is looked up by name: it is missing from early macOS 14, where
/// linking it would keep the whole app from launching.
NSString *_Nullable NTCreateProcessTap(NSArray<NSNumber *> *processes, NSString *name, AudioObjectID *tapID)
    API_AVAILABLE(macos(14.4));

NS_ASSUME_NONNULL_END
#endif

#endif
