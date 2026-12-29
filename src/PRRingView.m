#import "PRRingView.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static inline CGFloat PRDegToRad(CGFloat deg) {
    return deg * (CGFloat)M_PI / 180.0;
}

@interface PRRingView ()
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) UILabel *phaseLabel;
@property (nonatomic, strong) CAShapeLayer *beadHaloLayer;
@property (nonatomic, strong) CAShapeLayer *beadRippleLayer;
@property (nonatomic, strong) CAShapeLayer *beadLayer;
@property (nonatomic, strong) CAShapeLayer *beadPauseMarkLayer;
@property (nonatomic, assign) BOOL hasSyncedRunningState;
@property (nonatomic, assign) BOOL lastRunningState;
@property (nonatomic, assign) NSUInteger beadAnimToken;
@end

@implementation PRRingView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.clipsToBounds = NO;
        self.layer.shouldRasterize = NO;

        _config = [PRConfig defaultConfig];
        _activeSegmentIndex = 0;
        _activePhase = PRPhaseStudy;
        _phaseProgress = 0.0;
        _remainingSeconds = 25.0 * 60.0;
        _isRunning = NO;

        _timeLabel = [[UILabel alloc] init];
        _timeLabel.textAlignment = NSTextAlignmentCenter;
        _timeLabel.textColor = [UIColor whiteColor];
        _timeLabel.font = [UIFont monospacedDigitSystemFontOfSize:22 weight:UIFontWeightBold];
        _timeLabel.adjustsFontSizeToFitWidth = YES;
        _timeLabel.minimumScaleFactor = 0.45;
        _timeLabel.layer.shadowColor = [UIColor blackColor].CGColor;
        _timeLabel.layer.shadowOpacity = 0.65;
        _timeLabel.layer.shadowRadius = 4.0;
        _timeLabel.layer.shadowOffset = CGSizeMake(0, 1);
        [self addSubview:_timeLabel];

        _phaseLabel = [[UILabel alloc] init];
        _phaseLabel.textAlignment = NSTextAlignmentCenter;
        _phaseLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        _phaseLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        _phaseLabel.adjustsFontSizeToFitWidth = YES;
        _phaseLabel.minimumScaleFactor = 0.55;
        _phaseLabel.numberOfLines = 1;
        _phaseLabel.layer.shadowColor = [UIColor blackColor].CGColor;
        _phaseLabel.layer.shadowOpacity = 0.65;
        _phaseLabel.layer.shadowRadius = 3.0;
        _phaseLabel.layer.shadowOffset = CGSizeMake(0, 1);
        [self addSubview:_phaseLabel];

        _beadHaloLayer = [CAShapeLayer layer];
        _beadHaloLayer.opacity = 0.0;
        [self.layer addSublayer:_beadHaloLayer];

        _beadRippleLayer = [CAShapeLayer layer];
        _beadRippleLayer.fillColor = [UIColor clearColor].CGColor;
        _beadRippleLayer.strokeColor = [UIColor whiteColor].CGColor;
        _beadRippleLayer.opacity = 0.0;
        [self.layer addSublayer:_beadRippleLayer];

        _beadLayer = [CAShapeLayer layer];
        _beadLayer.fillColor = [UIColor whiteColor].CGColor;
        _beadLayer.shadowOffset = CGSizeZero;
        _beadLayer.shadowRadius = 4.0;
        _beadLayer.shadowOpacity = 0.50;
        [self.layer addSublayer:_beadLayer];

        _beadPauseMarkLayer = [CAShapeLayer layer];
        _beadPauseMarkLayer.opacity = 1.0;
        [_beadLayer addSublayer:_beadPauseMarkLayer];
    }
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window && self.isRunning) {
        [self startBeadBreathingWithToken:self.beadAnimToken delayBeadScale:NO];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateLabels];
    [self updateBeadLayers];
}

- (void)refreshDisplay {
    if (!self.config) return;
    self.alpha = self.config.overallOpacity;
    [self updateLabels];
    [self updateBeadLayers];
    [self setNeedsDisplay];
}

- (void)updateLabels {
    if (!self.config) return;
    PRCenterTextMode mode = self.config.centerTextMode;
    CGFloat d = MIN(self.bounds.size.width, self.bounds.size.height);
    CGFloat innerDiameter = MAX(24.0, d - (self.config.ringThickness * 2.0) - 10.0);

    if (mode == PRCenterTextModeNone || d < 64.0) {
        self.timeLabel.hidden = YES;
        self.phaseLabel.hidden = YES;
        return;
    }

    self.timeLabel.hidden = NO;
    self.timeLabel.text = PRFormatDuration(self.remainingSeconds);

    CGFloat timeFontSize = MAX(12.0, MIN(40.0, innerDiameter * 0.28));
    self.timeLabel.font = [UIFont monospacedDigitSystemFontOfSize:timeFontSize weight:UIFontWeightBold];

    CGFloat cx = self.bounds.size.width * 0.5;
    CGFloat cy = self.bounds.size.height * 0.5;
    CGFloat textWidth = innerDiameter * 0.88;

    if (mode == PRCenterTextModeTimeOnly) {
        self.phaseLabel.hidden = YES;
        self.timeLabel.frame = CGRectMake(cx - textWidth * 0.5, cy - timeFontSize * 0.65, textWidth, timeFontSize * 1.3);
        return;
    }

    self.phaseLabel.hidden = NO;
    PRSegment *seg = nil;
    if (self.activeSegmentIndex >= 0 && self.activeSegmentIndex < (NSInteger)self.config.segments.count) {
        seg = self.config.segments[self.activeSegmentIndex];
    }
    NSString *phaseWord = (self.activePhase == PRPhaseStudy) ? @"STUDY" : @"BREAK";
    NSString *stateIcon = self.isRunning ? @"" : @"⏸ ";
    NSString *segName = seg.name.length > 0 ? seg.name : @"Part";
    self.phaseLabel.text = [NSString stringWithFormat:@"%@%@ · %@", stateIcon, phaseWord, segName];

    CGFloat phaseFontSize = MAX(8.5, MIN(16.0, innerDiameter * 0.115));
    self.phaseLabel.font = [UIFont systemFontOfSize:phaseFontSize weight:UIFontWeightSemibold];

    CGFloat timeH = timeFontSize * 1.18;
    CGFloat phaseH = phaseFontSize * 1.35;
    CGFloat totalH = timeH + phaseH + 2.0;
    self.timeLabel.frame = CGRectMake(cx - textWidth * 0.5, cy - totalH * 0.5, textWidth, timeH);
    self.phaseLabel.frame = CGRectMake(cx - textWidth * 0.5, CGRectGetMaxY(self.timeLabel.frame) + 2.0, textWidth, phaseH);
}

- (BOOL)getActiveBeadCenter:(CGPoint *)outCenter radius:(CGFloat *)outRadius color:(UIColor * __autoreleasing *)outColor {
    if (!self.config || self.config.segments.count == 0) return NO;
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat minSide = MIN(w, h);
    if (minSide <= 1.0) return NO;

    CGPoint center = CGPointMake(w * 0.5, h * 0.5);
    CGFloat thickness = MIN(self.config.ringThickness, minSide * 0.42);
    CGFloat outerInset = 6.0;
    CGFloat radius = MAX(10.0, (minSide * 0.5) - outerInset - (thickness * 0.5));

    NSArray<NSNumber *> *fractions = [self.config segmentFractions];
    NSInteger count = (NSInteger)self.config.segments.count;
    CGFloat gapDeg = (count > 1) ? self.config.gapDegrees : 0.0;
    CGFloat totalAvailableDeg = MAX(30.0, 360.0 - (gapDeg * count));
    CGFloat cursorDeg = -90.0 + self.config.startAngleDeg;

    for (NSInteger i = 0; i < count; i++) {
        PRSegment *seg = self.config.segments[i];
        CGFloat frac = (CGFloat)fractions[i].doubleValue;
        CGFloat sweepDeg = MAX(1.5, frac * totalAvailableDeg);
        if (i == self.activeSegmentIndex) {
            CGFloat startRad = PRDegToRad(cursorDeg);
            CGFloat endRad = PRDegToRad(cursorDeg + sweepDeg);
            double segTotal = [seg totalMinutes];
            double studyRatio = seg.breakMinutes > 0.0 ? (seg.studyMinutes / segTotal) : 1.0;
            CGFloat studySweepDeg = sweepDeg * (CGFloat)studyRatio;
            CGFloat splitRad = PRDegToRad(cursorDeg + studySweepDeg);
            CGFloat arcWidth = thickness + 2.5;
            double clampedProg = fmin(1.0, fmax(0.0, self.phaseProgress));

            CGFloat progEndRad;
            if (self.config.showStudyBreakSplit && seg.breakMinutes > 0.0) {
                if (self.activePhase == PRPhaseStudy) {
                    progEndRad = startRad + (splitRad - startRad) * (CGFloat)clampedProg;
                } else {
                    progEndRad = splitRad + (endRad - splitRad) * (CGFloat)clampedProg;
                }
            } else {
                progEndRad = startRad + (endRad - startRad) * (CGFloat)clampedProg;
            }

            if (outCenter) {
                *outCenter = CGPointMake(center.x + cos(progEndRad) * radius,
                                         center.y + sin(progEndRad) * radius);
            }
            if (outRadius) {
                *outRadius = MAX(5.0, MIN(10.0, arcWidth * 0.40));
            }
            if (outColor) {
                *outColor = [seg uiColor];
            }
            return YES;
        }
        cursorDeg += sweepDeg + gapDeg;
    }
    return NO;
}

- (void)updateBeadLayers {
    CGPoint dotCenter = CGPointZero;
    CGFloat dotR = 7.0;
    UIColor *baseColor = nil;
    BOOL valid = [self getActiveBeadCenter:&dotCenter radius:&dotR color:&baseColor];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if (!valid) {
        self.beadLayer.hidden = YES;
        self.beadHaloLayer.hidden = YES;
        self.beadRippleLayer.hidden = YES;
        [CATransaction commit];
        return;
    }

    self.beadLayer.hidden = NO;
    self.beadHaloLayer.hidden = NO;
    self.beadRippleLayer.hidden = NO;

    CGFloat d = dotR * 2.0;
    CGRect circleBounds = CGRectMake(0, 0, d, d);
    CGPathRef circlePath = [UIBezierPath bezierPathWithOvalInRect:circleBounds].CGPath;

    self.beadHaloLayer.bounds = circleBounds;
    self.beadHaloLayer.position = dotCenter;
    self.beadHaloLayer.path = circlePath;
    self.beadHaloLayer.fillColor = [baseColor colorWithAlphaComponent:0.55].CGColor;

    self.beadRippleLayer.bounds = circleBounds;
    self.beadRippleLayer.position = dotCenter;
    self.beadRippleLayer.path = circlePath;
    self.beadRippleLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.95].CGColor;

    self.beadLayer.bounds = circleBounds;
    self.beadLayer.position = dotCenter;
    self.beadLayer.path = circlePath;
    self.beadLayer.shadowColor = [baseColor colorWithAlphaComponent:0.95].CGColor;
    self.beadLayer.shadowPath = circlePath;

    // Two sleek vertical pause bars inside the white circle (visible when paused)
    CGFloat barW = MAX(1.5, dotR * 0.28);
    CGFloat barH = MAX(4.0, dotR * 0.92);
    CGFloat barGap = MAX(1.3, dotR * 0.24);
    CGFloat barY = (d - barH) * 0.5;
    CGFloat totalW = barW * 2.0 + barGap;
    CGFloat leftX = (d - totalW) * 0.5;
    CGFloat cornerR = barW * 0.45;
    UIBezierPath *barsPath = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(leftX, barY, barW, barH) cornerRadius:cornerR];
    [barsPath appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(leftX + barW + barGap, barY, barW, barH) cornerRadius:cornerR]];
    self.beadPauseMarkLayer.frame = circleBounds;
    self.beadPauseMarkLayer.path = barsPath.CGPath;
    self.beadPauseMarkLayer.fillColor = [self pauseBarColorForSegmentColor:baseColor].CGColor;

    if (!self.hasSyncedRunningState) {
        self.hasSyncedRunningState = YES;
        self.lastRunningState = self.isRunning;
        [self applySteadyBeadStateForRunning:self.isRunning];
        [CATransaction commit];
        if (self.isRunning) {
            [self startBeadBreathingWithToken:self.beadAnimToken delayBeadScale:NO];
        }
        return;
    }

    if (self.isRunning != self.lastRunningState) {
        self.lastRunningState = self.isRunning;
        [CATransaction commit];
        [self animateBeadForRunning:self.isRunning];
        return;
    }

    if (self.isRunning && ![self.beadHaloLayer animationForKey:@"pr.breathe"]) {
        [CATransaction commit];
        [self startBeadBreathingWithToken:self.beadAnimToken delayBeadScale:NO];
        return;
    }

    [CATransaction commit];
}

- (void)applySteadyBeadStateForRunning:(BOOL)running {
    if (running) {
        self.beadLayer.opacity = 1.0;
        self.beadLayer.shadowOpacity = 0.95;
        self.beadLayer.shadowRadius = 8.0;
        self.beadPauseMarkLayer.opacity = 0.0;
        self.beadHaloLayer.opacity = 0.45;
    } else {
        self.beadLayer.opacity = 0.86;
        self.beadLayer.shadowOpacity = 0.42;
        self.beadLayer.shadowRadius = 3.0;
        self.beadPauseMarkLayer.opacity = 1.0;
        self.beadHaloLayer.opacity = 0.0;
    }
}

- (void)startBeadBreathingWithToken:(NSUInteger)token delayBeadScale:(BOOL)delayScale {
    [self.beadHaloLayer removeAnimationForKey:@"pr.breathe"];
    [self.beadLayer removeAnimationForKey:@"pr.beadBreathe"];

    CABasicAnimation *haloScale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    haloScale.fromValue = @0.95;
    haloScale.toValue = @1.72;

    CABasicAnimation *haloOpacity = [CABasicAnimation animationWithKeyPath:@"opacity"];
    haloOpacity.fromValue = @0.52;
    haloOpacity.toValue = @0.10;

    CAAnimationGroup *haloGroup = [CAAnimationGroup animation];
    haloGroup.animations = @[haloScale, haloOpacity];
    haloGroup.duration = 1.0;
    haloGroup.autoreverses = YES;
    haloGroup.repeatCount = HUGE_VALF;
    haloGroup.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    haloGroup.removedOnCompletion = NO;
    [self.beadHaloLayer addAnimation:haloGroup forKey:@"pr.breathe"];

    void (^attachBeadScale)(void) = ^{
        if (!self.isRunning || self.beadAnimToken != token) return;
        CABasicAnimation *beadPulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        beadPulse.fromValue = @1.0;
        beadPulse.toValue = @1.14;
        beadPulse.duration = 1.0;
        beadPulse.autoreverses = YES;
        beadPulse.repeatCount = HUGE_VALF;
        beadPulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        beadPulse.removedOnCompletion = NO;
        [self.beadLayer addAnimation:beadPulse forKey:@"pr.beadBreathe"];
    };

    if (delayScale) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.42 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || !s.isRunning || s.beadAnimToken != token) return;
            CABasicAnimation *beadPulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
            beadPulse.fromValue = @1.0;
            beadPulse.toValue = @1.14;
            beadPulse.duration = 1.0;
            beadPulse.autoreverses = YES;
            beadPulse.repeatCount = HUGE_VALF;
            beadPulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            beadPulse.removedOnCompletion = NO;
            [s.beadLayer addAnimation:beadPulse forKey:@"pr.beadBreathe"];
        });
    } else {
        attachBeadScale();
    }
}

- (void)animateBeadForRunning:(BOOL)running {
    self.beadAnimToken += 1;
    NSUInteger token = self.beadAnimToken;

    [self.beadHaloLayer removeAnimationForKey:@"pr.breathe"];
    [self.beadLayer removeAnimationForKey:@"pr.beadBreathe"];
    [self.beadLayer removeAnimationForKey:@"pr.pop"];
    [self.beadRippleLayer removeAnimationForKey:@"pr.ripple"];

    if (running) {
        // Outward white shockwave ripple on Start
        CABasicAnimation *rScale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        rScale.fromValue = @0.95;
        rScale.toValue = @3.1;

        CABasicAnimation *rWidth = [CABasicAnimation animationWithKeyPath:@"lineWidth"];
        rWidth.fromValue = @3.2;
        rWidth.toValue = @0.7;

        CABasicAnimation *rOpacity = [CABasicAnimation animationWithKeyPath:@"opacity"];
        rOpacity.fromValue = @0.98;
        rOpacity.toValue = @0.0;

        CAAnimationGroup *ripple = [CAAnimationGroup animation];
        ripple.animations = @[rScale, rWidth, rOpacity];
        ripple.duration = 0.50;
        ripple.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        ripple.removedOnCompletion = YES;
        [self.beadRippleLayer addAnimation:ripple forKey:@"pr.ripple"];

        // Energetic pop bounce on the white circle
        CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        pop.values = @[@0.78, @1.52, @0.92, @1.10, @1.0];
        pop.keyTimes = @[@0.0, @0.32, @0.60, @0.82, @1.0];
        pop.duration = 0.42;
        pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [self.beadLayer addAnimation:pop forKey:@"pr.pop"];

        // Fade pause bars out smoothly
        CABasicAnimation *barsOut = [CABasicAnimation animationWithKeyPath:@"opacity"];
        barsOut.fromValue = @(self.beadPauseMarkLayer.opacity);
        barsOut.toValue = @0.0;
        barsOut.duration = 0.16;
        [self.beadPauseMarkLayer addAnimation:barsOut forKey:@"pr.bars"];

        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.beadRippleLayer.opacity = 0.0;
        [self applySteadyBeadStateForRunning:YES];
        [CATransaction commit];

        [self startBeadBreathingWithToken:token delayBeadScale:YES];
    } else {
        // Inward contracting white ripple on Pause (distinct opposite motion)
        CABasicAnimation *rScale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        rScale.fromValue = @2.7;
        rScale.toValue = @0.82;

        CABasicAnimation *rWidth = [CABasicAnimation animationWithKeyPath:@"lineWidth"];
        rWidth.fromValue = @1.0;
        rWidth.toValue = @2.6;

        CAKeyframeAnimation *rOpacity = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        rOpacity.values = @[@0.0, @0.92, @0.0];
        rOpacity.keyTimes = @[@0.0, @0.18, @1.0];

        CAAnimationGroup *ripple = [CAAnimationGroup animation];
        ripple.animations = @[rScale, rWidth, rOpacity];
        ripple.duration = 0.42;
        ripple.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        ripple.removedOnCompletion = YES;
        [self.beadRippleLayer addAnimation:ripple forKey:@"pr.ripple"];

        // Squeeze-and-settle motion on Pause
        CAKeyframeAnimation *settle = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        settle.values = @[@1.14, @0.70, @1.04, @1.0];
        settle.keyTimes = @[@0.0, @0.36, @0.72, @1.0];
        settle.duration = 0.38;
        settle.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [self.beadLayer addAnimation:settle forKey:@"pr.pop"];

        // Fade pause bars in cleanly
        CABasicAnimation *barsIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
        barsIn.fromValue = @(self.beadPauseMarkLayer.opacity);
        barsIn.toValue = @1.0;
        barsIn.duration = 0.22;
        [self.beadPauseMarkLayer addAnimation:barsIn forKey:@"pr.bars"];

        CABasicAnimation *haloOut = [CABasicAnimation animationWithKeyPath:@"opacity"];
        CALayer *haloPres = (CALayer *)self.beadHaloLayer.presentationLayer;
        haloOut.fromValue = @(haloPres ? haloPres.opacity : self.beadHaloLayer.opacity);
        haloOut.toValue = @0.0;
        haloOut.duration = 0.18;
        [self.beadHaloLayer addAnimation:haloOut forKey:@"pr.haloOut"];

        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.beadRippleLayer.opacity = 0.0;
        [self applySteadyBeadStateForRunning:NO];
        [CATransaction commit];
    }
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx || !self.config || self.config.segments.count == 0) return;

    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGPoint center = CGPointMake(w * 0.5, h * 0.5);
    CGFloat minSide = MIN(w, h);
    CGFloat thickness = MIN(self.config.ringThickness, minSide * 0.42);
    CGFloat outerInset = 6.0;
    CGFloat radius = MAX(10.0, (minSide * 0.5) - outerInset - (thickness * 0.5));
    CGFloat innerEdge = MAX(4.0, radius - thickness * 0.5);

    // Subtle dark backing inside ring when text is shown so contrast stays readable over bright apps
    if (self.config.centerTextMode != PRCenterTextModeNone && self.config.fillOpacity < 0.30) {
        CGContextSaveGState(ctx);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:0.20].CGColor);
        CGContextAddArc(ctx, center.x, center.y, innerEdge, 0, (CGFloat)(M_PI * 2.0), 0);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);
    }

    NSArray<NSNumber *> *fractions = [self.config segmentFractions];
    NSInteger count = (NSInteger)self.config.segments.count;
    CGFloat gapDeg = (count > 1) ? self.config.gapDegrees : 0.0;
    CGFloat totalAvailableDeg = MAX(30.0, 360.0 - (gapDeg * count));

    // 0 deg in config = 12 o'clock (-90 deg in CoreGraphics radians)
    CGFloat cursorDeg = -90.0 + self.config.startAngleDeg;

    for (NSInteger i = 0; i < count; i++) {
        PRSegment *seg = self.config.segments[i];
        CGFloat frac = (CGFloat)fractions[i].doubleValue;
        CGFloat sweepDeg = MAX(1.5, frac * totalAvailableDeg);
        CGFloat startRad = PRDegToRad(cursorDeg);
        CGFloat endRad = PRDegToRad(cursorDeg + sweepDeg);
        BOOL isActive = (i == self.activeSegmentIndex);

        UIColor *baseColor = [seg uiColor];

        // Optional translucent pie wedge inside the segment
        if (self.config.fillOpacity > 0.005 && innerEdge > 4.0) {
            CGContextSaveGState(ctx);
            CGFloat sliceAlpha = isActive ? MIN(0.82, self.config.fillOpacity * 1.35) : self.config.fillOpacity * 0.72;
            CGContextSetFillColorWithColor(ctx, [baseColor colorWithAlphaComponent:sliceAlpha].CGColor);
            CGContextMoveToPoint(ctx, center.x, center.y);
            CGContextAddArc(ctx, center.x, center.y, innerEdge, startRad, endRad, 0);
            CGContextClosePath(ctx);
            CGContextFillPath(ctx);
            CGContextRestoreGState(ctx);
        }

        double segTotal = [seg totalMinutes];
        double studyRatio = seg.breakMinutes > 0.0 ? (seg.studyMinutes / segTotal) : 1.0;
        CGFloat studySweepDeg = sweepDeg * (CGFloat)studyRatio;
        CGFloat splitRad = PRDegToRad(cursorDeg + studySweepDeg);

        CGFloat baseTrackAlpha = isActive ? 0.38 : 0.56;
        CGFloat arcWidth = isActive ? (thickness + 2.5) : thickness;
        CGLineCap capStyle = (gapDeg >= 1.5 && !self.config.showStudyBreakSplit) ? kCGLineCapRound : kCGLineCapButt;

        if (self.config.showStudyBreakSplit && seg.breakMinutes > 0.0 && sweepDeg > 4.0) {
            // Study sub-arc
            CGContextSaveGState(ctx);
            CGContextSetLineWidth(ctx, arcWidth);
            CGContextSetLineCap(ctx, kCGLineCapButt);
            CGContextSetStrokeColorWithColor(ctx, [baseColor colorWithAlphaComponent:isActive ? 0.42 : 0.78].CGColor);
            CGContextAddArc(ctx, center.x, center.y, radius, startRad, splitRad, 0);
            CGContextStrokePath(ctx);
            CGContextRestoreGState(ctx);

            // Break sub-arc (lighter softer tint of segment color)
            CGContextSaveGState(ctx);
            CGContextSetLineWidth(ctx, arcWidth);
            CGContextSetLineCap(ctx, kCGLineCapButt);
            UIColor *breakColor = [self lighterVariantOfColor:baseColor alpha:(isActive ? 0.28 : 0.44)];
            CGContextSetStrokeColorWithColor(ctx, breakColor.CGColor);
            CGContextAddArc(ctx, center.x, center.y, radius, splitRad, endRad, 0);
            CGContextStrokePath(ctx);
            CGContextRestoreGState(ctx);

            // Subtle white hairline dividing study & break
            CGContextSaveGState(ctx);
            CGContextSetLineWidth(ctx, 1.5);
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.65].CGColor);
            CGFloat rIn = radius - arcWidth * 0.5;
            CGFloat rOut = radius + arcWidth * 0.5;
            CGContextMoveToPoint(ctx, center.x + cos(splitRad) * rIn, center.y + sin(splitRad) * rIn);
            CGContextAddLineToPoint(ctx, center.x + cos(splitRad) * rOut, center.y + sin(splitRad) * rOut);
            CGContextStrokePath(ctx);
            CGContextRestoreGState(ctx);
        } else {
            CGContextSaveGState(ctx);
            CGContextSetLineWidth(ctx, arcWidth);
            CGContextSetLineCap(ctx, capStyle);
            CGContextSetStrokeColorWithColor(ctx, [baseColor colorWithAlphaComponent:baseTrackAlpha].CGColor);
            CGContextAddArc(ctx, center.x, center.y, radius, startRad, endRad, 0);
            CGContextStrokePath(ctx);
            CGContextRestoreGState(ctx);
        }

        // Active progress fill & border halo (white bead dot is rendered via animated CAShapeLayer)
        if (isActive) {
            double clampedProg = fmin(1.0, fmax(0.0, self.phaseProgress));
            CGFloat progStartRad;
            CGFloat progEndRad;
            UIColor *progColor;

            if (self.config.showStudyBreakSplit && seg.breakMinutes > 0.0) {
                if (self.activePhase == PRPhaseStudy) {
                    progStartRad = startRad;
                    progEndRad = startRad + (splitRad - startRad) * (CGFloat)clampedProg;
                    progColor = [baseColor colorWithAlphaComponent:1.0];
                } else {
                    // Fill study portion completely, then sweep break portion
                    CGContextSaveGState(ctx);
                    CGContextSetLineWidth(ctx, arcWidth);
                    CGContextSetStrokeColorWithColor(ctx, [baseColor colorWithAlphaComponent:0.92].CGColor);
                    CGContextAddArc(ctx, center.x, center.y, radius, startRad, splitRad, 0);
                    CGContextStrokePath(ctx);
                    CGContextRestoreGState(ctx);

                    progStartRad = splitRad;
                    progEndRad = splitRad + (endRad - splitRad) * (CGFloat)clampedProg;
                    progColor = [self lighterVariantOfColor:baseColor alpha:0.96];
                }
            } else {
                progStartRad = startRad;
                progEndRad = startRad + (endRad - startRad) * (CGFloat)clampedProg;
                progColor = (self.activePhase == PRPhaseStudy)
                    ? [baseColor colorWithAlphaComponent:1.0]
                    : [self lighterVariantOfColor:baseColor alpha:0.95];
            }

            if (progEndRad > progStartRad + 0.002) {
                CGContextSaveGState(ctx);
                CGContextSetLineWidth(ctx, arcWidth);
                CGContextSetLineCap(ctx, kCGLineCapButt);
                CGContextSetStrokeColorWithColor(ctx, progColor.CGColor);
                CGContextAddArc(ctx, center.x, center.y, radius, progStartRad, progEndRad, 0);
                CGContextStrokePath(ctx);
                CGContextRestoreGState(ctx);
            }

            // Active border halo for instant glance readability
            CGContextSaveGState(ctx);
            CGContextSetLineWidth(ctx, 1.5);
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.75].CGColor);
            CGContextAddArc(ctx, center.x, center.y, radius + arcWidth * 0.5 + 1.0, startRad, endRad, 0);
            CGContextStrokePath(ctx);
            CGContextRestoreGState(ctx);
        }

        cursorDeg += sweepDeg + gapDeg;
    }
}

- (UIColor *)lighterVariantOfColor:(UIColor *)color alpha:(CGFloat)alpha {
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) {
        return [color colorWithAlphaComponent:alpha];
    }
    return [UIColor colorWithRed:r + (1.0 - r) * 0.55
                           green:g + (1.0 - g) * 0.55
                            blue:b + (1.0 - b) * 0.55
                           alpha:alpha];
}

- (UIColor *)pauseBarColorForSegmentColor:(UIColor *)color {
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) {
        return [UIColor colorWithWhite:0.15 alpha:0.95];
    }
    CGFloat lum = 0.299 * r + 0.587 * g + 0.114 * b;
    if (lum > 0.55) {
        return [UIColor colorWithRed:r * 0.34 green:g * 0.34 blue:b * 0.34 alpha:0.95];
    }
    return [UIColor colorWithRed:r * 0.72 green:g * 0.72 blue:b * 0.72 alpha:0.95];
}

@end
