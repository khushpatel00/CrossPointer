//
//  VirtualHIDDevice.m
//  CrossPointer Input Daemon (com.crosspointer.input)
//
//  Primary: Genuine kernel-registered HID Mouse + Keyboard via IOHIDUserDevice.
//  Fallback: IOHIDEventSystemClient relative pointer + keyboard dispatch
//            (only if the iOS kernel rejects IOHIDUserDeviceCreate).
//

#import "VirtualHIDDevice.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <os/lock.h>

// Opaque IOKit types
typedef CFTypeRef IOHIDUserDeviceRef;
typedef CFTypeRef IOHIDEventSystemClientRef;
typedef CFTypeRef IOHIDEventRef;
typedef int32_t CP_IOReturn;
typedef double CP_IOHIDFloat; // __LP64__ on arm64

// IOHIDUserDevice symbols (IOKit.framework)
typedef IOHIDUserDeviceRef (*fn_IOHIDUserDeviceCreate)(CFAllocatorRef, CFDictionaryRef);
typedef IOHIDUserDeviceRef (*fn_IOHIDUserDeviceCreateWithProperties)(CFAllocatorRef, CFDictionaryRef, uint32_t);
typedef void (*fn_IOHIDUserDeviceSetDispatchQueue)(IOHIDUserDeviceRef, dispatch_queue_t);
typedef void (*fn_IOHIDUserDeviceActivate)(IOHIDUserDeviceRef);
typedef void (*fn_IOHIDUserDeviceCancel)(IOHIDUserDeviceRef);
typedef CP_IOReturn (*fn_IOHIDUserDeviceHandleReport)(IOHIDUserDeviceRef, const uint8_t *, CFIndex);
typedef CP_IOReturn (*fn_IOHIDUserDeviceHandleReportWithTimeStamp)(IOHIDUserDeviceRef, uint64_t, const uint8_t *, CFIndex);

// IOHIDEventSystemClient symbols (fallback only)
typedef IOHIDEventSystemClientRef (*fn_IOHIDEventSystemClientCreate)(CFAllocatorRef);
typedef void (*fn_IOHIDEventSystemClientDispatchEvent)(IOHIDEventSystemClientRef, IOHIDEventRef);
typedef IOHIDEventRef (*fn_IOHIDEventCreateRelativePointerEvent)(CFAllocatorRef, uint64_t, CP_IOHIDFloat, CP_IOHIDFloat, CP_IOHIDFloat, uint32_t);
typedef IOHIDEventRef (*fn_IOHIDEventCreateButtonEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t);
typedef IOHIDEventRef (*fn_IOHIDEventCreateScrollEvent)(CFAllocatorRef, uint64_t, CP_IOHIDFloat, CP_IOHIDFloat, CP_IOHIDFloat, uint32_t);
typedef IOHIDEventRef (*fn_IOHIDEventCreateKeyboardEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, Boolean, uint32_t);
typedef void (*fn_IOHIDEventSetSenderID)(IOHIDEventRef, uint64_t);

// USB HID Mouse Report Descriptor:
// 5 buttons (1 byte) + relative X/Y 16-bit signed (4 bytes) + Wheel 8-bit (1 byte) + AC Pan 8-bit (1 byte) = 7 bytes
static const uint8_t kVirtualMouseReportDescriptor[] = {
    0x05, 0x01,        // Usage Page (Generic Desktop)
    0x09, 0x02,        // Usage (Mouse)
    0xA1, 0x01,        // Collection (Application)
    0x09, 0x01,        //   Usage (Pointer)
    0xA1, 0x00,        //   Collection (Physical)
    // 5 Buttons
    0x05, 0x09,        //     Usage Page (Button)
    0x19, 0x01,        //     Usage Minimum (Button 1)
    0x29, 0x05,        //     Usage Maximum (Button 5)
    0x15, 0x00,        //     Logical Minimum (0)
    0x25, 0x01,        //     Logical Maximum (1)
    0x95, 0x05,        //     Report Count (5)
    0x75, 0x01,        //     Report Size (1)
    0x81, 0x02,        //     Input (Data,Var,Abs)
    // 3 bits padding
    0x95, 0x01,        //     Report Count (1)
    0x75, 0x03,        //     Report Size (3)
    0x81, 0x03,        //     Input (Const,Array,Abs)
    // Relative X, Y (-32767..32767)
    0x05, 0x01,        //     Usage Page (Generic Desktop)
    0x09, 0x30,        //     Usage (X)
    0x09, 0x31,        //     Usage (Y)
    0x16, 0x01, 0x80,  //     Logical Minimum (-32767)
    0x26, 0xFF, 0x7F,  //     Logical Maximum (32767)
    0x75, 0x10,        //     Report Size (16)
    0x95, 0x02,        //     Report Count (2)
    0x81, 0x06,        //     Input (Data,Var,Rel)
    // Vertical Wheel (-127..127)
    0x09, 0x38,        //     Usage (Wheel)
    0x15, 0x81,        //     Logical Minimum (-127)
    0x25, 0x7F,        //     Logical Maximum (127)
    0x75, 0x08,        //     Report Size (8)
    0x95, 0x01,        //     Report Count (1)
    0x81, 0x06,        //     Input (Data,Var,Rel)
    // Horizontal AC Pan (-127..127)
    0x05, 0x0C,        //     Usage Page (Consumer)
    0x0A, 0x38, 0x02,  //     Usage (AC Pan)
    0x15, 0x81,        //     Logical Minimum (-127)
    0x25, 0x7F,        //     Logical Maximum (127)
    0x75, 0x08,        //     Report Size (8)
    0x95, 0x01,        //     Report Count (1)
    0x81, 0x06,        //     Input (Data,Var,Rel)
    0xC0,              //   End Collection
    0xC0               // End Collection
};

// USB HID Standard Boot Keyboard Report Descriptor (8 bytes: modifiers, reserved, 6 keys)
static const uint8_t kVirtualKeyboardReportDescriptor[] = {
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
    0x81, 0x02,        //   Input (Data,Var,Abs)
    0x95, 0x01,        //   Report Count (1)
    0x75, 0x08,        //   Report Size (8)
    0x81, 0x03,        //   Input (Const,Array,Abs)
    0x95, 0x06,        //   Report Count (6)
    0x75, 0x08,        //   Report Size (8)
    0x15, 0x00,        //   Logical Minimum (0)
    0x26, 0xFF, 0x00,  //   Logical Maximum (255)
    0x05, 0x07,        //   Usage Page (Keyboard/Keypad)
    0x19, 0x00,        //   Usage Minimum (0)
    0x29, 0xFF,        //   Usage Maximum (255)
    0x81, 0x00,        //   Input (Data,Array)
    0xC0               // End Collection
};

typedef struct __attribute__((packed)) {
    uint8_t buttons;
    int16_t dx;
    int16_t dy;
    int8_t wheelY;
    int8_t wheelX;
} CPMouseHIDReport;

typedef struct __attribute__((packed)) {
    uint8_t modifiers;
    uint8_t reserved;
    uint8_t keys[6];
} CPKeyboardHIDReport;

static const uint64_t kCPFallbackSenderID = 0x0000000100000201ULL;

@interface VirtualHIDDevice () {
    fn_IOHIDUserDeviceCreate _fnUserDeviceCreate;
    fn_IOHIDUserDeviceCreateWithProperties _fnUserDeviceCreateWithProps;
    fn_IOHIDUserDeviceSetDispatchQueue _fnUserDeviceSetQueue;
    fn_IOHIDUserDeviceActivate _fnUserDeviceActivate;
    fn_IOHIDUserDeviceCancel _fnUserDeviceCancel;
    fn_IOHIDUserDeviceHandleReport _fnUserDeviceHandleReport;
    fn_IOHIDUserDeviceHandleReportWithTimeStamp _fnUserDeviceHandleReportTS;

    fn_IOHIDEventSystemClientCreate _fnEventClientCreate;
    fn_IOHIDEventSystemClientDispatchEvent _fnEventDispatch;
    fn_IOHIDEventCreateRelativePointerEvent _fnEventRelPointer;
    fn_IOHIDEventCreateButtonEvent _fnEventButton;
    fn_IOHIDEventCreateScrollEvent _fnEventScroll;
    fn_IOHIDEventCreateKeyboardEvent _fnEventKeyboard;
    fn_IOHIDEventSetSenderID _fnEventSetSenderID;

    IOHIDUserDeviceRef _virtualMouse;
    IOHIDUserDeviceRef _virtualKeyboard;
    IOHIDEventSystemClientRef _eventSystemClient;

    uint8_t _buttonMask;
    uint8_t _hidModifiers;
    uint8_t _pressedUsages[6];
    BOOL _usesNewActivationAPI;
    os_unfair_lock _lock;
}

@property (nonatomic, strong) dispatch_queue_t hidQueue;
@property (nonatomic, assign) CPHIDBackendType backendType;
@property (nonatomic, assign) BOOL virtualMouseReady;
@property (nonatomic, assign) BOOL virtualKeyboardReady;
@property (nonatomic, copy, nullable) NSString *lastDiagnosticMessage;

@end

@implementation VirtualHIDDevice

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _hidQueue = dispatch_queue_create("com.crosspointer.input.hid", DISPATCH_QUEUE_SERIAL);
        [self loadSymbols];
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)loadSymbols {
    void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!iokit) {
        self.lastDiagnosticMessage = [NSString stringWithFormat:@"dlopen IOKit failed: %s", dlerror()];
        return;
    }

    _fnUserDeviceCreate          = (fn_IOHIDUserDeviceCreate)dlsym(iokit, "IOHIDUserDeviceCreate");
    _fnUserDeviceCreateWithProps = (fn_IOHIDUserDeviceCreateWithProperties)dlsym(iokit, "IOHIDUserDeviceCreateWithProperties");
    _fnUserDeviceSetQueue        = (fn_IOHIDUserDeviceSetDispatchQueue)dlsym(iokit, "IOHIDUserDeviceSetDispatchQueue");
    _fnUserDeviceActivate        = (fn_IOHIDUserDeviceActivate)dlsym(iokit, "IOHIDUserDeviceActivate");
    _fnUserDeviceCancel          = (fn_IOHIDUserDeviceCancel)dlsym(iokit, "IOHIDUserDeviceCancel");
    _fnUserDeviceHandleReport    = (fn_IOHIDUserDeviceHandleReport)dlsym(iokit, "IOHIDUserDeviceHandleReport");
    _fnUserDeviceHandleReportTS  = (fn_IOHIDUserDeviceHandleReportWithTimeStamp)dlsym(iokit, "IOHIDUserDeviceHandleReportWithTimeStamp");

    _fnEventClientCreate         = (fn_IOHIDEventSystemClientCreate)dlsym(iokit, "IOHIDEventSystemClientCreate");
    _fnEventDispatch             = (fn_IOHIDEventSystemClientDispatchEvent)dlsym(iokit, "IOHIDEventSystemClientDispatchEvent");
    _fnEventRelPointer           = (fn_IOHIDEventCreateRelativePointerEvent)dlsym(iokit, "IOHIDEventCreateRelativePointerEvent");
    _fnEventButton               = (fn_IOHIDEventCreateButtonEvent)dlsym(iokit, "IOHIDEventCreateButtonEvent");
    _fnEventScroll               = (fn_IOHIDEventCreateScrollEvent)dlsym(iokit, "IOHIDEventCreateScrollEvent");
    _fnEventKeyboard             = (fn_IOHIDEventCreateKeyboardEvent)dlsym(iokit, "IOHIDEventCreateKeyboardEvent");
    _fnEventSetSenderID          = (fn_IOHIDEventSetSenderID)dlsym(iokit, "IOHIDEventSetSenderID");
}

- (NSString *)backendDescription {
    switch (self.backendType) {
        case CPHIDBackendVirtualUserDevice:
            return @"IOHIDUserDevice (Kernel Virtual HID)";
        case CPHIDBackendEventSystemFallback:
            return @"IOHIDEventSystemClient (Relative Pointer Fallback)";
        default:
            return @"Inactive";
    }
}

- (IOHIDUserDeviceRef)createVirtualDeviceWithName:(NSString *)name
                                        productID:(uint32_t)productID
                                      usagePage:(uint32_t)usagePage
                                          usage:(uint32_t)usage
                                 reportDescriptor:(const uint8_t *)desc
                                           length:(size_t)length {
    NSData *descData = [NSData dataWithBytes:desc length:length];
    NSDictionary *props = @{
        @"ReportDescriptor": descData,
        @"VendorID": @(0x1209),
        @"ProductID": @(productID),
        @"VersionNumber": @(0x0100),
        @"Manufacturer": @"CrossPointer",
        @"Product": name,
        @"Transport": @"USB",
        @"LocationID": @(0x43500000 + productID),
        @"PrimaryUsagePage": @(usagePage),
        @"PrimaryUsage": @(usage),
        @"HIDDefaultBehavior": @""
    };

    IOHIDUserDeviceRef dev = NULL;
    if (_fnUserDeviceCreateWithProps && _fnUserDeviceSetQueue && _fnUserDeviceActivate) {
        dev = _fnUserDeviceCreateWithProps(kCFAllocatorDefault, (__bridge CFDictionaryRef)props, 0);
        if (dev) {
            _fnUserDeviceSetQueue(dev, self.hidQueue);
            _fnUserDeviceActivate(dev);
            _usesNewActivationAPI = YES;
            return dev;
        }
    }

    if (_fnUserDeviceCreate) {
        dev = _fnUserDeviceCreate(kCFAllocatorDefault, (__bridge CFDictionaryRef)props);
        if (dev) {
            _usesNewActivationAPI = NO;
            return dev;
        }
    }

    return NULL;
}

- (BOOL)start {
    if (self.backendType != CPHIDBackendNone) return YES;

    // Tier 1: Attempt genuine virtual HID devices via IOHIDUserDevice
    _virtualMouse = [self createVirtualDeviceWithName:@"CrossPointer Virtual Mouse"
                                            productID:0x4351
                                            usagePage:0x01
                                                usage:0x02
                                     reportDescriptor:kVirtualMouseReportDescriptor
                                               length:sizeof(kVirtualMouseReportDescriptor)];

    _virtualKeyboard = [self createVirtualDeviceWithName:@"CrossPointer Virtual Keyboard"
                                               productID:0x4352
                                               usagePage:0x01
                                                   usage:0x06
                                        reportDescriptor:kVirtualKeyboardReportDescriptor
                                                  length:sizeof(kVirtualKeyboardReportDescriptor)];

    if (_virtualMouse != NULL) {
        self.virtualMouseReady = YES;
        self.virtualKeyboardReady = (_virtualKeyboard != NULL);
        self.backendType = CPHIDBackendVirtualUserDevice;
        self.lastDiagnosticMessage = [NSString stringWithFormat:@"Registered IOHIDUserDevice mouse=%d keyboard=%d",
                                      self.virtualMouseReady, self.virtualKeyboardReady];
        NSLog(@"[crosspointerd] %@", self.lastDiagnosticMessage);
        return YES;
    }

    // Tier 2: IOHIDUserDevice was rejected by the kernel -> fallback to IOHIDEventSystemClient
    if (_fnEventClientCreate && _fnEventDispatch) {
        _eventSystemClient = _fnEventClientCreate(kCFAllocatorDefault);
    }

    if (_eventSystemClient != NULL) {
        self.virtualMouseReady = (_fnEventRelPointer != NULL);
        self.virtualKeyboardReady = (_fnEventKeyboard != NULL);
        self.backendType = CPHIDBackendEventSystemFallback;
        self.lastDiagnosticMessage = @"IOHIDUserDeviceCreate returned NULL (kernel restricted IOHIDResource); using IOHIDEventSystemClient relative pointer dispatch";
        NSLog(@"[crosspointerd] %@", self.lastDiagnosticMessage);
        return YES;
    }

    self.backendType = CPHIDBackendNone;
    self.lastDiagnosticMessage = @"Failed to initialize both IOHIDUserDevice and IOHIDEventSystemClient";
    NSLog(@"[crosspointerd] ERROR: %@", self.lastDiagnosticMessage);
    return NO;
}

- (void)stop {
    [self releaseAllInputs];

    if (_virtualMouse) {
        if (_usesNewActivationAPI && _fnUserDeviceCancel) {
            _fnUserDeviceCancel(_virtualMouse);
        }
        CFRelease(_virtualMouse);
        _virtualMouse = NULL;
    }

    if (_virtualKeyboard) {
        if (_usesNewActivationAPI && _fnUserDeviceCancel) {
            _fnUserDeviceCancel(_virtualKeyboard);
        }
        CFRelease(_virtualKeyboard);
        _virtualKeyboard = NULL;
    }

    if (_eventSystemClient) {
        CFRelease(_eventSystemClient);
        _eventSystemClient = NULL;
    }

    self.virtualMouseReady = NO;
    self.virtualKeyboardReady = NO;
    self.backendType = CPHIDBackendNone;
}

- (void)dispatchMouseReportWithDX:(int16_t)dx dy:(int16_t)dy wheelY:(int8_t)wheelY wheelX:(int8_t)wheelX {
    if (!_virtualMouse) return;

    CPMouseHIDReport report;
    report.buttons = _buttonMask & 0x1F;
    report.dx = dx;
    report.dy = dy;
    report.wheelY = wheelY;
    report.wheelX = wheelX;

    uint64_t ts = mach_absolute_time();
    CP_IOReturn ret = -1;
    if (_fnUserDeviceHandleReportTS) {
        ret = _fnUserDeviceHandleReportTS(_virtualMouse, ts, (const uint8_t *)&report, sizeof(report));
    } else if (_fnUserDeviceHandleReport) {
        ret = _fnUserDeviceHandleReport(_virtualMouse, (const uint8_t *)&report, sizeof(report));
    }

    if (ret != 0) {
        NSLog(@"[crosspointerd] Mouse HID report failed: 0x%x", ret);
    }
}

- (void)dispatchKeyboardReport {
    if (!_virtualKeyboard) return;

    CPKeyboardHIDReport report;
    report.modifiers = _hidModifiers;
    report.reserved = 0;
    memcpy(report.keys, _pressedUsages, 6);

    uint64_t ts = mach_absolute_time();
    if (_fnUserDeviceHandleReportTS) {
        _fnUserDeviceHandleReportTS(_virtualKeyboard, ts, (const uint8_t *)&report, sizeof(report));
    } else if (_fnUserDeviceHandleReport) {
        _fnUserDeviceHandleReport(_virtualKeyboard, (const uint8_t *)&report, sizeof(report));
    }
}

- (void)releaseAllInputs {
    os_unfair_lock_lock(&_lock);
    BOOL hadButtons = (_buttonMask != 0);
    _buttonMask = 0;

    BOOL hadKeys = (_hidModifiers != 0);
    for (int i = 0; i < 6; i++) {
        if (_pressedUsages[i] != 0) hadKeys = YES;
        _pressedUsages[i] = 0;
    }
    _hidModifiers = 0;

    if (self.backendType == CPHIDBackendVirtualUserDevice) {
        if (hadButtons) {
            [self dispatchMouseReportWithDX:0 dy:0 wheelY:0 wheelX:0];
        }
        if (hadKeys) {
            [self dispatchKeyboardReport];
        }
    } else if (self.backendType == CPHIDBackendEventSystemFallback && _eventSystemClient && _fnEventDispatch) {
        if (hadButtons && _fnEventButton) {
            IOHIDEventRef ev = _fnEventButton(kCFAllocatorDefault, mach_absolute_time(), 0, 0);
            if (ev) {
                if (_fnEventSetSenderID) _fnEventSetSenderID(ev, kCPFallbackSenderID);
                _fnEventDispatch(_eventSystemClient, ev);
                CFRelease(ev);
            }
        }
    }
    os_unfair_lock_unlock(&_lock);
}

#pragma mark - Pointer

- (void)sendMouseDeltaX:(int16_t)dx deltaY:(int16_t)dy {
    if (dx == 0 && dy == 0) return;

    os_unfair_lock_lock(&_lock);
    if (self.backendType == CPHIDBackendVirtualUserDevice) {
        [self dispatchMouseReportWithDX:dx dy:dy wheelY:0 wheelX:0];
    } else if (self.backendType == CPHIDBackendEventSystemFallback && _eventSystemClient && _fnEventRelPointer && _fnEventDispatch) {
        IOHIDEventRef ev = _fnEventRelPointer(kCFAllocatorDefault, mach_absolute_time(), (CP_IOHIDFloat)dx, (CP_IOHIDFloat)dy, 0.0, 0);
        if (ev) {
            if (_fnEventSetSenderID) _fnEventSetSenderID(ev, kCPFallbackSenderID);
            _fnEventDispatch(_eventSystemClient, ev);
            CFRelease(ev);
        }
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)sendMouseButton:(uint8_t)buttonIndex pressed:(BOOL)pressed {
    // buttonIndex from protocol: 1=left, 2=right, 3=middle, 4=button4, 5=button5
    if (buttonIndex < 1 || buttonIndex > 5) return;
    uint8_t bit = (uint8_t)(1U << (buttonIndex - 1));

    os_unfair_lock_lock(&_lock);
    if (pressed) {
        _buttonMask |= bit;
    } else {
        _buttonMask &= (uint8_t)~bit;
    }

    if (self.backendType == CPHIDBackendVirtualUserDevice) {
        [self dispatchMouseReportWithDX:0 dy:0 wheelY:0 wheelX:0];
    } else if (self.backendType == CPHIDBackendEventSystemFallback && _eventSystemClient && _fnEventButton && _fnEventDispatch) {
        IOHIDEventRef ev = _fnEventButton(kCFAllocatorDefault, mach_absolute_time(), _buttonMask, 0);
        if (ev) {
            if (_fnEventSetSenderID) _fnEventSetSenderID(ev, kCPFallbackSenderID);
            _fnEventDispatch(_eventSystemClient, ev);
            CFRelease(ev);
        }
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)syncMouseButtonMask:(uint8_t)buttonMask {
    uint8_t masked = buttonMask & 0x1F;
    os_unfair_lock_lock(&_lock);
    if (masked == _buttonMask) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    _buttonMask = masked;
    if (self.backendType == CPHIDBackendVirtualUserDevice) {
        [self dispatchMouseReportWithDX:0 dy:0 wheelY:0 wheelX:0];
    } else if (self.backendType == CPHIDBackendEventSystemFallback && _eventSystemClient && _fnEventButton && _fnEventDispatch) {
        IOHIDEventRef ev = _fnEventButton(kCFAllocatorDefault, mach_absolute_time(), _buttonMask, 0);
        if (ev) {
            if (_fnEventSetSenderID) _fnEventSetSenderID(ev, kCPFallbackSenderID);
            _fnEventDispatch(_eventSystemClient, ev);
            CFRelease(ev);
        }
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)sendScrollDeltaX:(int16_t)dx deltaY:(int16_t)dy {
    if (dx == 0 && dy == 0) return;

    os_unfair_lock_lock(&_lock);
    if (self.backendType == CPHIDBackendVirtualUserDevice) {
        int8_t wy = (int8_t)MAX(-127, MIN(127, (int)dy));
        int8_t wx = (int8_t)MAX(-127, MIN(127, (int)dx));
        [self dispatchMouseReportWithDX:0 dy:0 wheelY:wy wheelX:wx];
    } else if (self.backendType == CPHIDBackendEventSystemFallback && _eventSystemClient && _fnEventScroll && _fnEventDispatch) {
        IOHIDEventRef ev = _fnEventScroll(kCFAllocatorDefault, mach_absolute_time(), (CP_IOHIDFloat)dx, (CP_IOHIDFloat)dy, 0.0, 0);
        if (ev) {
            if (_fnEventSetSenderID) _fnEventSetSenderID(ev, kCPFallbackSenderID);
            _fnEventDispatch(_eventSystemClient, ev);
            CFRelease(ev);
        }
    }
    os_unfair_lock_unlock(&_lock);
}

#pragma mark - Keyboard

- (uint8_t)hidModifiersFromMacBitmask:(uint32_t)macMods {
    // Protocol modifier bits (MacInputManager.convertModifiers):
    // bit 1 (0x02): Shift, bit 2 (0x04): Control, bit 3 (0x08): Option/Alt, bit 4 (0x10): Command/GUI
    // HID Keyboard modifier byte:
    // bit 0: LCtrl, bit 1: LShift, bit 2: LAlt, bit 3: LGUI
    uint8_t hid = 0;
    if (macMods & (1U << 2)) hid |= (1U << 0); // Ctrl
    if (macMods & (1U << 1)) hid |= (1U << 1); // Shift
    if (macMods & (1U << 3)) hid |= (1U << 2); // Option/Alt
    if (macMods & (1U << 4)) hid |= (1U << 3); // Command/GUI
    return hid;
}

- (void)syncMacModifiers:(uint32_t)modifiers {
    uint8_t newMods = [self hidModifiersFromMacBitmask:modifiers];
    os_unfair_lock_lock(&_lock);
    if (newMods == _hidModifiers) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    _hidModifiers = newMods;
    if (self.backendType == CPHIDBackendVirtualUserDevice && _virtualKeyboard) {
        [self dispatchKeyboardReport];
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)sendMacKeyCode:(uint16_t)macKeyCode pressed:(BOOL)pressed modifiers:(uint32_t)modifiers {
    os_unfair_lock_lock(&_lock);
    _hidModifiers = [self hidModifiersFromMacBitmask:modifiers];
    uint32_t usage = [self macKeyCodeToHIDUsage:macKeyCode];
    if (usage == 0) {
        if (self.backendType == CPHIDBackendVirtualUserDevice && _virtualKeyboard) {
            [self dispatchKeyboardReport];
        }
        os_unfair_lock_unlock(&_lock);
        return;
    }

    if (self.backendType == CPHIDBackendVirtualUserDevice && _virtualKeyboard) {
        if (usage >= 0xE0 && usage <= 0xE7) {
            uint8_t modBit = (uint8_t)(1U << (usage - 0xE0));
            if (pressed) _hidModifiers |= modBit;
            else _hidModifiers &= (uint8_t)~modBit;
        } else {
            uint8_t u = (uint8_t)usage;
            if (pressed) {
                BOOL exists = NO;
                for (int i = 0; i < 6; i++) {
                    if (_pressedUsages[i] == u) { exists = YES; break; }
                }
                if (!exists) {
                    for (int i = 0; i < 6; i++) {
                        if (_pressedUsages[i] == 0) { _pressedUsages[i] = u; break; }
                    }
                }
            } else {
                for (int i = 0; i < 6; i++) {
                    if (_pressedUsages[i] == u) { _pressedUsages[i] = 0; }
                }
            }
        }
        [self dispatchKeyboardReport];
    } else if (_eventSystemClient && _fnEventKeyboard && _fnEventDispatch) {
        IOHIDEventRef ev = _fnEventKeyboard(kCFAllocatorDefault, mach_absolute_time(), 0x07, usage, pressed ? true : false, 0);
        if (ev) {
            if (_fnEventSetSenderID) _fnEventSetSenderID(ev, kCPFallbackSenderID);
            _fnEventDispatch(_eventSystemClient, ev);
            CFRelease(ev);
        }
    }
    os_unfair_lock_unlock(&_lock);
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
        case 57: return 0x39;  // Caps Lock
        case 122: return 0x3A; // F1
        case 120: return 0x3B; // F2
        case 99: return 0x3C;  // F3
        case 118: return 0x3D; // F4
        case 96: return 0x3E;  // F5
        case 97: return 0x3F;  // F6
        case 98: return 0x40;  // F7
        case 100: return 0x41; // F8
        case 101: return 0x42; // F9
        case 109: return 0x43; // F10
        case 103: return 0x44; // F11
        case 111: return 0x45; // F12
        case 115: return 0x4A; // Home
        case 116: return 0x4B; // Page Up
        case 117: return 0x4C; // Forward Delete
        case 119: return 0x4D; // End
        case 121: return 0x4E; // Page Down
        case 124: return 0x4F; // Right Arrow
        case 123: return 0x50; // Left Arrow
        case 125: return 0x51; // Down Arrow
        case 126: return 0x52; // Up Arrow
        case 59: return 0xE0;  // Left Control
        case 56: return 0xE1;  // Left Shift
        case 58: return 0xE2;  // Left Option
        case 55: return 0xE3;  // Left Command
        case 62: return 0xE4;  // Right Control
        case 60: return 0xE5;  // Right Shift
        case 61: return 0xE6;  // Right Option
        case 54: return 0xE7;  // Right Command
        default: return 0;
    }
}

@end
