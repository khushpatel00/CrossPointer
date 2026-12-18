//
//  IOHIDEventInjection.m
//  CrossPointer Jailbreak Tweak
//
//  Dynamically resolves private IOKit HID event functions at runtime
//  so the tweak compiles cleanly against public iPhoneOS SDKs and
//  injects system-wide touch, scroll, and keyboard events on iPadOS 15.
//

#import "IOHIDEventInjection.h"
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <mach/mach_time.h>

// Opaque CoreFoundation/IOKit types
typedef void *IOHIDEventRef;
typedef void *IOHIDEventSystemClientRef;

// Dynamic function pointer typedefs
typedef IOHIDEventSystemClientRef (*CP_IOHIDEventSystemClientCreate)(CFAllocatorRef allocator);
typedef void (*CP_IOHIDEventSystemClientDispatchEvent)(IOHIDEventSystemClientRef client, IOHIDEventRef event);
typedef IOHIDEventRef (*CP_IOHIDEventCreateDigitizerFingerEvent)(
    CFAllocatorRef allocator,
    uint64_t timeStamp,
    uint32_t index,
    uint32_t identity,
    uint32_t eventMask,
    float x,
    float y,
    float z,
    float tipPressure,
    float twist,
    Boolean range,
    Boolean touch,
    uint32_t options
);
typedef IOHIDEventRef (*CP_IOHIDEventCreateScrollEvent)(
    CFAllocatorRef allocator,
    uint64_t timeStamp,
    float x,
    float y,
    float z,
    uint32_t options
);
typedef IOHIDEventRef (*CP_IOHIDEventCreateKeyboardEvent)(
    CFAllocatorRef allocator,
    uint64_t timeStamp,
    uint32_t usagePage,
    uint32_t usage,
    Boolean down,
    uint32_t options
);
typedef void (*CP_IOHIDEventSetSenderID)(IOHIDEventRef event, uint64_t senderID);

// Digitizer event masks (from IOHIDEventTypes.h)
static const uint32_t kCPDigitizerRange    = 1 << 0;
static const uint32_t kCPDigitizerTouch    = 1 << 1;
static const uint32_t kCPDigitizerPosition = 1 << 2;

static const uint32_t kCPKeyboardUsagePage = 0x07;
static const uint64_t kCPVirtualSenderID   = 0x0000000100000201ULL;

@interface IOHIDEventInjection ()

@property (nonatomic, assign) BOOL isActive;
@property (nonatomic, assign) BOOL inputEnabled;
@property (nonatomic, assign) BOOL isTouchDown;
@property (nonatomic, assign) CGPoint currentPoint;

@property (nonatomic, assign) IOHIDEventSystemClientRef eventSystem;
@property (nonatomic, assign) CP_IOHIDEventSystemClientCreate fnCreateClient;
@property (nonatomic, assign) CP_IOHIDEventSystemClientDispatchEvent fnDispatchEvent;
@property (nonatomic, assign) CP_IOHIDEventCreateDigitizerFingerEvent fnCreateFinger;
@property (nonatomic, assign) CP_IOHIDEventCreateScrollEvent fnCreateScroll;
@property (nonatomic, assign) CP_IOHIDEventCreateKeyboardEvent fnCreateKeyboard;
@property (nonatomic, assign) CP_IOHIDEventSetSenderID fnSetSenderID;

@property (nonatomic, strong) UIWindow *cursorWindow;
@property (nonatomic, strong) UIView *cursorView;

@end

@implementation IOHIDEventInjection

- (instancetype)init {
    self = [super init];
    if (self) {
        _currentPoint = CGPointMake(200, 200);
        [self loadIOKitSymbols];
    }
    return self;
}

- (void)loadIOKitSymbols {
    void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!iokit) {
        NSLog(@"[CrossPointerTweak] Failed to dlopen IOKit: %s", dlerror());
        return;
    }

    _fnCreateClient   = (CP_IOHIDEventSystemClientCreate)dlsym(iokit, "IOHIDEventSystemClientCreate");
    _fnDispatchEvent  = (CP_IOHIDEventSystemClientDispatchEvent)dlsym(iokit, "IOHIDEventSystemClientDispatchEvent");
    _fnCreateFinger   = (CP_IOHIDEventCreateDigitizerFingerEvent)dlsym(iokit, "IOHIDEventCreateDigitizerFingerEvent");
    _fnCreateScroll   = (CP_IOHIDEventCreateScrollEvent)dlsym(iokit, "IOHIDEventCreateScrollEvent");
    _fnCreateKeyboard = (CP_IOHIDEventCreateKeyboardEvent)dlsym(iokit, "IOHIDEventCreateKeyboardEvent");
    _fnSetSenderID    = (CP_IOHIDEventSetSenderID)dlsym(iokit, "IOHIDEventSetSenderID");

    NSLog(@"[CrossPointerTweak] IOKit symbols resolved: create=%d dispatch=%d finger=%d scroll=%d key=%d",
          _fnCreateClient != NULL,
          _fnDispatchEvent != NULL,
          _fnCreateFinger != NULL,
          _fnCreateScroll != NULL,
          _fnCreateKeyboard != NULL);
}

- (void)activate {
    if (_isActive) return;

    if (_fnCreateClient) {
        _eventSystem = _fnCreateClient(kCFAllocatorDefault);
    }

    [self setupCursorWindow];
    _isActive = YES;
}

- (void)deactivate {
    if (!_isActive) return;

    if (_isTouchDown) {
        [self sendTouchAtPoint:_currentPoint pressed:NO eventMask:kCPDigitizerTouch];
        _isTouchDown = NO;
    }

    _cursorWindow.hidden = YES;
    _cursorWindow = nil;
    _cursorView = nil;

    if (_eventSystem) {
        CFRelease((CFTypeRef)_eventSystem);
        _eventSystem = NULL;
    }

    _inputEnabled = NO;
    _isActive = NO;
}

- (void)setInputEnabled:(BOOL)enabled {
    _inputEnabled = enabled;
    if (!enabled && _isTouchDown) {
        [self sendTouchAtPoint:_currentPoint pressed:NO eventMask:kCPDigitizerTouch];
        _isTouchDown = NO;
    }

    if (!_cursorWindow) {
        [self setupCursorWindow];
    }
    _cursorWindow.hidden = !enabled;
}

- (void)setupCursorWindow {
    UIScreen *screen = [UIScreen mainScreen];
    if (!screen) return;

    _cursorWindow = [[UIWindow alloc] initWithFrame:screen.bounds];
    _cursorWindow.windowLevel = UIWindowLevelAlert + 1000.0;
    _cursorWindow.userInteractionEnabled = NO;
    _cursorWindow.backgroundColor = [UIColor clearColor];
    _cursorWindow.hidden = !_inputEnabled;

    UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 20, 20)];
    dot.backgroundColor = [UIColor colorWithWhite:0.25 alpha:0.65];
    dot.layer.cornerRadius = 10.0;
    dot.layer.borderWidth = 1.5;
    dot.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
    dot.center = [self pointInScreenPoints:_currentPoint];
    [_cursorWindow addSubview:dot];
    _cursorView = dot;
}

- (CGPoint)pointInScreenPoints:(CGPoint)pixelOrPoint {
    UIScreen *screen = [UIScreen mainScreen];
    CGFloat scale = screen.scale > 0 ? screen.scale : 1.0;
    CGSize bounds = screen.bounds.size;

    CGFloat x = pixelOrPoint.x / scale;
    CGFloat y = pixelOrPoint.y / scale;

    x = MAX(0, MIN(x, bounds.width - 1));
    y = MAX(0, MIN(y, bounds.height - 1));
    return CGPointMake(x, y);
}

- (void)updateCursorVisual:(CGPoint)point {
    if (!_cursorWindow) {
        [self setupCursorWindow];
    }
    if (_cursorWindow.hidden && _inputEnabled) {
        _cursorWindow.hidden = NO;
    }
    _cursorView.center = [self pointInScreenPoints:point];
}

- (void)injectMouseMoveToPoint:(CGPoint)point {
    _currentPoint = point;
    [self updateCursorVisual:point];

    if (_isTouchDown) {
        [self sendTouchAtPoint:point pressed:YES eventMask:kCPDigitizerPosition];
    }
}

- (void)injectMouseButton:(uint8_t)button pressed:(BOOL)pressed atPoint:(CGPoint)point {
    _currentPoint = point;
    [self updateCursorVisual:point];

    // Map primary button (left click) to touch down/up for universal iPadOS 15 interaction
    if (button == 0x01) {
        _isTouchDown = pressed;
        uint32_t mask = kCPDigitizerTouch | (pressed ? kCPDigitizerRange : 0);
        [self sendTouchAtPoint:point pressed:pressed eventMask:mask];
    }
}

- (void)injectScrollDeltaX:(int16_t)deltaX deltaY:(int16_t)deltaY atPoint:(CGPoint)point {
    _currentPoint = point;
    [self updateCursorVisual:point];

    if (!_eventSystem || !_fnCreateScroll || !_fnDispatchEvent) return;

    uint64_t ts = mach_absolute_time();
    float sx = (float)deltaX / 100.0f;
    float sy = (float)deltaY / 100.0f;
    IOHIDEventRef event = _fnCreateScroll(kCFAllocatorDefault, ts, sx, sy, 0.0f, 0);
    if (event) {
        if (_fnSetSenderID) _fnSetSenderID(event, kCPVirtualSenderID);
        _fnDispatchEvent(_eventSystem, event);
        CFRelease((CFTypeRef)event);
    }
}

- (void)injectKeyEvent:(uint16_t)macKeyCode pressed:(BOOL)pressed modifiers:(uint32_t)modifiers {
    if (!_eventSystem || !_fnCreateKeyboard || !_fnDispatchEvent) return;

    uint32_t usage = [self macKeyCodeToHIDUsage:macKeyCode];
    if (usage == 0) return;

    uint64_t ts = mach_absolute_time();
    IOHIDEventRef event = _fnCreateKeyboard(kCFAllocatorDefault, ts, kCPKeyboardUsagePage, usage, pressed, 0);
    if (event) {
        if (_fnSetSenderID) _fnSetSenderID(event, kCPVirtualSenderID);
        _fnDispatchEvent(_eventSystem, event);
        CFRelease((CFTypeRef)event);
    }
}

- (void)injectModifiersChanged:(uint32_t)modifiers {
    // Modifier key events are forwarded as keyDown/keyUp by MacInputManager
}

- (void)sendTouchAtPoint:(CGPoint)point pressed:(BOOL)pressed eventMask:(uint32_t)eventMask {
    if (!_eventSystem || !_fnCreateFinger || !_fnDispatchEvent) return;

    UIScreen *screen = [UIScreen mainScreen];
    CGFloat scale = screen.scale > 0 ? screen.scale : 1.0;
    CGFloat pixelW = MAX(1.0, screen.bounds.size.width * scale);
    CGFloat pixelH = MAX(1.0, screen.bounds.size.height * scale);

    float normX = (float)MAX(0.0, MIN(1.0, point.x / pixelW));
    float normY = (float)MAX(0.0, MIN(1.0, point.y / pixelH));

    uint64_t ts = mach_absolute_time();
    IOHIDEventRef event = _fnCreateFinger(
        kCFAllocatorDefault,
        ts,
        1, // index
        2, // identity
        eventMask,
        normX,
        normY,
        0.0f,
        pressed ? 1.0f : 0.0f,
        0.0f,
        pressed,
        pressed,
        0
    );

    if (event) {
        if (_fnSetSenderID) _fnSetSenderID(event, kCPVirtualSenderID);
        _fnDispatchEvent(_eventSystem, event);
        CFRelease((CFTypeRef)event);
    }
}

- (uint32_t)macKeyCodeToHIDUsage:(uint16_t)macKeyCode {
    switch (macKeyCode) {
        case 0: return 0x04;   // A
        case 11: return 0x05;  // B
        case 8: return 0x06;   // C
        case 2: return 0x07;   // D
        case 14: return 0x08;  // E
        case 3: return 0x09;   // F
        case 5: return 0x0A;   // G
        case 4: return 0x0B;   // H
        case 34: return 0x0C;  // I
        case 38: return 0x0D;  // J
        case 40: return 0x0E;  // K
        case 37: return 0x0F;  // L
        case 46: return 0x10;  // M
        case 45: return 0x11;  // N
        case 31: return 0x12;  // O
        case 35: return 0x13;  // P
        case 12: return 0x14;  // Q
        case 15: return 0x15;  // R
        case 1: return 0x16;   // S
        case 17: return 0x17;  // T
        case 32: return 0x18;  // U
        case 9: return 0x19;   // V
        case 13: return 0x1A;  // W
        case 7: return 0x1B;   // X
        case 16: return 0x1C;  // Y
        case 6: return 0x1D;   // Z
        case 18: return 0x1E;  // 1
        case 19: return 0x1F;  // 2
        case 20: return 0x20;  // 3
        case 21: return 0x21;  // 4
        case 23: return 0x22;  // 5
        case 22: return 0x23;  // 6
        case 26: return 0x24;  // 7
        case 28: return 0x25;  // 8
        case 25: return 0x26;  // 9
        case 29: return 0x27;  // 0
        case 36: return 0x28;  // Return
        case 53: return 0x29;  // Escape
        case 51: return 0x2A;  // Backspace
        case 48: return 0x2B;  // Tab
        case 49: return 0x2C;  // Space
        case 27: return 0x2D;  // -
        case 24: return 0x2E;  // =
        case 33: return 0x2F;  // [
        case 30: return 0x30;  // ]
        case 42: return 0x31;  // Backslash
        case 41: return 0x33;  // ;
        case 39: return 0x34;  // '
        case 50: return 0x35;  // `
        case 43: return 0x36;  // ,
        case 47: return 0x37;  // .
        case 44: return 0x38;  // /
        case 123: return 0x50; // Left Arrow
        case 124: return 0x4F; // Right Arrow
        case 125: return 0x51; // Down Arrow
        case 126: return 0x52; // Up Arrow
        case 57: return 0x39;  // Caps Lock
        case 56: return 0xE1;  // Left Shift
        case 60: return 0xE5;  // Right Shift
        case 59: return 0xE0;  // Left Control
        case 62: return 0xE4;  // Right Control
        case 58: return 0xE2;  // Left Option
        case 61: return 0xE6;  // Right Option
        case 55: return 0xE3;  // Left Command
        case 54: return 0xE7;  // Right Command
        default: return 0;
    }
}

@end
