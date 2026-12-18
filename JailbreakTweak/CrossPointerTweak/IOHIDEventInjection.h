//
//  IOHIDEventInjection.h
//  CrossPointer Jailbreak Tweak
//
//  System-wide input injection using dynamically resolved IOKit HID APIs
//  plus a floating cursor indicator window in SpringBoard.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface IOHIDEventInjection : NSObject

@property (nonatomic, readonly) BOOL isActive;
@property (nonatomic, readonly) BOOL inputEnabled;

- (void)activate;
- (void)deactivate;
- (void)setInputEnabled:(BOOL)enabled;

// Mouse / Pointer events (coordinates in screen points or pixels)
- (void)injectMouseMoveToPoint:(CGPoint)point;
- (void)injectMouseButton:(uint8_t)button pressed:(BOOL)pressed atPoint:(CGPoint)point;
- (void)injectScrollDeltaX:(int16_t)deltaX deltaY:(int16_t)deltaY atPoint:(CGPoint)point;

// Keyboard events
- (void)injectKeyEvent:(uint16_t)macKeyCode pressed:(BOOL)pressed modifiers:(uint32_t)modifiers;
- (void)injectModifiersChanged:(uint32_t)modifiers;

@end

NS_ASSUME_NONNULL_END
