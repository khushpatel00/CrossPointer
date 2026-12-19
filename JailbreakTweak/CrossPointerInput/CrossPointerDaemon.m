//
//  CrossPointerDaemon.m
//  CrossPointer Input Daemon (com.crosspointer.input)
//

#import "CrossPointerDaemon.h"
#import "VirtualHIDDevice.h"
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonHMAC.h>
#import <Network/Network.h>
#import <Security/SecProtocolOptions.h>
#import <Security/SecRandom.h>
#import <arpa/inet.h>
#import <errno.h>
#import <mach/mach.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <os/lock.h>
#import <sys/socket.h>
#import <time.h>
#import <unistd.h>

static const uint32_t kCPMagic = 0x43505850; // "CPXP"
static const uint8_t  kCPVersion = 1;
static const size_t   kCPHeaderSize = 24;
static NSString * const kPairingCodeFile = @"/var/jb/var/mobile/Library/Preferences/com.crosspointer.input.pairing";
static NSString * const kPairingFallbackFile = @"/var/jb/tmp/crosspointer_pairing_code";

typedef NS_ENUM(uint8_t, CPMessageType) {
    CPMessageTypeHandshake        = 0x01,
    CPMessageTypeHandshakeAck     = 0x02,
    CPMessageTypeInputEvent       = 0x10,
    CPMessageTypeInputStateSync   = 0x14,
    CPMessageTypeOwnershipRequest = 0x20,
    CPMessageTypeOwnershipGrant   = 0x21,
    CPMessageTypeOwnershipRelease = 0x22,
    CPMessageTypeConfigUpdate     = 0x30,
    CPMessageTypeUDPProbeAck      = 0x31,
    CPMessageTypePing             = 0xF0,
    CPMessageTypePong             = 0xF1,
    CPMessageTypeTelemetryReport  = 0xF2,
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

static inline uint64_t CPMonotonicUs(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000ULL;
}

static inline uint64_t CPMonotonicNs(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

@interface CrossPointerDaemon () {
    os_unfair_lock _statsLock;
    os_unfair_lock _udpLock;
    uint8_t _udpSessionKey[32];
    uint32_t _udpSessionID;
    uint32_t _lastUDPSeq;
    uint64_t _lastInputActivityNs;
    uint64_t _prevCpuUs;
    uint64_t _prevCpuSampleNs;
}

@property (nonatomic, strong) VirtualHIDDevice *hidDevice;
@property (nonatomic, strong) dispatch_queue_t usbQueue;
@property (nonatomic, strong) dispatch_queue_t wifiQueue;
@property (nonatomic, strong) dispatch_queue_t udpQueue;
@property (nonatomic, strong) dispatch_queue_t diagQueue;
@property (nonatomic, strong) dispatch_source_t telemetryTimer;

@property (nonatomic, assign) BOOL isRunning;
@property (nonatomic, assign) int usbListenFD;
@property (nonatomic, assign) int usbClientFD;
@property (nonatomic, assign) int udpFD;
@property (nonatomic, assign) int diagListenFD;

@property (nonatomic, strong) nw_listener_t wifiListener;
@property (nonatomic, strong) nw_connection_t wifiConnection;
@property (nonatomic, strong) NSMutableData *wifiReceiveBuffer;
@property (nonatomic, copy) NSString *pairingCode;

@property (nonatomic, assign) BOOL usbConnected;
@property (nonatomic, assign) BOOL wifiConnected;
@property (nonatomic, copy) NSString *activeTransportName;
@property (nonatomic, assign) BOOL handshakeCompleted;
@property (nonatomic, assign) BOOL ownedByMac;
@property (nonatomic, assign) uint16_t macScreenWidth;
@property (nonatomic, assign) uint16_t macScreenHeight;
@property (nonatomic, assign) uint16_t targetHz;

@property (nonatomic, assign) uint64_t bytesSent;
@property (nonatomic, assign) uint64_t bytesReceived;
@property (nonatomic, assign) uint64_t packetsSent;
@property (nonatomic, assign) uint64_t packetsReceived;
@property (nonatomic, assign) uint64_t eventsInjected;
@property (nonatomic, assign) uint64_t droppedPackets;
@property (nonatomic, assign) uint64_t outOfOrderPackets;
@property (nonatomic, assign) uint64_t udpMovementPacketsReceived;
@property (nonatomic, assign) uint64_t udpMovementPacketsDropped;
@property (nonatomic, assign) uint64_t tcpMovementPacketsReceived;
@property (nonatomic, assign) int16_t lastDecodedDeltaX;
@property (nonatomic, assign) int16_t lastDecodedDeltaY;
@property (nonatomic, assign) uint64_t errorsCount;
@property (nonatomic, assign) uint32_t txSequence;

// Windowed 1-second telemetry metrics
@property (nonatomic, assign) uint64_t prevPacketsReceived;
@property (nonatomic, assign) uint64_t prevEventsInjected;
@property (nonatomic, assign) uint32_t rxPacketsPerSec;
@property (nonatomic, assign) uint32_t eventsInjectedPerSec;
@property (nonatomic, assign) uint64_t accumProcessUs;
@property (nonatomic, assign) uint32_t accumProcessCount;
@property (nonatomic, assign) uint32_t avgProcessUs;
@property (nonatomic, assign) uint16_t cpuTenthsPercent;

@property (nonatomic, copy) NSString *lastEventDescription;

@end

@implementation CrossPointerDaemon

- (instancetype)init {
    self = [super init];
    if (self) {
        _statsLock = OS_UNFAIR_LOCK_INIT;
        _udpLock = OS_UNFAIR_LOCK_INIT;
        _hidDevice = [[VirtualHIDDevice alloc] init];
        _usbQueue = dispatch_queue_create("com.crosspointer.input.usb", DISPATCH_QUEUE_SERIAL);
        _wifiQueue = dispatch_queue_create("com.crosspointer.input.wifi", DISPATCH_QUEUE_SERIAL);
        _udpQueue = dispatch_queue_create("com.crosspointer.input.udp", DISPATCH_QUEUE_SERIAL);
        _diagQueue = dispatch_queue_create("com.crosspointer.input.diag", DISPATCH_QUEUE_SERIAL);
        _wifiReceiveBuffer = [NSMutableData data];
        _usbListenFD = -1;
        _usbClientFD = -1;
        _udpFD = -1;
        _diagListenFD = -1;
        _targetHz = 120;
        _activeTransportName = @"None";
        _lastEventDescription = @"Listening on USB :27015 & Wi-Fi :27018";
        _pairingCode = [self loadOrCreatePairingCode];
        [self regenerateUDPSessionKey];
    }
    return self;
}

- (void)start {
    if (self.isRunning) return;
    self.isRunning = YES;
    _prevCpuSampleNs = CPMonotonicNs();
    _prevCpuUs = [self currentTaskCpuUs];

    [self.hidDevice start];

    dispatch_async(self.usbQueue, ^{
        [self runUSBListener];
    });

    dispatch_async(self.udpQueue, ^{
        [self runUDPListener];
    });

    dispatch_async(self.wifiQueue, ^{
        [self startWiFiListener];
    });

    dispatch_async(self.diagQueue, ^{
        [self runDiagListener];
    });

    [self startTelemetryAndWatchdogTimer];
}

- (void)stop {
    if (!self.isRunning) return;
    self.isRunning = NO;

    if (self.telemetryTimer) {
        dispatch_source_cancel(self.telemetryTimer);
        self.telemetryTimer = nil;
    }

    [self stopWiFiListener];
    [self closeFD:&_usbClientFD];
    [self closeFD:&_usbListenFD];
    [self closeFD:&_udpFD];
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

#pragma mark - Pairing Code & Crypto Helpers

- (NSString *)loadOrCreatePairingCode {
    NSArray<NSString *> *paths = @[kPairingCodeFile, kPairingFallbackFile];
    for (NSString *path in paths) {
        NSString *existing = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        existing = [existing stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (existing.length == 6) {
            return existing;
        }
    }
    return [self generateAndSaveNewPairingCode];
}

- (NSString *)generateAndSaveNewPairingCode {
    uint32_t rnd = 0;
    (void)SecRandomCopyBytes(kSecRandomDefault, sizeof(rnd), &rnd);
    uint32_t codeNum = 100000 + (rnd % 900000);
    NSString *code = [NSString stringWithFormat:@"%06u", codeNum];

    NSArray<NSString *> *paths = @[kPairingCodeFile, kPairingFallbackFile];
    for (NSString *path in paths) {
        NSString *dir = [path stringByDeletingLastPathComponent];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        if ([code writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
            break;
        }
    }
    return code;
}

- (void)regenerateUDPSessionKey {
    os_unfair_lock_lock(&_udpLock);
    (void)SecRandomCopyBytes(kSecRandomDefault, sizeof(_udpSessionKey), _udpSessionKey);
    uint32_t sid = 0;
    (void)SecRandomCopyBytes(kSecRandomDefault, sizeof(sid), &sid);
    _udpSessionID = (sid == 0) ? 1 : sid;
    _lastUDPSeq = 0;
    os_unfair_lock_unlock(&_udpLock);
}

- (NSData *)derivePSKData {
    NSString *material = [NSString stringWithFormat:@"CrossPointer-v0.2-PSK:%@", self.pairingCode];
    NSData *matData = [material dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(matData.bytes, (CC_LONG)matData.length, digest);
    return [NSData dataWithBytes:digest length:CC_SHA256_DIGEST_LENGTH];
}

#pragma mark - Watchdog & Telemetry Timer (1 Hz)

- (uint64_t)currentTaskCpuUs {
    thread_array_t threadList = NULL;
    mach_msg_type_number_t threadCount = 0;
    if (task_threads(mach_task_self(), &threadList, &threadCount) != KERN_SUCCESS) {
        return 0;
    }

    uint64_t totalUs = 0;
    for (mach_msg_type_number_t i = 0; i < threadCount; i++) {
        thread_basic_info_data_t info;
        mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
        if (thread_info(threadList[i], THREAD_BASIC_INFO, (thread_info_t)&info, &count) == KERN_SUCCESS) {
            if (!(info.flags & TH_FLAGS_IDLE)) {
                totalUs += ((uint64_t)info.user_time.seconds * 1000000ULL + info.user_time.microseconds);
                totalUs += ((uint64_t)info.system_time.seconds * 1000000ULL + info.system_time.microseconds);
            }
        }
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threadList, threadCount * sizeof(thread_t));
    return totalUs;
}

- (void)startTelemetryAndWatchdogTimer {
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    self.telemetryTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(self.telemetryTimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, 50 * NSEC_PER_MSEC);

    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(self.telemetryTimer, ^{
        [weakSelf onOneSecondTick];
    });
    dispatch_resume(self.telemetryTimer);
}

- (void)onOneSecondTick {
    if (!self.isRunning) return;

    uint64_t nowNs = CPMonotonicNs();
    uint64_t cpuUs = [self currentTaskCpuUs];

    os_unfair_lock_lock(&_statsLock);
    uint64_t rxDelta = self.packetsReceived - self.prevPacketsReceived;
    uint64_t injDelta = self.eventsInjected - self.prevEventsInjected;
    self.prevPacketsReceived = self.packetsReceived;
    self.prevEventsInjected = self.eventsInjected;
    self.rxPacketsPerSec = (uint32_t)rxDelta;
    self.eventsInjectedPerSec = (uint32_t)injDelta;

    if (self.accumProcessCount > 0) {
        self.avgProcessUs = (uint32_t)(self.accumProcessUs / self.accumProcessCount);
    } else {
        self.avgProcessUs = 0;
    }
    self.accumProcessUs = 0;
    self.accumProcessCount = 0;

    uint64_t dtUs = (nowNs - _prevCpuSampleNs) / 1000ULL;
    uint64_t dCpuUs = (cpuUs >= _prevCpuUs) ? (cpuUs - _prevCpuUs) : 0;
    _prevCpuSampleNs = nowNs;
    _prevCpuUs = cpuUs;
    if (dtUs > 0) {
        uint64_t tenths = (dCpuUs * 1000ULL) / dtUs;
        self.cpuTenthsPercent = (uint16_t)MIN(1000ULL, tenths);
    }

    uint64_t idleNs = (nowNs > _lastInputActivityNs) ? (nowNs - _lastInputActivityNs) : 0;
    BOOL shouldWatchdogRelease = (self.ownedByMac && _lastInputActivityNs > 0 && idleNs > 2500000000ULL);
    os_unfair_lock_unlock(&_statsLock);

    // Watchdog: never leave mouse buttons or keys held if connection silently stalls
    if (shouldWatchdogRelease) {
        [self.hidDevice releaseAllInputs];
    }

    // Push live telemetry snapshot to active Mac session
    if (self.handshakeCompleted && (self.usbConnected || self.wifiConnected)) {
        uint8_t payload[24];
        memset(payload, 0, sizeof(payload));
        uint32_t rxLE = CFSwapInt32HostToLittle(self.rxPacketsPerSec);
        uint32_t injLE = CFSwapInt32HostToLittle(self.eventsInjectedPerSec);
        uint32_t dropLE = CFSwapInt32HostToLittle((uint32_t)self.droppedPackets);
        uint32_t oooLE = CFSwapInt32HostToLittle((uint32_t)self.outOfOrderPackets);
        uint32_t procLE = CFSwapInt32HostToLittle(self.avgProcessUs);
        uint16_t cpuLE = CFSwapInt16HostToLittle(self.cpuTenthsPercent);
        memcpy(payload + 0, &rxLE, 4);
        memcpy(payload + 4, &injLE, 4);
        memcpy(payload + 8, &dropLE, 4);
        memcpy(payload + 12, &oooLE, 4);
        memcpy(payload + 16, &procLE, 4);
        memcpy(payload + 20, &cpuLE, 2);
        payload[22] = (uint8_t)self.hidDevice.backendType;

        NSData *data = [NSData dataWithBytes:payload length:24];
        [self sendActiveControlMessage:CPMessageTypeTelemetryReport payload:data sequence:0];
    }
}

#pragma mark - Wired USB TCP Listener (Port 27015)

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
        close(fd);
        return;
    }

    self.usbListenFD = fd;
    NSLog(@"[crosspointerd] USB listening on TCP :%d", CP_USB_PORT);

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
        self.activeTransportName = @"USB";
        self.handshakeCompleted = NO;
        self.ownedByMac = NO;
        self.lastEventDescription = @"Mac connected (USB)";

        [self handleUSBClient:cfd];

        [self.hidDevice releaseAllInputs];
        [self closeFD:&_usbClientFD];
        self.usbConnected = NO;
        if (!self.wifiConnected) {
            self.activeTransportName = @"None";
            self.handshakeCompleted = NO;
            self.ownedByMac = NO;
            self.lastEventDescription = @"Disconnected — listening";
        }
    }
}

- (void)handleUSBClient:(int)cfd {
    NSMutableData *buffer = [NSMutableData data];
    uint8_t chunk[4096];

    while (self.isRunning && self.usbClientFD == cfd) {
        ssize_t n = recv(cfd, chunk, sizeof(chunk), 0);
        if (n > 0) {
            os_unfair_lock_lock(&_statsLock);
            self.bytesReceived += (uint64_t)n;
            _lastInputActivityNs = CPMonotonicNs();
            os_unfair_lock_unlock(&_statsLock);
            [buffer appendBytes:chunk length:(NSUInteger)n];
            [self parseControlBuffer:buffer isUSB:YES];
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
}

#pragma mark - Wireless TLS-PSK Listener + Bonjour (Port 27018)

- (void)startWiFiListener {
    [self stopWiFiListener];

    NSData *pskData = [self derivePSKData];
    NSData *idData = [@"crosspointer-v0.2" dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_data_t dPsk = dispatch_data_create(pskData.bytes, pskData.length, DISPATCH_TARGET_QUEUE_DEFAULT, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    dispatch_data_t dId = dispatch_data_create(idData.bytes, idData.length, DISPATCH_TARGET_QUEUE_DEFAULT, DISPATCH_DATA_DESTRUCTOR_DEFAULT);

    nw_parameters_t params = nw_parameters_create_secure_tcp(
        ^(nw_protocol_options_t tls_options) {
            sec_protocol_options_t sec = nw_tls_copy_sec_protocol_options(tls_options);
            sec_protocol_options_set_min_tls_protocol_version(sec, tls_protocol_version_TLSv12);
            sec_protocol_options_set_max_tls_protocol_version(sec, tls_protocol_version_TLSv12);
            sec_protocol_options_append_tls_ciphersuite(sec, (tls_ciphersuite_t)0x00A8); // TLS_PSK_WITH_AES_128_GCM_SHA256
            sec_protocol_options_add_pre_shared_key(sec, dPsk, dId);
        },
        ^(nw_protocol_options_t tcp_options) {
            nw_tcp_options_set_no_delay(tcp_options, true);
        }
    );
    nw_parameters_set_reuse_local_address(params, true);

    char portStr[16];
    snprintf(portStr, sizeof(portStr), "%d", CP_WIFI_TLS_PORT);
    nw_listener_t listener = nw_listener_create_with_port(portStr, params);
    if (!listener) {
        NSLog(@"[crosspointerd] Failed to create Wi-Fi TLS-PSK listener");
        return;
    }

    NSString *deviceName = [NSProcessInfo processInfo].hostName;
    if (deviceName.length == 0) deviceName = @"CrossPointer-iPad";
    nw_advertise_descriptor_t adv = nw_advertise_descriptor_create_bonjour_service(deviceName.UTF8String, "_crosspointer._tcp", "local.");
    nw_txt_record_t txt = nw_txt_record_create_dictionary();
    char udpPortStr[16];
    snprintf(udpPortStr, sizeof(udpPortStr), "%d", CP_WIFI_UDP_PORT);
    nw_txt_record_set_key(txt, "udpPort", (const uint8_t *)udpPortStr, strlen(udpPortStr));
    nw_txt_record_set_key(txt, "ver", (const uint8_t *)"2", 1);
    nw_advertise_descriptor_set_txt_record_object(adv, txt);
    nw_listener_set_advertise_descriptor(listener, adv);

    __weak typeof(self) weakSelf = self;
    nw_listener_set_queue(listener, self.wifiQueue);
    nw_listener_set_new_connection_handler(listener, ^(nw_connection_t conn) {
        [weakSelf handleNewWiFiConnection:conn];
    });
    nw_listener_set_state_changed_handler(listener, ^(nw_listener_state_t state, nw_error_t error) {
        if (state == nw_listener_state_ready) {
            NSLog(@"[crosspointerd] Wi-Fi TLS-PSK + Bonjour listening on :%d", CP_WIFI_TLS_PORT);
        } else if (state == nw_listener_state_failed) {
            NSLog(@"[crosspointerd] Wi-Fi listener failed: %@", error);
        }
    });

    self.wifiListener = listener;
    nw_listener_start(listener);
}

- (void)stopWiFiListener {
    if (self.wifiConnection) {
        nw_connection_cancel(self.wifiConnection);
        self.wifiConnection = nil;
    }
    if (self.wifiListener) {
        nw_listener_cancel(self.wifiListener);
        self.wifiListener = nil;
    }
    self.wifiConnected = NO;
}

- (void)handleNewWiFiConnection:(nw_connection_t)conn {
    if (self.wifiConnection) {
        nw_connection_cancel(self.wifiConnection);
        self.wifiConnection = nil;
    }
    [self.wifiReceiveBuffer setLength:0];

    self.wifiConnection = conn;
    nw_connection_set_queue(conn, self.wifiQueue);

    __weak typeof(self) weakSelf = self;
    nw_connection_set_state_changed_handler(conn, ^(nw_connection_state_t state, nw_error_t error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.wifiConnection != conn) return;

        if (state == nw_connection_state_ready) {
            strongSelf.wifiConnected = YES;
            if (!strongSelf.usbConnected) {
                strongSelf.activeTransportName = @"Wi-Fi";
                strongSelf.handshakeCompleted = NO;
                strongSelf.ownedByMac = NO;
                strongSelf.lastEventDescription = @"Mac connected (Wi-Fi TLS-PSK)";
            }
            [strongSelf wifiReceiveNextOn:conn];
        } else if (state == nw_connection_state_failed || state == nw_connection_state_cancelled) {
            [strongSelf.hidDevice releaseAllInputs];
            strongSelf.wifiConnected = NO;
            strongSelf.wifiConnection = nil;
            if (!strongSelf.usbConnected) {
                strongSelf.activeTransportName = @"None";
                strongSelf.handshakeCompleted = NO;
                strongSelf.ownedByMac = NO;
                strongSelf.lastEventDescription = @"Wi-Fi disconnected — listening";
            }
        }
    });

    nw_connection_start(conn);
}

- (void)wifiReceiveNextOn:(nw_connection_t)conn {
    __weak typeof(self) weakSelf = self;
    nw_connection_receive(conn, 1, 65536, ^(dispatch_data_t content, nw_content_context_t context, bool is_complete, nw_error_t error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.wifiConnection != conn) return;

        if (content) {
            dispatch_data_apply(content, ^bool(dispatch_data_t region, size_t offset, const void *buffer, size_t size) {
                [strongSelf.wifiReceiveBuffer appendBytes:buffer length:size];
                os_unfair_lock_lock(&strongSelf->_statsLock);
                strongSelf.bytesReceived += (uint64_t)size;
                strongSelf->_lastInputActivityNs = CPMonotonicNs();
                os_unfair_lock_unlock(&strongSelf->_statsLock);
                return true;
            });
            [strongSelf parseControlBuffer:strongSelf.wifiReceiveBuffer isUSB:NO];
        }

        if (error || is_complete) {
            nw_connection_cancel(conn);
            return;
        }
        [strongSelf wifiReceiveNextOn:conn];
    });
}

#pragma mark - Wireless Encrypted UDP Fast Path (Port 27017, Dual-Stack IPv6/IPv4)

- (void)runUDPListener {
    int fd = socket(AF_INET6, SOCK_DGRAM, 0);
    BOOL usingDualStackV6 = NO;
    if (fd >= 0) {
        int yes = 1;
        int v6only = 0;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6only, sizeof(v6only));
        int rcvBuf = 262144;
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, sizeof(rcvBuf));

        struct sockaddr_in6 addr6;
        memset(&addr6, 0, sizeof(addr6));
        addr6.sin6_family = AF_INET6;
        addr6.sin6_port = htons(CP_WIFI_UDP_PORT);
        addr6.sin6_addr = in6addr_any;

        if (bind(fd, (struct sockaddr *)&addr6, sizeof(addr6)) == 0) {
            usingDualStackV6 = YES;
        } else {
            NSLog(@"[crosspointerd] Dual-stack UDP bind(:%d) failed (%s), falling back to IPv4", CP_WIFI_UDP_PORT, strerror(errno));
            close(fd);
            fd = -1;
        }
    }

    if (fd < 0) {
        fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) {
            NSLog(@"[crosspointerd] UDP socket() failed: %s", strerror(errno));
            return;
        }

        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        int rcvBuf = 262144;
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, sizeof(rcvBuf));

        struct sockaddr_in addr4;
        memset(&addr4, 0, sizeof(addr4));
        addr4.sin_family = AF_INET;
        addr4.sin_port = htons(CP_WIFI_UDP_PORT);
        addr4.sin_addr.s_addr = htonl(INADDR_ANY);

        if (bind(fd, (struct sockaddr *)&addr4, sizeof(addr4)) < 0) {
            NSLog(@"[crosspointerd] UDP IPv4 bind(:%d) failed: %s", CP_WIFI_UDP_PORT, strerror(errno));
            close(fd);
            return;
        }
    }

    self.udpFD = fd;
    NSLog(@"[crosspointerd] UDP fast-path listening on :%d (%@)",
          CP_WIFI_UDP_PORT,
          usingDualStackV6 ? @"IPv6+IPv4 dual-stack" : @"IPv4 only");

    uint8_t pkt[128];
    while (self.isRunning && self.udpFD == fd) {
        ssize_t n = recvfrom(fd, pkt, sizeof(pkt), 0, NULL, NULL);
        if (n == 36) {
            [self handleUDPMovementPacket:pkt];
        } else if (n > 0) {
            os_unfair_lock_lock(&_statsLock);
            self.droppedPackets++;
            self.udpMovementPacketsDropped++;
            os_unfair_lock_unlock(&_statsLock);
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0) {
            break;
        }
    }
}

- (void)handleUDPMovementPacket:(const uint8_t *)pkt {
    uint64_t tStartUs = CPMonotonicUs();

    uint32_t sidLE = 0, seqLE = 0;
    memcpy(&sidLE, pkt + 0, 4);
    memcpy(&seqLE, pkt + 4, 4);
    uint32_t sid = CFSwapInt32LittleToHost(sidLE);
    uint32_t seq = CFSwapInt32LittleToHost(seqLE);

    uint32_t expectedSID = 0;
    uint8_t sessionKey[32];
    os_unfair_lock_lock(&_udpLock);
    expectedSID = _udpSessionID;
    memcpy(sessionKey, _udpSessionKey, sizeof(sessionKey));
    os_unfair_lock_unlock(&_udpLock);

    if (sid != expectedSID) {
        os_unfair_lock_lock(&_statsLock);
        self.droppedPackets++;
        uint64_t drops = ++self.udpMovementPacketsDropped;
        os_unfair_lock_unlock(&_statsLock);
        if (drops == 1) {
            NSLog(@"[crosspointerd] UDP drop: session mismatch got=0x%08x expected=0x%08x", sid, expectedSID);
        }
        return;
    }

    // Verify 12-byte truncated HMAC-SHA256
    uint8_t expectedHmac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, sessionKey + 16, 16, pkt, 24, expectedHmac);
    uint8_t diff = 0;
    for (int i = 0; i < 12; i++) {
        diff |= (pkt[24 + i] ^ expectedHmac[i]);
    }
    if (diff != 0) {
        os_unfair_lock_lock(&_statsLock);
        self.droppedPackets++;
        uint64_t drops = ++self.udpMovementPacketsDropped;
        os_unfair_lock_unlock(&_statsLock);
        if (drops == 1) {
            NSLog(@"[crosspointerd] UDP drop: HMAC mismatch seq=%u", seq);
        }
        return;
    }

    // Decrypt 8-byte payload with AES-128-CTR
    uint8_t plain[8];
    size_t moved = 0;
    CCCryptorRef cryptor = NULL;
    CCCryptorStatus st = CCCryptorCreateWithMode(
        kCCEncrypt, kCCModeCTR, kCCAlgorithmAES, ccNoPadding,
        pkt, sessionKey, 16, NULL, 0, 0, kCCModeOptionCTR_BE, &cryptor
    );
    if (st != kCCSuccess || !cryptor) {
        if (cryptor) CCCryptorRelease(cryptor);
        return;
    }
    st = CCCryptorUpdate(cryptor, pkt + 16, 8, plain, 8, &moved);
    CCCryptorRelease(cryptor);
    if (st != kCCSuccess || moved != 8) return;

    int16_t dxLE = 0, dyLE = 0;
    memcpy(&dxLE, plain + 0, 2);
    memcpy(&dyLE, plain + 2, 2);
    int16_t dx = (int16_t)CFSwapInt16LittleToHost((uint16_t)dxLE);
    int16_t dy = (int16_t)CFSwapInt16LittleToHost((uint16_t)dyLE);
    uint8_t buttonMask = plain[4];
    uint8_t flags = plain[5];
    BOOL isProbe = (flags & 0x01) != 0;

    // Validate sequence number monotonically inside the active session
    os_unfair_lock_lock(&_udpLock);
    if (sid != _udpSessionID || seq <= _lastUDPSeq) {
        os_unfair_lock_unlock(&_udpLock);
        os_unfair_lock_lock(&_statsLock);
        self.outOfOrderPackets++;
        self.droppedPackets++;
        self.udpMovementPacketsDropped++;
        os_unfair_lock_unlock(&_statsLock);
        return;
    }
    uint32_t gap = (_lastUDPSeq > 0 && seq > _lastUDPSeq + 1) ? (seq - _lastUDPSeq - 1) : 0;
    _lastUDPSeq = seq;
    os_unfair_lock_unlock(&_udpLock);

    // Handle UDP path verification probe (can arrive before ownership grant)
    if (isProbe) {
        NSLog(@"[crosspointerd] UDP fast-path probe verified (sid=0x%08x seq=%u)", sid, seq);
        NSData *ackData = [NSData dataWithBytes:&sidLE length:4];
        [self sendMessageType:CPMessageTypeUDPProbeAck payload:ackData sequence:seq isUSB:NO];
        os_unfair_lock_lock(&_statsLock);
        self.bytesReceived += 36;
        self.packetsReceived++;
        _lastInputActivityNs = CPMonotonicNs();
        os_unfair_lock_unlock(&_statsLock);
        return;
    }

    if (!self.ownedByMac) {
        os_unfair_lock_lock(&_statsLock);
        self.droppedPackets++;
        self.udpMovementPacketsDropped++;
        os_unfair_lock_unlock(&_statsLock);
        return;
    }

    [self.hidDevice syncMouseButtonMask:buttonMask];
    [self.hidDevice sendMouseDeltaX:dx deltaY:dy];

    uint64_t procUs = CPMonotonicUs() - tStartUs;
    os_unfair_lock_lock(&_statsLock);
    self.bytesReceived += 36;
    self.packetsReceived++;
    self.eventsInjected++;
    uint64_t udpRx = ++self.udpMovementPacketsReceived;
    self.lastDecodedDeltaX = dx;
    self.lastDecodedDeltaY = dy;
    self.droppedPackets += gap;
    self.accumProcessUs += procUs;
    self.accumProcessCount++;
    _lastInputActivityNs = CPMonotonicNs();
    os_unfair_lock_unlock(&_statsLock);

    if (udpRx == 1 || (udpRx % 500) == 0) {
        NSLog(@"[crosspointerd] UDP move #%llu seq=%u dx=%d dy=%d mask=%u", udpRx, seq, dx, dy, buttonMask);
    }
}

#pragma mark - Shared Control Protocol Parser

- (void)parseControlBuffer:(NSMutableData *)buffer isUSB:(BOOL)isUSB {
    while (buffer.length >= kCPHeaderSize) {
        const uint8_t *bytes = (const uint8_t *)buffer.bytes;
        uint32_t magic = 0;
        memcpy(&magic, bytes, 4);
        magic = CFSwapInt32LittleToHost(magic);

        if (magic != kCPMagic) {
            self.errorsCount++;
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
            }
            [buffer setLength:0];
            return;
        }

        uint8_t version = bytes[4];
        if (version != kCPVersion) {
            self.errorsCount++;
            [buffer setLength:0];
            return;
        }

        uint8_t msgType = bytes[5];
        uint32_t payloadLen = 0, seqNum = 0;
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
        if (buffer.length < totalLen) return;

        NSData *payload = [NSData dataWithBytes:(bytes + kCPHeaderSize) length:payloadLen];
        [buffer replaceBytesInRange:NSMakeRange(0, totalLen) withBytes:NULL length:0];

        os_unfair_lock_lock(&_statsLock);
        self.packetsReceived++;
        os_unfair_lock_unlock(&_statsLock);

        [self handleControlMessage:msgType payload:payload sequence:seqNum isUSB:isUSB];
    }
}

- (void)handleControlMessage:(uint8_t)msgType payload:(NSData *)payload sequence:(uint32_t)sequence isUSB:(BOOL)isUSB {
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
            [self regenerateUDPSessionKey];
            self.handshakeCompleted = YES;
            self.activeTransportName = isUSB ? @"USB" : @"Wi-Fi";
            self.lastEventDescription = isUSB ? @"USB Handshake complete" : @"Wi-Fi TLS Handshake complete";

            // 40-byte HandshakeAckPayload: udpPort(2), hidBackend(1), pad(1), sessionID(4), sessionKey(32)
            uint8_t ack[40];
            memset(ack, 0, sizeof(ack));
            uint16_t portLE = CFSwapInt16HostToLittle(CP_WIFI_UDP_PORT);
            os_unfair_lock_lock(&_udpLock);
            uint32_t sidLE = CFSwapInt32HostToLittle(_udpSessionID);
            memcpy(ack + 0, &portLE, 2);
            ack[2] = (uint8_t)self.hidDevice.backendType;
            memcpy(ack + 4, &sidLE, 4);
            memcpy(ack + 8, _udpSessionKey, 32);
            os_unfair_lock_unlock(&_udpLock);

            [self sendMessageType:CPMessageTypeHandshakeAck payload:[NSData dataWithBytes:ack length:40] sequence:0 isUSB:isUSB];
            break;
        }
        case CPMessageTypeOwnershipRequest: {
            self.ownedByMac = YES;
            _lastInputActivityNs = CPMonotonicNs();
            self.lastEventDescription = @"Controlling iPad (System HID active)";
            [self sendMessageType:CPMessageTypeOwnershipGrant payload:[self ownershipPayloadWithType:1] sequence:0 isUSB:isUSB];
            break;
        }
        case CPMessageTypeOwnershipRelease: {
            [self.hidDevice releaseAllInputs];
            self.ownedByMac = NO;
            self.lastEventDescription = @"Released back to Mac";
            [self sendMessageType:CPMessageTypeOwnershipRelease payload:[self ownershipPayloadWithType:2] sequence:0 isUSB:isUSB];
            break;
        }
        case CPMessageTypeConfigUpdate: {
            if (payload.length >= 4) {
                uint16_t hzLE = 0;
                memcpy(&hzLE, payload.bytes, 2);
                self.targetHz = CFSwapInt16LittleToHost(hzLE);
            }
            break;
        }
        case CPMessageTypeInputStateSync: {
            if (self.ownedByMac && payload.length >= 8) {
                const uint8_t *p = (const uint8_t *)payload.bytes;
                uint8_t buttonMask = p[0];
                uint32_t modsLE = 0;
                memcpy(&modsLE, p + 4, 4);
                uint32_t mods = CFSwapInt32LittleToHost(modsLE);
                [self.hidDevice syncMouseButtonMask:buttonMask];
                [self.hidDevice syncMacModifiers:mods];
            }
            break;
        }
        case CPMessageTypeInputEvent: {
            if (!self.ownedByMac || payload.length < sizeof(CPInputEventPayload)) break;
            CPInputEventPayload ev;
            memcpy(&ev, payload.bytes, sizeof(CPInputEventPayload));
            ev.deltaX = (int16_t)CFSwapInt16LittleToHost((uint16_t)ev.deltaX);
            ev.deltaY = (int16_t)CFSwapInt16LittleToHost((uint16_t)ev.deltaY);
            ev.modifiers = CFSwapInt32LittleToHost(ev.modifiers);
            ev.keyCode = CFSwapInt16LittleToHost(ev.keyCode);
            [self processInputEvent:ev];
            break;
        }
        case CPMessageTypePing: {
            uint64_t t2Us = CPMonotonicUs();
            uint64_t t1Ns = 0;
            if (payload.length >= 8) {
                uint64_t t1LE = 0;
                memcpy(&t1LE, payload.bytes, 8);
                t1Ns = CFSwapInt64LittleToHost(t1LE);
            }
            uint64_t t3Us = CPMonotonicUs();
            uint8_t pong[24];
            uint64_t t1Out = CFSwapInt64HostToLittle(t1Ns);
            uint64_t t2Out = CFSwapInt64HostToLittle(t2Us);
            uint64_t t3Out = CFSwapInt64HostToLittle(t3Us);
            memcpy(pong + 0, &t1Out, 8);
            memcpy(pong + 8, &t2Out, 8);
            memcpy(pong + 16, &t3Out, 8);
            [self sendMessageType:CPMessageTypePong payload:[NSData dataWithBytes:pong length:24] sequence:sequence isUSB:isUSB];
            break;
        }
        case CPMessageTypeDisconnect: {
            [self.hidDevice releaseAllInputs];
            self.ownedByMac = NO;
            if (isUSB && self.usbClientFD >= 0) shutdown(self.usbClientFD, SHUT_RDWR);
            else if (!isUSB && self.wifiConnection) nw_connection_cancel(self.wifiConnection);
            break;
        }
        default:
            break;
    }
}

- (void)processInputEvent:(CPInputEventPayload)ev {
    uint64_t tStartUs = CPMonotonicUs();

    switch (ev.eventType) {
        case CPInputEventTypeMouseMove:
        case CPInputEventTypeMouseDrag:
            [self.hidDevice sendMouseDeltaX:ev.deltaX deltaY:ev.deltaY];
            os_unfair_lock_lock(&_statsLock);
            self.tcpMovementPacketsReceived++;
            self.lastDecodedDeltaX = ev.deltaX;
            self.lastDecodedDeltaY = ev.deltaY;
            os_unfair_lock_unlock(&_statsLock);
            break;
        case CPInputEventTypeMouseDown:
            [self.hidDevice sendMouseButton:ev.button pressed:YES];
            break;
        case CPInputEventTypeMouseUp:
            [self.hidDevice sendMouseButton:ev.button pressed:NO];
            break;
        case CPInputEventTypeScroll:
            [self.hidDevice sendScrollDeltaX:ev.deltaX deltaY:ev.deltaY];
            break;
        case CPInputEventTypeKeyDown:
            [self.hidDevice sendMacKeyCode:ev.keyCode pressed:YES modifiers:ev.modifiers];
            break;
        case CPInputEventTypeKeyUp:
            [self.hidDevice sendMacKeyCode:ev.keyCode pressed:NO modifiers:ev.modifiers];
            break;
        case CPInputEventTypeModifiersChanged:
            [self.hidDevice syncMacModifiers:ev.modifiers];
            break;
        default:
            break;
    }

    uint64_t procUs = CPMonotonicUs() - tStartUs;
    os_unfair_lock_lock(&_statsLock);
    self.eventsInjected++;
    self.accumProcessUs += procUs;
    self.accumProcessCount++;
    os_unfair_lock_unlock(&_statsLock);
}

- (NSData *)ownershipPayloadWithType:(uint8_t)requestType {
    uint8_t buf[16];
    memset(buf, 0, sizeof(buf));
    buf[0] = requestType;
    uint64_t pid = CFSwapInt64HostToLittle((uint64_t)getpid());
    memcpy(buf + 4, &pid, 8);
    return [NSData dataWithBytes:buf length:16];
}

- (void)sendActiveControlMessage:(CPMessageType)msgType payload:(NSData *)payload sequence:(uint32_t)sequence {
    if (self.usbConnected && self.usbClientFD >= 0) {
        [self sendMessageType:msgType payload:payload sequence:sequence isUSB:YES];
    } else if (self.wifiConnected && self.wifiConnection) {
        [self sendMessageType:msgType payload:payload sequence:sequence isUSB:NO];
    }
}

- (void)sendMessageType:(uint8_t)msgType payload:(NSData *)payload sequence:(uint32_t)sequence isUSB:(BOOL)isUSB {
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

    if (isUSB) {
        int cfd = self.usbClientFD;
        if (cfd < 0) return;
        const uint8_t *ptr = (const uint8_t *)packet.bytes;
        size_t total = packet.length;
        size_t sent = 0;
        while (sent < total) {
            ssize_t n = send(cfd, ptr + sent, total - sent, 0);
            if (n > 0) sent += (size_t)n;
            else if (n < 0 && errno == EINTR) continue;
            else {
                self.errorsCount++;
                return;
            }
        }
        os_unfair_lock_lock(&_statsLock);
        self.bytesSent += (uint64_t)total;
        self.packetsSent++;
        os_unfair_lock_unlock(&_statsLock);
    } else {
        nw_connection_t conn = self.wifiConnection;
        if (!conn) return;
        dispatch_data_t d = dispatch_data_create(packet.bytes, packet.length, DISPATCH_TARGET_QUEUE_DEFAULT, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        NSUInteger len = packet.length;
        nw_connection_send(conn, d, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t error) {
            os_unfair_lock_lock(&self->_statsLock);
            if (error) {
                self.errorsCount++;
            } else {
                self.bytesSent += (uint64_t)len;
                self.packetsSent++;
            }
            os_unfair_lock_unlock(&self->_statsLock);
        });
    }
}

#pragma mark - Local Diagnostics & Pairing IPC (127.0.0.1:27016)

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
        close(fd);
        return;
    }
    if (listen(fd, 4) < 0) {
        close(fd);
        return;
    }

    self.diagListenFD = fd;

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
                [self sendActiveControlMessage:CPMessageTypeOwnershipRelease payload:[self ownershipPayloadWithType:2] sequence:0];
            } else if ([cmd isEqualToString:@"REQUEST"]) {
                if ((self.usbConnected || self.wifiConnected) && self.handshakeCompleted) {
                    self.ownedByMac = YES;
                    _lastInputActivityNs = CPMonotonicNs();
                    [self sendActiveControlMessage:CPMessageTypeOwnershipGrant payload:[self ownershipPayloadWithType:1] sequence:0];
                }
            } else if ([cmd isEqualToString:@"REGEN_PAIRING"]) {
                self.pairingCode = [self generateAndSaveNewPairingCode];
                dispatch_async(self.wifiQueue, ^{
                    [self startWiFiListener];
                });
            } else if ([cmd isEqualToString:@"RESET_STATS"]) {
                os_unfair_lock_lock(&_statsLock);
                self.bytesSent = 0;
                self.bytesReceived = 0;
                self.packetsSent = 0;
                self.packetsReceived = 0;
                self.eventsInjected = 0;
                self.droppedPackets = 0;
                self.outOfOrderPackets = 0;
                self.udpMovementPacketsReceived = 0;
                self.udpMovementPacketsDropped = 0;
                self.tcpMovementPacketsReceived = 0;
                self.lastDecodedDeltaX = 0;
                self.lastDecodedDeltaY = 0;
                self.errorsCount = 0;
                self.prevPacketsReceived = 0;
                self.prevEventsInjected = 0;
                os_unfair_lock_unlock(&_statsLock);
            }
        }

        NSDictionary *status = @{
            @"daemonRunning": @(self.isRunning),
            @"hidBackend": self.hidDevice.backendDescription ?: @"Unknown",
            @"virtualMouseReady": @(self.hidDevice.virtualMouseReady),
            @"virtualKeyboardReady": @(self.hidDevice.virtualKeyboardReady),
            @"diagnosticMessage": self.hidDevice.lastDiagnosticMessage ?: @"",
            @"usbConnected": @(self.usbConnected),
            @"wifiConnected": @(self.wifiConnected),
            @"activeTransport": self.activeTransportName ?: @"None",
            @"handshakeCompleted": @(self.handshakeCompleted),
            @"ownedByMac": @(self.ownedByMac),
            @"pairingCode": self.pairingCode ?: @"000000",
            @"targetHz": @(self.targetHz),
            @"macScreenWidth": @(self.macScreenWidth),
            @"macScreenHeight": @(self.macScreenHeight),
            @"bytesSent": @(self.bytesSent),
            @"bytesReceived": @(self.bytesReceived),
            @"packetsSent": @(self.packetsSent),
            @"packetsReceived": @(self.packetsReceived),
            @"eventsInjected": @(self.eventsInjected),
            @"rxPacketsPerSec": @(self.rxPacketsPerSec),
            @"eventsInjectedPerSec": @(self.eventsInjectedPerSec),
            @"droppedPackets": @(self.droppedPackets),
            @"outOfOrderPackets": @(self.outOfOrderPackets),
            @"udpMovementPacketsReceived": @(self.udpMovementPacketsReceived),
            @"udpMovementPacketsDropped": @(self.udpMovementPacketsDropped),
            @"tcpMovementPacketsReceived": @(self.tcpMovementPacketsReceived),
            @"lastDecodedDeltaX": @(self.lastDecodedDeltaX),
            @"lastDecodedDeltaY": @(self.lastDecodedDeltaY),
            @"avgProcessUs": @(self.avgProcessUs),
            @"cpuTenthsPercent": @(self.cpuTenthsPercent),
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
