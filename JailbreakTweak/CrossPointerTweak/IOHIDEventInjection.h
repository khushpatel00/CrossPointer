//
//  IOHIDEventInjection.h
//  CrossPointer Jailbreak Tweak
//
//  System-wide input injection using IOHIDEventSystemClient
//

#import <Foundation/Foundation.h>
#import <IOKit/hid/IOHIDEventSystemClient.h>
#import <IOKit/hid/IOHIDEventServiceClient.h>
#import <IOKit/hid/IOHIDEventTypes.h>

NS_ASSUME_NONNULL_BEGIN

@interface IOHIDEventInjection : NSObject

@property (nonatomic, assign, readonly) BOOL isActive;

- (void)activate;
- (void)deactivate;
- (void)setInputEnabled:(BOOL)enabled;
- (void)setMacScreenDimensions:(uint16_t)width height:(uint16_t)height;

// Mouse events
- (void)injectMouseMoveToPoint:(CGPoint)point deltaX:(int16_t)deltaX deltaY:(int16_t)deltaY;
- (void)injectMouseButton:(uint8_t)button pressed:(BOOL)pressed atPoint:(CGPoint)point;
- (void)injectScrollDeltaX:(int16_t)deltaX deltaY:(int16_t)deltaY atPoint:(CGPoint)point isMomentum:(BOOL)isMomentum;

// Keyboard events
- (void)injectKeyEvent:(uint16_t)keyCode pressed:(BOOL)pressed modifiers:(uint32_t)modifiers;
- (void)injectModifiersChanged:(uint32_t)modifiers;

@end

NS_ASSUME_NONNULL_END
