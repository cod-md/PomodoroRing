#import <UIKit/UIKit.h>
#import "PRManager.h"

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            [[PRManager shared] start];
        } @catch (NSException *ex) {
            NSLog(@"[PomodoroRing] Startup exception suppressed: %@", ex);
        }
    });
}

%end
