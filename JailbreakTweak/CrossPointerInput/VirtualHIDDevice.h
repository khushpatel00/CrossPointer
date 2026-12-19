//
//  VirtualHIDDevice.h
//  CrossPointer Input Daemon (com.crosspointer.input)
//
//  Registers genuine virtual HID Mouse and Keyboard devices via IOHIDUserDevice
//  so iPadOS backboardd natively owns pointer rendering, acceleration,
//  hover, Dock activation, and orientation handling.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CPHIDBackendType) {
    CPHIDBackendNone = 0,
    CPHIDBackendVirtualUserDevice = 1,
    CPHIDBackendEventSystemFallback = 2,
};

@interface VirtualHIDDevice : NSObject

@property (nonatomic, readonly) CPHIDBackendType backendType;
@property (nonatomic, readonly) NSString *backendDescription;
@property (nonatomic, readonly) BOOL virtualMouseReady;
@property (nonatomic, readonly) BOOL virtualKeyboardReady;
@property (nonatomic, readonly, nullable) NSString *lastDiagnosticMessage;

- (BOOL)start;
- (void)stop;
- (void)releaseAllInputs;

// Pointer (relative HID deltas)
- (void)sendMouseDeltaX:(int16_t)dx deltaY:(int16_t)dy;
- (void)sendMouseButton:(uint8_t)buttonIndex pressed:(BOOL)pressed;
- (void)syncMouseButtonMask:(uint8_t)buttonMask;
- (void)sendScrollDeltaX:(int16_t)dx deltaY:(int16_t)dy;

// Keyboard
- (void)sendMacKeyCode:(uint16_t)macKeyCode pressed:(BOOL)pressed modifiers:(uint32_t)modifiers;
- (void)syncMacModifiers:(uint32_t)modifiers;

@end

NS_ASSUME_NONNULL_END
