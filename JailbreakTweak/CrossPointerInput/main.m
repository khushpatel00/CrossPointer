//
//  main.m
//  CrossPointer Input Daemon (com.crosspointer.input)
//

#import <Foundation/Foundation.h>
#import <signal.h>
#import "CrossPointerDaemon.h"

static volatile sig_atomic_t gShouldExit = 0;

static void handleSignal(int sig) {
    gShouldExit = 1;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        signal(SIGTERM, handleSignal);
        signal(SIGINT, handleSignal);

        CrossPointerDaemon *daemon = [[CrossPointerDaemon alloc] init];
        [daemon start];

        while (!gShouldExit) {
            @autoreleasepool {
                [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
            }
        }

        [daemon stop];
    }
    return 0;
}
