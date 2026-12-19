//
//  CrossPointerDaemon.m
//  CrossPointer Input Daemon (com.crosspointer.input)
//

#import "CrossPointerDaemon.h"
#import "VirtualHIDDevice.h"
#import <arpa/inet.h>
#import <errno.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <sys/socket.h>
#import <unistd.h>

static const uint32_t kCPMagic = 0x43505850; // "CPXP"
static const uint8_t  kCPVersion = 1;
static const size_t   kCPHeaderSize = 24;

typedef NS_ENUM(uint8_t, CPMessageType) {
    CPMessageTypeHandshake        = 0x01,
    CPMessageTypeHandshakeAck     = 0x02,
    CPMessageTypeInputEvent       = 0x10,
    CPMessageTypeOwnershipRequest = 0x20,
    CPMessageTypeOwnershipGrant   = 0x21,
    CPMessageTypeOwnershipRelease = 0x22,
    CPMessageTypePing             = 0xF0,
    CPMessageTypePong             = 0xF1,
    CPMessageTypeDisconnect       = 0xFF,
    CPMessageTypeError            = 0xFE,
};

typedef NS_ENUM(uint8_t, CPInputEventType) {
    CPInputEventTypeMouseMove        = 0x01,
    CPInputEventTypeMouseDown        = 0x02,
    CPInputEventTypeMouseUp          = 0x03,
    CPInputEventTypeMouseDrag        = 0x04,
    CPInputEventTypeScroll           = 0x05,
    CPInputEventTypeKeyDown          = 0x10,
    CPInputEventTypeKeyUp            = 0x11,
    CPInputEventTypeModifiersChanged = 0x12,
};

typedef struct __attribute__((packed)) {
    uint8_t  eventType;
    uint8_t  button;
    uint16_t x;
    uint16_t y;
    int16_t  deltaX;
    int16_t  deltaY;
    uint32_t modifiers;
    uint16_t keyCode;
    uint16_t reserved;
} CPInputEventPayload;

@interface CrossPointerDaemon ()

@property (nonatomic, strong) VirtualHIDDevice *hidDevice;
@property (nonatomic, strong) dispatch_queue_t usbQueue;
@property (nonatomic, strong) dispatch_queue_t diagQueue;

@property (nonatomic, assign) BOOL isRunning;
@property (nonatomic, assign) int usbListenFD;
@property (nonatomic, assign) int usbClientFD;
@property (nonatomic, assign) int diagListenFD;

@property (nonatomic, assign) BOOL usbConnected;
@property (nonatomic, assign) BOOL handshakeCompleted;
@property (nonatomic, assign) BOOL ownedByMac;
@property (nonatomic, assign) uint16_t macScreenWidth;
@property (nonatomic, assign) uint16_t macScreenHeight;

@property (nonatomic, assign) uint64_t bytesSent;
@property (nonatomic, assign) uint64_t bytesReceived;
@property (nonatomic, assign) uint64_t packetsSent;
@property (nonatomic, assign) uint64_t packetsReceived;
@property (nonatomic, assign) uint64_t eventsInjected;
@property (nonatomic, assign) uint64_t errorsCount;
@property (nonatomic, assign) uint32_t txSequence;
@property (nonatomic, copy) NSString *lastEventDescription;

@end

@implementation CrossPointerDaemon

- (instancetype)init {
    self = [super init];
    if (self) {
        _hidDevice = [[VirtualHIDDevice alloc] init];
        _usbQueue = dispatch_queue_create("com.crosspointer.input.usb", DISPATCH_QUEUE_SERIAL);
        _diagQueue = dispatch_queue_create("com.crosspointer.input.diag", DISPATCH_QUEUE_SERIAL);
        _usbListenFD = -1;
        _usbClientFD = -1;
        _diagListenFD = -1;
        _lastEventDescription = @"Waiting for Mac USB connection...";
    }
    return self;
}

- (void)start {
    if (self.isRunning) return;
    self.isRunning = YES;

    [self.hidDevice start];

    dispatch_async(self.usbQueue, ^{
        [self runUSBListener];
    });

    dispatch_async(self.diagQueue, ^{
        [self runDiagListener];
    });
}

- (void)stop {
    if (!self.isRunning) return;
    self.isRunning = NO;

    [self closeFD:&_usbClientFD];
    [self closeFD:&_usbListenFD];
    [self closeFD:&_diagListenFD];
    [self.hidDevice stop];
}

- (void)closeFD:(int *)fdPtr {
    int fd = *fdPtr;
    *fdPtr = -1;
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
}

#pragma mark - USB TCP Listener (Port 27015)

- (void)runUSBListener {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        NSLog(@"[crosspointerd] USB socket() failed: %s", strerror(errno));
        return;
    }

    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(CP_USB_PORT);
    addr.sin_addr.s_addr = htonl(INADDR_ANY);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        NSLog(@"[crosspointerd] USB bind(:%d) failed: %s", CP_USB_PORT, strerror(errno));
        close(fd);
        return;
    }

    if (listen(fd, 4) < 0) {
        NSLog(@"[crosspointerd] USB listen() failed: %s", strerror(errno));
        close(fd);
        return;
    }

    self.usbListenFD = fd;
    NSLog(@"[crosspointerd] Listening for Mac on TCP port %d", CP_USB_PORT);

    while (self.isRunning) {
        struct sockaddr_in clientAddr;
        socklen_t clientLen = sizeof(clientAddr);
        int cfd = accept(fd, (struct sockaddr *)&clientAddr, &clientLen);
        if (cfd < 0) {
            if (!self.isRunning) break;
            if (errno == EINTR) continue;
            usleep(100000);
            continue;
        }

        int noDelay = 1;
        setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &noDelay, sizeof(noDelay));

        [self closeFD:&_usbClientFD];
        self.usbClientFD = cfd;
        self.usbConnected = YES;
        self.handshakeCompleted = NO;
        self.ownedByMac = NO;
        self.lastEventDescription = @"Mac connected over USB";
        NSLog(@"[crosspointerd] Mac connected on port %d", CP_USB_PORT);

        [self handleUSBClient:cfd];

        [self.hidDevice releaseAllInputs];
        [self closeFD:&_usbClientFD];
        self.usbConnected = NO;
        self.handshakeCompleted = NO;
        self.ownedByMac = NO;
        self.lastEventDescription = @"Mac disconnected — listening on port 27015";
        NSLog(@"[crosspointerd] Mac disconnected");
    }
}

- (void)handleUSBClient:(int)cfd {
    NSMutableData *buffer = [NSMutableData data];
    uint8_t chunk[4096];

    while (self.isRunning && self.usbClientFD == cfd) {
        ssize_t n = recv(cfd, chunk, sizeof(chunk), 0);
        if (n > 0) {
            self.bytesReceived += (uint64_t)n;
            [buffer appendBytes:chunk length:(NSUInteger)n];
            [self parseBuffer:buffer clientFD:cfd];
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
}

- (void)parseBuffer:(NSMutableData *)buffer clientFD:(int)cfd {
    while (buffer.length >= kCPHeaderSize) {
        const uint8_t *bytes = (const uint8_t *)buffer.bytes;
        uint32_t magic = 0;
        memcpy(&magic, bytes, 4);
        magic = CFSwapInt32LittleToHost(magic);

        if (magic != kCPMagic) {
            self.errorsCount++;
            // Search for magic bytes "P" "X" "P" "C"
            NSUInteger found = NSNotFound;
            for (NSUInteger i = 1; i + 4 <= buffer.length; i++) {
                uint32_t m = 0;
                memcpy(&m, bytes + i, 4);
                if (CFSwapInt32LittleToHost(m) == kCPMagic) {
                    found = i;
                    break;
                }
            }
            if (found != NSNotFound) {
                [buffer replaceBytesInRange:NSMakeRange(0, found) withBytes:NULL length:0];
                continue;
            } else {
                [buffer setLength:0];
                return;
            }
        }

        uint8_t version = bytes[4];
        if (version != kCPVersion) {
            self.errorsCount++;
            [buffer setLength:0];
            return;
        }

        uint8_t msgType = bytes[5];
        uint32_t payloadLen = 0;
        uint32_t seqNum = 0;
        memcpy(&payloadLen, bytes + 8, 4);
        memcpy(&seqNum, bytes + 12, 4);
        payloadLen = CFSwapInt32LittleToHost(payloadLen);
        seqNum = CFSwapInt32LittleToHost(seqNum);

        if (payloadLen > 65536) {
            self.errorsCount++;
            [buffer setLength:0];
            return;
        }

        NSUInteger totalLen = kCPHeaderSize + (NSUInteger)payloadLen;
        if (buffer.length < totalLen) {
            return;
        }

        NSData *payload = [NSData dataWithBytes:(bytes + kCPHeaderSize) length:payloadLen];
        [buffer replaceBytesInRange:NSMakeRange(0, totalLen) withBytes:NULL length:0];

        self.packetsReceived++;
        [self handleMessageType:msgType payload:payload sequence:seqNum clientFD:cfd];
    }
}

- (void)handleMessageType:(uint8_t)msgType payload:(NSData *)payload sequence:(uint32_t)sequence clientFD:(int)cfd {
    switch (msgType) {
        case CPMessageTypeHandshake: {
            if (payload.length >= 14) {
                const uint8_t *p = (const uint8_t *)payload.bytes;
                uint16_t w = 0, h = 0;
                memcpy(&w, p + 4, 2);
                memcpy(&h, p + 6, 2);
                self.macScreenWidth = CFSwapInt16LittleToHost(w);
                self.macScreenHeight = CFSwapInt16LittleToHost(h);
            }
            self.handshakeCompleted = YES;
            self.lastEventDescription = @"Handshake complete — ready";
            [self sendMessageType:CPMessageTypeHandshakeAck payload:[NSData data] sequence:0 clientFD:cfd];
            break;
        }
        case CPMessageTypeOwnershipRequest: {
            self.ownedByMac = YES;
            self.lastEventDescription = @"Controlling iPad (system HID active)";
            NSData *ackPayload = [self ownershipPayloadWithType:1];
            [self sendMessageType:CPMessageTypeOwnershipGrant payload:ackPayload sequence:0 clientFD:cfd];
            break;
        }
        case CPMessageTypeOwnershipRelease: {
            [self.hidDevice releaseAllInputs];
            self.ownedByMac = NO;
            self.lastEventDescription = @"Released back to Mac";
            NSData *relPayload = [self ownershipPayloadWithType:2];
            [self sendMessageType:CPMessageTypeOwnershipRelease payload:relPayload sequence:0 clientFD:cfd];
            break;
        }
        case CPMessageTypeInputEvent: {
            if (!self.ownedByMac || payload.length < sizeof(CPInputEventPayload)) break;
            CPInputEventPayload ev;
            memcpy(&ev, payload.bytes, sizeof(CPInputEventPayload));
            ev.x = CFSwapInt16LittleToHost(ev.x);
            ev.y = CFSwapInt16LittleToHost(ev.y);
            ev.deltaX = (int16_t)CFSwapInt16LittleToHost((uint16_t)ev.deltaX);
            ev.deltaY = (int16_t)CFSwapInt16LittleToHost((uint16_t)ev.deltaY);
            ev.modifiers = CFSwapInt32LittleToHost(ev.modifiers);
            ev.keyCode = CFSwapInt16LittleToHost(ev.keyCode);
            [self processInputEvent:ev];
            break;
        }
        case CPMessageTypePing: {
            [self sendMessageType:CPMessageTypePong payload:[NSData data] sequence:sequence clientFD:cfd];
            break;
        }
        case CPMessageTypeDisconnect: {
            [self.hidDevice releaseAllInputs];
            self.ownedByMac = NO;
            shutdown(cfd, SHUT_RDWR);
            break;
        }
        default:
            break;
    }
}

- (void)processInputEvent:(CPInputEventPayload)ev {
    self.eventsInjected++;

    switch (ev.eventType) {
        case CPInputEventTypeMouseMove:
        case CPInputEventTypeMouseDrag:
            [self.hidDevice sendMouseDeltaX:ev.deltaX deltaY:ev.deltaY];
            self.lastEventDescription = [NSString stringWithFormat:@"Pointer Δ(%d, %d)", ev.deltaX, ev.deltaY];
            break;
        case CPInputEventTypeMouseDown:
            [self.hidDevice sendMouseButton:ev.button pressed:YES];
            self.lastEventDescription = [NSString stringWithFormat:@"Mouse Down btn=%u", ev.button];
            break;
        case CPInputEventTypeMouseUp:
            [self.hidDevice sendMouseButton:ev.button pressed:NO];
            self.lastEventDescription = [NSString stringWithFormat:@"Mouse Up btn=%u", ev.button];
            break;
        case CPInputEventTypeScroll:
            [self.hidDevice sendScrollDeltaX:ev.deltaX deltaY:ev.deltaY];
            self.lastEventDescription = [NSString stringWithFormat:@"Scroll Δ(%d, %d)", ev.deltaX, ev.deltaY];
            break;
        case CPInputEventTypeKeyDown:
            [self.hidDevice sendMacKeyCode:ev.keyCode pressed:YES modifiers:ev.modifiers];
            self.lastEventDescription = [NSString stringWithFormat:@"Key Down code=%u", ev.keyCode];
            break;
        case CPInputEventTypeKeyUp:
            [self.hidDevice sendMacKeyCode:ev.keyCode pressed:NO modifiers:ev.modifiers];
            self.lastEventDescription = [NSString stringWithFormat:@"Key Up code=%u", ev.keyCode];
            break;
        case CPInputEventTypeModifiersChanged:
            [self.hidDevice syncMacModifiers:ev.modifiers];
            self.lastEventDescription = [NSString stringWithFormat:@"Modifiers 0x%x", ev.modifiers];
            break;
        default:
            break;
    }
}

- (NSData *)ownershipPayloadWithType:(uint8_t)requestType {
    uint8_t buf[16];
    memset(buf, 0, sizeof(buf));
    buf[0] = requestType;
    uint64_t pid = CFSwapInt64HostToLittle((uint64_t)getpid());
    memcpy(buf + 4, &pid, 8);
    return [NSData dataWithBytes:buf length:16];
}

- (void)sendMessageType:(uint8_t)msgType payload:(NSData *)payload sequence:(uint32_t)sequence clientFD:(int)cfd {
    if (cfd < 0) return;

    uint32_t seq = sequence != 0 ? sequence : ++self.txSequence;
    uint8_t header[24];
    memset(header, 0, sizeof(header));

    uint32_t magicLE = CFSwapInt32HostToLittle(kCPMagic);
    uint32_t lenLE = CFSwapInt32HostToLittle((uint32_t)payload.length);
    uint32_t seqLE = CFSwapInt32HostToLittle(seq);

    memcpy(header + 0, &magicLE, 4);
    header[4] = kCPVersion;
    header[5] = msgType;
    memcpy(header + 8, &lenLE, 4);
    memcpy(header + 12, &seqLE, 4);

    NSMutableData *packet = [NSMutableData dataWithBytes:header length:24];
    [packet appendData:payload];

    const uint8_t *ptr = (const uint8_t *)packet.bytes;
    size_t total = packet.length;
    size_t sent = 0;
    while (sent < total) {
        ssize_t n = send(cfd, ptr + sent, total - sent, 0);
        if (n > 0) {
            sent += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            self.errorsCount++;
            return;
        }
    }

    self.bytesSent += (uint64_t)total;
    self.packetsSent++;
}

#pragma mark - Local Diagnostics & Control IPC (127.0.0.1:27016)

- (void)runDiagListener {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return;

    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(CP_DIAG_PORT);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        NSLog(@"[crosspointerd] Diagnostics bind(127.0.0.1:%d) failed: %s", CP_DIAG_PORT, strerror(errno));
        close(fd);
        return;
    }

    if (listen(fd, 4) < 0) {
        close(fd);
        return;
    }

    self.diagListenFD = fd;
    NSLog(@"[crosspointerd] Diagnostics IPC listening on 127.0.0.1:%d", CP_DIAG_PORT);

    while (self.isRunning) {
        struct sockaddr_in clientAddr;
        socklen_t clientLen = sizeof(clientAddr);
        int cfd = accept(fd, (struct sockaddr *)&clientAddr, &clientLen);
        if (cfd < 0) {
            if (!self.isRunning) break;
            if (errno == EINTR) continue;
            usleep(100000);
            continue;
        }

        char cmdBuf[256];
        ssize_t n = recv(cfd, cmdBuf, sizeof(cmdBuf) - 1, 0);
        if (n > 0) {
            cmdBuf[n] = '\0';
            NSString *cmd = [[NSString stringWithUTF8String:cmdBuf] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([cmd isEqualToString:@"RELEASE"]) {
                [self.hidDevice releaseAllInputs];
                self.ownedByMac = NO;
                if (self.usbClientFD >= 0) {
                    [self sendMessageType:CPMessageTypeOwnershipRelease payload:[self ownershipPayloadWithType:2] sequence:0 clientFD:self.usbClientFD];
                }
            } else if ([cmd isEqualToString:@"REQUEST"]) {
                if (self.usbConnected && self.handshakeCompleted && self.usbClientFD >= 0) {
                    self.ownedByMac = YES;
                    [self sendMessageType:CPMessageTypeOwnershipGrant payload:[self ownershipPayloadWithType:1] sequence:0 clientFD:self.usbClientFD];
                }
            } else if ([cmd isEqualToString:@"RESET_STATS"]) {
                self.bytesSent = 0;
                self.bytesReceived = 0;
                self.packetsSent = 0;
                self.packetsReceived = 0;
                self.eventsInjected = 0;
                self.errorsCount = 0;
            }
        }

        NSDictionary *status = @{
            @"daemonRunning": @(self.isRunning),
            @"hidBackend": self.hidDevice.backendDescription ?: @"Unknown",
            @"virtualMouseReady": @(self.hidDevice.virtualMouseReady),
            @"virtualKeyboardReady": @(self.hidDevice.virtualKeyboardReady),
            @"diagnosticMessage": self.hidDevice.lastDiagnosticMessage ?: @"",
            @"usbConnected": @(self.usbConnected),
            @"handshakeCompleted": @(self.handshakeCompleted),
            @"ownedByMac": @(self.ownedByMac),
            @"macScreenWidth": @(self.macScreenWidth),
            @"macScreenHeight": @(self.macScreenHeight),
            @"bytesSent": @(self.bytesSent),
            @"bytesReceived": @(self.bytesReceived),
            @"packetsSent": @(self.packetsSent),
            @"packetsReceived": @(self.packetsReceived),
            @"eventsInjected": @(self.eventsInjected),
            @"errors": @(self.errorsCount),
            @"lastEvent": self.lastEventDescription ?: @""
        };

        NSData *json = [NSJSONSerialization dataWithJSONObject:status options:0 error:nil];
        if (json) {
            NSMutableData *line = [json mutableCopy];
            [line appendBytes:"\n" length:1];
            send(cfd, line.bytes, line.length, 0);
        }

        close(cfd);
    }
}

@end
