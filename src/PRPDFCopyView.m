#import "PRPDFCopyView.h"

@interface PRPDFCopyView () <UITextFieldDelegate>
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *refreshButton;

@property (nonatomic, strong) UISegmentedControl *pagesModeControl;
@property (nonatomic, strong) UIView *rangeRow;
@property (nonatomic, strong) UITextField *fromField;
@property (nonatomic, strong) UITextField *toField;
@property (nonatomic, strong) UIButton *thisPageButton;
@property (nonatomic, strong) UIView *offsetRow;
@property (nonatomic, strong) UIButton *offsetMinusButton;
@property (nonatomic, strong) UIButton *offsetPlusButton;
@property (nonatomic, strong) UILabel *offsetValueLabel;
@property (nonatomic, strong) UILabel *offsetPreviewLabel;

@property (nonatomic, strong) UISwitch *ocrSwitch;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) UILabel *feedbackLabel;
@property (nonatomic, strong) UIButton *actionButton;

@property (nonatomic, assign) BOOL isWorking;
@property (nonatomic, assign) BOOL pdfReachable;
@property (nonatomic, assign) BOOL pdfReady;
@property (nonatomic, assign) uint16_t knownTotalPages;
@property (nonatomic, assign) uint16_t knownCurrentPage;
@property (nonatomic, assign) BOOL hasUserEditedRange;
@property (nonatomic, assign) BOOL hasDiag;
@property (nonatomic, assign) PRGN5Diag lastDiag;
@property (nonatomic, assign) BOOL hasPageInfo;
@property (nonatomic, assign) PRGN5PageInfo lastPageInfo;
@property (nonatomic, assign) NSInteger addedPagesBefore;
@property (nonatomic, assign) BOOL userOverrodeOffset;
@property (nonatomic, assign) BOOL offsetIsAutoDetected;
@end

@implementation PRPDFCopyView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 22.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.45;
        self.layer.shadowRadius = 22.0;
        self.layer.shadowOffset = CGSizeMake(0, 10);

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
        _blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
        _blurView.translatesAutoresizingMaskIntoConstraints = NO;
        _blurView.layer.cornerRadius = 22.0;
        _blurView.layer.cornerCurve = kCACornerCurveContinuous;
        _blurView.layer.masksToBounds = YES;
        _blurView.layer.borderWidth = 1.0;
        _blurView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
        [self addSubview:_blurView];

        UIView *host = _blurView.contentView;

        // Drag from header bar
        UIPanGestureRecognizer *drag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleHeaderDrag:)];
        [host addGestureRecognizer:drag];

        // Dismiss keyboard when tapping card background
        UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBackgroundTap)];
        dismissTap.cancelsTouchesInView = NO;
        [host addGestureRecognizer:dismissTap];

        UILabel *titleLabel = [[UILabel alloc] init];
        titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        titleLabel.text = @"PDF Text Copy";
        titleLabel.textColor = [UIColor whiteColor];
        titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
        [host addSubview:titleLabel];

        UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [closeBtn setTitle:@"Done" forState:UIControlStateNormal];
        closeBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        [closeBtn setTitleColor:[UIColor systemTealColor] forState:UIControlStateNormal];
        [closeBtn addTarget:self action:@selector(handleClose) forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:closeBtn];

        UIStackView *stack = [[UIStackView alloc] init];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 12.0;
        [host addSubview:stack];

        // Status Card
        UIView *statusCard = [self makeCardView];
        _statusDot = [[UIView alloc] init];
        _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
        _statusDot.layer.cornerRadius = 4.5;
        _statusDot.backgroundColor = [UIColor systemOrangeColor];
        [statusCard addSubview:_statusDot];

        _statusLabel = [[UILabel alloc] init];
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusLabel.text = @"Checking GoodNotes 5…";
        _statusLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        _statusLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        _statusLabel.numberOfLines = 3;
        [statusCard addSubview:_statusLabel];

        _refreshButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _refreshButton.translatesAutoresizingMaskIntoConstraints = NO;
        _refreshButton.tintColor = [UIColor colorWithWhite:1.0 alpha:0.84];
        _refreshButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        _refreshButton.layer.cornerRadius = 14.0;
        UIImage *refreshImg = [UIImage systemImageNamed:@"arrow.clockwise"
                                      withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightBold]];
        if (refreshImg) {
            [_refreshButton setImage:refreshImg forState:UIControlStateNormal];
        } else {
            [_refreshButton setTitle:@"↻" forState:UIControlStateNormal];
        }
        [_refreshButton addTarget:self action:@selector(handleRefresh) forControlEvents:UIControlEventTouchUpInside];
        [statusCard addSubview:_refreshButton];

        [NSLayoutConstraint activateConstraints:@[
            [_statusDot.leadingAnchor constraintEqualToAnchor:statusCard.leadingAnchor constant:12],
            [_statusDot.centerYAnchor constraintEqualToAnchor:statusCard.centerYAnchor],
            [_statusDot.widthAnchor constraintEqualToConstant:9],
            [_statusDot.heightAnchor constraintEqualToConstant:9],

            [_refreshButton.trailingAnchor constraintEqualToAnchor:statusCard.trailingAnchor constant:-10],
            [_refreshButton.centerYAnchor constraintEqualToAnchor:statusCard.centerYAnchor],
            [_refreshButton.widthAnchor constraintEqualToConstant:28],
            [_refreshButton.heightAnchor constraintEqualToConstant:28],

            [_statusLabel.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:9],
            [_statusLabel.trailingAnchor constraintEqualToAnchor:_refreshButton.leadingAnchor constant:-8],
            [_statusLabel.topAnchor constraintEqualToAnchor:statusCard.topAnchor constant:10],
            [_statusLabel.bottomAnchor constraintEqualToAnchor:statusCard.bottomAnchor constant:-10],
        ]];
        [stack addArrangedSubview:statusCard];

        // Pages Card
        UIView *pagesCard = [self makeCardView];
        UIStackView *pagesStack = [[UIStackView alloc] init];
        pagesStack.translatesAutoresizingMaskIntoConstraints = NO;
        pagesStack.axis = UILayoutConstraintAxisVertical;
        pagesStack.spacing = 10.0;
        [pagesCard addSubview:pagesStack];

        UILabel *pagesHeader = [[UILabel alloc] init];
        pagesHeader.text = @"PAGES";
        pagesHeader.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        pagesHeader.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        [pagesStack addArrangedSubview:pagesHeader];

        _pagesModeControl = [[UISegmentedControl alloc] initWithItems:@[@"All Pages", @"Page Range"]];
        _pagesModeControl.selectedSegmentIndex = 0;
        _pagesModeControl.selectedSegmentTintColor = [UIColor colorWithRed:0.10 green:0.56 blue:0.62 alpha:0.95];
        [_pagesModeControl setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor]}
                                         forState:UIControlStateSelected];
        [_pagesModeControl setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.78]}
                                         forState:UIControlStateNormal];
        [_pagesModeControl addTarget:self action:@selector(handlePagesModeChanged) forControlEvents:UIControlEventValueChanged];
        [pagesStack addArrangedSubview:_pagesModeControl];

        _rangeRow = [[UIView alloc] init];
        _rangeRow.hidden = YES;

        UILabel *fromLbl = [[UILabel alloc] init];
        fromLbl.translatesAutoresizingMaskIntoConstraints = NO;
        fromLbl.text = @"From";
        fromLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.80];
        fromLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        [_rangeRow addSubview:fromLbl];

        _fromField = [self makePageNumberFieldWithPlaceholder:@"1"];
        [_rangeRow addSubview:_fromField];

        UILabel *toLbl = [[UILabel alloc] init];
        toLbl.translatesAutoresizingMaskIntoConstraints = NO;
        toLbl.text = @"To";
        toLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.80];
        toLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        [_rangeRow addSubview:toLbl];

        _toField = [self makePageNumberFieldWithPlaceholder:@"1"];
        [_rangeRow addSubview:_toField];

        _thisPageButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _thisPageButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_thisPageButton setTitle:@"Current" forState:UIControlStateNormal];
        _thisPageButton.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        [_thisPageButton setTitleColor:[UIColor systemTealColor] forState:UIControlStateNormal];
        _thisPageButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        _thisPageButton.layer.cornerRadius = 8.0;
        [_thisPageButton addTarget:self action:@selector(handleFillCurrentPage) forControlEvents:UIControlEventTouchUpInside];
        [_rangeRow addSubview:_thisPageButton];

        [NSLayoutConstraint activateConstraints:@[
            [fromLbl.leadingAnchor constraintEqualToAnchor:_rangeRow.leadingAnchor],
            [fromLbl.centerYAnchor constraintEqualToAnchor:_rangeRow.centerYAnchor],

            [_fromField.leadingAnchor constraintEqualToAnchor:fromLbl.trailingAnchor constant:6],
            [_fromField.centerYAnchor constraintEqualToAnchor:_rangeRow.centerYAnchor],
            [_fromField.widthAnchor constraintEqualToConstant:62],
            [_fromField.heightAnchor constraintEqualToConstant:34],

            [toLbl.leadingAnchor constraintEqualToAnchor:_fromField.trailingAnchor constant:12],
            [toLbl.centerYAnchor constraintEqualToAnchor:_rangeRow.centerYAnchor],

            [_toField.leadingAnchor constraintEqualToAnchor:toLbl.trailingAnchor constant:6],
            [_toField.centerYAnchor constraintEqualToAnchor:_rangeRow.centerYAnchor],
            [_toField.widthAnchor constraintEqualToConstant:62],
            [_toField.heightAnchor constraintEqualToConstant:34],

            [_thisPageButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:_toField.trailingAnchor constant:10],
            [_thisPageButton.trailingAnchor constraintEqualToAnchor:_rangeRow.trailingAnchor],
            [_thisPageButton.centerYAnchor constraintEqualToAnchor:_rangeRow.centerYAnchor],
            [_thisPageButton.widthAnchor constraintEqualToConstant:66],
            [_thisPageButton.heightAnchor constraintEqualToConstant:32],

            [_rangeRow.heightAnchor constraintEqualToConstant:36],
        ]];
        [pagesStack addArrangedSubview:_rangeRow];

        _offsetRow = [[UIView alloc] init];
        _offsetRow.hidden = YES;

        UILabel *offsetTitle = [[UILabel alloc] init];
        offsetTitle.translatesAutoresizingMaskIntoConstraints = NO;
        offsetTitle.text = @"Added before";
        offsetTitle.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
        offsetTitle.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        [_offsetRow addSubview:offsetTitle];

        _offsetMinusButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _offsetMinusButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_offsetMinusButton setTitle:@"−" forState:UIControlStateNormal];
        _offsetMinusButton.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
        [_offsetMinusButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _offsetMinusButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
        _offsetMinusButton.layer.cornerRadius = 7.0;
        [_offsetMinusButton addTarget:self action:@selector(handleOffsetMinus) forControlEvents:UIControlEventTouchUpInside];
        [_offsetRow addSubview:_offsetMinusButton];

        _offsetValueLabel = [[UILabel alloc] init];
        _offsetValueLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _offsetValueLabel.text = @"0";
        _offsetValueLabel.textAlignment = NSTextAlignmentCenter;
        _offsetValueLabel.textColor = [UIColor whiteColor];
        _offsetValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightBold];
        [_offsetRow addSubview:_offsetValueLabel];

        _offsetPlusButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _offsetPlusButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_offsetPlusButton setTitle:@"+" forState:UIControlStateNormal];
        _offsetPlusButton.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
        [_offsetPlusButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _offsetPlusButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
        _offsetPlusButton.layer.cornerRadius = 7.0;
        [_offsetPlusButton addTarget:self action:@selector(handleOffsetPlus) forControlEvents:UIControlEventTouchUpInside];
        [_offsetRow addSubview:_offsetPlusButton];

        _offsetPreviewLabel = [[UILabel alloc] init];
        _offsetPreviewLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _offsetPreviewLabel.text = @"";
        _offsetPreviewLabel.textAlignment = NSTextAlignmentRight;
        _offsetPreviewLabel.textColor = [UIColor systemTealColor];
        _offsetPreviewLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightSemibold];
        _offsetPreviewLabel.adjustsFontSizeToFitWidth = YES;
        _offsetPreviewLabel.minimumScaleFactor = 0.75;
        [_offsetRow addSubview:_offsetPreviewLabel];

        [NSLayoutConstraint activateConstraints:@[
            [offsetTitle.leadingAnchor constraintEqualToAnchor:_offsetRow.leadingAnchor],
            [offsetTitle.centerYAnchor constraintEqualToAnchor:_offsetRow.centerYAnchor],

            [_offsetMinusButton.leadingAnchor constraintEqualToAnchor:offsetTitle.trailingAnchor constant:8],
            [_offsetMinusButton.centerYAnchor constraintEqualToAnchor:_offsetRow.centerYAnchor],
            [_offsetMinusButton.widthAnchor constraintEqualToConstant:28],
            [_offsetMinusButton.heightAnchor constraintEqualToConstant:26],

            [_offsetValueLabel.leadingAnchor constraintEqualToAnchor:_offsetMinusButton.trailingAnchor constant:2],
            [_offsetValueLabel.centerYAnchor constraintEqualToAnchor:_offsetRow.centerYAnchor],
            [_offsetValueLabel.widthAnchor constraintEqualToConstant:24],

            [_offsetPlusButton.leadingAnchor constraintEqualToAnchor:_offsetValueLabel.trailingAnchor constant:2],
            [_offsetPlusButton.centerYAnchor constraintEqualToAnchor:_offsetRow.centerYAnchor],
            [_offsetPlusButton.widthAnchor constraintEqualToConstant:28],
            [_offsetPlusButton.heightAnchor constraintEqualToConstant:26],

            [_offsetPreviewLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:_offsetPlusButton.trailingAnchor constant:8],
            [_offsetPreviewLabel.trailingAnchor constraintEqualToAnchor:_offsetRow.trailingAnchor],
            [_offsetPreviewLabel.centerYAnchor constraintEqualToAnchor:_offsetRow.centerYAnchor],

            [_offsetRow.heightAnchor constraintEqualToConstant:30],
        ]];
        [pagesStack addArrangedSubview:_offsetRow];

        [NSLayoutConstraint activateConstraints:@[
            [pagesStack.topAnchor constraintEqualToAnchor:pagesCard.topAnchor constant:12],
            [pagesStack.bottomAnchor constraintEqualToAnchor:pagesCard.bottomAnchor constant:-12],
            [pagesStack.leadingAnchor constraintEqualToAnchor:pagesCard.leadingAnchor constant:12],
            [pagesStack.trailingAnchor constraintEqualToAnchor:pagesCard.trailingAnchor constant:-12],
            [_pagesModeControl.heightAnchor constraintEqualToConstant:30],
        ]];
        [stack addArrangedSubview:pagesCard];

        // OCR Card
        UIView *ocrCard = [self makeCardView];
        UILabel *ocrTitle = [[UILabel alloc] init];
        ocrTitle.translatesAutoresizingMaskIntoConstraints = NO;
        ocrTitle.text = @"Use OCR (Vision)";
        ocrTitle.textColor = [UIColor whiteColor];
        ocrTitle.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        [ocrCard addSubview:ocrTitle];

        UILabel *ocrSub = [[UILabel alloc] init];
        ocrSub.translatesAutoresizingMaskIntoConstraints = NO;
        ocrSub.text = @"For scanned PDFs, images & slides (on-device)";
        ocrSub.textColor = [UIColor colorWithWhite:1.0 alpha:0.60];
        ocrSub.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
        ocrSub.numberOfLines = 2;
        [ocrCard addSubview:ocrSub];

        _ocrSwitch = [[UISwitch alloc] init];
        _ocrSwitch.translatesAutoresizingMaskIntoConstraints = NO;
        _ocrSwitch.onTintColor = [UIColor colorWithRed:0.10 green:0.56 blue:0.62 alpha:0.95];
        _ocrSwitch.on = [[NSUserDefaults standardUserDefaults] boolForKey:kPRPDFUseOCRDefaultsKey];
        [_ocrSwitch addTarget:self action:@selector(handleOCRToggle) forControlEvents:UIControlEventValueChanged];
        [ocrCard addSubview:_ocrSwitch];

        [NSLayoutConstraint activateConstraints:@[
            [_ocrSwitch.trailingAnchor constraintEqualToAnchor:ocrCard.trailingAnchor constant:-12],
            [_ocrSwitch.centerYAnchor constraintEqualToAnchor:ocrCard.centerYAnchor],

            [ocrTitle.topAnchor constraintEqualToAnchor:ocrCard.topAnchor constant:11],
            [ocrTitle.leadingAnchor constraintEqualToAnchor:ocrCard.leadingAnchor constant:12],
            [ocrTitle.trailingAnchor constraintLessThanOrEqualToAnchor:_ocrSwitch.leadingAnchor constant:-10],

            [ocrSub.topAnchor constraintEqualToAnchor:ocrTitle.bottomAnchor constant:2],
            [ocrSub.leadingAnchor constraintEqualToAnchor:ocrCard.leadingAnchor constant:12],
            [ocrSub.trailingAnchor constraintEqualToAnchor:_ocrSwitch.leadingAnchor constant:-10],
            [ocrSub.bottomAnchor constraintEqualToAnchor:ocrCard.bottomAnchor constant:-11],
        ]];
        [stack addArrangedSubview:ocrCard];

        // Progress + feedback area
        _progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        _progressView.progressTintColor = [UIColor systemTealColor];
        _progressView.trackTintColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        _progressView.hidden = YES;
        [stack addArrangedSubview:_progressView];

        _feedbackLabel = [[UILabel alloc] init];
        _feedbackLabel.text = @"";
        _feedbackLabel.textAlignment = NSTextAlignmentCenter;
        _feedbackLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.78];
        _feedbackLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        _feedbackLabel.numberOfLines = 2;
        [stack addArrangedSubview:_feedbackLabel];

        // Primary action button
        _actionButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _actionButton.layer.cornerRadius = 12.0;
        _actionButton.layer.cornerCurve = kCACornerCurveContinuous;
        _actionButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
        [_actionButton setTitle:@"Copy Text" forState:UIControlStateNormal];
        [_actionButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _actionButton.backgroundColor = [UIColor colorWithRed:0.10 green:0.56 blue:0.62 alpha:0.95];
        [_actionButton addTarget:self action:@selector(handleActionTap) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:_actionButton];

        [NSLayoutConstraint activateConstraints:@[
            [_blurView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_blurView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_blurView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_blurView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],

            [titleLabel.topAnchor constraintEqualToAnchor:host.topAnchor constant:16],
            [titleLabel.leadingAnchor constraintEqualToAnchor:host.leadingAnchor constant:18],

            [closeBtn.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
            [closeBtn.trailingAnchor constraintEqualToAnchor:host.trailingAnchor constant:-18],

            [stack.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:14],
            [stack.leadingAnchor constraintEqualToAnchor:host.leadingAnchor constant:16],
            [stack.trailingAnchor constraintEqualToAnchor:host.trailingAnchor constant:-16],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:host.bottomAnchor constant:-16],

            [_actionButton.heightAnchor constraintEqualToConstant:44],
        ]];
    }
    return self;
}

- (UIView *)makeCardView {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    card.layer.cornerRadius = 14.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = 0.75;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    return card;
}

- (UITextField *)makePageNumberFieldWithPlaceholder:(NSString *)placeholder {
    UITextField *tf = [[UITextField alloc] init];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.delegate = self;
    tf.keyboardType = UIKeyboardTypeNumberPad;
    tf.textAlignment = NSTextAlignmentCenter;
    tf.textColor = [UIColor whiteColor];
    tf.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
    tf.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.32];
    tf.layer.cornerRadius = 8.0;
    tf.layer.borderWidth = 0.75;
    tf.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:placeholder
                                                               attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.35]}];
    [tf addTarget:self action:@selector(handleRangeFieldEdited) forControlEvents:UIControlEventEditingChanged];
    return tf;
}

- (NSInteger)maxExtraGoodNotesPages {
    if (!self.hasPageInfo || !self.lastPageInfo.hasGNIndicator || self.lastPageInfo.hasExactMap) {
        return 0;
    }
    uint16_t pdfTotal = (self.knownTotalPages > 0) ? self.knownTotalPages : self.lastPageInfo.pdfTotalPages;
    if (pdfTotal == 0) {
        return 0;
    }
    if (self.lastPageInfo.gnTotalPages > pdfTotal) {
        return (NSInteger)(self.lastPageInfo.gnTotalPages - pdfTotal);
    }
    return 0;
}

- (void)syncOffsetRowAndNotifyHeightIfNeeded {
    NSInteger maxExtra = [self maxExtraGoodNotesPages];
    if (self.addedPagesBefore > maxExtra) self.addedPagesBefore = maxExtra;
    if (self.addedPagesBefore < 0) self.addedPagesBefore = 0;

    BOOL showRange = (self.pagesModeControl.selectedSegmentIndex == 1);
    BOOL shouldShowOffset = (showRange && maxExtra > 0);
    BOOL changed = (self.offsetRow.hidden == shouldShowOffset);
    self.offsetRow.hidden = !shouldShowOffset;

    self.offsetValueLabel.text = [NSString stringWithFormat:@"%ld", (long)self.addedPagesBefore];
    self.offsetMinusButton.enabled = (!self.isWorking && self.addedPagesBefore > 0);
    self.offsetPlusButton.enabled = (!self.isWorking && self.addedPagesBefore < maxExtra);
    self.offsetMinusButton.alpha = self.offsetMinusButton.enabled ? 1.0 : 0.4;
    self.offsetPlusButton.alpha = self.offsetPlusButton.enabled ? 1.0 : 0.4;

    if (shouldShowOffset) {
        NSString *autoSuffix = self.offsetIsAutoDetected ? @" (auto)" : @"";
        NSInteger s = [self.fromField.text integerValue];
        NSInteger e = [self.toField.text integerValue];
        if (s >= 1 && e >= s) {
            NSInteger pdfS = s - self.addedPagesBefore;
            NSInteger pdfE = e - self.addedPagesBefore;
            if (pdfE < 1) {
                self.offsetPreviewLabel.text = @"Added only";
                self.offsetPreviewLabel.textColor = [UIColor systemOrangeColor];
            } else {
                if (pdfS < 1) pdfS = 1;
                if (self.knownTotalPages > 0 && pdfE > (NSInteger)self.knownTotalPages) pdfE = self.knownTotalPages;
                if (pdfS > pdfE) {
                    self.offsetPreviewLabel.text = @"Out of range";
                    self.offsetPreviewLabel.textColor = [UIColor systemOrangeColor];
                } else {
                    self.offsetPreviewLabel.text = (pdfS == pdfE)
                        ? [NSString stringWithFormat:@"→ PDF p.%ld%@", (long)pdfS, autoSuffix]
                        : [NSString stringWithFormat:@"→ PDF %ld–%ld%@", (long)pdfS, (long)pdfE, autoSuffix];
                    self.offsetPreviewLabel.textColor = [UIColor systemTealColor];
                }
            }
        } else {
            self.offsetPreviewLabel.text = self.offsetIsAutoDetected ? @"auto-detected" : @"";
            self.offsetPreviewLabel.textColor = [UIColor systemTealColor];
        }
    }

    if (changed && self.onPreferredHeightChanged) {
        self.onPreferredHeightChanged([self preferredHeight]);
    }
}

- (CGFloat)preferredHeight {
    BOOL showRange = (self.pagesModeControl.selectedSegmentIndex == 1);
    if (!showRange) return 410.0;
    BOOL hasExtra = ([self maxExtraGoodNotesPages] > 0);
    return hasExtra ? 500.0 : 460.0;
}

- (void)prepareForPresentation {
    self.ocrSwitch.on = [[NSUserDefaults standardUserDefaults] boolForKey:kPRPDFUseOCRDefaultsKey];
    self.hasUserEditedRange = NO;
    self.userOverrodeOffset = NO;
    self.offsetIsAutoDetected = NO;
    self.feedbackLabel.text = @"";
    self.feedbackLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.78];
    self.progressView.hidden = YES;
    self.progressView.progress = 0.0;
    self.isWorking = NO;
    [self syncActionButtonAppearance];
}

- (void)showPingInProgress {
    if (self.isWorking) return;
    self.statusDot.backgroundColor = [UIColor systemTealColor];
    self.statusLabel.text = @"Checking GoodNotes 5…";
}

- (void)showLocalError:(NSString *)message {
    self.isWorking = NO;
    self.progressView.hidden = YES;
    self.feedbackLabel.text = message ?: @"";
    self.feedbackLabel.textColor = [UIColor systemOrangeColor];
    [self syncActionButtonAppearance];
}

- (void)syncActionButtonAppearance {
    if (self.isWorking) {
        [self.actionButton setTitle:@"Cancel" forState:UIControlStateNormal];
        self.actionButton.backgroundColor = [UIColor colorWithRed:0.86 green:0.24 blue:0.28 alpha:0.92];
    } else {
        [self.actionButton setTitle:@"Copy Text" forState:UIControlStateNormal];
        self.actionButton.backgroundColor = [UIColor colorWithRed:0.10 green:0.56 blue:0.62 alpha:0.95];
    }
    BOOL controlsEnabled = !self.isWorking;
    self.pagesModeControl.enabled = controlsEnabled;
    self.fromField.enabled = controlsEnabled;
    self.toField.enabled = controlsEnabled;
    self.thisPageButton.enabled = controlsEnabled;
    self.ocrSwitch.enabled = controlsEnabled;
    self.refreshButton.enabled = controlsEnabled;
    [self syncOffsetRowAndNotifyHeightIfNeeded];
}

- (void)prefillRangeFieldsIfNeeded {
    if (self.hasUserEditedRange) return;
    if (self.hasPageInfo && self.lastPageInfo.hasExactMap && self.lastPageInfo.gnTotalPages > 0) {
        uint16_t gnTot = self.lastPageInfo.gnTotalPages;
        uint16_t cur = (self.lastPageInfo.gnCurrentPage >= 1 && self.lastPageInfo.gnCurrentPage <= gnTot)
            ? self.lastPageInfo.gnCurrentPage : 1;
        self.fromField.text = [NSString stringWithFormat:@"%u", cur];
        self.toField.text = [NSString stringWithFormat:@"%u", gnTot];
        return;
    }
    if (self.knownTotalPages > 0) {
        uint16_t cur = (self.knownCurrentPage >= 1 && self.knownCurrentPage <= self.knownTotalPages)
            ? self.knownCurrentPage : 1;
        self.fromField.text = [NSString stringWithFormat:@"%u", cur];
        self.toField.text = [NSString stringWithFormat:@"%u", self.knownTotalPages];
    }
}

- (NSString *)diagSummarySuffix {
    if (!self.hasDiag) return @"";
    return [NSString stringWithFormat:@"\n(u:%u p:%u g:%u d:%u k:%u fd:%u att:%u)",
            self.lastDiag.createURLHits,
            self.lastDiag.createProvHits,
            self.lastDiag.getPageHits,
            self.lastDiag.drawHits,
            self.lastDiag.pdfKitHits,
            self.lastDiag.fdScanHits,
            self.lastDiag.attachPDFCount];
}

- (void)updateWithDiag:(PRGN5Diag)diag {
    self.hasDiag = YES;
    self.lastDiag = diag;
    if (self.pdfReachable && !self.pdfReady && !self.isWorking) {
        self.statusLabel.text = [NSString stringWithFormat:@"No PDF detected yet — reopen or refresh%@",
                                 [self diagSummarySuffix]];
    }
}

- (void)updateWithPageInfo:(PRGN5PageInfo)info {
    uint16_t prevGNTot = self.hasPageInfo ? self.lastPageInfo.gnTotalPages : 0;
    uint16_t prevPDFTot = self.hasPageInfo ? self.lastPageInfo.pdfTotalPages : 0;
    BOOL docChanged = self.hasPageInfo &&
                      ((info.gnTotalPages != 0 && info.gnTotalPages != prevGNTot) ||
                       (info.pdfTotalPages != 0 && info.pdfTotalPages != prevPDFTot));
    self.hasPageInfo = YES;
    self.lastPageInfo = info;

    if (docChanged) {
        self.userOverrodeOffset = NO;
        self.offsetIsAutoDetected = NO;
        self.addedPagesBefore = 0;
    }

    if (info.hasExactMap) {
        self.offsetIsAutoDetected = NO;
        self.addedPagesBefore = 0;
    } else if (info.hasAutoOffset && !self.userOverrodeOffset) {
        self.addedPagesBefore = (NSInteger)info.autoOffset;
        self.offsetIsAutoDetected = YES;
    }

    if (self.pdfReachable && self.pdfReady && !self.isWorking && self.knownTotalPages > 0) {
        self.statusLabel.text = [self readyStatusTextForTotal:self.knownTotalPages current:self.knownCurrentPage];
    }
    [self syncOffsetRowAndNotifyHeightIfNeeded];
}

- (NSString *)readyStatusTextForTotal:(uint16_t)pdfTotal current:(uint16_t)pdfCurrent {
    if (self.hasPageInfo && self.lastPageInfo.hasGNIndicator &&
        self.lastPageInfo.gnTotalPages > 0 && self.lastPageInfo.gnCurrentPage > 0) {
        uint16_t gnCur = self.lastPageInfo.gnCurrentPage;
        uint16_t gnTot = self.lastPageInfo.gnTotalPages;
        BOOL exact = self.lastPageInfo.hasExactMap;
        if (gnTot > pdfTotal) {
            uint16_t extra = gnTot - pdfTotal;
            NSString *extraNoun = (extra == 1) ? @"page" : @"pages";
            if (exact) {
                return [NSString stringWithFormat:@"PDF: %u pages (+%u GN5 %@ · exact map)\nViewing GN5 p. %u of %u",
                        pdfTotal, extra, extraNoun, gnCur, gnTot];
            }
            return [NSString stringWithFormat:@"PDF: %u pages (+%u GN5 %@)\nViewing GN5 p. %u of %u",
                    pdfTotal, extra, extraNoun, gnCur, gnTot];
        }
        if (gnTot == pdfTotal) {
            if (exact) {
                return [NSString stringWithFormat:@"GoodNotes 5 PDF · %u pages (exact map · p. %u)",
                        pdfTotal, gnCur];
            }
            return [NSString stringWithFormat:@"GoodNotes 5 PDF · %u pages (viewing p. %u)",
                    pdfTotal, gnCur];
        }
        if (exact) {
            return [NSString stringWithFormat:@"GoodNotes 5 PDF · %u pages (exact map · p. %u)",
                    gnTot, gnCur];
        }
    }
    if (pdfCurrent >= 1 && pdfCurrent <= pdfTotal) {
        return [NSString stringWithFormat:@"GoodNotes 5 PDF · %u pages (viewing p. %u)",
                pdfTotal, pdfCurrent];
    }
    return [NSString stringWithFormat:@"GoodNotes 5 PDF · %u pages ready", pdfTotal];
}

- (void)updateWithGoodNotesState:(PRGN5State)state reachable:(BOOL)reachable {
    self.pdfReachable = reachable;
    if (!reachable) {
        self.pdfReady = NO;
        self.isWorking = NO;
        self.progressView.hidden = YES;
        self.statusDot.backgroundColor = [UIColor systemOrangeColor];
        self.statusLabel.text = @"Open a PDF in GoodNotes 5 first";
        [self syncActionButtonAppearance];
        return;
    }

    if (state.totalPages > 0) {
        self.knownTotalPages = state.totalPages;
    }
    if (state.currentPage > 0) {
        self.knownCurrentPage = state.currentPage;
    }

    switch (state.status) {
        case PRGN5StatusNoPDF:
            self.pdfReady = NO;
            self.isWorking = NO;
            self.progressView.hidden = YES;
            self.statusDot.backgroundColor = [UIColor systemOrangeColor];
            self.statusLabel.text = [NSString stringWithFormat:@"No PDF detected yet — reopen or refresh%@",
                                     [self diagSummarySuffix]];
            break;

        case PRGN5StatusReady: {
            self.isWorking = NO;
            self.progressView.hidden = YES;
            BOOL usable = (state.hasURL || state.hasProvider);
            self.pdfReady = usable;
            if (usable) {
                self.statusDot.backgroundColor = [UIColor systemGreenColor];
                self.statusLabel.text = [self readyStatusTextForTotal:state.totalPages current:state.currentPage];
                if (self.hasPageInfo && self.lastPageInfo.hasGNIndicator &&
                    self.lastPageInfo.gnTotalPages > state.totalPages &&
                    self.feedbackLabel.text.length == 0) {
                    if (self.lastPageInfo.hasExactMap) {
                        self.feedbackLabel.text = @"Exact page map active — enter GoodNotes page numbers directly (added pages skipped).";
                        self.feedbackLabel.textColor = [UIColor systemTealColor];
                    } else {
                        self.feedbackLabel.text = @"Added GN5 pages aren't in the raw PDF (use Copy Text tweak via Export → PDF to include them).";
                        self.feedbackLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
                    }
                }
            } else {
                self.statusDot.backgroundColor = [UIColor systemOrangeColor];
                self.statusLabel.text = [NSString stringWithFormat:@"PDF seen (%u pages) — reopen it once in GoodNotes 5 to copy",
                                         state.totalPages];
            }
            [self prefillRangeFieldsIfNeeded];
            break;
        }

        case PRGN5StatusWorking:
            self.pdfReady = YES;
            self.isWorking = YES;
            self.progressView.hidden = NO;
            self.statusDot.backgroundColor = [UIColor systemTealColor];
            if (state.totalPages > 0) {
                self.statusLabel.text = [NSString stringWithFormat:@"GoodNotes 5 PDF · %u pages", state.totalPages];
            }
            if (self.pagesModeControl.selectedSegmentIndex == 0 && state.totalPages > 0) {
                float frac = (float)state.processedCount / (float)state.totalPages;
                self.progressView.progress = fminf(1.0f, fmaxf(0.0f, frac));
                self.feedbackLabel.text = [NSString stringWithFormat:@"Reading page %u of %u…",
                                           state.currentPage, state.totalPages];
            } else {
                NSInteger s = MAX(1, [self.fromField.text integerValue]);
                NSInteger e = MAX(s, [self.toField.text integerValue]);
                if (state.totalPages > 0) e = MIN(e, (NSInteger)state.totalPages);
                NSInteger span = MAX(1, (e - s) + 1);
                float frac = (float)state.processedCount / (float)span;
                self.progressView.progress = fminf(1.0f, fmaxf(0.0f, frac));
                self.feedbackLabel.text = [NSString stringWithFormat:@"Reading page %u (%u / %ld)…",
                                           state.currentPage, state.processedCount, (long)span];
            }
            self.feedbackLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
            break;

        case PRGN5StatusDone:
            self.isWorking = NO;
            self.pdfReady = YES;
            self.progressView.hidden = YES;
            self.progressView.progress = 1.0;
            self.statusDot.backgroundColor = [UIColor systemGreenColor];
            if (self.feedbackLabel.text.length == 0 || [self.feedbackLabel.text hasPrefix:@"Reading"]) {
                self.feedbackLabel.text = @"Copied to clipboard";
                self.feedbackLabel.textColor = [UIColor systemGreenColor];
            }
            break;

        case PRGN5StatusCancelled:
            self.isWorking = NO;
            self.progressView.hidden = YES;
            self.statusDot.backgroundColor = self.pdfReady ? [UIColor systemGreenColor] : [UIColor systemOrangeColor];
            self.feedbackLabel.text = @"Cancelled";
            self.feedbackLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
            break;

        case PRGN5StatusError:
            self.isWorking = NO;
            self.progressView.hidden = YES;
            self.statusDot.backgroundColor = [UIColor systemOrangeColor];
            self.feedbackLabel.text = [self messageForErrorCode:state.errorCode totalPages:state.totalPages];
            self.feedbackLabel.textColor = [UIColor systemOrangeColor];
            break;
    }

    [self syncActionButtonAppearance];
}

- (void)updateWithResult:(PRGN5Result)result state:(PRGN5State)state {
    self.isWorking = NO;
    self.progressView.hidden = YES;
    self.statusDot.backgroundColor = [UIColor systemGreenColor];

    NSNumberFormatter *fmt = [[NSNumberFormatter alloc] init];
    fmt.numberStyle = NSNumberFormatterDecimalStyle;
    NSString *charsStr = [fmt stringFromNumber:@(result.charCount)] ?: [NSString stringWithFormat:@"%u", result.charCount];
    NSString *pageNoun = (result.pagesExtracted == 1) ? @"page" : @"pages";
    NSString *modeNote = result.ocrUsed ? @" (OCR)" : @"";
    self.feedbackLabel.text = [NSString stringWithFormat:@"Copied %@ chars from %u %@%@",
                               charsStr, result.pagesExtracted, pageNoun, modeNote];
    self.feedbackLabel.textColor = [UIColor systemGreenColor];
    [self syncActionButtonAppearance];
}

- (NSString *)messageForErrorCode:(PRGN5ErrorCode)code totalPages:(uint16_t)total {
    switch (code) {
        case PRGN5ErrorNoPDF:
            return self.pdfReachable
                ? @"No PDF detected yet — reopen the PDF and tap Refresh."
                : @"Open a PDF in GoodNotes 5 first.";
        case PRGN5ErrorInvalidRange:
            return total > 0
                ? [NSString stringWithFormat:@"Invalid page range (enter 1–%u).", total]
                : @"Invalid page range.";
        case PRGN5ErrorEmptyText:
            return self.ocrSwitch.on
                ? @"No text detected on the selected pages."
                : @"No embedded text found — turn on OCR and try again.";
        case PRGN5ErrorVisionUnavailable:
            return @"Apple Vision OCR is unavailable on this device.";
        case PRGN5ErrorBusy:
            return @"Already copying — please wait or tap Cancel.";
        case PRGN5ErrorReadFailed:
        default:
            return @"Couldn't read the PDF — try reopening it in GoodNotes 5.";
    }
}

#pragma mark - Actions

- (void)handleHeaderDrag:(UIPanGestureRecognizer *)pan {
    if (!self.superview) return;
    CGPoint loc = [pan locationInView:self];
    if (pan.state == UIGestureRecognizerStateBegan && loc.y > 54.0) {
        pan.enabled = NO;
        pan.enabled = YES;
        return;
    }
    CGPoint delta = [pan translationInView:self.superview];
    [pan setTranslation:CGPointZero inView:self.superview];
    CGPoint c = CGPointMake(self.center.x + delta.x, self.center.y + delta.y);
    CGRect b = self.superview.bounds;
    CGFloat halfW = self.bounds.size.width * 0.5;
    CGFloat halfH = self.bounds.size.height * 0.5;
    c.x = fmin(b.size.width - halfW + 40.0, fmax(halfW - 40.0, c.x));
    c.y = fmin(b.size.height - halfH + 60.0, fmax(halfH, c.y));
    self.center = c;
}

- (void)handleBackgroundTap {
    [self endEditing:YES];
}

- (void)handleClose {
    [self endEditing:YES];
    if ([self.delegate respondsToSelector:@selector(pdfCopyViewDidRequestClose)]) {
        [self.delegate pdfCopyViewDidRequestClose];
    }
}

- (void)handleRefresh {
    [self endEditing:YES];
    self.userOverrodeOffset = NO;
    self.offsetIsAutoDetected = NO;
    [self showPingInProgress];
    if ([self.delegate respondsToSelector:@selector(pdfCopyViewDidRequestRefresh)]) {
        [self.delegate pdfCopyViewDidRequestRefresh];
    }
}

- (void)handlePagesModeChanged {
    [self endEditing:YES];
    BOOL showRange = (self.pagesModeControl.selectedSegmentIndex == 1);
    self.rangeRow.hidden = !showRange;
    if (showRange) {
        [self prefillRangeFieldsIfNeeded];
    }
    [self syncOffsetRowAndNotifyHeightIfNeeded];
    if (self.onPreferredHeightChanged) {
        self.onPreferredHeightChanged([self preferredHeight]);
    }
}

- (void)handleRangeFieldEdited {
    self.hasUserEditedRange = YES;
    [self syncOffsetRowAndNotifyHeightIfNeeded];
}

- (void)handleOffsetMinus {
    if (self.addedPagesBefore > 0) {
        self.addedPagesBefore -= 1;
        self.userOverrodeOffset = YES;
        self.offsetIsAutoDetected = NO;
        [self syncOffsetRowAndNotifyHeightIfNeeded];
    }
}

- (void)handleOffsetPlus {
    NSInteger maxExtra = [self maxExtraGoodNotesPages];
    if (self.addedPagesBefore < maxExtra) {
        self.addedPagesBefore += 1;
        self.userOverrodeOffset = YES;
        self.offsetIsAutoDetected = NO;
        [self syncOffsetRowAndNotifyHeightIfNeeded];
    }
}

- (void)handleFillCurrentPage {
    self.hasUserEditedRange = YES;
    uint16_t cur = 1;
    BOOL useExact = (self.hasPageInfo && self.lastPageInfo.hasExactMap);
    if ((useExact || [self maxExtraGoodNotesPages] > 0) && self.lastPageInfo.gnCurrentPage >= 1) {
        cur = self.lastPageInfo.gnCurrentPage;
    } else if (self.knownCurrentPage >= 1) {
        cur = self.knownCurrentPage;
    }
    NSString *s = [NSString stringWithFormat:@"%u", cur];
    self.fromField.text = s;
    self.toField.text = s;
    [self syncOffsetRowAndNotifyHeightIfNeeded];
}

- (void)handleOCRToggle {
    [[NSUserDefaults standardUserDefaults] setBool:self.ocrSwitch.on forKey:kPRPDFUseOCRDefaultsKey];
}

- (void)handleActionTap {
    [self endEditing:YES];
    if (self.isWorking) {
        if ([self.delegate respondsToSelector:@selector(pdfCopyViewDidRequestCancel)]) {
            [self.delegate pdfCopyViewDidRequestCancel];
        }
        return;
    }

    if (!self.pdfReachable) {
        [self showLocalError:@"Open a PDF in GoodNotes 5 first."];
        return;
    }

    BOOL allPages = (self.pagesModeControl.selectedSegmentIndex == 0);
    BOOL useExact = (self.hasPageInfo && self.lastPageInfo.hasExactMap && self.lastPageInfo.gnTotalPages > 0);
    NSInteger startPage = 1;
    NSInteger endPage = 0;

    if (!allPages) {
        NSString *fromStr = [self.fromField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *toStr = [self.toField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (fromStr.length == 0 || toStr.length == 0) {
            [self showLocalError:@"Enter both From and To page numbers."];
            return;
        }
        startPage = [fromStr integerValue];
        endPage = [toStr integerValue];
        if (startPage < 1 || endPage < 1 || startPage > endPage) {
            [self showLocalError:@"Invalid page range (From must be ≤ To)."];
            return;
        }

        if (useExact) {
            NSInteger gnTot = (NSInteger)self.lastPageInfo.gnTotalPages;
            if (startPage > gnTot) {
                [self showLocalError:[NSString stringWithFormat:@"Start page exceeds GoodNotes total (%ld pages).", (long)gnTot]];
                return;
            }
            if (endPage > gnTot) {
                endPage = gnTot;
            }
        } else {
            NSInteger maxExtra = [self maxExtraGoodNotesPages];
            NSInteger offset = (maxExtra > 0) ? MIN(maxExtra, MAX(0, self.addedPagesBefore)) : 0;
            if (offset > 0) {
                startPage -= offset;
                endPage -= offset;
                if (endPage < 1) {
                    [self showLocalError:@"That range is only added GoodNotes pages (use Copy Text via Export → PDF)."];
                    return;
                }
                if (startPage < 1) startPage = 1;
            }

            if (self.knownTotalPages > 0 && startPage > (NSInteger)self.knownTotalPages) {
                [self showLocalError:[NSString stringWithFormat:@"Start page exceeds PDF total (%u pages).", self.knownTotalPages]];
                return;
            }
            if (self.knownTotalPages > 0 && endPage > (NSInteger)self.knownTotalPages) {
                endPage = self.knownTotalPages;
            }
        }
    }

    self.isWorking = YES;
    self.progressView.hidden = NO;
    self.progressView.progress = 0.0;
    self.feedbackLabel.text = self.ocrSwitch.on ? @"Starting Vision OCR…" : @"Extracting text…";
    self.feedbackLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
    [self syncActionButtonAppearance];

    if ([self.delegate respondsToSelector:@selector(pdfCopyViewDidRequestExtractAllPages:startPage:endPage:useOCR:useGNPageNumbers:)]) {
        [self.delegate pdfCopyViewDidRequestExtractAllPages:allPages
                                                  startPage:startPage
                                                    endPage:endPage
                                                     useOCR:self.ocrSwitch.on
                                           useGNPageNumbers:useExact];
    }
}

#pragma mark - UITextFieldDelegate

- (BOOL)textField:(UITextField *)textField shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)string {
    if (string.length == 0) return YES;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    return ([string rangeOfCharacterFromSet:nonDigits].location == NSNotFound);
}

@end
