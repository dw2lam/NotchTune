// Ported from Vorssaint (Sources/CoreAudioTapCompat), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

#import "NotchTuneAudioTap.h"
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>

NSString *NTCreateProcessTap(NSArray<NSNumber *> *processes, NSString *name, AudioObjectID *tapID) {
    Class tapClass = NSClassFromString(@"CATapDescription");
    CATapDescription *description = [[tapClass alloc] initStereoMixdownOfProcesses:processes];
    if (!description) return nil;
    description.name = name;
    description.privateTap = YES;
    description.muteBehavior = CATapMutedWhenTapped;

    AudioObjectID tap = kAudioObjectUnknown;
    if (AudioHardwareCreateProcessTap(description, &tap) != noErr || tap == kAudioObjectUnknown) return nil;
    *tapID = tap;
    return description.UUID.UUIDString;
}
