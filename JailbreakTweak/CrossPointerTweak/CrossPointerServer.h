//
//  CrossPointerServer.h
//  CrossPointer Jailbreak Tweak
//
//  Server running on iPad to handle USB communication and input injection
//

#import <Foundation/Foundation.h>
#import <IOKit/hid/IOHIDEventSystemClient.h>
#import <IOKit/hid/IOHIDEventServiceClient.h>
#import <IOKit/hid/IOHIDEventTypes.h>
#import <Network/Network.h>

NS_ASSUME_NONNULL_BEGIN

// Protocol definitions (must match Mac side)
typedef NS_ENUM(uint8_t, CPMessageType) {
    CPMessageTypeHandshake = 0x01,
    CPMessageTypeHandshakeAck = 0x02,
    CPMessageTypeInputEvent = 0x10,
    CPMessageTypeCursorPosition = 0x11,
    CPMessageTypeKeyboardEvent = 0x12,
    CPMessageTypeScrollEvent = 0x13,
    CPMessageTypeOwnershipRequest = 0x20,
    CPMessageTypeOwnershipGrant = 0x21,
    CPMessageTypeOwnershipRelease = 0x22,
    CPMessageTypePing = 0xF0,
    CPMessageTypePong = 0xF1,
    CPMessageTypeDisconnect = 0xFF,
    CPMessageTypeError = 0xFE
};

typedef NS_ENUM(uint8_t, CPInputEventType) {
    CPInputEventTypeMouseMove = 0x01,
    CPInputEventTypeMouseDown = 0x02,
    CPInputEventTypeMouseUp = 0x03,
    CPInputEventTypeMouseDrag = 0x04,
    CPInputEventTypeScroll = 0x05,
    CPInputEventTypeKeyDown = 0x10,
    CPInputEventTypeKeyUp = 0x11,
    CPInputEventTypeModifiersChanged = 0x12
};

typedef NS_ENUM(uint8_t, CPMouseButton) {
    CPMouseButtonLeft = 0x01,
    CPMouseButtonRight = 0x02,
    CPMouseButtonMiddle = 0x03,
    CPMouseButton4 = 0x04,
    CPMouseButton5 = 0x05
};

typedef struct {
    uint8_t eventType;
    uint8_t button;
    uint16_t x;
    uint16_t y;
    int16_t deltaX;
    int16_t deltaY;
    uint32_t modifiers;
    uint16_t keyCode;
    uint16_t reserved;
} __attribute__((packed)) CPInputEventPayload;

@protocol CrossPointerServerDelegate <NSObject>
@optional
- (void)crossPointerServerDidConnect:(CrossPointerServer *)server;
- (void)crossPointerServerDidDisconnect:(CrossPointerServer *)server error:(NSError *)error;
- (void)crossPointerServer:(CrossPointerServer *)server ownershipChanged:(BOOL)ownedByMac;
@end

@interface CrossPointerServer : NSObject

+ (instancetype)sharedInstance;

@property (nonatomic, weak) id<CrossPointerServerDelegate> delegate;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) BOOL isInputActive;
@property (nonatomic, readonly) BOOL isConnected;

- (void)start;
- (void)stop;
- (void)sendHandshakeAck;
- (void)sendOwnershipGrant;
- (void)sendOwnershipRelease;
- (void)sendCursorPosition:(CGPoint)position;
- (void)sendPongWithSequence:(uint32_t)sequence;

@end

NS_ASSUME_NONNULL_END
