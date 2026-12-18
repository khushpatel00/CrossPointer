//
//  CrossPointerServer.m
//  CrossPointer Jailbreak Tweak
//
//  Server implementation for USB communication and system-wide input injection
//

#import "CrossPointerServer.h"
#import "IOHIDEventInjection.h"

@interface CrossPointerServer ()

@property (nonatomic, strong) NWListener *listener;
@property (nonatomic, strong) NWConnection *connection;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, assign) BOOL isRunning;
@property (nonatomic, assign) BOOL isInputActive;
@property (nonatomic, assign) BOOL handshakeCompleted;
@property (nonatomic, assign) uint32_t sequenceNumber;
@property (nonatomic, strong) NSMutableData *receiveBuffer;
@property (nonatomic, assign) uint16_t macScreenWidth;
@property (nonatomic, assign) uint16_t macScreenHeight;
@property (nonatomic, assign) uint16_t macScaleFactor;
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
        _queue = dispatch_queue_create("com.crosspointer.server", DISPATCH_QUEUE_SERIAL);
        _receiveBuffer = [NSMutableData data];
        _sequenceNumber = 0;
        _eventInjection = [[IOHIDEventInjection alloc] init];
    }
    return self;
}

- (void)start {
    if (_isRunning) return;
    
    _isRunning = YES;
    _handshakeCompleted = NO;
    
    // Start event injection system
    [_eventInjection activate];
    
    // Start network listener on usbmuxd port (27015)
    NWParameters *parameters = [NWParameters tcp];
    parameters.allowLocalEndpointReuse = YES;
    parameters.includePeerToPeer = YES;
    
    NSError *error = nil;
    _listener = [[NWListener alloc] initWithParameters:parameters error:&error];
    
    if (error) {
        NSLog(@"CrossPointer: Failed to create listener: %@", error);
        _isRunning = NO;
        return;
    }
    
    // Bind to port 27015 (standard usbmuxd port)
    [_listener setService:NWListenerServiceRegistration(domain:@"local", type:@"_crosspointer._tcp", name:nil, port:27015)];
    
    __weak typeof(self) weakSelf = self;
    _listener.newConnectionHandler = ^(NWConnection *newConnection) {
        [weakSelf handleNewConnection:newConnection];
    };
    
    _listener.stateUpdateHandler = ^(NWListenerState state) {
        [weakSelf handleListenerState:state];
    };
    
    [_listener startQueue:_queue];
    NSLog(@"CrossPointer: Server listening on port 27015");
}

- (void)stop {
    if (!_isRunning) return;
    
    _isRunning = NO;
    _handshakeCompleted = NO;
    
    [_listener cancel];
    _listener = nil;
    
    [_connection cancel];
    _connection = nil;
    
    [_eventInjection deactivate];
    
    NSLog(@"CrossPointer: Server stopped");
}

- (void)handleNewConnection:(NWConnection *)newConnection {
    // Close existing connection
    [_connection cancel];
    
    _connection = newConnection;
    
    __weak typeof(self) weakSelf = self;
    _connection.stateUpdateHandler = ^(NWConnectionState state) {
        [weakSelf handleConnectionState:state];
    };
    
    [_connection startQueue:_queue];
    [self receiveLoop];
}

- (void)handleListenerState:(NWListenerState)state {
    switch (state) {
        case NWListenerStateReady:
            NSLog(@"CrossPointer: Listener ready");
            break;
        case NWListenerStateFailed:
            NSLog(@"CrossPointer: Listener failed");
            break;
        case NWListenerStateCancelled:
            NSLog(@"CrossPointer: Listener cancelled");
            break;
        default:
            break;
    }
}

- (void)handleConnectionState:(NWConnectionState)state {
    switch (state) {
        case NWConnectionStateReady:
            NSLog(@"CrossPointer: Connection ready");
            _handshakeCompleted = NO;
            if ([_delegate respondsToSelector:@selector(crossPointerServerDidConnect:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [_delegate crossPointerServerDidConnect:self];
                });
            }
            break;
        case NWConnectionStateFailed:
            NSLog(@"CrossPointer: Connection failed");
            [self handleDisconnection];
            break;
        case NWConnectionStateCancelled:
            NSLog(@"CrossPointer: Connection cancelled");
            [self handleDisconnection];
            break;
        default:
            break;
    }
}

- (void)receiveLoop {
    __weak typeof(self) weakSelf = self;
    [_connection receiveMinimumIncompleteLength:1 maximumLength:65536 completion:^(NSData * _Nullable content, NWConnectionContentContext * _Nullable contentContext, BOOL isComplete, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        
        if (content && content.length > 0) {
            [strongSelf handleReceivedData:content];
        }
        
        if (error) {
            NSLog(@"CrossPointer: Receive error: %@", error);
            [strongSelf handleDisconnection];
            return;
        }
        
        if (isComplete) {
            NSLog(@"CrossPointer: Connection closed by peer");
            [strongSelf handleDisconnection];
            return;
        }
        
        // Continue receiving
        [strongSelf receiveLoop];
    }];
}

- (void)handleReceivedData:(NSData *)data {
    [_receiveBuffer appendData:data];
    
    while (YES) {
        CPParseResult result = [self parseNextMessage];
        if (result == CPParseResultComplete) {
            // Message handled in parseNextMessage
        } else if (result == CPParseResultIncomplete) {
            break;
        } else {
            [_receiveBuffer setData:[NSData data]];
            break;
        }
    }
}

typedef NS_ENUM(NSInteger, CPParseResult) {
    CPParseResultComplete,
    CPParseResultIncomplete,
    CPParseResultError
};

- (CPParseResult)parseNextMessage {
    const size_t headerSize = 24; // Magic(4) + Version(1) + Type(1) + Padding(2) + PayloadLen(4) + Seq(4) + Timestamp(8)
    
    if (_receiveBuffer.length < headerSize) {
        return CPParseResultIncomplete;
    }
    
    // Check magic
    uint32_t magic;
    [_receiveBuffer getBytes:&magic range:NSMakeRange(0, 4)];
    magic = CFSwapInt32LittleToHost(magic);
    
    if (magic != 0x43505850) { // "CPXP"
        // Try to find magic
        NSRange range = [_receiveBuffer rangeOfData:[NSData dataWithBytes:&magic length:4] options:0 range:NSMakeRange(0, _receiveBuffer.length)];
        if (range.location != NSNotFound) {
            [_receiveBuffer replaceBytesInRange:NSMakeRange(0, range.location) withBytes:NULL length:0];
            return [self parseNextMessage];
        }
        [_receiveBuffer setData:[NSData data]];
        return CPParseResultError;
    }
    
    uint8_t version;
    [_receiveBuffer getBytes:&version range:NSMakeRange(4, 1)];
    if (version != 1) {
        return CPParseResultError;
    }
    
    uint8_t messageType;
    [_receiveBuffer getBytes:&messageType range:NSMakeRange(5, 1)];
    
    uint32_t payloadLength;
    [_receiveBuffer getBytes:&payloadLength range:NSMakeRange(8, 4)];
    payloadLength = CFSwapInt32LittleToHost(payloadLength);
    
    uint32_t sequence;
    [_receiveBuffer getBytes:&sequence range:NSMakeRange(12, 4)];
    sequence = CFSwapInt32LittleToHost(sequence);
    
    size_t totalSize = headerSize + payloadLength;
    if (_receiveBuffer.length < totalSize) {
        return CPParseResultIncomplete;
    }
    
    // Extract payload
    NSData *payload = [_receiveBuffer subdataWithRange:NSMakeRange(headerSize, payloadLength)];
    [_receiveBuffer replaceBytesInRange:NSMakeRange(0, totalSize) withBytes:NULL length:0];
    
    // Handle message
    [self handleMessageType:messageType payload:payload sequence:sequence];
    
    return CPParseResultComplete;
}

- (void)handleMessageType:(uint8_t)messageType payload:(NSData *)payload sequence:(uint32_t)sequence {
    switch (messageType) {
        case CPMessageTypeHandshake:
            [self handleHandshake:payload];
            break;
        case CPMessageTypeOwnershipRequest:
            [self handleOwnershipRequest:payload];
            break;
        case CPMessageTypeOwnershipRelease:
            [self handleOwnershipRelease:payload];
            break;
        case CPMessageTypeInputEvent:
            [self handleInputEvent:payload];
            break;
        case CPMessageTypePing:
            [self sendPongWithSequence:sequence];
            break;
        case CPMessageTypeDisconnect:
            [self handleDisconnection];
            break;
        default:
            NSLog(@"CrossPointer: Unknown message type: 0x%02x", messageType);
            break;
    }
}

- (void)handleHandshake:(NSData *)payload {
    if (payload.length < 12) return;
    
    uint8_t clientType;
    [payload getBytes:&clientType range:NSMakeRange(0, 1)];
    
    [payload getBytes:&_macScreenWidth range:NSMakeRange(4, 2)];
    _macScreenWidth = CFSwapInt16LittleToHost(_macScreenWidth);
    
    [payload getBytes:&_macScreenHeight range:NSMakeRange(6, 2)];
    _macScreenHeight = CFSwapInt16LittleToHost(_macScreenHeight);
    
    [payload getBytes:&_macScaleFactor range:NSMakeRange(8, 2)];
    _macScaleFactor = CFSwapInt16LittleToHost(_macScaleFactor);
    
    uint32_t capabilities;
    [payload getBytes:&capabilities range:NSMakeRange(10, 4)];
    capabilities = CFSwapInt32LittleToHost(capabilities);
    
    NSLog(@"CrossPointer: Handshake from Mac: %ux%u scale:%u caps:0x%x", _macScreenWidth, _macScreenHeight, _macScaleFactor, capabilities);
    
    _handshakeCompleted = YES;
    [self sendHandshakeAck];
    
    // Update event injection with Mac screen dimensions
    [_eventInjection setMacScreenDimensions:_macScreenWidth height:_macScreenHeight];
}

- (void)handleOwnershipRequest:(NSData *)payload {
    NSLog(@"CrossPointer: Ownership request received");
    
    _isInputActive = YES;
    [_eventInjection setInputEnabled:YES];
    
    if ([_delegate respondsToSelector:@selector(crossPointerServer:ownershipChanged:)]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [_delegate crossPointerServer:self ownershipChanged:YES];
        });
    }
    
    [self sendOwnershipGrant];
}

- (void)handleOwnershipRelease:(NSData *)payload {
    NSLog(@"CrossPointer: Ownership release received");
    
    [self releaseOwnership];
}

- (void)releaseOwnership {
    _isInputActive = NO;
    [_eventInjection setInputEnabled:NO];
    
    if ([_delegate respondsToSelector:@selector(crossPointerServer:ownershipChanged:)]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [_delegate crossPointerServer:self ownershipChanged:NO];
        });
    }
    
    [self sendOwnershipRelease];
}

- (void)handleInputEvent:(NSData *)payload {
    if (!_isInputActive || payload.length < sizeof(CPInputEventPayload)) return;
    
    CPInputEventPayload event;
    [payload getBytes:&event length:sizeof(CPInputEventPayload)];
    
    // Convert from little-endian
    event.x = CFSwapInt16LittleToHost(event.x);
    event.y = CFSwapInt16LittleToHost(event.y);
    event.deltaX = CFSwapInt16LittleToHost(event.deltaX);
    event.deltaY = CFSwapInt16LittleToHost(event.deltaY);
    event.modifiers = CFSwapInt32LittleToHost(event.modifiers);
    event.keyCode = CFSwapInt16LittleToHost(event.keyCode);
    event.reserved = CFSwapInt16LittleToHost(event.reserved);
    
    // Map coordinates from Mac screen to iPad screen
    CGPoint mappedPoint = [self mapPointFromMac:CGPointMake(event.x, event.y)];
    
    switch (event.eventType) {
        case CPInputEventTypeMouseMove:
        case CPInputEventTypeMouseDrag:
            [_eventInjection injectMouseMoveToPoint:mappedPoint deltaX:event.deltaX deltaY:event.deltaY];
            break;
        case CPInputEventTypeMouseDown:
            [_eventInjection injectMouseButton:event.button pressed:YES atPoint:mappedPoint];
            break;
        case CPInputEventTypeMouseUp:
            [_eventInjection injectMouseButton:event.button pressed:NO atPoint:mappedPoint];
            break;
        case CPInputEventTypeScroll:
            [_eventInjection injectScrollDeltaX:event.deltaX deltaY:event.deltaY atPoint:mappedPoint isMomentum:event.reserved != 0];
            break;
        case CPInputEventTypeKeyDown:
            [_eventInjection injectKeyEvent:event.keyCode pressed:YES modifiers:event.modifiers];
            break;
        case CPInputEventTypeKeyUp:
            [_eventInjection injectKeyEvent:event.keyCode pressed:NO modifiers:event.modifiers];
            break;
        case CPInputEventTypeModifiersChanged:
            [_eventInjection injectModifiersChanged:event.modifiers];
            break;
        default:
            break;
    }
}

- (CGPoint)mapPointFromMac:(CGPoint)macPoint {
    if (_macScreenWidth == 0 || _macScreenHeight == 0) return macPoint;
    
    UIScreen *screen = [UIScreen mainScreen];
    CGFloat iPadWidth = screen.bounds.size.width * screen.scale;
    CGFloat iPadHeight = screen.bounds.size.height * screen.scale;
    
    // Map X
    double ratioX = macPoint.x / _macScreenWidth;
    CGFloat mappedX = ratioX * iPadWidth;
    
    // Map Y (flip: macOS bottom-left, iOS top-left)
    double flippedY = (_macScreenHeight - 1 - macPoint.y) / _macScreenHeight;
    CGFloat mappedY = flippedY * iPadHeight;
    
    return CGPointMake(mappedX, mappedY);
}

- (void)handleDisconnection {
    if (!_isRunning) return;
    
    BOOL wasInputActive = _isInputActive;
    _isInputActive = NO;
    _handshakeCompleted = NO;
    
    [_connection cancel];
    _connection = nil;
    
    if (wasInputActive) {
        [_eventInjection setInputEnabled:NO];
    }
    
    if ([_delegate respondsToSelector:@selector(crossPointerServerDidDisconnect:error:)]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [_delegate crossPointerServerDidDisconnect:self error:nil];
        });
    }
    
    NSLog(@"CrossPointer: Disconnected");
}

- (void)sendData:(NSData *)data {
    if (!_connection || _connection.state != NWConnectionStateReady) return;
    
    __weak typeof(self) weakSelf = self;
    [_connection sendContent:data completion:NWConnectionSendCompletion.contentProcessed(^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf && error) {
            NSLog(@"CrossPointer: Send error: %@", error);
        }
    })];
}

- (void)sendHandshakeAck {
    NSData *data = [self buildMessageWithType:CPMessageTypeHandshakeAck payload:[NSData data] sequence:0];
    [self sendData:data];
}

- (void)sendOwnershipGrant {
    uint64_t clientId = (uint64_t)getpid();
    NSData *payload = [self buildOwnershipPayloadWithType:1 clientId:clientId];
    NSData *data = [self buildMessageWithType:CPMessageTypeOwnershipGrant payload:payload sequence:[self nextSequence]];
    [self sendData:data];
}

- (void)sendOwnershipRelease {
    uint64_t clientId = (uint64_t)getpid();
    NSData *payload = [self buildOwnershipPayloadWithType:2 clientId:clientId];
    NSData *data = [self buildMessageWithType:CPMessageTypeOwnershipRelease payload:payload sequence:[self nextSequence]];
    [self sendData:data];
}

- (void)sendCursorPosition:(CGPoint)position {
    uint16_t x = (uint16_t)position.x;
    uint16_t y = (uint16_t)position.y;
    
    NSMutableData *payload = [NSMutableData data];
    [payload appendBytes:&x length:2];
    [payload appendBytes:&y length:2];
    
    NSData *data = [self buildMessageWithType:CPMessageTypeCursorPosition payload:payload sequence:[self nextSequence]];
    [self sendData:data];
}

- (void)sendPongWithSequence:(uint32_t)sequence {
    NSData *data = [self buildMessageWithType:CPMessageTypePong payload:[NSData data] sequence:sequence];
    [self sendData:data];
}

- (uint32_t)nextSequence {
    return OSAtomicIncrement32(&_sequenceNumber);
}

- (NSData *)buildMessageWithType:(uint8_t)type payload:(NSData *)payload sequence:(uint32_t)sequence {
    NSMutableData *data = [NSMutableData data];
    
    // Magic
    uint32_t magic = 0x43505850; // "CPXP" little-endian
    [data appendBytes:&magic length:4];
    
    // Version
    uint8_t version = 1;
    [data appendBytes:&version length:1];
    
    // Message type
    [data appendBytes:&type length:1];
    
    // Padding
    uint16_t padding = 0;
    [data appendBytes:&padding length:2];
    
    // Payload length
    uint32_t payloadLen = CFSwapInt32HostToLittle((uint32_t)payload.length);
    [data appendBytes:&payloadLen length:4];
    
    // Sequence number
    uint32_t seq = CFSwapInt32HostToLittle(sequence);
    [data appendBytes:&seq length:4];
    
    // Timestamp (microseconds since boot)
    uint64_t timestamp = CFSwapInt64HostToLittle((uint64_t)(mach_absolute_time() / 1000));
    [data appendBytes:&timestamp length:8];
    
    // Payload
    [data appendData:payload];
    
    return data;
}

- (NSData *)buildOwnershipPayloadWithType:(uint8_t)requestType clientId:(uint64_t)clientId {
    NSMutableData *payload = [NSMutableData data];
    
    [payload appendBytes:&requestType length:1];
    
    // Padding (7 bytes)
    uint64_t padding = 0;
    [payload appendBytes:&padding length:7];
    
    // Client ID
    uint64_t id = CFSwapInt64HostToLittle(clientId);
    [payload appendBytes:&id length:8];
    
    // Reserved
    uint32_t reserved = 0;
    [payload appendBytes:&reserved length:4];
    
    return payload;
}

@end
