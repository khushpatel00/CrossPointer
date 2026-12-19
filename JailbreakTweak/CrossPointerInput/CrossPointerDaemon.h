//
//  CrossPointerDaemon.h
//  CrossPointer Input Daemon (com.crosspointer.input)
//
//  v0.2 dual-transport daemon:
//   - Wired USB TCP listener on :27015 (usbmuxd)
//   - Wireless TLS-PSK TCP listener on :27018 + Bonjour (_crosspointer._tcp.)
//   - Wireless encrypted+authenticated UDP movement receiver on :27017
//   - Local diagnostics/pairing IPC on 127.0.0.1:27016
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#define CP_USB_PORT      27015
#define CP_DIAG_PORT     27016
#define CP_WIFI_UDP_PORT 27017
#define CP_WIFI_TLS_PORT 27018

@interface CrossPointerDaemon : NSObject

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
