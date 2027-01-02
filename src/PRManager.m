#import "PRManager.h"
#import "PRModels.h"
#import "PRRingView.h"
#import "PRSettingsView.h"
#import "PRPDFBridge.h"
#import "PRPDFCopyView.h"
#import <AudioToolbox/AudioToolbox.h>
#import <notify.h>

@interface PRPassThroughWindow : UIWindow
@property (nonatomic, weak, nullable) UIView *ringView;
@property (nonatomic, weak, nullable) UIView *badgeView;
@property (nonatomic, weak, nullable) UIView *settingsView;
@property (nonatomic, weak, nullable) UIView *pdfToolView;
@property (nonatomic, assign) BOOL ringTouchThrough;
@end

@implementation PRPassThroughWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha <= 0.01) return nil;

    if (self.pdfToolView && !self.pdfToolView.hidden) {
        CGPoint inPDF = [self.pdfToolView convertPoint:point fromView:self];
        if ([self.pdfToolView pointInside:inPDF withEvent:event]) {
            return [super hitTest:point withEvent:event];
        }
        return nil;
    }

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

    if (self.badgeView && !self.badgeView.hidden && self.badgeView.alpha > 0.01) {
        CGPoint inBadge = [self.badgeView convertPoint:point fromView:self];
        if ([self.badgeView pointInside:inBadge withEvent:event]) {
            return [super hitTest:point withEvent:event];
        }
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

static NSString * const kPRTimerStatePath = @"/var/mobile/Library/Preferences/com.codmd.pomodororing.timerstate.json";

@interface PRTimerSnapshot : NSObject
@property (nonatomic, assign) NSInteger activeSegmentIndex;
@property (nonatomic, assign) PRPhase activePhase;
@property (nonatomic, assign) NSTimeInterval remainingSeconds;
@property (nonatomic, assign) NSTimeInterval phaseTotalSeconds;
- (NSDictionary *)toDictionary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@implementation PRTimerSnapshot

- (NSDictionary *)toDictionary {
    return @{
        @"activeSegmentIndex": @(MAX(0, self.activeSegmentIndex)),
        @"activePhase": @(self.activePhase == PRPhaseBreak ? PRPhaseBreak : PRPhaseStudy),
        @"remainingSeconds": @(isfinite(self.remainingSeconds) ? MAX(0.0, self.remainingSeconds) : 0.0),
        @"phaseTotalSeconds": @(isfinite(self.phaseTotalSeconds) ? MAX(0.0, self.phaseTotalSeconds) : 0.0),
    };
}

+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    PRTimerSnapshot *snap = [[PRTimerSnapshot alloc] init];
    snap.activeSegmentIndex = [dict[@"activeSegmentIndex"] respondsToSelector:@selector(integerValue)]
        ? MAX(0, [dict[@"activeSegmentIndex"] integerValue]) : 0;
    NSInteger phaseVal = [dict[@"activePhase"] respondsToSelector:@selector(integerValue)]
        ? [dict[@"activePhase"] integerValue] : PRPhaseStudy;
    snap.activePhase = (phaseVal == PRPhaseBreak) ? PRPhaseBreak : PRPhaseStudy;
    double rem = [dict[@"remainingSeconds"] respondsToSelector:@selector(doubleValue)]
        ? [dict[@"remainingSeconds"] doubleValue] : 0.0;
    double total = [dict[@"phaseTotalSeconds"] respondsToSelector:@selector(doubleValue)]
        ? [dict[@"phaseTotalSeconds"] doubleValue] : 0.0;
    snap.remainingSeconds = isfinite(rem) ? MAX(0.0, rem) : 0.0;
    snap.phaseTotalSeconds = isfinite(total) ? MAX(0.0, total) : 0.0;
    if (snap.phaseTotalSeconds <= 0.0) return nil;
    return snap;
}

@end

@interface PRManager () <PRSettingsViewDelegate, PRPDFCopyViewDelegate>
@property (nonatomic, strong) PRConfig *config;
@property (nonatomic, strong, nullable) PRPassThroughWindow *window;
@property (nonatomic, strong, nullable) PRRingView *ringView;
@property (nonatomic, strong, nullable) PRSettingsView *settingsView;
@property (nonatomic, strong, nullable) PRPDFCopyView *pdfCopyView;

@property (nonatomic, assign) NSInteger activeSegmentIndex;
@property (nonatomic, assign) PRPhase activePhase;
@property (nonatomic, assign) NSTimeInterval remainingSeconds;
@property (nonatomic, assign) NSTimeInterval phaseTotalSeconds;
@property (nonatomic, assign) CFAbsoluteTime phaseEndTimestamp;
@property (nonatomic, assign) BOOL isRunning;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, PRTimerSnapshot *> *presetTimerSnapshots;

@property (nonatomic, strong, nullable) NSTimer *tickTimer;
@property (nonatomic, assign) int reloadNotifyToken;
@property (nonatomic, assign) int openNotifyToken;
@property (nonatomic, assign) int resetPosNotifyToken;
@property (nonatomic, assign) int gn5CmdNotifyToken;
@property (nonatomic, assign) int gn5StateNotifyToken;
@property (nonatomic, assign) int gn5ResultNotifyToken;
@property (nonatomic, assign) int gn5DiagNotifyToken;
@property (nonatomic, assign) int gn5PageInfoNotifyToken;
@property (nonatomic, assign) uint32_t gn5RequestCounter;
@property (nonatomic, assign) NSUInteger gn5PingToken;
@property (nonatomic, assign) BOOL gn5GotReply;
@property (nonatomic, assign) PRGN5State gn5LastState;
@property (nonatomic, assign) BOOL gn5HasDiag;
@property (nonatomic, assign) PRGN5Diag gn5LastDiag;
@property (nonatomic, assign) BOOL gn5HasPageInfo;
@property (nonatomic, assign) PRGN5PageInfo gn5LastPageInfo;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL isAnimatingVisibility;
@property (nonatomic, assign) NSUInteger visibilityAnimToken;
@property (nonatomic, strong) PRSessionStats *sessionStats;
@property (nonatomic, strong, nullable) UIVisualEffectView *sessionsBadgeView;
@property (nonatomic, strong, nullable) UILabel *sessionsBadgeLabel;
@property (nonatomic, strong, nullable) UIButton *pdfToolButton;
@property (nonatomic, strong, nullable) UIButton *historyToggleButton;
@property (nonatomic, strong, nullable) UIView *historyDividerView;
@property (nonatomic, strong, nullable) UIScrollView *historyScrollView;
@property (nonatomic, assign) BOOL sessionsBadgeVisible;
@property (nonatomic, assign) BOOL historyExpanded;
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
        _presetTimerSnapshots = [NSMutableDictionary dictionary];
        [self loadTimerSnapshotsFromDisk];
        _activeSegmentIndex = 0;
        _activePhase = PRPhaseStudy;
        _isRunning = NO;
        [self restoreTimerStateForPresetIndex:_config.activePresetIndex];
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
    notify_register_check(kPRGN5CommandNotification.UTF8String, &_gn5CmdNotifyToken);
    notify_register_dispatch(kPRGN5StateNotification.UTF8String, &_gn5StateNotifyToken, dispatch_get_main_queue(), ^(int token) {
        uint64_t raw = 0;
        if (notify_get_state(token, &raw) == NOTIFY_STATUS_OK) {
            [weakSelf handleGN5StateUpdate:PRGN5UnpackState(raw)];
        }
    });
    notify_register_dispatch(kPRGN5ResultNotification.UTF8String, &_gn5ResultNotifyToken, dispatch_get_main_queue(), ^(int token) {
        uint64_t raw = 0;
        if (notify_get_state(token, &raw) == NOTIFY_STATUS_OK) {
            [weakSelf handleGN5ResultUpdate:PRGN5UnpackResult(raw)];
        }
    });
    notify_register_dispatch(kPRGN5DiagNotification.UTF8String, &_gn5DiagNotifyToken, dispatch_get_main_queue(), ^(int token) {
        uint64_t raw = 0;
        if (notify_get_state(token, &raw) == NOTIFY_STATUS_OK) {
            [weakSelf handleGN5DiagUpdate:PRGN5UnpackDiag(raw)];
        }
    });
    notify_register_dispatch(kPRGN5PageInfoNotification.UTF8String, &_gn5PageInfoNotifyToken, dispatch_get_main_queue(), ^(int token) {
        uint64_t raw = 0;
        if (notify_get_state(token, &raw) == NOTIFY_STATUS_OK) {
            [weakSelf handleGN5PageInfoUpdate:PRGN5UnpackPageInfo(raw)];
        }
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
        BOOL wasPDFToolOpen = (self.pdfCopyView && !self.pdfCopyView.hidden);
        if (self.window) {
            self.window.hidden = YES;
            self.window = nil;
            self.ringView = nil;
            self.settingsView = nil;
            self.pdfCopyView = nil;
            self.sessionsBadgeView = nil;
            self.sessionsBadgeLabel = nil;
            self.pdfToolButton = nil;
            self.historyToggleButton = nil;
            self.historyDividerView = nil;
            self.historyScrollView = nil;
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
        badgeView.userInteractionEnabled = YES;
        badgeView.layer.masksToBounds = YES;
        badgeView.layer.borderWidth = 0.75;
        badgeView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        badgeView.hidden = !self.sessionsBadgeVisible;
        badgeView.alpha = self.sessionsBadgeVisible ? 0.96 : 0.0;

        UILabel *badgeLabel = [[UILabel alloc] init];
        badgeLabel.textAlignment = NSTextAlignmentLeft;
        badgeLabel.textColor = [UIColor whiteColor];
        badgeLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
        badgeLabel.numberOfLines = 1;
        [badgeView.contentView addSubview:badgeLabel];

        UIButton *pdfBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        pdfBtn.backgroundColor = [UIColor colorWithRed:0.10 green:0.56 blue:0.62 alpha:0.75];
        pdfBtn.layer.cornerRadius = 11.0;
        pdfBtn.tintColor = [UIColor whiteColor];
        pdfBtn.accessibilityLabel = @"PDF Text Copy";
        UIImage *pdfIcon = [UIImage systemImageNamed:@"doc.text.viewfinder"
                                   withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11.0 weight:UIImageSymbolWeightSemibold]];
        if (pdfIcon) {
            [pdfBtn setImage:pdfIcon forState:UIControlStateNormal];
        } else {
            [pdfBtn setTitle:@"PDF" forState:UIControlStateNormal];
            pdfBtn.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
        }
        [pdfBtn addTarget:self action:@selector(handlePDFToolButtonTap) forControlEvents:UIControlEventTouchUpInside];
        [badgeView.contentView addSubview:pdfBtn];

        UIButton *expandBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        expandBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        expandBtn.layer.cornerRadius = 11.0;
        expandBtn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        UIImage *chev = [UIImage systemImageNamed:@"chevron.down"
                                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10.5 weight:UIImageSymbolWeightBold]];
        if (chev) {
            [expandBtn setImage:chev forState:UIControlStateNormal];
        } else {
            [expandBtn setTitle:@"▾" forState:UIControlStateNormal];
            expandBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
        }
        [expandBtn addTarget:self action:@selector(handleHistoryToggleTap) forControlEvents:UIControlEventTouchUpInside];
        [badgeView.contentView addSubview:expandBtn];

        UIView *divider = [[UIView alloc] init];
        divider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
        divider.hidden = !self.historyExpanded;
        [badgeView.contentView addSubview:divider];

        UIScrollView *historyScroll = [[UIScrollView alloc] init];
        historyScroll.showsVerticalScrollIndicator = YES;
        historyScroll.alwaysBounceVertical = NO;
        historyScroll.hidden = !self.historyExpanded;
        [badgeView.contentView addSubview:historyScroll];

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
        win.badgeView = badgeView;
        win.hidden = NO;

        self.window = win;
        self.ringView = ring;
        self.settingsView = nil;
        self.pdfCopyView = nil;
        self.sessionsBadgeView = badgeView;
        self.sessionsBadgeLabel = badgeLabel;
        self.pdfToolButton = pdfBtn;
        self.historyToggleButton = expandBtn;
        self.historyDividerView = divider;
        self.historyScrollView = historyScroll;

        [self updateSessionsBadgeTextAndLayout];
        [self applyConfigToViews];
        [self layoutRingAndPanelInSize:vc.view.bounds.size];

        if (wasSettingsOpen) {
            [self openSettingsPanel];
        } else if (wasPDFToolOpen) {
            [self openPDFCopyPanel];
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

    if (self.pdfCopyView && !self.pdfCopyView.hidden) {
        CGFloat pw = MIN(372.0, size.width - 28.0);
        CGFloat ph = MIN([self.pdfCopyView preferredHeight], size.height - 80.0);
        self.pdfCopyView.bounds = CGRectMake(0, 0, pw, ph);
        CGPoint c = self.pdfCopyView.center;
        if (CGPointEqualToPoint(c, CGPointZero) || c.x < 40 || c.y < 60 || c.x > size.width || c.y > size.height) {
            self.pdfCopyView.center = CGPointMake(size.width * 0.5, MIN(size.height * 0.42, size.height - ph * 0.5 - 24.0));
        }
    }
}

- (void)rebuildHistoryRows {
    if (!self.historyScrollView) return;
    for (UIView *sub in [self.historyScrollView.subviews copy]) {
        [sub removeFromSuperview];
    }

    NSArray<PRDayStats *> *items = self.sessionStats.history ?: @[];
    if (items.count == 0) {
        UILabel *emptyLbl = [[UILabel alloc] init];
        emptyLbl.text = @"No past days yet";
        emptyLbl.textAlignment = NSTextAlignmentCenter;
        emptyLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.58];
        emptyLbl.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        emptyLbl.tag = 9001;
        [self.historyScrollView addSubview:emptyLbl];
        return;
    }

    for (NSInteger i = 0; i < (NSInteger)items.count; i++) {
        PRDayStats *day = items[i];
        UIView *row = [[UIView alloc] init];
        row.tag = 1000 + i;

        UILabel *dateLbl = [[UILabel alloc] init];
        dateLbl.text = [day displayDateString];
        dateLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
        dateLbl.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        dateLbl.tag = 1;
        [row addSubview:dateLbl];

        UILabel *sumLbl = [[UILabel alloc] init];
        sumLbl.text = [day formattedSummaryText];
        sumLbl.textAlignment = NSTextAlignmentRight;
        sumLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
        sumLbl.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightSemibold];
        sumLbl.tag = 2;
        [row addSubview:sumLbl];

        [self.historyScrollView addSubview:row];
    }
}

- (void)layoutSessionsBadgeInSize:(CGSize)size {
    if (!self.ringView || !self.sessionsBadgeView || !self.sessionsBadgeLabel) return;
    if (size.width <= 0 || size.height <= 0) return;

    [self.sessionsBadgeLabel sizeToFit];
    CGSize labelSize = self.sessionsBadgeLabel.bounds.size;

    CGFloat padX = 12.0;
    CGFloat padTop = 7.0;
    CGFloat btnSize = 22.0;
    CGFloat gapToBtn = 8.0;
    CGFloat btnGap = 6.0;
    CGFloat buttonsTotalW = 0.0;
    if (self.pdfToolButton) buttonsTotalW += btnSize;
    if (self.historyToggleButton) buttonsTotalW += (buttonsTotalW > 0.0 ? btnGap : 0.0) + btnSize;
    if (buttonsTotalW > 0.0) buttonsTotalW += gapToBtn;

    CGFloat maxBadgeW = MIN(332.0, size.width - 16.0);
    CGFloat headerW = ceil(labelSize.width) + padX * 2.0 + buttonsTotalW;
    CGFloat headerH = MAX(34.0, ceil(MAX(labelSize.height, btnSize)) + padTop * 2.0 - 2.0);

    CGFloat bw = headerW;
    CGFloat bh = headerH;
    CGFloat historyContentH = 0.0;
    CGFloat visibleHistoryH = 0.0;

    if (self.historyExpanded && self.historyScrollView) {
        NSArray<PRDayStats *> *items = self.sessionStats.history ?: @[];
        bw = MAX(headerW, 250.0);
        bw = MIN(bw, maxBadgeW);
        CGFloat rowH = 26.0;
        if (items.count == 0) {
            historyContentH = 28.0;
        } else {
            historyContentH = (CGFloat)items.count * rowH + 6.0;
        }
        visibleHistoryH = MIN(170.0, historyContentH);
        bh = headerH + 1.0 + visibleHistoryH + 6.0;
    } else {
        bw = MIN(bw, maxBadgeW);
    }

    self.sessionsBadgeView.bounds = CGRectMake(0, 0, bw, bh);
    self.sessionsBadgeView.layer.cornerRadius = self.historyExpanded ? 16.0 : (bh * 0.5);

    CGFloat availLabelW = bw - padX * 2.0 - buttonsTotalW;
    self.sessionsBadgeLabel.frame = CGRectMake(padX,
                                               (headerH - labelSize.height) * 0.5,
                                               MAX(40.0, availLabelW),
                                               labelSize.height);
    CGFloat rightEdge = bw - padX;
    if (self.historyToggleButton) {
        rightEdge -= btnSize;
        self.historyToggleButton.frame = CGRectMake(rightEdge,
                                                    (headerH - btnSize) * 0.5,
                                                    btnSize,
                                                    btnSize);
        self.historyToggleButton.transform = self.historyExpanded
            ? CGAffineTransformMakeRotation((CGFloat)M_PI)
            : CGAffineTransformIdentity;
        rightEdge -= btnGap;
    }
    if (self.pdfToolButton) {
        rightEdge -= btnSize;
        self.pdfToolButton.frame = CGRectMake(rightEdge,
                                              (headerH - btnSize) * 0.5,
                                              btnSize,
                                              btnSize);
    }

    if (self.historyDividerView) {
        self.historyDividerView.hidden = !self.historyExpanded;
        self.historyDividerView.frame = CGRectMake(padX, headerH, bw - padX * 2.0, 0.5);
    }

    if (self.historyScrollView) {
        self.historyScrollView.hidden = !self.historyExpanded;
        if (self.historyExpanded) {
            CGFloat scrollY = headerH + 2.0;
            self.historyScrollView.frame = CGRectMake(0, scrollY, bw, visibleHistoryH);
            self.historyScrollView.contentSize = CGSizeMake(bw, historyContentH);

            CGFloat rowW = bw - padX * 2.0;
            CGFloat y = 3.0;
            for (UIView *sub in self.historyScrollView.subviews) {
                if (sub.tag == 9001) {
                    sub.frame = CGRectMake(padX, 0, rowW, 28.0);
                    continue;
                }
                sub.frame = CGRectMake(padX, y, rowW, 24.0);
                UILabel *dateLbl = (UILabel *)[sub viewWithTag:1];
                UILabel *sumLbl = (UILabel *)[sub viewWithTag:2];
                if (dateLbl && sumLbl) {
                    [sumLbl sizeToFit];
                    CGFloat sumW = MIN(ceil(sumLbl.bounds.size.width) + 4.0, rowW * 0.65);
                    sumLbl.frame = CGRectMake(rowW - sumW, 0, sumW, 24.0);
                    dateLbl.frame = CGRectMake(0, 0, MAX(40.0, rowW - sumW - 6.0), 24.0);
                }
                y += 26.0;
            }
        }
    }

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
    [self.sessionStats refreshForTodayIfNeeded];
    self.sessionsBadgeLabel.text = [self.sessionStats formattedBadgeText];
    [self rebuildHistoryRows];
    if (self.ringView && self.ringView.superview) {
        [self layoutSessionsBadgeInSize:self.ringView.superview.bounds.size];
    }
}

- (void)handleHistoryToggleTap {
    [self.sessionStats refreshForTodayIfNeeded];
    self.historyExpanded = !self.historyExpanded;
    [self playHapticLight];
    [self rebuildHistoryRows];

    UIView *container = self.ringView.superview;
    if (!container) return;
    [UIView animateWithDuration:0.24
                          delay:0.0
         usingSpringWithDamping:0.84
          initialSpringVelocity:0.4
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        [self layoutSessionsBadgeInSize:container.bounds.size];
    } completion:nil];
}

- (void)hideSessionsBadgeImmediately {
    self.sessionsBadgeVisible = NO;
    self.historyExpanded = NO;
    self.badgeAnimToken += 1;
    if (self.sessionsBadgeView) {
        self.sessionsBadgeView.hidden = YES;
        self.sessionsBadgeView.alpha = 0.0;
        self.sessionsBadgeView.transform = CGAffineTransformIdentity;
    }
    if (self.historyToggleButton) {
        self.historyToggleButton.transform = CGAffineTransformIdentity;
    }
    if (self.historyDividerView) self.historyDividerView.hidden = YES;
    if (self.historyScrollView) self.historyScrollView.hidden = YES;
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
    if (!show) {
        self.historyExpanded = NO;
    }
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
            if (self.ringView && self.ringView.superview) {
                [self layoutSessionsBadgeInSize:self.ringView.superview.bounds.size];
            }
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

- (void)loadTimerSnapshotsFromDisk {
    NSData *data = [NSData dataWithContentsOfFile:kPRTimerStatePath];
    if (!data) return;
    NSError *err = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (err || ![json isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *dict = (NSDictionary *)json;
    for (NSString *key in dict) {
        NSInteger idx = [key integerValue];
        if (idx != 0 && idx != 1) continue;
        PRTimerSnapshot *snap = [PRTimerSnapshot fromDictionary:dict[key]];
        if (snap) {
            self.presetTimerSnapshots[@(idx)] = snap;
        }
    }
}

- (void)saveTimerSnapshotsToDisk {
    if (!self.presetTimerSnapshots) return;
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    for (NSNumber *key in self.presetTimerSnapshots) {
        PRTimerSnapshot *snap = self.presetTimerSnapshots[key];
        if (snap) {
            dict[key.stringValue] = [snap toDictionary];
        }
    }
    NSString *dir = [kPRTimerStatePath stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:&err];
    if (!err && data) {
        [data writeToFile:kPRTimerStatePath atomically:YES];
    }
}

- (void)saveCurrentTimerSnapshotForPresetIndex:(NSInteger)presetIndex {
    NSInteger keyIdx = (presetIndex == 1) ? 1 : 0;
    if (self.isRunning) {
        self.remainingSeconds = MAX(0.0, self.phaseEndTimestamp - CFAbsoluteTimeGetCurrent());
    }
    PRTimerSnapshot *snap = [[PRTimerSnapshot alloc] init];
    snap.activeSegmentIndex = self.activeSegmentIndex;
    snap.activePhase = self.activePhase;
    snap.remainingSeconds = self.remainingSeconds;
    snap.phaseTotalSeconds = self.phaseTotalSeconds;
    if (!self.presetTimerSnapshots) {
        self.presetTimerSnapshots = [NSMutableDictionary dictionary];
    }
    self.presetTimerSnapshots[@(keyIdx)] = snap;
    [self saveTimerSnapshotsToDisk];
}

- (void)restoreTimerStateForPresetIndex:(NSInteger)presetIndex {
    NSInteger keyIdx = (presetIndex == 1) ? 1 : 0;
    PRTimerSnapshot *snap = self.presetTimerSnapshots[@(keyIdx)];
    if (!snap || self.config.segments.count == 0) {
        self.activeSegmentIndex = 0;
        self.activePhase = PRPhaseStudy;
        [self loadPhaseDurationForCurrentState];
        return;
    }

    if (snap.activeSegmentIndex < 0 || snap.activeSegmentIndex >= (NSInteger)self.config.segments.count) {
        self.activeSegmentIndex = 0;
        self.activePhase = PRPhaseStudy;
        [self loadPhaseDurationForCurrentState];
        return;
    }

    self.activeSegmentIndex = snap.activeSegmentIndex;
    self.activePhase = (snap.activePhase == PRPhaseBreak) ? PRPhaseBreak : PRPhaseStudy;

    PRSegment *seg = self.config.segments[self.activeSegmentIndex];
    double mins = (self.activePhase == PRPhaseStudy) ? seg.studyMinutes : seg.breakMinutes;
    if (mins <= 0.0) {
        self.activePhase = PRPhaseStudy;
        mins = MAX(0.5, seg.studyMinutes);
    }
    NSTimeInterval expectedTotal = mins * 60.0;
    self.phaseTotalSeconds = expectedTotal;

    if (snap.remainingSeconds <= 0.1) {
        self.remainingSeconds = expectedTotal;
    } else if (fabs(snap.phaseTotalSeconds - expectedTotal) > 0.01 &&
               snap.remainingSeconds >= snap.phaseTotalSeconds - 0.1) {
        self.remainingSeconds = expectedTotal;
    } else {
        self.remainingSeconds = fmin(expectedTotal, fmax(0.5, snap.remainingSeconds));
    }
    self.phaseEndTimestamp = CFAbsoluteTimeGetCurrent() + self.remainingSeconds;
}

- (void)switchTimerFromPresetIndex:(NSInteger)fromIndex toPresetIndex:(NSInteger)toIndex {
    if (self.isRunning) {
        self.remainingSeconds = MAX(0.0, self.phaseEndTimestamp - CFAbsoluteTimeGetCurrent());
        self.isRunning = NO;
        [self.tickTimer invalidate];
        self.tickTimer = nil;
    }
    [self saveCurrentTimerSnapshotForPresetIndex:fromIndex];
    [self restoreTimerStateForPresetIndex:toIndex];
    [self applyConfigToViews];
}

- (void)syncPhaseDurationPreservingProgress {
    if (self.config.segments.count == 0) return;
    if (self.activeSegmentIndex < 0 || self.activeSegmentIndex >= (NSInteger)self.config.segments.count) {
        self.activeSegmentIndex = 0;
        self.activePhase = PRPhaseStudy;
        [self loadPhaseDurationForCurrentState];
        return;
    }
    PRSegment *seg = self.config.segments[self.activeSegmentIndex];
    double mins = (self.activePhase == PRPhaseStudy) ? seg.studyMinutes : seg.breakMinutes;
    if (mins <= 0.0) {
        self.activePhase = PRPhaseStudy;
        mins = MAX(0.5, seg.studyMinutes);
        self.phaseTotalSeconds = mins * 60.0;
        self.remainingSeconds = self.phaseTotalSeconds;
        self.phaseEndTimestamp = CFAbsoluteTimeGetCurrent() + self.remainingSeconds;
        return;
    }
    NSTimeInterval newTotal = mins * 60.0;
    if (fabs(newTotal - self.phaseTotalSeconds) > 0.01) {
        BOOL wasFresh = (self.phaseTotalSeconds <= 0.0 || self.remainingSeconds >= self.phaseTotalSeconds - 0.1);
        self.phaseTotalSeconds = newTotal;
        if (wasFresh) {
            self.remainingSeconds = newTotal;
        } else {
            self.remainingSeconds = fmin(newTotal, fmax(0.5, self.remainingSeconds));
        }
        self.phaseEndTimestamp = CFAbsoluteTimeGetCurrent() + self.remainingSeconds;
    }
}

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
        [self saveCurrentTimerSnapshotForPresetIndex:self.config.activePresetIndex];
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
            [self saveCurrentTimerSnapshotForPresetIndex:self.config.activePresetIndex];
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
    [self saveCurrentTimerSnapshotForPresetIndex:self.config.activePresetIndex];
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
        [self switchTimerFromPresetIndex:prevPresetIdx toPresetIndex:fresh.activePresetIndex];
    } else {
        self.config = fresh;
        if (!self.isRunning) {
            [self syncPhaseDurationPreservingProgress];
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

- (void)handlePDFToolButtonTap {
    [self playHapticLight];
    [self openPDFCopyPanel];
}

- (void)openPDFCopyPanel {
    [self attachToActiveSceneIfNeeded];
    if (!self.window || !self.window.rootViewController) return;
    if (self.settingsView && !self.settingsView.hidden) {
        [self closeSettingsPanel];
    }
    if (!self.pdfCopyView) {
        PRPDFCopyView *panel = [[PRPDFCopyView alloc] initWithFrame:CGRectMake(0, 0, 360, 396)];
        panel.delegate = self;
        panel.hidden = YES;
        __weak typeof(self) weakSelf = self;
        panel.onPreferredHeightChanged = ^(CGFloat newHeight) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.pdfCopyView || !strongSelf.pdfCopyView.superview) return;
            CGSize s = strongSelf.pdfCopyView.superview.bounds.size;
            CGFloat pw = MIN(372.0, s.width - 28.0);
            CGFloat ph = MIN(newHeight, s.height - 80.0);
            CGPoint c = strongSelf.pdfCopyView.center;
            [UIView animateWithDuration:0.22
                                  delay:0.0
                 usingSpringWithDamping:0.86
                  initialSpringVelocity:0.3
                                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                strongSelf.pdfCopyView.bounds = CGRectMake(0, 0, pw, ph);
                strongSelf.pdfCopyView.center = CGPointMake(c.x, MIN(c.y, s.height - ph * 0.5 - 20.0));
                [strongSelf.pdfCopyView layoutIfNeeded];
            } completion:nil];
        };
        [self.window.rootViewController.view addSubview:panel];
        self.window.pdfToolView = panel;
        self.pdfCopyView = panel;
    }

    [self.pdfCopyView prepareForPresentation];
    [self.pdfCopyView showPingInProgress];
    self.pdfCopyView.hidden = NO;
    if (self.pdfCopyView.superview) {
        CGSize s = self.pdfCopyView.superview.bounds.size;
        CGFloat pw = MIN(372.0, s.width - 28.0);
        CGFloat ph = MIN([self.pdfCopyView preferredHeight], s.height - 80.0);
        self.pdfCopyView.bounds = CGRectMake(0, 0, pw, ph);
        self.pdfCopyView.center = CGPointMake(s.width * 0.5, MIN(s.height * 0.42, s.height - ph * 0.5 - 24.0));
        [self.pdfCopyView.superview bringSubviewToFront:self.pdfCopyView];
    }
    [self pingGoodNotes5];
}

- (void)closePDFCopyPanel {
    if (!self.pdfCopyView) return;
    [self.pdfCopyView endEditing:YES];
    self.pdfCopyView.hidden = YES;
}

- (void)sendGN5Command:(PRGN5Command)cmd {
    if (self.gn5CmdNotifyToken == 0) {
        notify_register_check(kPRGN5CommandNotification.UTF8String, &_gn5CmdNotifyToken);
    }
    self.gn5RequestCounter = (self.gn5RequestCounter + 1) & 0xFFFFFFU;
    cmd.requestId = self.gn5RequestCounter;
    uint64_t packed = PRGN5PackCommand(cmd);
    notify_set_state(self.gn5CmdNotifyToken, packed);
    notify_post(kPRGN5CommandNotification.UTF8String);
}

- (void)pingGoodNotes5 {
    self.gn5PingToken += 1;
    NSUInteger token = self.gn5PingToken;
    self.gn5GotReply = NO;

    PRGN5Command cmd = {0};
    cmd.action = PRGN5ActionPing;
    [self sendGN5Command:cmd];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.gn5PingToken != token || strongSelf.gn5GotReply) return;
        if (strongSelf.pdfCopyView && !strongSelf.pdfCopyView.hidden) {
            PRGN5State empty = {0};
            [strongSelf.pdfCopyView updateWithGoodNotesState:empty reachable:NO];
        }
    });
}

- (void)handleGN5StateUpdate:(PRGN5State)state {
    self.gn5GotReply = YES;
    self.gn5LastState = state;
    if (self.pdfCopyView && !self.pdfCopyView.hidden) {
        [self.pdfCopyView updateWithGoodNotesState:state reachable:YES];
    }
}

- (void)handleGN5ResultUpdate:(PRGN5Result)result {
    self.gn5GotReply = YES;
    if (self.pdfCopyView && !self.pdfCopyView.hidden) {
        [self.pdfCopyView updateWithResult:result state:self.gn5LastState];
    }
    if (self.config.hapticEnabled) {
        UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
        [gen notificationOccurred:UINotificationFeedbackTypeSuccess];
    }
}

- (void)handleGN5DiagUpdate:(PRGN5Diag)diag {
    self.gn5HasDiag = YES;
    self.gn5LastDiag = diag;
    if (self.pdfCopyView && !self.pdfCopyView.hidden) {
        [self.pdfCopyView updateWithDiag:diag];
    }
}

- (void)handleGN5PageInfoUpdate:(PRGN5PageInfo)info {
    self.gn5HasPageInfo = YES;
    self.gn5LastPageInfo = info;
    if (self.pdfCopyView && !self.pdfCopyView.hidden) {
        [self.pdfCopyView updateWithPageInfo:info];
    }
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
        if (self.pdfCopyView && !self.pdfCopyView.hidden) {
            [self closePDFCopyPanel];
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
        [self syncPhaseDurationPreservingProgress];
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
    if (self.activePhase == PRPhaseStudy &&
        self.activeSegmentIndex >= 0 &&
        self.activeSegmentIndex < (NSInteger)self.config.segments.count &&
        self.phaseTotalSeconds > 0.0) {
        NSTimeInterval remaining = self.isRunning
            ? MAX(0.0, self.phaseEndTimestamp - CFAbsoluteTimeGetCurrent())
            : MAX(0.0, self.remainingSeconds);
        NSTimeInterval elapsed = MIN(self.phaseTotalSeconds, MAX(0.0, self.phaseTotalSeconds - remaining));
        if (elapsed >= 1.0) {
            double studiedMinutes = elapsed / 60.0;
            if (remaining <= 5.0) {
                [self.sessionStats recordCompletedStudyMinutes:studiedMinutes];
            } else {
                [self.sessionStats recordPartialStudyMinutes:studiedMinutes];
            }
            [self updateSessionsBadgeTextAndLayout];
        }
    }
    [self advancePhase];
    if (!self.isRunning) {
        [self saveCurrentTimerSnapshotForPresetIndex:self.config.activePresetIndex];
    }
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
    [self.presetTimerSnapshots removeAllObjects];
    [self resetTimer];
    if (self.settingsView) {
        self.settingsView.config = self.config;
        [self.settingsView reloadUI];
    }
}

- (void)settingsDidSelectPresetAtIndex:(NSInteger)index {
    NSInteger prevIdx = self.config.activePresetIndex;
    NSInteger targetIdx = (index == 1) ? 1 : 0;
    if (targetIdx == prevIdx) return;
    [self.config switchToPresetIndex:targetIdx];
    [self.config saveToDisk];
    [self playHapticLight];
    [self switchTimerFromPresetIndex:prevIdx toPresetIndex:targetIdx];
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

#pragma mark - PRPDFCopyViewDelegate

- (void)pdfCopyViewDidRequestClose {
    [self closePDFCopyPanel];
}

- (void)pdfCopyViewDidRequestRefresh {
    [self pingGoodNotes5];
}

- (void)pdfCopyViewDidRequestExtractAllPages:(BOOL)allPages
                                   startPage:(NSInteger)startPage
                                     endPage:(NSInteger)endPage
                                      useOCR:(BOOL)useOCR
                            useGNPageNumbers:(BOOL)useGNPageNumbers {
    PRGN5Command cmd = {0};
    cmd.action = PRGN5ActionExtract;
    cmd.useOCR = useOCR;
    cmd.allPages = allPages;
    cmd.useGNPageNumbers = useGNPageNumbers;
    cmd.startPage = (uint16_t)MAX(0, MIN(65535, startPage));
    cmd.endPage = (uint16_t)MAX(0, MIN(65535, endPage));
    [self sendGN5Command:cmd];

    __weak typeof(self) weakSelf = self;
    self.gn5PingToken += 1;
    NSUInteger token = self.gn5PingToken;
    self.gn5GotReply = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.gn5PingToken != token || strongSelf.gn5GotReply) return;
        if (strongSelf.pdfCopyView && !strongSelf.pdfCopyView.hidden) {
            [strongSelf.pdfCopyView showLocalError:@"No response from GoodNotes 5 — make sure it's open."];
        }
    });
}

- (void)pdfCopyViewDidRequestCancel {
    PRGN5Command cmd = {0};
    cmd.action = PRGN5ActionCancel;
    [self sendGN5Command:cmd];
}

@end
