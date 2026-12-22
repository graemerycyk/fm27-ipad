// Desktop HAL queries for the current iPad output. AudioUnit owns playback.
#import <Foundation/Foundation.h>
#import <CoreAudio/AudioHardwareBase.h>
#ifndef FMAUDIO_SELFTEST
#import <AVFAudio/AVAudioSession.h>
#import <AVFAudio/AVAudioSessionRoute.h>
#endif
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

// AudioHardware.h and AudioHardwareDeprecated.h are desktop-only headers.
// Their legacy device IDs, property IDs and channel arguments are UInt32.
enum { FMOutput = 2, FMStream = 3 };
typedef struct {
    Boolean present;
    UInt32 channels, frames, latency, transport;
    Float64 rate;
} Output;

#ifdef FMAUDIO_SELFTEST
static Output fixture;
static Output currentOutput(void) { return fixture; }
#else
static UInt32 framesForTime(double seconds, double rate) {
    double frames = seconds * rate;
    return frames > 0 && frames <= UINT32_MAX ? (UInt32)llround(frames) : 0;
}
static Output currentOutput(void) {
    @autoreleasepool {
        AVAudioSession *s = AVAudioSession.sharedInstance;
        AVAudioSessionPortDescription *port = s.currentRoute.outputs.firstObject;
        if (!port) return (Output){0};
        NSInteger channels = s.outputNumberOfChannels;
        if (channels <= 0) channels = (NSInteger)port.channels.count;
        double rate = s.sampleRate;
        Output out = { .present = true,
            .channels = channels > 0 && channels <= 1024 ? (UInt32)channels : 0,
            .rate = isfinite(rate) && rate > 0 ? rate : 0,
            .frames = framesForTime(s.IOBufferDuration, rate),
            .latency = framesForTime(s.outputLatency, rate) };
        NSString *type = port.portType;
        if ([type isEqual:AVAudioSessionPortBuiltInSpeaker] ||
            [type isEqual:AVAudioSessionPortBuiltInReceiver] ||
            [type isEqual:AVAudioSessionPortHeadphones]) out.transport = kAudioDeviceTransportTypeBuiltIn;
        else if ([type isEqual:AVAudioSessionPortBluetoothA2DP] ||
                 [type isEqual:AVAudioSessionPortBluetoothHFP]) out.transport = kAudioDeviceTransportTypeBluetooth;
        else if ([type isEqual:AVAudioSessionPortBluetoothLE]) out.transport = kAudioDeviceTransportTypeBluetoothLE;
        else if ([type isEqual:AVAudioSessionPortUSBAudio]) out.transport = kAudioDeviceTransportTypeUSB;
        else if ([type isEqual:AVAudioSessionPortAirPlay]) out.transport = kAudioDeviceTransportTypeAirPlay;
        else if ([type isEqual:AVAudioSessionPortHDMI]) out.transport = kAudioDeviceTransportTypeHDMI;
        return out;
    }
}
#endif

static OSStatus trace(UInt32 selector, OSStatus status) {
    char text[5] = {0};
    for (unsigned i = 0; i < 4; ++i) {
        UInt8 c = (UInt8)(selector >> (24 - i*8));
        text[i] = c >= 32 && c < 127 ? (char)c : '.';
    }
    fprintf(stderr,"FMAUDIO %.4s %d\n",text,(int)status);
    return status;
}

typedef struct { UInt32 *size; void *data; Boolean info; } Reply;
static OSStatus put(Reply r, const void *data, UInt32 bytes) {
    if (!r.info) {
        if (!r.size || *r.size < bytes || (bytes && !r.data))
            return kAudioHardwareBadPropertySizeError;
        if (bytes) memcpy(r.data,data,bytes);
    }
    if (r.size) *r.size = bytes;
    return noErr;
}
static OSStatus number(Reply r, UInt32 value) { return put(r,&value,sizeof(value)); }
static OSStatus stringValue(Reply r, CFStringRef value) {
    OSStatus status = put(r,&value,sizeof(value));
    if (!status && !r.info) CFRetain(value);
    return status;
}
static OSStatus hardware(UInt32 key, Reply r) {
    if (key == 'dIn ') return number(r,kAudioObjectUnknown);
    Output o = currentOutput();
    UInt32 output = o.present ? FMOutput : kAudioObjectUnknown;
    switch (key) {
        case 'dev#': return put(r,&output,o.present ? sizeof(output) : 0);
        case 'dOut': case 'sOut': return number(r,output);
        default: return kAudioHardwareUnknownPropertyError;
    }
}
static OSStatus device(UInt32 dev, UInt32 channel, Boolean input, UInt32 key, Reply r) {
    if (dev != FMOutput) return kAudioHardwareBadDeviceError;
    Output o = currentOutput();
    if (key == 'livn') return number(r,o.present);
    if (!o.present) return kAudioHardwareBadDeviceError;
    if (channel > o.channels) return kAudioHardwareUnknownPropertyError;
    if (key == 'dflt' || key == 'sflt') return number(r,!input);
    if (key == 'stm#') {
        UInt32 stream = FMStream;
        return put(r,&stream,input ? 0 : sizeof(stream));
    }
    if (key == 'slay') {
        AudioBufferList list = {0};
        if (input) return put(r,&list,offsetof(AudioBufferList,mBuffers));
        if (!o.channels) return kAudioHardwareNotReadyError;
        list.mNumberBuffers = 1;
        list.mBuffers[0].mNumberChannels = o.channels;
        return put(r,&list,sizeof(list));
    }
    if (input) return kAudioHardwareUnknownPropertyError;
    switch (key) {
        case 'name': return put(r,"iPad audio output",sizeof("iPad audio output"));
        case 'lnam': case 'lmod': return stringValue(r,CFSTR("iPad audio output"));
        case 'uid ': case 'muid': return stringValue(r,CFSTR("iPad.current-output"));
        case 'tran': return number(r,o.transport);
        case 'hidn': case 'saft': return number(r,0);
        case 'ltnc': return number(r,o.latency);
        case 'dch2': {
            if (o.channels < 2) return kAudioHardwareUnknownPropertyError;
            UInt32 stereo[] = {1,2};
            return put(r,stereo,sizeof(stereo));
        }
        case 'nsrt': case 'asrt':
            return o.rate ? put(r,&o.rate,sizeof(o.rate)) : kAudioHardwareNotReadyError;
        case 'nsr#': case 'fsz#': {
            Float64 value = key == 'nsr#' ? o.rate : o.frames;
            AudioValueRange range = {value,value};
            return value ? put(r,&range,sizeof(range)) : kAudioHardwareNotReadyError;
        }
        case 'fsiz': return o.frames ? number(r,o.frames) : kAudioHardwareNotReadyError;
        case 'bsiz': {
            uint64_t bytes = (uint64_t)o.frames * o.channels * sizeof(Float32);
            return bytes && bytes <= UINT32_MAX ? number(r,(UInt32)bytes) : kAudioHardwareNotReadyError;
        }
        case 'sfmt': case 'sfm#': {
            if (!o.rate || !o.channels) return kAudioHardwareNotReadyError;
            UInt32 stride = o.channels * sizeof(Float32);
            AudioStreamBasicDescription fmt = {
                .mSampleRate = o.rate, .mFormatID = kAudioFormatLinearPCM,
                .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
                .mBytesPerPacket = stride, .mFramesPerPacket = 1, .mBytesPerFrame = stride,
                .mChannelsPerFrame = o.channels, .mBitsPerChannel = 32
            };
            return put(r,&fmt,sizeof(fmt));
        }
        default: return kAudioHardwareUnknownPropertyError;
    }
}

#define EXPORT __attribute__((visibility("default"))) OSStatus
EXPORT AudioHardwareGetPropertyInfo(UInt32 key, UInt32 *size, Boolean *writable) {
    if (writable) *writable = false;
    return trace(key,hardware(key,(Reply){size,NULL,true}));
}
EXPORT AudioHardwareGetProperty(UInt32 key, UInt32 *size, void *data) {
    return trace(key,hardware(key,(Reply){size,data,false}));
}
EXPORT AudioDeviceGetPropertyInfo(UInt32 dev, UInt32 channel, Boolean input, UInt32 key,
                                  UInt32 *size, Boolean *writable) {
    if (writable) *writable = false;
    return trace(key,device(dev,channel,input,key,(Reply){size,NULL,true}));
}
EXPORT AudioDeviceGetProperty(UInt32 dev, UInt32 channel, Boolean input, UInt32 key,
                              UInt32 *size, void *data) {
    return trace(key,device(dev,channel,input,key,(Reply){size,data,false}));
}
EXPORT AudioDeviceSetProperty(UInt32 dev, const AudioTimeStamp *when, UInt32 channel,
                              Boolean input, UInt32 key, UInt32 size, const void *data) {
    (void)when;
    // Accept only exact, already-satisfied requests. Never alter route or preferences.
    if (key != 'nsrt' && key != 'fsiz' && key != 'bsiz' && key != 'sfmt')
        return trace(key,kAudioHardwareUnsupportedOperationError);
    unsigned char current[sizeof(AudioStreamBasicDescription)];
    UInt32 n = sizeof(current);
    OSStatus s = device(dev,channel,input,key,(Reply){&n,current,false});
    if (!s && (!data || n != size)) s = kAudioHardwareBadPropertySizeError;
    if (!s && memcmp(current,data,n)) s = kAudioHardwareUnsupportedOperationError;
    return trace(key,s);
}
EXPORT AudioHardwareAddPropertyListener(UInt32 key, OSStatus (*proc)(UInt32,void *), void *context) {
    // No lifetime-safe unregister operation is imported. Do not retain a client pointer.
    (void)proc; (void)context;
    return trace(key,kAudioHardwareUnsupportedOperationError);
}
