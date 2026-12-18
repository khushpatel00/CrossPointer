//
//  Tweak.xm
//  CrossPointer Jailbreak Tweak
//
//  Hooks SpringBoard to start the local loopback IPC server (127.0.0.1:27016)
//  that receives forwarded events from CrossPointerPad.
//

#import <UIKit/UIKit.h>
#import "CrossPointerServer.h"

@interface SpringBoard : UIApplication
@end

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CrossPointerServer *server = [CrossPointerServer sharedInstance];
        [server start];
        NSLog(@"[CrossPointerTweak] Server started on 127.0.0.1:%d", CP_IPC_PORT);
    });
}

%end
