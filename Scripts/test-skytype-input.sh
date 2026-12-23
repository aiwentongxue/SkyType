#!/bin/bash
# Uses the actual WebRTC delegate protocol and the production Objective-C
# callbacks. Only Core Audio hardware and the other end of the call are fake.
set -euo pipefail
cd "$(dirname "$0")/.."
frameworks=".build/DerivedData/Build/Products/Release-iphoneos"
if [[ ! -f "$frameworks/WebRTC.framework/Headers/RTCAudioDevice.h" ]]; then
    echo "先运行 Scripts/build-skytype.sh 以准备 WebRTC 头文件。" >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/main.m" <<'OBJC'
// Test the app's real gate and binding logic without running any device I/O.
#import "SkydiveAudio.h"
#import <AVFoundation/AVFoundation.h>
#include <assert.h>
static int starts, stops, reads, deliveries, played;
static OSStatus startError;
static int fakeUnit;
#define kAudioUnitSubType_RemoteIO 1
#define AudioComponentFindNext(...) ((AudioComponent)&fakeUnit)
#define AudioComponentInstanceNew(c,u) ((*(u)=(AudioUnit)&fakeUnit),noErr)
#define AudioUnitSetProperty(...) noErr
#define AudioUnitInitialize(...) noErr
#define AudioOutputUnitStart(u) (++starts,startError)
#define AudioOutputUnitStop(u) (++stops)
#define AudioUnitUninitialize(u) ((void)0)
#define AudioComponentInstanceDispose(u) ((void)0)
#define AudioUnitRender(u,f,t,b,n,buf) (++reads,memset((buf)->mBuffers[0].mData,30,(n)*2),noErr)
@interface TestSession : NSObject
@property(readonly,class) TestSession *sharedInstance;
@property(readonly) NSString *category;
@property(readonly) double IOBufferDuration, inputLatency, outputLatency;
@end
@implementation TestSession
+ (TestSession *)sharedInstance { return nil; }
@end
#define AVAudioSession TestSession
#define AVAudioSessionCategoryRecord @"record"
#import "SkydiveAudio.m"
@interface Sink : NSObject<RTCAudioDeviceDelegate>
@end
@implementation Sink
- (double)preferredInputSampleRate { return 48000; }
- (double)preferredOutputSampleRate { return 48000; }
- (double)preferredInputIOBufferDuration { return 0.01; }
- (double)preferredOutputIOBufferDuration { return 0.01; }
- (void)notifyAudioInputInterrupted {}
- (void)notifyAudioOutputInterrupted {}
- (void)notifyAudioInputParametersChange {}
- (void)notifyAudioOutputParametersChange {}
- (void)dispatchAsync:(dispatch_block_t)b { b(); }
- (void)dispatchSync:(dispatch_block_t)b { b(); }
- (RTCAudioDeviceDeliverRecordedDataBlock)deliverRecordedData {
  return ^OSStatus(AudioUnitRenderActionFlags *f, const AudioTimeStamp *t, NSInteger bus, UInt32 n, const AudioBufferList *buf, void *ctx, RTCAudioDeviceRenderRecordedDataBlock render) {
    assert(n==480 && buf && buf->mBuffers[0].mDataByteSize==960);
    deliveries++;
    return noErr;
  };
}
- (RTCAudioDeviceGetPlayoutDataBlock)getPlayoutData {
  return ^OSStatus(AudioUnitRenderActionFlags *f, const AudioTimeStamp *t, NSInteger bus, UInt32 n, AudioBufferList *buf) { played++; return noErr; };
}
@end
static void tick(SkydiveAudio *d) {
    AudioTimeStamp t={0};
    AudioUnitRenderActionFlags f=0;
    int16_t out[480]={0};
    AudioBufferList b={ .mNumberBuffers=1,.mBuffers={{1,sizeof(out),out}} };
    capture((__bridge void *)d,&f,&t,1,480,NULL);
    playback((__bridge void *)d,&f,&t,0,480,&b);
}
int main(void) { @autoreleasepool {
    SkydiveAudio *d=[SkydiveAudio new];
    assert([d prepareCapture] && ![d prepareCapture]);
    tick(d);
    assert(!reads && !deliveries && !played && !d.inputFrames);
    assert([d initializeWithDelegate:[Sink new]]);
    assert([d startRecording] && [d startPlayout]);
    tick(d);
    assert(!reads && !deliveries && !played && !d.hasSignal);
    assert([d startCapture]);
    tick(d);
    assert(starts==1 && !stops && reads==1 && played==1 && deliveries==1);
    assert(d.hasSignal && d.inputFrames==480 && d.deliveredFrames==480);
    [d stopCapture]; tick(d);
    assert(stops==1 && !d.waveformSnapshot && deliveries==1 && reads==1 && played==1);
    assert([d startCapture]); tick(d);
    assert(starts==2 && deliveries==2);
    [d terminateDevice]; tick(d);
    assert(stops==2 && reads==2 && deliveries==2);
    startError=560557684;
    d=[SkydiveAudio new];
    assert(![d prepareCapture] && d.lastStatus==560557684);
    [d stopCapture]; tick(d);
    assert(starts==3 && stops==3 && reads==2 && deliveries==2);
    puts("PASS: one audio start, no pre-connection samples, recording/playback, stop, resume, teardown, denied activation");
} }
OBJC
xcrun --sdk macosx clang -fobjc-arc -fblocks -F"$frameworks" -IExamples/CellUseDemo -framework Foundation \
    "$tmp/main.m" -o "$tmp/check-input"
"$tmp/check-input"
