#import "MoonlightBridge.h"
#import "Limelight.h"

#include <arpa/inet.h>
#include <stdarg.h>

static __weak MoonlightBridge *gActiveBridge = nil;
static dispatch_queue_t gControlQueue = nil;

// MARK: - Video Callbacks

static int dr_setup(int videoFormat, int width, int height, int redrawRate, void *context, int drFlags) {
    MoonlightBridge *bridge = gActiveBridge;
    if (!bridge) return -1;
    RePadVideoCodec codec = (videoFormat & VIDEO_FORMAT_MASK_H265) ? RePadVideoCodecHEVC : RePadVideoCodecH264;
    [bridge.delegate moonlightDidSetupVideoWithCodec:codec width:width height:height fps:redrawRate];
    return 0;
}

static void dr_start(void) {}
static void dr_stop(void) {}
static void dr_cleanup(void) {}

static int dr_submit_decode_unit(PDECODE_UNIT decodeUnit) {
    MoonlightBridge *bridge = gActiveBridge;
    if (!bridge || !decodeUnit) return DR_OK;

    NSMutableData *frameData = [NSMutableData dataWithCapacity:(NSUInteger)decodeUnit->fullLength];
    PLENTRY entry = decodeUnit->bufferList;
    while (entry != NULL) {
        if (entry->data && entry->length > 0) {
            [frameData appendBytes:entry->data length:(NSUInteger)entry->length];
        }
        entry = entry->next;
    }

    BOOL isKey = (decodeUnit->frameType == FRAME_TYPE_IDR);
    BOOL ok = [bridge.delegate moonlightDidReceiveVideoAccessUnit:frameData
                                                       isKeyFrame:isKey
                                                      frameNumber:decodeUnit->frameNumber];
    return ok ? DR_OK : DR_NEED_IDR;
}

// MARK: - Connection Callbacks

static void cl_stage_starting(int stage) {
    MoonlightBridge *bridge = gActiveBridge;
    const char *name = LiGetStageName(stage);
    NSString *str = name ? [NSString stringWithUTF8String:name] : @"Connecting";
    [bridge.delegate moonlightDidUpdateStage:str];
}

static void cl_stage_complete(int stage) {}

static void cl_stage_failed(int stage, int errorCode) {
    MoonlightBridge *bridge = gActiveBridge;
    const char *name = LiGetStageName(stage);
    NSString *msg = [NSString stringWithFormat:@"Stage %s failed (code %d)", name ? name : "?", errorCode];
    [bridge.delegate moonlightDidDisconnectWithError:msg];
}

static void cl_connection_started(void) {
    MoonlightBridge *bridge = gActiveBridge;
    [bridge.delegate moonlightDidConnect];
}

static void cl_connection_terminated(int errorCode) {
    MoonlightBridge *bridge = gActiveBridge;
    NSString *msg = (errorCode == 0 || errorCode == ML_ERROR_GRACEFUL_TERMINATION)
        ? nil
        : [NSString stringWithFormat:@"Connection terminated (code %d)", errorCode];
    [bridge.delegate moonlightDidDisconnectWithError:msg];
}

static void cl_log_message(const char *format, ...) {
    MoonlightBridge *bridge = gActiveBridge;
    if (!bridge) return;
    char buf[1024];
    va_list args;
    va_start(args, format);
    vsnprintf(buf, sizeof(buf), format, args);
    va_end(args);
    NSString *str = [NSString stringWithUTF8String:buf];
    if (str) {
        [bridge.delegate moonlightDidLog:str];
    }
}

static void cl_connection_status_update(int connectionStatus) {}
static void cl_set_hdr_mode(bool enabled) {}

@interface MoonlightBridge ()
@property (nonatomic, assign) BOOL running;
@end

@implementation MoonlightBridge

- (instancetype)init {
    self = [super init];
    if (self) {
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            gControlQueue = dispatch_queue_create("com.repad.moonlight.lifecycle", DISPATCH_QUEUE_SERIAL);
        });
    }
    return self;
}

- (void)startStreamWithAddress:(NSString *)address
                    appVersion:(NSString *)appVersion
                    gfeVersion:(NSString *)gfeVersion
                rtspSessionUrl:(NSString *)rtspSessionUrl
        serverCodecModeSupport:(int)serverCodecModeSupport
                         width:(int)width
                        height:(int)height
                           fps:(int)fps
                       bitrate:(int)bitrateKbps
                       useHEVC:(BOOL)useHEVC
                      riKeyData:(NSData *)riKeyData
                       riKeyId:(int32_t)riKeyId {
    gActiveBridge = self;
    self.running = YES;

    dispatch_async(gControlQueue, ^{
        SERVER_INFORMATION serverInfo;
        LiInitializeServerInformation(&serverInfo);
        serverInfo.address = address.UTF8String;
        serverInfo.serverInfoAppVersion = appVersion.UTF8String;
        serverInfo.serverInfoGfeVersion = gfeVersion.UTF8String;
        serverInfo.rtspSessionUrl = rtspSessionUrl.UTF8String;
        serverInfo.serverCodecModeSupport = serverCodecModeSupport;

        STREAM_CONFIGURATION streamConfig;
        LiInitializeStreamConfiguration(&streamConfig);
        streamConfig.width = width;
        streamConfig.height = height;
        streamConfig.fps = fps;
        streamConfig.bitrate = bitrateKbps;
        streamConfig.packetSize = 1392;
        streamConfig.streamingRemotely = STREAM_CFG_LOCAL;
        streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
        streamConfig.supportedVideoFormats = useHEVC
            ? (VIDEO_FORMAT_H265 | VIDEO_FORMAT_H264)
            : VIDEO_FORMAT_H264;
        streamConfig.clientRefreshRateX100 = fps * 100;
        streamConfig.colorSpace = COLORSPACE_REC_709;
        streamConfig.colorRange = COLOR_RANGE_LIMITED;
        streamConfig.encryptionFlags = ENCFLG_NONE;

        if (riKeyData.length >= 16) {
            memcpy(streamConfig.remoteInputAesKey, riKeyData.bytes, 16);
        }
        uint32_t ivBe = htonl((uint32_t)riKeyId);
        memset(streamConfig.remoteInputAesIv, 0, 16);
        memcpy(streamConfig.remoteInputAesIv, &ivBe, sizeof(ivBe));

        CONNECTION_LISTENER_CALLBACKS clCallbacks;
        LiInitializeConnectionCallbacks(&clCallbacks);
        clCallbacks.stageStarting = cl_stage_starting;
        clCallbacks.stageComplete = cl_stage_complete;
        clCallbacks.stageFailed = cl_stage_failed;
        clCallbacks.connectionStarted = cl_connection_started;
        clCallbacks.connectionTerminated = cl_connection_terminated;
        clCallbacks.logMessage = cl_log_message;
        clCallbacks.connectionStatusUpdate = cl_connection_status_update;
        clCallbacks.setHdrMode = cl_set_hdr_mode;

        DECODER_RENDERER_CALLBACKS drCallbacks;
        LiInitializeVideoCallbacks(&drCallbacks);
        drCallbacks.setup = dr_setup;
        drCallbacks.start = dr_start;
        drCallbacks.stop = dr_stop;
        drCallbacks.cleanup = dr_cleanup;
        drCallbacks.submitDecodeUnit = dr_submit_decode_unit;
        drCallbacks.capabilities = CAPABILITY_DIRECT_SUBMIT;

        // Audio callbacks NULL for v0.1 (video + input focus; audio can be added right after)
        int err = LiStartConnection(&serverInfo, &streamConfig, &clCallbacks, &drCallbacks, NULL, NULL, 0, NULL, 0);
        if (err != 0) {
            self.running = NO;
            [self.delegate moonlightDidDisconnectWithError:[NSString stringWithFormat:@"LiStartConnection failed (%d)", err]];
        }
    });
}

- (void)stopStream {
    if (!self.running) return;
    self.running = NO;
    LiInterruptConnection();
    dispatch_async(gControlQueue, ^{
        LiStopConnection();
    });
}

- (void)sendMousePositionX:(int16_t)x y:(int16_t)y refWidth:(int16_t)refWidth refHeight:(int16_t)refHeight {
    if (!self.running) return;
    LiSendMousePositionEvent(x, y, refWidth, refHeight);
}

- (void)sendMouseMoveDeltaX:(int16_t)dx deltaY:(int16_t)dy {
    if (!self.running) return;
    LiSendMouseMoveEvent(dx, dy);
}

- (void)sendMouseButton:(int)button pressed:(BOOL)pressed {
    if (!self.running) return;
    LiSendMouseButtonEvent(pressed ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, button);
}

- (void)sendScrollHighRes:(int16_t)distance {
    if (!self.running) return;
    LiSendHighResScrollEvent(distance);
}

- (void)sendKeyCode:(uint16_t)vkCode pressed:(BOOL)pressed modifiers:(uint8_t)modifiers {
    if (!self.running) return;
    short code = (short)(0x8000 | (vkCode & 0xFF));
    LiSendKeyboardEvent(code, pressed ? KEY_ACTION_DOWN : KEY_ACTION_UP, (char)modifiers);
}

- (void)sendUtf8Text:(NSString *)text {
    if (!self.running || text.length == 0) return;
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    LiSendUtf8TextEvent((const char *)utf8.bytes, (unsigned int)utf8.length);
}

- (int)estimatedRttMs {
    if (!self.running) return -1;
    uint32_t rtt = 0, rttVar = 0;
    if (LiGetEstimatedRttInfo(&rtt, &rttVar)) {
        return (int)rtt;
    }
    return -1;
}

@end
