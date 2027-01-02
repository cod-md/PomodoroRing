#import <UIKit/UIKit.h>
#import <notify.h>
#import "PRManager.h"

@interface SBHomeHardwareButton : NSObject
@property (nonatomic) BOOL longPressDidOccur;
- (void)initialButtonDown:(UIGestureRecognizer *)recognizer;
- (void)initialButtonUp:(UIGestureRecognizer *)recognizer;
- (void)longPress:(UIGestureRecognizer *)recognizer;
- (void)cancelLongPress;
- (void)screenshotRecognizerDidRecognize:(UIGestureRecognizer *)recognizer;
@end

@interface SBHomeHardwareButtonActions : NSObject
- (void)performLongPressActions;
@end

static NSTimer *gPRHomeHoldTimer = nil;
static BOOL gPRHomeHoldTriggered = NO;
static BOOL gPRHomeHoldSuppressedLongPress = NO;
static BOOL gPRAllowDeferredLongPress = NO;
static BOOL gPRScreenIsBlanked = NO;
static CFAbsoluteTime gPRHomeHoldStartTime = 0.0;
static __weak SBHomeHardwareButton *gPRActiveHomeButton = nil;
static __weak SBHomeHardwareButtonActions *gPRPendingButtonActions = nil;
static int gPRBlankedNotifyToken = 0;

static void PRCancelHomeHoldTimer(void) {
    if (gPRHomeHoldTimer) {
        [gPRHomeHoldTimer invalidate];
        gPRHomeHoldTimer = nil;
    }
}

%group PRSpringBoardHooks

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    notify_register_dispatch("com.apple.springboard.hasBlankedScreen", &gPRBlankedNotifyToken, dispatch_get_main_queue(), ^(int token) {
        uint64_t state = 0;
        if (notify_get_state(token, &state) == NOTIFY_STATUS_OK) {
            gPRScreenIsBlanked = (state != 0);
            if (gPRScreenIsBlanked) {
                PRCancelHomeHoldTimer();
                gPRHomeHoldSuppressedLongPress = NO;
                gPRPendingButtonActions = nil;
            }
        }
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            [[PRManager shared] start];
        } @catch (NSException *ex) {
            NSLog(@"[PomodoroRing] Startup exception suppressed: %@", ex);
        }
    });
}

%end

%hook SBHomeHardwareButton

- (void)initialButtonDown:(UIGestureRecognizer *)recognizer {
    %orig;
    @try {
        if (recognizer.state == UIGestureRecognizerStateEnded &&
            !gPRScreenIsBlanked &&
            [[PRManager shared] isHomeHoldToggleEnabled]) {
            PRCancelHomeHoldTimer();
            gPRHomeHoldTriggered = NO;
            gPRHomeHoldSuppressedLongPress = NO;
            gPRPendingButtonActions = nil;
            gPRActiveHomeButton = self;
            gPRHomeHoldStartTime = CFAbsoluteTimeGetCurrent();

            NSTimer *timer = [NSTimer timerWithTimeInterval:2.0 repeats:NO block:^(NSTimer * _Nonnull t) {
                gPRHomeHoldTimer = nil;
                if (gPRScreenIsBlanked || ![[PRManager shared] isHomeHoldToggleEnabled]) {
                    return;
                }
                gPRHomeHoldTriggered = YES;
                gPRHomeHoldSuppressedLongPress = NO;
                gPRPendingButtonActions = nil;

                SBHomeHardwareButton *homeBtn = gPRActiveHomeButton;
                if (homeBtn && [homeBtn respondsToSelector:@selector(setLongPressDidOccur:)]) {
                    [homeBtn setLongPressDidOccur:YES];
                }
                @try {
                    [[PRManager shared] toggleRingVisibility];
                } @catch (NSException *ex) {
                    NSLog(@"[PomodoroRing] toggleRingVisibility exception: %@", ex);
                }
            }];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
            gPRHomeHoldTimer = timer;
        }
    } @catch (NSException *ex) {
        NSLog(@"[PomodoroRing] initialButtonDown exception: %@", ex);
    }
}

- (void)initialButtonUp:(UIGestureRecognizer *)recognizer {
    @try {
        if (recognizer.state == UIGestureRecognizerStateEnded) {
            NSTimeInterval held = CFAbsoluteTimeGetCurrent() - gPRHomeHoldStartTime;
            BOOL shouldReplayLongPress = (!gPRHomeHoldTriggered &&
                                          gPRHomeHoldSuppressedLongPress &&
                                          held >= 0.35 &&
                                          held < 1.2 &&
                                          gPRPendingButtonActions != nil);
            SBHomeHardwareButtonActions *pending = gPRPendingButtonActions;
            PRCancelHomeHoldTimer();
            gPRHomeHoldSuppressedLongPress = NO;
            gPRPendingButtonActions = nil;
            gPRHomeHoldTriggered = NO;

            if (shouldReplayLongPress && pending) {
                gPRAllowDeferredLongPress = YES;
                @try {
                    [pending performLongPressActions];
                } @finally {
                    gPRAllowDeferredLongPress = NO;
                }
            }
        }
    } @catch (NSException *ex) {
        NSLog(@"[PomodoroRing] initialButtonUp exception: %@", ex);
    }
    %orig;
}

- (void)cancelLongPress {
    PRCancelHomeHoldTimer();
    gPRHomeHoldSuppressedLongPress = NO;
    gPRPendingButtonActions = nil;
    %orig;
}

- (void)screenshotRecognizerDidRecognize:(UIGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateEnded) {
        PRCancelHomeHoldTimer();
        gPRHomeHoldSuppressedLongPress = NO;
        gPRPendingButtonActions = nil;
    }
    %orig;
}

%end

%hook SBHomeHardwareButtonActions

- (void)performLongPressActions {
    if (!gPRAllowDeferredLongPress &&
        gPRHomeHoldTimer != nil &&
        !gPRHomeHoldTriggered &&
        [[PRManager shared] isHomeHoldToggleEnabled]) {
        gPRHomeHoldSuppressedLongPress = YES;
        gPRPendingButtonActions = self;
        return;
    }
    %orig;
}

%end

%end

%ctor {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        %init(PRSpringBoardHooks);
    }
}
