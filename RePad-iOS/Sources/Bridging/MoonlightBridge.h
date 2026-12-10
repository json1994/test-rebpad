#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, RePadVideoCodec) {
    RePadVideoCodecH264 = 0,
    RePadVideoCodecHEVC = 1,
};

@protocol MoonlightBridgeDelegate <NSObject>
- (void)moonlightDidSetupVideoWithCodec:(RePadVideoCodec)codec width:(int)width height:(int)height fps:(int)fps;
- (BOOL)moonlightDidReceiveVideoAccessUnit:(NSData *)annexBData
                                isKeyFrame:(BOOL)isKeyFrame
                             frameNumber:(int)frameNumber;
- (void)moonlightDidUpdateStage:(NSString *)stageName;
- (void)moonlightDidConnect;
- (void)moonlightDidDisconnectWithError:(nullable NSString *)errorMessage;
- (void)moonlightDidLog:(NSString *)message;
@end

@interface MoonlightBridge : NSObject

@property (nonatomic, weak, nullable) id<MoonlightBridgeDelegate> delegate;

/// Start streaming connection asynchronously on a background queue.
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
                       riKeyId:(int32_t)riKeyId;

/// Stop streaming cleanly.
- (void)stopStream;

// Mouse & Keyboard input helpers
- (void)sendMousePositionX:(int16_t)x y:(int16_t)y refWidth:(int16_t)refWidth refHeight:(int16_t)refHeight;
- (void)sendMouseMoveDeltaX:(int16_t)dx deltaY:(int16_t)dy;
- (void)sendMouseButton:(int)button pressed:(BOOL)pressed;
- (void)sendScrollHighRes:(int16_t)distance;
- (void)sendKeyCode:(uint16_t)vkCode pressed:(BOOL)pressed modifiers:(uint8_t)modifiers;
- (void)sendUtf8Text:(NSString *)text;

/// Returns estimated network RTT in ms, or -1 if unavailable.
- (int)estimatedRttMs;

@end

NS_ASSUME_NONNULL_END
