#import "PRManager.h"
#import "PRModels.h"
#import "PRRingView.h"
#import "PRSettingsView.h"
#import <AudioToolbox/AudioToolbox.h>
#import <notify.h>

@interface PRPassThroughWindow : UIWindow
@property (nonatomic, weak, nullable) UIView *ringView;
@property (nonatomic, weak, nullable) UIView *settingsView;
@property (nonatomic, assign) BOOL ringTouchThrough;
@end

@implementation PRPassThroughWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha <= 0.01) return nil;

    if (self.settingsView && !self.settingsView.hidden) {
        CGPoint inSettings = [self.settingsView convertPoint:point fromView:self];
        if ([self.settingsView pointInside:inSettings withEvent:event]) {
            return [super hitTest:point withEvent:event];
        }
        return nil;
    }

    if (self.ringTouchThrough) {
        return nil;
    }

    if (self.ringView && !self.ringView.hidden) {
        CGPoint inRing = [self.ringView convertPoint:point fromView:self];
        if ([self.ringView pointInside:inRing withEvent:event]) {
            return [super hitTest:point withEvent:event];
        }
    }
    return nil;
}

@end

@interface PRRootViewController : UIViewController
@property (nonatomic, copy, nullable) void (^onLayout)(CGSize size);
@end

@implementation PRRootViewController

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.onLayout) {
        self.onLayout(self.view.bounds.size);
    }
}

@end

@interface PRManager () <PRSettingsViewDelegate>
@property (nonatomic, strong) PRConfig *config;
@property (nonatomic, strong, nullable) PRPassThroughWindow *window;
@property (nonatomic, strong, nullable) PRRingView *ringView;
@property (nonatomic, strong, nullable) PRSettingsView *settingsView;

@property (nonatomic, assign) NSInteger activeSegmentIndex;
@property (nonatomic, assign) PRPhase activePhase;
@property (nonatomic, assign) NSTimeInterval remainingSeconds;
@property (nonatomic, assign) NSTimeInterval phaseTotalSeconds;
@property (nonatomic, assign) CFAbsoluteTime phaseEndTimestamp;
@property (nonatomic, assign) BOOL isRunning;

@property (nonatomic, strong, nullable) NSTimer *tickTimer;
@property (nonatomic, assign) int reloadNotifyToken;
@property (nonatomic, assign) int openNotifyToken;
@property (nonatomic, assign) int resetPosNotifyToken;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL isAnimatingVisibility;
@property (nonatomic, assign) NSUInteger visibilityAnimToken;
@property (nonatomic, strong) PRSessionStats *sessionStats;
@property (nonatomic, strong, nullable) UIVisualEffectView *sessionsBadgeView;
@property (nonatomic, strong, nullable) UILabel *sessionsBadgeLabel;
@property (nonatomic, assign) BOOL sessionsBadgeVisible;
@property (nonatomic, assign) NSUInteger badgeAnimToken;
@end

@implementation PRManager

+ (instancetype)shared {
    static PRManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[PRManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        @try {
            _config = [PRConfig loadFromDisk];
        } @catch (NSException *ex) {
            _config = [PRConfig defaultConfig];
        }
        if (!_config) _config = [PRConfig defaultConfig];
        @try {
            _sessionStats = [PRSessionStats loadToday];
        } @catch (NSException *ex) {
            _sessionStats = [[PRSessionStats alloc] init];
        }
        _activeSegmentIndex = 0;
        _activePhase = PRPhaseStudy;
        _isRunning = NO;
        [self loadPhaseDurationForCurrentState];
    }
    return self;
}

- (void)start {
    if (self.started) return;
    self.started = YES;

    [self registerDarwinNotifications];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleSceneActivated:)
                                                 name:UISceneDidActivateNotification
                                               object:nil];

    [self attachToActiveSceneIfNeeded];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attachToActiveSceneIfNeeded];
    });
}

- (void)registerDarwinNotifications {
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch(kPRReloadNotification.UTF8String, &_reloadNotifyToken, dispatch_get_main_queue(), ^(int token) {
        [weakSelf reloadConfigFromDisk];
    });
    notify_register_dispatch(kPROpenEditorNotification.UTF8String, &_openNotifyToken, dispatch_get_main_queue(), ^(int token) {
        [weakSelf openSettingsPanel];
    });
    notify_register_dispatch(kPRResetPositionNotification.UTF8String, &_resetPosNotifyToken, dispatch_get_main_queue(), ^(int token) {
        [weakSelf resetCirclePosition];
    });
}

- (void)handleSceneActivated:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self attachToActiveSceneIfNeeded];
    });
}

- (UIWindowScene *)findBestWindowScene {
    UIWindowScene *fallback = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            return ws;
        }
        if (!fallback && ws.activationState == UISceneActivationStateForegroundInactive) {
            fallback = ws;
        }
    }
    return fallback;
}

- (void)attachToActiveSceneIfNeeded {
    @try {
        UIWindowScene *scene = [self findBestWindowScene];
        if (!scene) return;

        if (self.window && self.window.windowScene == scene) {
            [self applyConfigToViews];
            return;
        }

        BOOL wasSettingsOpen = (self.settingsView && !self.settingsView.hidden);
        if (self.window) {
            self.window.hidden = YES;
            self.window = nil;
            self.ringView = nil;
            self.settingsView = nil;
            self.sessionsBadgeView = nil;
            self.sessionsBadgeLabel = nil;
        }

        PRPassThroughWindow *win = [[PRPassThroughWindow alloc] initWithWindowScene:scene];
        win.frame = scene.coordinateSpace.bounds;
        win.backgroundColor = [UIColor clearColor];
        win.windowLevel = UIWindowLevelAlert + 50.0;
        win.clipsToBounds = NO;

        PRRootViewController *vc = [[PRRootViewController alloc] init];
        vc.view.backgroundColor = [UIColor clearColor];
        __weak typeof(self) weakSelf = self;
        vc.onLayout = ^(CGSize size) {
            [weakSelf layoutRingAndPanelInSize:size];
        };
        win.rootViewController = vc;

        CGFloat d = self.config.diameter;
        PRRingView *ring = [[PRRingView alloc] initWithFrame:CGRectMake(0, 0, d, d)];
        ring.config = self.config;
        [vc.view addSubview:ring];

        UIBlurEffect *badgeBlur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
        UIVisualEffectView *badgeView = [[UIVisualEffectView alloc] initWithEffect:badgeBlur];
        badgeView.userInteractionEnabled = NO;
        badgeView.layer.masksToBounds = YES;
        badgeView.layer.borderWidth = 0.75;
        badgeView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        badgeView.hidden = !self.sessionsBadgeVisible;
        badgeView.alpha = self.sessionsBadgeVisible ? 0.96 : 0.0;

        UILabel *badgeLabel = [[UILabel alloc] init];
        badgeLabel.textAlignment = NSTextAlignmentCenter;
        badgeLabel.textColor = [UIColor whiteColor];
        badgeLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
        badgeLabel.numberOfLines = 1;
        [badgeView.contentView addSubview:badgeLabel];
        [vc.view addSubview:badgeView];

        UITapGestureRecognizer *singleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleSingleTap)];
        singleTap.numberOfTapsRequired = 1;

        UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap)];
        doubleTap.numberOfTapsRequired = 2;
        [singleTap requireGestureRecognizerToFail:doubleTap];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleRingPan:)];
        UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleRingLongPress:)];
        longPress.minimumPressDuration = 0.55;

        [ring addGestureRecognizer:singleTap];
        [ring addGestureRecognizer:doubleTap];
        [ring addGestureRecognizer:pan];
        [ring addGestureRecognizer:longPress];

        win.ringView = ring;
        win.hidden = NO;

        self.window = win;
        self.ringView = ring;
        self.settingsView = nil;
        self.sessionsBadgeView = badgeView;
        self.sessionsBadgeLabel = badgeLabel;

        [self updateSessionsBadgeTextAndLayout];
        [self applyConfigToViews];
        [self layoutRingAndPanelInSize:vc.view.bounds.size];

        if (wasSettingsOpen) {
            [self openSettingsPanel];
        }
    } @catch (NSException *ex) {
        NSLog(@"[PomodoroRing] attachToActiveScene exception: %@", ex);
    }
}

- (void)layoutRingAndPanelInSize:(CGSize)size {
    if (size.width <= 0 || size.height <= 0) return;

    if (self.ringView) {
        CGFloat d = self.config.diameter;
        CGFloat half = d * 0.5;
        CGFloat cx = self.config.centerXRatio * size.width;
        CGFloat cy = self.config.centerYRatio * size.height;
        cx = fmin(size.width - half - 6.0, fmax(half + 6.0, cx));
        cy = fmin(size.height - half - 14.0, fmax(half + 24.0, cy));
        self.ringView.bounds = CGRectMake(0, 0, d, d);
        self.ringView.center = CGPointMake(cx, cy);
        [self.ringView setNeedsLayout];
        [self layoutSessionsBadgeInSize:size];
    }

    if (self.settingsView && !self.settingsView.hidden) {
        CGFloat pw = MIN(400.0, size.width - 28.0);
        CGFloat ph = MIN(590.0, size.height - 90.0);
        self.settingsView.bounds = CGRectMake(0, 0, pw, ph);
        CGPoint c = self.settingsView.center;
        if (CGPointEqualToPoint(c, CGPointZero) || c.x < 40 || c.y < 60 || c.x > size.width || c.y > size.height) {
            self.settingsView.center = CGPointMake(size.width * 0.5, size.height * 0.5);
        }
    }
}

- (void)layoutSessionsBadgeInSize:(CGSize)size {
    if (!self.ringView || !self.sessionsBadgeView || !self.sessionsBadgeLabel) return;
    if (size.width <= 0 || size.height <= 0) return;

    [self.sessionsBadgeLabel sizeToFit];
    CGSize labelSize = self.sessionsBadgeLabel.bounds.size;
    CGFloat bw = ceil(labelSize.width) + 24.0;
    CGFloat bh = MAX(30.0, ceil(labelSize.height) + 12.0);
    bw = MIN(bw, size.width - 16.0);

    self.sessionsBadgeView.bounds = CGRectMake(0, 0, bw, bh);
    self.sessionsBadgeView.layer.cornerRadius = bh * 0.5;
    self.sessionsBadgeLabel.frame = CGRectMake(12.0, (bh - labelSize.height) * 0.5, bw - 24.0, labelSize.height);

    CGFloat halfRing = self.config.diameter * 0.5;
    CGFloat bx = fmin(size.width - bw * 0.5 - 8.0, fmax(bw * 0.5 + 8.0, self.ringView.center.x));
    CGFloat belowY = self.ringView.center.y + halfRing + 8.0 + bh * 0.5;
    CGFloat by = belowY;
    if (belowY + bh * 0.5 > size.height - 12.0) {
        // Flip cleanly above the ring when parked at the very bottom edge
        by = MAX(bh * 0.5 + 24.0, self.ringView.center.y - halfRing - 8.0 - bh * 0.5);
    }
    self.sessionsBadgeView.center = CGPointMake(bx, by);
}

- (void)updateSessionsBadgeTextAndLayout {
    if (!self.sessionsBadgeLabel) return;
    self.sessionsBadgeLabel.text = [self.sessionStats formattedBadgeText];
    if (self.ringView && self.ringView.superview) {
        [self layoutSessionsBadgeInSize:self.ringView.superview.bounds.size];
    }
}

- (void)hideSessionsBadgeImmediately {
    self.sessionsBadgeVisible = NO;
    self.badgeAnimToken += 1;
    if (self.sessionsBadgeView) {
        self.sessionsBadgeView.hidden = YES;
        self.sessionsBadgeView.alpha = 0.0;
        self.sessionsBadgeView.transform = CGAffineTransformIdentity;
    }
}

- (void)toggleSessionsBadge {
    if (!self.ringView || !self.config.enabled) return;
    if (!self.sessionsBadgeView) {
        [self attachToActiveSceneIfNeeded];
    }
    if (!self.sessionsBadgeView) return;

    [self.sessionStats refreshForTodayIfNeeded];
    self.sessionsBadgeVisible = !self.sessionsBadgeVisible;
    BOOL show = self.sessionsBadgeVisible;
    [self updateSessionsBadgeTextAndLayout];
    [self playHapticLight];

    self.badgeAnimToken += 1;
    NSUInteger token = self.badgeAnimToken;
    UIVisualEffectView *badge = self.sessionsBadgeView;

    if (show) {
        badge.hidden = NO;
        badge.alpha = 0.0;
        badge.transform = CGAffineTransformMakeScale(0.84, 0.84);
        [UIView animateWithDuration:0.22
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            badge.alpha = 0.96;
            badge.transform = CGAffineTransformIdentity;
        } completion:nil];
    } else {
        [UIView animateWithDuration:0.18
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            badge.alpha = 0.0;
            badge.transform = CGAffineTransformMakeScale(0.84, 0.84);
        } completion:^(BOOL finished) {
            if (self.badgeAnimToken != token) return;
            badge.hidden = YES;
            badge.transform = CGAffineTransformIdentity;
        }];
    }
}

- (void)applyConfigToViews {
    [self.config normalize];
    if (self.activeSegmentIndex >= (NSInteger)self.config.segments.count) {
        self.activeSegmentIndex = 0;
        self.activePhase = PRPhaseStudy;
        [self loadPhaseDurationForCurrentState];
    }
    if (self.window) {
        self.window.ringTouchThrough = self.config.touchThrough;
    }
    if (self.ringView) {
        if (!self.isAnimatingVisibility) {
            self.ringView.hidden = !self.config.enabled;
            if (!self.config.enabled && self.sessionsBadgeVisible) {
                [self hideSessionsBadgeImmediately];
            }
        }
        self.ringView.config = self.config;
        self.ringView.activeSegmentIndex = self.activeSegmentIndex;
        self.ringView.activePhase = self.activePhase;
        self.ringView.remainingSeconds = self.remainingSeconds;
        self.ringView.isRunning = self.isRunning;
        double prog = self.phaseTotalSeconds > 0.0
            ? (1.0 - (self.remainingSeconds / self.phaseTotalSeconds)) : 0.0;
        self.ringView.phaseProgress = fmin(1.0, fmax(0.0, prog));

        if (self.ringView.superview) {
            [self layoutRingAndPanelInSize:self.ringView.superview.bounds.size];
        }
        if (!self.isAnimatingVisibility) {
            [self.ringView refreshDisplay];
        } else {
            [self.ringView setNeedsDisplay];
        }
    }
}

#pragma mark - Gestures

- (void)handleSingleTap {
    [self togglePlayPause];
}

- (void)handleDoubleTap {
    [self toggleSessionsBadge];
}

- (void)handleRingPan:(UIPanGestureRecognizer *)pan {
    if (!self.ringView || !self.ringView.superview) return;
    UIView *container = self.ringView.superview;
    CGSize size = container.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    CGPoint delta = [pan translationInView:container];
    [pan setTranslation:CGPointZero inView:container];

    CGFloat half = self.config.diameter * 0.5;
    CGFloat cx = fmin(size.width - half - 6.0, fmax(half + 6.0, self.ringView.center.x + delta.x));
    CGFloat cy = fmin(size.height - half - 14.0, fmax(half + 24.0, self.ringView.center.y + delta.y));
    self.ringView.center = CGPointMake(cx, cy);
    [self layoutSessionsBadgeInSize:size];

    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        self.config.centerXRatio = cx / size.width;
        self.config.centerYRatio = cy / size.height;
        [self.config saveToDisk];
    }
}

- (void)handleRingLongPress:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    [self playHapticLight];
    [self openSettingsPanel];
}

#pragma mark - Timer Engine

- (void)loadPhaseDurationForCurrentState {
    if (self.config.segments.count == 0) return;
    if (self.activeSegmentIndex < 0 || self.activeSegmentIndex >= (NSInteger)self.config.segments.count) {
        self.activeSegmentIndex = 0;
    }
    PRSegment *seg = self.config.segments[self.activeSegmentIndex];
    double mins = (self.activePhase == PRPhaseStudy) ? seg.studyMinutes : seg.breakMinutes;
    if (mins <= 0.0) {
        self.activePhase = PRPhaseStudy;
        mins = MAX(0.5, seg.studyMinutes);
    }
    self.phaseTotalSeconds = mins * 60.0;
    self.remainingSeconds = self.phaseTotalSeconds;
    self.phaseEndTimestamp = CFAbsoluteTimeGetCurrent() + self.remainingSeconds;
}

- (void)togglePlayPause {
    if (self.isRunning) {
        self.remainingSeconds = MAX(0.0, self.phaseEndTimestamp - CFAbsoluteTimeGetCurrent());
        self.isRunning = NO;
        [self.tickTimer invalidate];
        self.tickTimer = nil;
    } else {
        if (self.remainingSeconds <= 0.1) {
            [self loadPhaseDurationForCurrentState];
        }
        self.phaseEndTimestamp = CFAbsoluteTimeGetCurrent() + self.remainingSeconds;
        self.isRunning = YES;
        [self ensureTickTimer];
    }
    [self playHapticLight];
    [self applyConfigToViews];
}

- (void)ensureTickTimer {
    if (self.tickTimer) return;
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer * _Nonnull t) {
        [weakSelf handleTick];
    }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    self.tickTimer = timer;
}

- (void)handleTick {
    if (!self.isRunning) return;
    NSTimeInterval left = self.phaseEndTimestamp - CFAbsoluteTimeGetCurrent();
    if (left <= 0.0) {
        if (self.activePhase == PRPhaseStudy &&
            self.activeSegmentIndex >= 0 &&
            self.activeSegmentIndex < (NSInteger)self.config.segments.count) {
            PRSegment *doneSeg = self.config.segments[self.activeSegmentIndex];
            [self.sessionStats recordCompletedStudyMinutes:doneSeg.studyMinutes];
            [self updateSessionsBadgeTextAndLayout];
        }
        [self playPhaseTransitionFeedback];
        [self advancePhase];
    } else {
        self.remainingSeconds = left;
    }
    [self applyConfigToViews];
}

- (void)advancePhase {
    if (self.config.segments.count == 0) return;
    PRSegment *current = self.config.segments[self.activeSegmentIndex];
    if (self.activePhase == PRPhaseStudy && current.breakMinutes > 0.0) {
        self.activePhase = PRPhaseBreak;
        [self loadPhaseDurationForCurrentState];
        return;
    }

    NSInteger nextIdx = self.activeSegmentIndex + 1;
    if (nextIdx >= (NSInteger)self.config.segments.count) {
        if (!self.config.loopCycle) {
            self.activeSegmentIndex = 0;
            self.activePhase = PRPhaseStudy;
            self.isRunning = NO;
            [self.tickTimer invalidate];
            self.tickTimer = nil;
            [self loadPhaseDurationForCurrentState];
            return;
        }
        nextIdx = 0;
    }
    self.activeSegmentIndex = nextIdx;
    self.activePhase = PRPhaseStudy;
    [self loadPhaseDurationForCurrentState];
}

- (void)resetTimer {
    self.isRunning = NO;
    [self.tickTimer invalidate];
    self.tickTimer = nil;
    self.activeSegmentIndex = 0;
    self.activePhase = PRPhaseStudy;
    [self loadPhaseDurationForCurrentState];
    [self applyConfigToViews];
}

- (void)playHapticLight {
    if (!self.config.hapticEnabled) return;
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen impactOccurred];
}

- (void)playPhaseTransitionFeedback {
    if (self.config.hapticEnabled) {
        UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
        [gen notificationOccurred:UINotificationFeedbackTypeSuccess];
    }
    if (self.config.soundEnabled) {
        AudioServicesPlaySystemSound(1057); // crisp subtle chime
    }
}

#pragma mark - Public Actions

- (void)reloadConfigFromDisk {
    NSInteger prevPresetIdx = self.config.activePresetIndex;
    PRConfig *fresh = [PRConfig loadFromDisk];
    if (fresh.activePresetIndex != prevPresetIdx) {
        [fresh applyPresetAtIndex:fresh.activePresetIndex];
        [fresh saveToDisk];
        self.config = fresh;
        [self resetTimer];
    } else {
        self.config = fresh;
        if (!self.isRunning) {
            [self loadPhaseDurationForCurrentState];
        }
        [self applyConfigToViews];
    }
    if (self.settingsView && !self.settingsView.hidden) {
        self.settingsView.config = self.config;
        [self.settingsView reloadUI];
    }
}

- (void)openSettingsPanel {
    [self attachToActiveSceneIfNeeded];
    if (!self.window || !self.window.rootViewController) return;
    if (!self.settingsView) {
        PRSettingsView *panel = [[PRSettingsView alloc] initWithConfig:self.config];
        panel.delegate = self;
        panel.hidden = YES;
        [self.window.rootViewController.view addSubview:panel];
        self.window.settingsView = panel;
        self.settingsView = panel;
    }
    self.settingsView.config = self.config;
    self.settingsView.hidden = NO;
    [self.settingsView reloadUI];
    if (self.settingsView.superview) {
        CGSize s = self.settingsView.superview.bounds.size;
        CGFloat pw = MIN(400.0, s.width - 28.0);
        CGFloat ph = MIN(590.0, s.height - 90.0);
        self.settingsView.bounds = CGRectMake(0, 0, pw, ph);
        self.settingsView.center = CGPointMake(s.width * 0.5, s.height * 0.5);
        [self.settingsView.superview bringSubviewToFront:self.settingsView];
    }
}

- (void)closeSettingsPanel {
    if (!self.settingsView) return;
    self.settingsView.hidden = YES;
    [self.config saveToDisk];
}

- (void)resetCirclePosition {
    self.config.centerXRatio = 0.86;
    self.config.centerYRatio = 0.24;
    [self.config saveToDisk];
    [self applyConfigToViews];
}

- (BOOL)isHomeHoldToggleEnabled {
    return self.config ? self.config.homeHoldToggleEnabled : NO;
}

- (void)toggleRingVisibility {
    BOOL shouldShow = !self.config.enabled;
    self.config.enabled = shouldShow;
    [self.config saveToDisk];

    if (self.config.hapticEnabled) {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [gen impactOccurred];
    }

    if (!shouldShow) {
        [self hideSessionsBadgeImmediately];
        if (self.settingsView && !self.settingsView.hidden) {
            [self closeSettingsPanel];
        }
    }

    if (shouldShow) {
        [self attachToActiveSceneIfNeeded];
    }
    if (!self.ringView) {
        return;
    }

    self.visibilityAnimToken += 1;
    NSUInteger token = self.visibilityAnimToken;
    self.isAnimatingVisibility = YES;
    [self applyConfigToViews];

    PRRingView *ring = self.ringView;
    CGFloat targetAlpha = self.config.overallOpacity;

    if (shouldShow) {
        ring.hidden = NO;
        ring.alpha = 0.0;
        ring.transform = CGAffineTransformMakeScale(0.68, 0.68);
        [UIView animateWithDuration:0.30
                              delay:0.0
             usingSpringWithDamping:0.74
              initialSpringVelocity:0.6
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            ring.alpha = targetAlpha;
            ring.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            if (self.visibilityAnimToken != token) return;
            self.isAnimatingVisibility = NO;
            [ring refreshDisplay];
        }];
    } else {
        ring.hidden = NO;
        [UIView animateWithDuration:0.22
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            ring.alpha = 0.0;
            ring.transform = CGAffineTransformMakeScale(0.68, 0.68);
        } completion:^(BOOL finished) {
            if (self.visibilityAnimToken != token) return;
            self.isAnimatingVisibility = NO;
            ring.hidden = YES;
            ring.transform = CGAffineTransformIdentity;
            ring.alpha = targetAlpha;
        }];
    }
}

#pragma mark - PRSettingsViewDelegate

- (void)settingsDidChangeConfig:(PRConfig *)config {
    self.config = config;
    [self.config saveToDisk];
    if (!self.isRunning) {
        [self loadPhaseDurationForCurrentState];
    }
    [self applyConfigToViews];
}

- (void)settingsDidRequestClose {
    [self closeSettingsPanel];
}

- (void)settingsDidRequestTogglePlay {
    [self togglePlayPause];
}

- (void)settingsDidRequestSkipPhase {
    [self advancePhase];
    [self applyConfigToViews];
}

- (void)settingsDidRequestResetTimer {
    [self resetTimer];
}

- (void)settingsDidRequestResetPosition {
    [self resetCirclePosition];
}

- (void)settingsDidRequestHideCircle {
    self.config.enabled = NO;
    [self.config saveToDisk];
    [self applyConfigToViews];
    [self closeSettingsPanel];
}

- (void)settingsDidRequestResetDefaults {
    self.config = [PRConfig defaultConfig];
    [self.config saveToDisk];
    [self resetTimer];
    if (self.settingsView) {
        self.settingsView.config = self.config;
        [self.settingsView reloadUI];
    }
}

- (void)settingsDidSelectPresetAtIndex:(NSInteger)index {
    [self.config switchToPresetIndex:index];
    [self.config saveToDisk];
    [self playHapticLight];
    [self resetTimer];
    if (self.settingsView) {
        self.settingsView.config = self.config;
        [self.settingsView reloadUI];
    }
}

- (void)settingsDidCopyPresetToOther {
    [self.config copyActivePresetToOtherPreset];
    [self.config saveToDisk];
    [self playHapticLight];
}

- (BOOL)settingsIsTimerRunning {
    return self.isRunning;
}

@end
