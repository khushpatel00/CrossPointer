//
//  CrossPointerDaemon.h
//  CrossPointer Input Daemon (com.crosspointer.input)
//
//  Owns TCP port 27015 (usbmuxd endpoint) independently of any foreground app,
//  parses the 24-byte CPXP binary protocol, feeds VirtualHIDDevice, and exposes
//  a local diagnostics/control socket on 127.0.0.1:27016 for the companion IPA.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#define CP_USB_PORT 27015
#define CP_DIAG_PORT 27016

@interface CrossPointerDaemon : NSObject

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
