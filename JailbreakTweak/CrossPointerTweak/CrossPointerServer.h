//
//  CrossPointerServer.h
//  CrossPointer Jailbreak Tweak
//
//  Local loopback IPC server (127.0.0.1:27016) receiving input events
//  forwarded from CrossPointerPad.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

#define CP_IPC_PORT 27016
#define CP_IPC_MAGIC 0xC9

typedef NS_ENUM(uint8_t, CPIPCCommand) {
    CPIPCCommandSetActive = 0x01,
    CPIPCCommandInputEvent = 0x02,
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

typedef struct __attribute__((packed)) {
    uint8_t eventType;
    uint8_t button;
    uint16_t x;
    uint16_t y;
    int16_t deltaX;
    int16_t deltaY;
    uint32_t modifiers;
    uint16_t keyCode;
    uint16_t reserved;
} CPInputEventPayload;

@interface CrossPointerServer : NSObject

+ (instancetype)sharedInstance;

@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) BOOL isInputActive;

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
