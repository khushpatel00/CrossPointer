//
//  CrossPointerServer.m
//  CrossPointer Jailbreak Tweak
//
//  POSIX TCP loopback server on 127.0.0.1:27016 receiving IPC frames
//  from CrossPointerPad and dispatching them to IOHIDEventInjection.
//

#import "CrossPointerServer.h"
#import "IOHIDEventInjection.h"
#import <arpa/inet.h>
#import <errno.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>

@interface CrossPointerServer ()

@property (nonatomic, assign) int listenFD;
@property (nonatomic, assign) int clientFD;
@property (nonatomic, strong) dispatch_queue_t serverQueue;
@property (nonatomic, assign) BOOL isRunning;
@property (nonatomic, assign) BOOL isInputActive;
@property (nonatomic, strong) IOHIDEventInjection *eventInjection;

@end

@implementation CrossPointerServer

+ (instancetype)sharedInstance {
    static CrossPointerServer *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[CrossPointerServer alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenFD = -1;
        _clientFD = -1;
        _serverQueue = dispatch_queue_create("com.crosspointer.tweak.ipc", DISPATCH_QUEUE_SERIAL);
        _eventInjection = [[IOHIDEventInjection alloc] init];
    }
    return self;
}

- (void)start {
    if (_isRunning) return;
    _isRunning = YES;

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.eventInjection activate];
    });

    dispatch_async(_serverQueue, ^{
        [self runAcceptLoop];
    });
}

- (void)stop {
    if (!_isRunning) return;
    _isRunning = NO;

    if (_clientFD >= 0) {
        shutdown(_clientFD, SHUT_RDWR);
        close(_clientFD);
        _clientFD = -1;
    }

    if (_listenFD >= 0) {
        shutdown(_listenFD, SHUT_RDWR);
        close(_listenFD);
        _listenFD = -1;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.eventInjection deactivate];
    });
}

- (void)runAcceptLoop {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        NSLog(@"[CrossPointerTweak] socket() failed: %s", strerror(errno));
        _isRunning = NO;
        return;
    }

    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(CP_IPC_PORT);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        NSLog(@"[CrossPointerTweak] bind(127.0.0.1:%d) failed: %s", CP_IPC_PORT, strerror(errno));
        close(fd);
        _isRunning = NO;
        return;
    }

    if (listen(fd, 2) < 0) {
        NSLog(@"[CrossPointerTweak] listen() failed: %s", strerror(errno));
        close(fd);
        _isRunning = NO;
        return;
    }

    _listenFD = fd;
    NSLog(@"[CrossPointerTweak] Listening on 127.0.0.1:%d", CP_IPC_PORT);

    while (_isRunning) {
        struct sockaddr_in clientAddr;
        socklen_t clientLen = sizeof(clientAddr);
        int cfd = accept(fd, (struct sockaddr *)&clientAddr, &clientLen);
        if (cfd < 0) {
            if (!_isRunning) break;
            if (errno == EINTR) continue;
            NSLog(@"[CrossPointerTweak] accept() failed: %s", strerror(errno));
            usleep(100000);
            continue;
        }

        _clientFD = cfd;
        NSLog(@"[CrossPointerTweak] CrossPointerPad connected to IPC");
        [self handleClientFD:cfd];
        close(cfd);
        if (_clientFD == cfd) _clientFD = -1;
        [self setActiveState:NO];
        NSLog(@"[CrossPointerTweak] CrossPointerPad disconnected from IPC");
    }
}

- (BOOL)readExact:(int)fd buffer:(uint8_t *)buf count:(size_t)count {
    size_t total = 0;
    while (total < count && _isRunning) {
        ssize_t n = recv(fd, buf + total, count - total, 0);
        if (n > 0) {
            total += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return NO;
        }
    }
    return total == count;
}

- (void)handleClientFD:(int)cfd {
    uint8_t header[4];
    while (_isRunning) {
        if (![self readExact:cfd buffer:header count:4]) {
            break;
        }

        if (header[0] != CP_IPC_MAGIC) {
            NSLog(@"[CrossPointerTweak] Invalid IPC magic: 0x%02x", header[0]);
            break;
        }

        uint8_t command = header[1];
        uint16_t length = (uint16_t)header[2] | ((uint16_t)header[3] << 8);
        if (length > 1024) {
            NSLog(@"[CrossPointerTweak] IPC payload too large: %u", length);
            break;
        }

        uint8_t payload[1024];
        if (length > 0 && ![self readExact:cfd buffer:payload count:length]) {
            break;
        }

        if (command == CPIPCCommandSetActive && length >= 1) {
            BOOL active = payload[0] != 0;
            [self setActiveState:active];
        } else if (command == CPIPCCommandInputEvent && length >= sizeof(CPInputEventPayload)) {
            CPInputEventPayload event;
            memcpy(&event, payload, sizeof(CPInputEventPayload));
            [self dispatchInputEvent:event];
        }
    }
}

- (void)setActiveState:(BOOL)active {
    _isInputActive = active;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.eventInjection setInputEnabled:active];
    });
}

- (void)dispatchInputEvent:(CPInputEventPayload)event {
    CGPoint point = CGPointMake((CGFloat)event.x, (CGFloat)event.y);

    dispatch_async(dispatch_get_main_queue(), ^{
        switch (event.eventType) {
            case CPInputEventTypeMouseMove:
            case CPInputEventTypeMouseDrag:
                [self.eventInjection injectMouseMoveToPoint:point];
                break;
            case CPInputEventTypeMouseDown:
                [self.eventInjection injectMouseButton:event.button pressed:YES atPoint:point];
                break;
            case CPInputEventTypeMouseUp:
                [self.eventInjection injectMouseButton:event.button pressed:NO atPoint:point];
                break;
            case CPInputEventTypeScroll:
                [self.eventInjection injectScrollDeltaX:event.deltaX deltaY:event.deltaY atPoint:point];
                break;
            case CPInputEventTypeKeyDown:
                [self.eventInjection injectKeyEvent:event.keyCode pressed:YES modifiers:event.modifiers];
                break;
            case CPInputEventTypeKeyUp:
                [self.eventInjection injectKeyEvent:event.keyCode pressed:NO modifiers:event.modifiers];
                break;
            case CPInputEventTypeModifiersChanged:
                [self.eventInjection injectModifiersChanged:event.modifiers];
                break;
            default:
                break;
        }
    });
}

@end
