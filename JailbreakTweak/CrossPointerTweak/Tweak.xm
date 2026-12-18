//
//  Tweak.xm
//  CrossPointer Jailbreak Tweak
//
//  Hooks into SpringBoard to enable system-wide mouse/keyboard injection
//  and provides the CrossPointerServer for USB communication
//

#import <SpringBoard/SpringBoard.h>
#import <UIKit/UIKit.h>
#import <IOKit/hid/IOHIDEventSystemClient.h>
#import <IOKit/hid/IOHIDEventServiceClient.h>
#import <IOKit/hid/IOHIDEventTypes.h>
#import <substrate.h>
#import "CrossPointerServer.h"

// Global server instance
static CrossPointerServer *sharedServer = nil;

// Hook SBSpringBoard to initialize our server on launch
%hook SBSpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    
    // Initialize CrossPointer server
    if (!sharedServer) {
        sharedServer = [[CrossPointerServer alloc] init];
        [sharedServer start];
        NSLog(@"CrossPointer: Server started");
    }
}

- (void)applicationWillTerminate:(id)application {
    if (sharedServer) {
        [sharedServer stop];
        sharedServer = nil;
        NSLog(@"CrossPointer: Server stopped");
    }
    %orig;
}

%end

// Hook SBApplication to allow input injection into any app
%hook SBApplication

- (BOOL)canReceiveInputEvents {
    // Allow all apps to receive injected input events
    return YES;
}

%end

// Hook UIApplication to intercept and allow external input
%hook UIApplication

- (void)sendEvent:(UIEvent *)event {
    // Allow all events to pass through
    %orig(event);
}

%end

// Hook UIWindow to allow cursor display
%hook UIWindow

- (BOOL)canShowCursor {
    // Allow cursor to be shown when CrossPointer is active
    return [CrossPointerServer sharedInstance].isInputActive || %orig();
}

%end

// Hook SBIconController to allow home screen interaction
%hook SBIconController

- (BOOL)allowsCursorInteraction {
    return [CrossPointerServer sharedInstance].isInputActive || %orig();
}

%end
