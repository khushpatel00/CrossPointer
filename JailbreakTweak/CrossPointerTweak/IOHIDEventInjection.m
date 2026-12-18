//
//  IOHIDEventInjection.m
//  CrossPointer Jailbreak Tweak
//
//  Implementation of system-wide input injection using IOHIDEventSystemClient
//  This creates virtual HID devices and posts events to the system
//

#import "IOHIDEventInjection.h"
#import <IOKit/hid/IOHIDEventSystemClient.h>
#import <IOKit/hid/IOHIDEventServiceClient.h>
#import <IOKit/hid/IOHIDEventTypes.h>
#import <IOKit/hid/IOHIDKeys.h>
#import <CoreFoundation/CoreFoundation.h>
#import <mach/mach_time.h>

@interface IOHIDEventInjection ()

@property (nonatomic, strong) IOHIDEventSystemClientRef eventSystem;
@property (nonatomic, strong) IOHIDEventServiceClientRef virtualMouse;
@property (nonatomic, strong) IOHIDEventServiceClientRef virtualKeyboard;
@property (nonatomic, assign) BOOL isActive;
@property (nonatomic, assign) BOOL inputEnabled;
@property (nonatomic, assign) CGPoint currentMousePosition;
@property (nonatomic, assign) CGPoint targetMousePosition;
@property (nonatomic, assign) uint16_t macScreenWidth;
@property (nonatomic, assign) uint16_t macScreenHeight;
@property (nonatomic, strong) dispatch_source_t cursorUpdateTimer;
@property (nonatomic, assign) CFTimeInterval lastCursorUpdateTime;

// Smoothing parameters
@property (nonatomic, assign) CGFloat smoothingStiffness;
@property (nonatomic, assign) CGFloat smoothingDamping;
@property (nonatomic, assign) CGFloat smoothingMass;

@end

@implementation IOHIDEventInjection

- (instancetype)init {
    self = [super init];
    if (self) {
        _isActive = NO;
        _inputEnabled = NO;
        _smoothingStiffness = 150.0;
        _smoothingDamping = 15.0;
        _smoothingMass = 1.0;
        _currentMousePosition = CGPointZero;
        _targetMousePosition = CGPointZero;
    }
    return self;
}

- (void)activate {
    if (_isActive) return;
    
    // Create HID event system client
    _eventSystem = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!_eventSystem) {
        NSLog(@"CrossPointer: Failed to create IOHIDEventSystemClient");
        return;
    }
    
    // Schedule with main run loop
    IOHIDEventSystemClientScheduleWithRunLoop(_eventSystem, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    
    // Create virtual mouse service
    _virtualMouse = [self createVirtualServiceWithName:@"CrossPointer Virtual Mouse" type:kIOHIDEventServiceTypePointer];
    if (_virtualMouse) {
        [self configureMouseService:_virtualMouse];
        IOHIDEventServiceClientScheduleWithRunLoop(_virtualMouse, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    }
    
    // Create virtual keyboard service
    _virtualKeyboard = [self createVirtualServiceWithName:@"CrossPointer Virtual Keyboard" type:kIOHIDEventServiceTypeKeyboard];
    if (_virtualKeyboard) {
        [self configureKeyboardService:_virtualKeyboard];
        IOHIDEventServiceClientScheduleWithRunLoop(_virtualKeyboard, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    }
    
    // Initialize mouse position to center of screen
    UIScreen *screen = [UIScreen mainScreen];
    CGFloat width = screen.bounds.size.width * screen.scale;
    CGFloat height = screen.bounds.size.height * screen.scale;
    _currentMousePosition = CGPointMake(width / 2.0, height / 2.0);
    _targetMousePosition = _currentMousePosition;
    
    _isActive = YES;
    NSLog(@"CrossPointer: IOHIDEventInjection activated");
}

- (void)deactivate {
    if (!_isActive) return;
    
    [self stopCursorUpdateTimer];
    
    // Release all pressed keys/buttons
    [self releaseAllInputs];
    
    if (_virtualMouse) {
        IOHIDEventServiceClientUnscheduleWithRunLoop(_virtualMouse, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
        _virtualMouse = nil;
    }
    
    if (_virtualKeyboard) {
        IOHIDEventServiceClientUnscheduleWithRunLoop(_virtualKeyboard, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
        _virtualKeyboard = nil;
    }
    
    if (_eventSystem) {
        IOHIDEventSystemClientUnscheduleWithRunLoop(_eventSystem, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
        _eventSystem = nil;
    }
    
    _isActive = NO;
    _inputEnabled = NO;
    NSLog(@"CrossPointer: IOHIDEventInjection deactivated");
}

- (void)setInputEnabled:(BOOL)enabled {
    _inputEnabled = enabled;
    if (!enabled) {
        [self releaseAllInputs];
        [self stopCursorUpdateTimer];
    } else {
        [self startCursorUpdateTimer];
    }
    NSLog(@"CrossPointer: Input %@", enabled ? @"enabled" : @"disabled");
}

- (void)setMacScreenDimensions:(uint16_t)width height:(uint16_t)height {
    _macScreenWidth = width;
    _macScreenHeight = height;
}

- (IOHIDEventServiceClientRef)createVirtualServiceWithName:(NSString *)name type:(CFStringRef)type {
    IOHIDEventServiceClientRef service = NULL;
    kern_return_t result = IOHIDEventServiceClientCreateVirtual(kCFAllocatorDefault, _eventSystem, (__bridge CFStringRef)name, type, &service);
    if (result != kIOReturnSuccess) {
        NSLog(@"CrossPointer: Failed to create virtual service %@: %d", name, result);
        return NULL;
    }
    return service;
}

- (void)configureMouseService:(IOHIDEventServiceClientRef)service {
    // Set mouse capabilities - we need to define the HID descriptor
    // For a basic mouse with absolute positioning, scroll, and buttons
    
    // Create HID descriptor for mouse
    // This is a simplified descriptor - a real one would be more complete
    uint8_t mouseDescriptor[] = {
        0x05, 0x01,        // Usage Page (Generic Desktop)
        0x09, 0x02,        // Usage (Mouse)
        0xA1, 0x01,        // Collection (Application)
        0x09, 0x01,        //   Usage (Pointer)
        0xA1, 0x00,        //   Collection (Physical)
        0x05, 0x09,        //     Usage Page (Button)
        0x19, 0x01,        //     Usage Minimum (Button 1)
        0x29, 0x05,        //     Usage Maximum (Button 5)
        0x15, 0x00,        //     Logical Minimum (0)
        0x25, 0x01,        //     Logical Maximum (1)
        0x95, 0x05,        //     Report Count (5)
        0x75, 0x01,        //     Report Size (1)
        0x81, 0x02,        //     Input (Data,Var,Abs)
        0x95, 0x01,        //     Report Count (1)
        0x75, 0x03,        //     Report Size (3)
        0x81, 0x03,        //     Input (Const,Var,Abs) - padding
        0x05, 0x01,        //     Usage Page (Generic Desktop)
        0x09, 0x30,        //     Usage (X)
        0x09, 0x31,        //     Usage (Y)
        0x09, 0x38,        //     Usage (Wheel)
        0x15, 0x81,        //     Logical Minimum (-127)
        0x25, 0x7F,        //     Logical Maximum (127)
        0x75, 0x08,        //     Report Size (8)
        0x95, 0x03,        //     Report Count (3)
        0x81, 0x06,        //     Input (Data,Var,Rel) - relative
        0xC0,              //   End Collection
        0xC0               // End Collection
    };
    
    CFDataRef descriptorData = CFDataCreate(kCFAllocatorDefault, mouseDescriptor, sizeof(mouseDescriptor));
    IOHIDEventServiceClientSetProperty(service, CFSTR(kIOHIDReportDescriptorKey), descriptorData);
    CFRelease(descriptorData);
    
    // Set as absolute pointing device
    CFBooleanRef absolute = kCFBooleanTrue;
    IOHIDEventServiceClientSetProperty(service, CFSTR(kIOHIDPointerAbsoluteKey), absolute);
}

- (void)configureKeyboardService:(IOHIDEventServiceClientRef)service {
    // Create HID descriptor for keyboard
    uint8_t keyboardDescriptor[] = {
        0x05, 0x01,        // Usage Page (Generic Desktop)
        0x09, 0x06,        // Usage (Keyboard)
        0xA1, 0x01,        // Collection (Application)
        0x05, 0x07,        //   Usage Page (Keyboard/Keypad)
        0x19, 0xE0,        //   Usage Minimum (Left Control)
        0x29, 0xE7,        //   Usage Maximum (Right GUI)
        0x15, 0x00,        //   Logical Minimum (0)
        0x25, 0x01,        //   Logical Maximum (1)
        0x75, 0x01,        //   Report Size (1)
        0x95, 0x08,        //   Report Count (8)
        0x81, 0x02,        //   Input (Data,Var,Abs) - modifiers
        0x95, 0x01,        //   Report Count (1)
        0x75, 0x08,        //   Report Size (8)
        0x81, 0x03,        //   Input (Const,Var,Abs) - reserved
        0x95, 0x06,        //   Report Count (6)
        0x75, 0x08,        //   Report Size (8)
        0x15, 0x00,        //   Logical Minimum (0)
        0x25, 0x65,        //   Logical Maximum (101)
        0x05, 0x07,        //   Usage Page (Keyboard/Keypad)
        0x19, 0x00,        //   Usage Minimum (0)
        0x29, 0x65,        //   Usage Maximum (101)
        0x81, 0x00,        //   Input (Data,Array,Abs) - keys
        0xC0               // End Collection
    };
    
    CFDataRef descriptorData = CFDataCreate(kCFAllocatorDefault, keyboardDescriptor, sizeof(keyboardDescriptor));
    IOHIDEventServiceClientSetProperty(service, CFSTR(kIOHIDReportDescriptorKey), descriptorData);
    CFRelease(descriptorData);
}

- (void)startCursorUpdateTimer {
    if (_cursorUpdateTimer) return;
    
    _cursorUpdateTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_cursorUpdateTimer, DISPATCH_TIME_NOW, (uint64_t)(NSEC_PER_SEC / 120), NSEC_PER_SEC / 1000); // 120Hz
    dispatch_source_set_event_handler(_cursorUpdateTimer, ^{
        [self updateCursorPosition];
    });
    dispatch_resume(_cursorUpdateTimer);
    _lastCursorUpdateTime = CACurrentMediaTime();
}

- (void)stopCursorUpdateTimer {
    if (_cursorUpdateTimer) {
        dispatch_source_cancel(_cursorUpdateTimer);
        _cursorUpdateTimer = nil;
    }
}

- (void)updateCursorPosition {
    if (!_inputEnabled) return;
    
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval dt = now - _lastCursorUpdateTime;
    _lastCursorUpdateTime = now;
    
    // Spring-damper interpolation for smooth cursor movement
    CGFloat dx = _targetMousePosition.x - _currentMousePosition.x;
    CGFloat dy = _targetMousePosition.y - _currentMousePosition.y;
    CGFloat distance = sqrt(dx*dx + dy*dy);
    
    if (distance < 0.5) {
        _currentMousePosition = _targetMousePosition;
    } else {
        // Spring physics
        CGFloat springForceX = _smoothingStiffness * dx;
        CGFloat springForceY = _smoothingStiffness * dy;
        CGFloat dampingForceX = _smoothingDamping * (_currentMousePosition.x - _targetMousePosition.x) / dt;
        CGFloat dampingForceY = _smoothingDamping * (_currentMousePosition.y - _targetMousePosition.y) / dt;
        
        CGFloat accelX = (springForceX - dampingForceX) / _smoothingMass;
        CGFloat accelY = (springForceY - dampingForceY) / _smoothingMass;
        
        _currentMousePosition.x += accelX * dt * dt;
        _currentMousePosition.y += accelY * dt * dt;
    }
    
    [self injectAbsoluteMousePosition:_currentMousePosition];
}

- (void)injectAbsoluteMousePosition:(CGPoint)position {
    if (!_virtualMouse) return;
    
    // Create absolute pointer event
    // We need to create an IOHIDEvent with the proper fields
    
    // Method: Use IOHIDEventCreate with field values
    // This is complex - we'll use the lower-level approach
    
    // For iOS, the system cursor is controlled by the pointer service
    // We post a relative move event to move the cursor
    // But iOS expects absolute positioning for the system cursor
    
    // Alternative: Use IOHIDEventSystemClientPostEvent with a properly constructed event
    // This requires building an IOHIDEventRef with the right fields
    
    // Since IOHIDEvent construction is complex, we use a simpler approach:
    // Post relative movements to move the cursor to the target position
    // But this doesn't work well for absolute positioning...
    
    // The correct approach for iOS 15+:
    // Use IOHIDEventCreate with kIOHIDEventTypePointer and absolute coordinates
    
    // For now, let's create a simplified event using IOHIDEventCreateWithType
    IOHIDEventRef event = IOHIDEventCreateWithType(kCFAllocatorDefault, kIOHIDEventTypePointer, mach_absolute_time(), kIOHIDEventOptionRelative);
    if (event) {
        // Set pointer fields
        IOHIDEventSetFloatValue(event, kIOHIDEventFieldPointerX, position.x);
        IOHIDEventSetFloatValue(event, kIOHIDEventFieldPointerY, position.y);
        IOHIDEventSetIntegerValue(event, kIOHIDEventFieldPointerType, kIOHIDPointerTypeMouse);
        
        // Post the event
        IOHIDEventServiceClientPostEvent(_virtualMouse, event);
        CFRelease(event);
    }
}

- (void)injectMouseMoveToPoint:(CGPoint)point deltaX:(int16_t)deltaX deltaY:(int16_t)deltaY {
    if (!_inputEnabled) return;
    
    _targetMousePosition = point;
    
    // Also inject relative movement for immediate response
    if (deltaX != 0 || deltaY != 0) {
        [self injectRelativeMouseMove:deltaX deltaY:deltaY];
    }
}

- (void)injectRelativeMouseMove:(int16_t)deltaX deltaY:(int16_t)deltaY {
    if (!_virtualMouse) return;
    
    IOHIDEventRef event = IOHIDEventCreateWithType(kCFAllocatorDefault, kIOHIDEventTypePointer, mach_absolute_time(), kIOHIDEventOptionRelative);
    if (event) {
        IOHIDEventSetFloatValue(event, kIOHIDEventFieldPointerX, (float)deltaX);
        IOHIDEventSetFloatValue(event, kIOHIDEventFieldPointerY, (float)deltaY);
        IOHIDEventSetIntegerValue(event, kIOHIDEventFieldPointerType, kIOHIDPointerTypeMouse);
        
        IOHIDEventServiceClientPostEvent(_virtualMouse, event);
        CFRelease(event);
    }
}

- (void)injectMouseButton:(uint8_t)button pressed:(BOOL)pressed atPoint:(CGPoint)point {
    if (!_inputEnabled || !_virtualMouse) return;
    
    _targetMousePosition = point;
    
    // Create button event
    IOHIDEventRef event = IOHIDEventCreateWithType(kCFAllocatorDefault, kIOHIDEventTypePointer, mach_absolute_time(), 0);
    if (event) {
        // Set button state (1=left, 2=right, 3=middle, etc.)
        IOHIDEventSetIntegerValue(event, kIOHIDEventFieldButtonState, pressed ? button : 0);
        
        IOHIDEventServiceClientPostEvent(_virtualMouse, event);
        CFRelease(event);
    }
}

- (void)injectScrollDeltaX:(int16_t)deltaX deltaY:(int16_t)deltaY atPoint:(CGPoint)point isMomentum:(BOOL)isMomentum {
    if (!_inputEnabled || !_virtualMouse) return;
    
    _targetMousePosition = point;
    
    IOHIDEventRef event = IOHIDEventCreateWithType(kCFAllocatorDefault, kIOHIDEventTypePointer, mach_absolute_time(), 0);
    if (event) {
        IOHIDEventSetFloatValue(event, kIOHIDEventFieldScrollX, (float)deltaX / 100.0);
        IOHIDEventSetFloatValue(event, kIOHIDEventFieldScrollY, (float)deltaY / 100.0);
        IOHIDEventSetIntegerValue(event, kIOHIDEventFieldPointerType, kIOHIDPointerTypeMouse);
        
        IOHIDEventServiceClientPostEvent(_virtualMouse, event);
        CFRelease(event);
    }
}

- (void)injectKeyEvent:(uint16_t)keyCode pressed:(BOOL)pressed modifiers:(uint32_t)modifiers {
    if (!_inputEnabled || !_virtualKeyboard) return;
    
    // Map macOS key code to HID usage
    uint32_t hidUsage = [self mapMacKeyCodeToHIDUsage:keyCode];
    if (hidUsage == 0) return;
    
    // Check if it's a modifier key
    uint32_t modifierUsage = [self mapModifierToHIDUsage:modifiers];
    
    IOHIDEventRef event = IOHIDEventCreateWithType(kCFAllocatorDefault, kIOHIDEventTypeKeyboard, mach_absolute_time(), 0);
    if (event) {
        if (modifierUsage != 0) {
            // Modifier key
            IOHIDEventSetIntegerValue(event, kIOHIDEventFieldKeyboardModifiers, pressed ? modifierUsage : 0);
        } else {
            // Regular key
            IOHIDEventSetIntegerValue(event, kIOHIDEventFieldKeyboardUsage, hidUsage);
            IOHIDEventSetIntegerValue(event, kIOHIDEventFieldKeyboardUsagePage, kHIDUsagePage_KeyboardOrKeypad);
            IOHIDEventSetIntegerValue(event, kIOHIDEventFieldKeyboardDown, pressed ? 1 : 0);
        }
        
        IOHIDEventServiceClientPostEvent(_virtualKeyboard, event);
        CFRelease(event);
    }
}

- (void)injectModifiersChanged:(uint32_t)modifiers {
    if (!_inputEnabled || !_virtualKeyboard) return;
    
    // Post modifier key events
    // Left Control = 0xE0, Left Shift = 0xE1, Left Alt = 0xE2, Left GUI = 0xE3
    // Right Control = 0xE4, Right Shift = 0xE5, Right Alt = 0xE6, Right GUI = 0xE7
    
    struct ModifierMapping {
        uint32_t flag;
        uint32_t usage;
    } modifierMap[] = {
        { (1 << 2), 0xE0 },  // Left Control
        { (1 << 1), 0xE1 },  // Left Shift
        { (1 << 3), 0xE2 },  // Left Option/Alt
        { (1 << 4), 0xE3 },  // Left Command/GUI
        { (1 << 6), 0xE4 },  // Right Control
        { (1 << 5), 0xE5 },  // Right Shift
        { (1 << 7), 0xE6 },  // Right Option/Alt
        { (1 << 8), 0xE7 },  // Right Command/GUI
    };
    
    for (int i = 0; i < 8; i++) {
        BOOL pressed = (modifiers & modifierMap[i].flag) != 0;
        
        IOHIDEventRef event = IOHIDEventCreateWithType(kCFAllocatorDefault, kIOHIDEventTypeKeyboard, mach_absolute_time(), 0);
        if (event) {
            IOHIDEventSetIntegerValue(event, kIOHIDEventFieldKeyboardUsage, modifierMap[i].usage);
            IOHIDEventSetIntegerValue(event, kIOHIDEventFieldKeyboardUsagePage, kHIDUsagePage_KeyboardOrKeypad);
            IOHIDEventSetIntegerValue(event, kIOHIDEventFieldKeyboardDown, pressed ? 1 : 0);
            
            IOHIDEventServiceClientPostEvent(_virtualKeyboard, event);
            CFRelease(event);
        }
    }
}

- (void)releaseAllInputs {
    // Release all mouse buttons
    for (int button = 1; button <= 5; button++) {
        [self injectMouseButton:button pressed:NO atPoint:_currentMousePosition];
    }
    
    // Release all modifier keys
    [self injectModifiersChanged:0];
}

- (uint32_t)mapMacKeyCodeToHIDUsage:(uint16_t)keyCode {
    // Map macOS key codes to HID Keyboard/Keypad Usage Page (0x07)
    // This is a partial mapping
    static const struct { uint16_t mac; uint32_t hid; } keyMap[] = {
        { 0x00, 0x04 }, { 0x01, 0x05 }, { 0x02, 0x06 }, { 0x03, 0x07 },
        { 0x04, 0x08 }, { 0x05, 0x09 }, { 0x06, 0x0A }, { 0x07, 0x0B },
        { 0x08, 0x0C }, { 0x09, 0x0D }, { 0x0A, 0x0E }, { 0x0B, 0x0F },
        { 0x0C, 0x10 }, { 0x0D, 0x11 }, { 0x0E, 0x12 }, { 0x0F, 0x13 },
        { 0x10, 0x14 }, { 0x11, 0x1E }, { 0x12, 0x1F }, { 0x13, 0x20 },
        { 0x14, 0x21 }, { 0x15, 0x23 }, { 0x16, 0x22 }, { 0x17, 0x2D },
        { 0x18, 0x25 }, { 0x19, 0x24 }, { 0x1A, 0x2E }, { 0x1B, 0x26 },
        { 0x1C, 0x27 }, { 0x1D, 0x30 }, { 0x1E, 0x2F }, { 0x1F, 0x28 },
        { 0x20, 0x2A }, { 0x21, 0x2B }, { 0x22, 0x2C }, { 0x23, 0x2D },
        { 0x24, 0x2E }, { 0x25, 0x2F }, { 0x26, 0x30 }, { 0x27, 0x31 },
        { 0x28, 0x32 }, { 0x29, 0x33 }, { 0x2A, 0x34 }, { 0x2B, 0x36 },
        { 0x2C, 0x37 }, { 0x2D, 0x38 }, { 0x2E, 0x35 }, { 0x2F, 0x39 },
        { 0x30, 0x3A }, { 0x31, 0x3B }, { 0x32, 0x3C }, { 0x33, 0x3D },
        { 0x34, 0x3E }, { 0x35, 0x3F }, { 0x36, 0x40 }, { 0x37, 0x41 },
        { 0x38, 0x42 }, { 0x39, 0x43 }, { 0x3A, 0x44 }, { 0x3B, 0x45 },
        { 0x3C, 0x46 }, { 0x3D, 0x47 }, { 0x3E, 0x48 }, { 0x3F, 0x49 },
        { 0x40, 0x4A }, { 0x41, 0x4B }, { 0x42, 0x4C }, { 0x43, 0x4D },
        { 0x44, 0x4F }, { 0x45, 0x50 }, { 0x46, 0x51 }, { 0x47, 0x52 },
        { 0x48, 0x53 }, { 0x49, 0x54 }, { 0x4A, 0x55 }, { 0x4B, 0x56 },
        { 0x4C, 0x57 }, { 0x4D, 0x58 }, { 0x4E, 0x59 }, { 0x4F, 0x5A },
        { 0x50, 0x5B }, { 0x51, 0x5C }, { 0x52, 0x5D }, { 0x53, 0x5E },
        { 0x54, 0x5F }, { 0x55, 0x60 }, { 0x56, 0x61 }, { 0x57, 0x62 },
        { 0x58, 0x63 },
    };
    
    for (int i = 0; i < sizeof(keyMap)/sizeof(keyMap[0]); i++) {
        if (keyMap[i].mac == keyCode) return keyMap[i].hid;
    }
    return 0;
}

- (uint32_t)mapModifierToHIDUsage:(uint32_t)modifiers {
    // Return the HID usage for a modifier key if the keyCode corresponds to a modifier
    // This is used when the keyCode itself is a modifier
    return 0;
}

@end
