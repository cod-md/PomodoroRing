#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <PDFKit/PDFKit.h>
#import <Vision/Vision.h>
#import <notify.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <math.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <unistd.h>
#import <sys/stat.h>
#import <limits.h>
#import <objc/runtime.h>
#import <string.h>
#import "PRPDFBridge.h"

#pragma mark - Shared Tracking State (GoodNotes 5 Process Only)

static os_unfair_lock gPRLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gDocToURL = NULL;       // CGPDFDocumentRef -> NSURL*
static CFMutableDictionaryRef gDocToProvider = NULL;  // CGPDFDocumentRef -> CGDataProviderRef
static CFMutableDictionaryRef gProviderToURL = NULL;  // CGDataProviderRef -> NSURL*

static CGPDFDocumentRef gActiveDocPtr = NULL; // identity pointer only; NEVER dereference outside hook
static NSURL *gActiveURL = nil;
static CGDataProviderRef gActiveProvider = NULL; // retained
static size_t gActiveTotalPages = 0;
static size_t gActiveCurrentPage = 0;
static BOOL gActiveHasDoc = NO;
static size_t gLastDisplayCurrent = 0;
static size_t gLastDisplayTotal = 0;
static BOOL gHasDisplayIndicator = NO;
static BOOL gHasAutoOffset = NO;
static uint8_t gLastAutoOffset = 0;
static size_t gLastCalibratedGNCur = 0;
static size_t gLastCalibratedGNTotal = 0;
static uint32_t gLastCalibratedDocGen = 0;
static uint32_t gDocGeneration = 0;
static CFAbsoluteTime gLastStatePostTime = 0.0;
static size_t gLastPostedDocPages = 0;
static size_t gLastPostedCurrentPage = 0;
static BOOL gLastPostedHasDoc = NO;

static __thread BOOL gPRInOwnRender = NO;

// Diagnostic hit counters
static _Atomic(uint32_t) gHitCreateURL = 0;
static _Atomic(uint32_t) gHitCreateProv = 0;
static _Atomic(uint32_t) gHitGetPage = 0;
static _Atomic(uint32_t) gHitDraw = 0;
static _Atomic(uint32_t) gHitPDFKit = 0;
static _Atomic(uint32_t) gHitFDScan = 0;
static _Atomic(uint32_t) gAttachPDFCount = 0;

static int gCmdNotifyToken = 0;
static int gStateNotifyToken = 0;
static int gResultNotifyToken = 0;
static int gDiagNotifyToken = 0;
static int gPageInfoNotifyToken = 0;
static dispatch_queue_t gExtractQueue = nil;
static dispatch_queue_t gNotifyQueue = nil;
static _Atomic(uint32_t) gActiveRequestId = 0;
static _Atomic(BOOL) gIsExtracting = false;
static _Atomic(BOOL) gIsCalibratingOffset = false;
static _Atomic(uint32_t) gStateSeq = 0;
static BOOL gBridgeStarted = NO;

static void PRInitMapsLocked(void) {
    static const CFDictionaryKeyCallBacks rawKeyCB = {0, NULL, NULL, NULL, NULL, NULL};
    if (!gDocToURL) {
        gDocToURL = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &rawKeyCB, &kCFTypeDictionaryValueCallBacks);
    }
    if (!gDocToProvider) {
        gDocToProvider = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &rawKeyCB, &kCFTypeDictionaryValueCallBacks);
    }
    if (!gProviderToURL) {
        gProviderToURL = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &rawKeyCB, &kCFTypeDictionaryValueCallBacks);
    }
}

static uint8_t PRCapU8(uint32_t v) {
    return (v > 255U) ? 255U : (uint8_t)v;
}

static void PRPostDiag(void) {
    if (gDiagNotifyToken == 0) return;
    PRGN5Diag d;
    d.createURLHits = PRCapU8(atomic_load(&gHitCreateURL));
    d.createProvHits = PRCapU8(atomic_load(&gHitCreateProv));
    d.getPageHits = PRCapU8(atomic_load(&gHitGetPage));
    d.drawHits = PRCapU8(atomic_load(&gHitDraw));
    d.pdfKitHits = PRCapU8(atomic_load(&gHitPDFKit));
    d.fdScanHits = PRCapU8(atomic_load(&gHitFDScan));
    uint32_t att = atomic_load(&gAttachPDFCount);
    d.attachPDFCount = (uint16_t)(att > 65535U ? 65535U : att);
    uint64_t packed = PRGN5PackDiag(d);
    notify_set_state(gDiagNotifyToken, packed);
    notify_post(kPRGN5DiagNotification.UTF8String);
}

static void PRPostState(PRGN5Status status,
                        PRGN5ErrorCode errorCode,
                        size_t totalPages,
                        size_t currentPage,
                        size_t processedCount,
                        BOOL hasURL,
                        BOOL hasProvider) {
    if (gStateNotifyToken == 0) return;
    PRGN5State st;
    st.status = status;
    st.errorCode = errorCode;
    st.totalPages = (uint16_t)MIN(totalPages, (size_t)0xFFFF);
    st.currentPage = (uint16_t)MIN(currentPage, (size_t)0xFFFF);
    st.processedCount = (uint16_t)MIN(processedCount, (size_t)0xFFFF);
    st.hasURL = hasURL;
    st.hasProvider = hasProvider;
    st.seq = (uint8_t)(atomic_fetch_add(&gStateSeq, 1) & 0x7F);
    uint64_t packed = PRGN5PackState(st);
    notify_set_state(gStateNotifyToken, packed);
    notify_post(kPRGN5StateNotification.UTF8String);
}

static void PRPostResult(uint32_t charCount,
                         uint16_t pagesExtracted,
                         BOOL ocrUsed,
                         uint16_t totalToExtract) {
    if (gResultNotifyToken == 0) return;
    PRGN5Result res;
    res.charCount = charCount;
    res.pagesExtracted = pagesExtracted;
    res.ocrUsed = ocrUsed;
    res.totalToExtract = (uint16_t)(totalToExtract & 0x7FFF);
    uint64_t packed = PRGN5PackResult(res);
    notify_set_state(gResultNotifyToken, packed);
    notify_post(kPRGN5ResultNotification.UTF8String);
}

static BOOL PRPathHasPDFMagicAtFD(int fd) {
    unsigned char magic[5] = {0};
    ssize_t n = pread(fd, magic, sizeof(magic), 0);
    if (n < 5) return NO;
    return (memcmp(magic, "%PDF-", 5) == 0);
}

static BOOL PRFileHasPDFMagic(NSString *path) {
    if (path.length == 0) return NO;
    int fd = open(path.UTF8String, O_RDONLY | O_NONBLOCK);
    if (fd < 0) return NO;
    BOOL isPDF = PRPathHasPDFMagicAtFD(fd);
    close(fd);
    return isPDF;
}

static void PRRefreshAttachmentsPDFCount(void) {
    NSString *home = NSHomeDirectory();
    if (home.length == 0) return;
    NSArray<NSString *> *candidates = @[
        [home stringByAppendingPathComponent:@"Library/Attachments"],
        [home stringByAppendingPathComponent:@"Documents"],
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    uint32_t count = 0;
    for (NSString *dir in candidates) {
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
        NSUInteger inspected = 0;
        for (NSString *name in entries) {
            if (inspected >= 300) break;
            NSString *full = [dir stringByAppendingPathComponent:name];
            struct stat st;
            if (stat(full.UTF8String, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 100) continue;
            inspected += 1;
            if ([name.lowercaseString hasSuffix:@".pdf"] || PRFileHasPDFMagic(full)) {
                count += 1;
            }
        }
    }
    atomic_store(&gAttachPDFCount, count);
}

static NSString *PRNormalizePath(NSString *path) {
    if ([path hasPrefix:@"/private/var/"]) {
        return [path substringFromIndex:[@"/private" length]];
    }
    return path ?: @"";
}

static void PRScanOpenPDFFileDescriptors(void) {
    NSString *home = PRNormalizePath(NSHomeDirectory());
    if (home.length == 0) return;

    NSURL *bestURL = nil;
    size_t bestPages = 0;
    int bestScore = -1;
    uint32_t foundCount = 0;

    char pathBuf[PATH_MAX];
    for (int fd = 3; fd < 512; fd++) {
        memset(pathBuf, 0, sizeof(pathBuf));
        if (fcntl(fd, F_GETPATH, pathBuf) != 0) continue;
        if (pathBuf[0] == '\0') continue;

        NSString *rawPath = [NSString stringWithUTF8String:pathBuf];
        if (!rawPath) continue;
        NSString *path = PRNormalizePath(rawPath);
        if (![path hasPrefix:home]) continue;

        NSString *lower = path.lowercaseString;
        if ([lower containsString:@"/caches/"] ||
            [lower containsString:@"/preferences/"] ||
            [lower containsString:@"/databases/"] ||
            [lower hasSuffix:@".sqlite"] ||
            [lower hasSuffix:@".sqlite-wal"] ||
            [lower hasSuffix:@".sqlite-shm"] ||
            [lower hasSuffix:@".db"] ||
            [lower hasSuffix:@".plist"]) {
            continue;
        }

        struct stat st;
        if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 100) continue;
        if (!PRPathHasPDFMagicAtFD(fd)) continue;

        foundCount += 1;
        NSURL *url = [NSURL fileURLWithPath:path];
        size_t pages = 0;
        gPRInOwnRender = YES;
        CGPDFDocumentRef testDoc = CGPDFDocumentCreateWithURL((__bridge CFURLRef)url);
        if (testDoc) {
            pages = CGPDFDocumentGetNumberOfPages(testDoc);
            CGPDFDocumentRelease(testDoc);
        }
        gPRInOwnRender = NO;

        if (pages == 0) continue;
        int score = 10;
        if ([lower containsString:@"/attachments/"]) score += 40;
        if ([lower containsString:@"/documents/"]) score += 25;
        if ([lower hasSuffix:@".pdf"]) score += 10;
        if (pages > 1) score += 20;

        if (score > bestScore || (score == bestScore && pages > bestPages)) {
            bestScore = score;
            bestPages = pages;
            bestURL = url;
        }
    }

    if (foundCount > 0) {
        atomic_fetch_add(&gHitFDScan, foundCount);
    }

    if (bestURL && bestPages > 0) {
        os_unfair_lock_lock(&gPRLock);
        BOOL shouldSet = (!gActiveHasDoc || (!gActiveURL && !gActiveProvider));
        if (shouldSet) {
            gActiveURL = bestURL;
            gActiveTotalPages = bestPages;
            gActiveHasDoc = YES;
            if (gActiveCurrentPage == 0) gActiveCurrentPage = 1;
            gDocGeneration += 1;
            gHasAutoOffset = NO;
            gLastAutoOffset = 0;
            gLastCalibratedGNCur = 0;
            gLastCalibratedGNTotal = 0;
            gLastCalibratedDocGen = 0;
        }
        os_unfair_lock_unlock(&gPRLock);
    }
}

static void PRPostPageInfo(size_t gnCur,
                           size_t gnTotal,
                           size_t pdfTotal,
                           BOOL hasGN,
                           uint8_t autoOffset,
                           BOOL hasAutoOffset) {
    if (gPageInfoNotifyToken == 0) return;
    PRGN5PageInfo info;
    info.gnCurrentPage = (uint16_t)MIN(gnCur, (size_t)0xFFFF);
    info.gnTotalPages = (uint16_t)MIN(gnTotal, (size_t)0xFFFF);
    info.pdfTotalPages = (uint16_t)MIN(pdfTotal, (size_t)0xFFFF);
    info.hasGNIndicator = hasGN;
    info.autoOffset = autoOffset;
    info.hasAutoOffset = hasAutoOffset;
    uint64_t packed = PRGN5PackPageInfo(info);
    notify_set_state(gPageInfoNotifyToken, packed);
    notify_post(kPRGN5PageInfoNotification.UTF8String);
}

static BOOL PRParsePageIndicatorText(NSString *raw, size_t *outCur, size_t *outTotal) {
    if (!raw) return NO;
    NSString *text = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length < 3 || text.length > 24) return NO;

    static NSRegularExpression *regex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"^(\\d{1,5})\\s*(?:of|/)\\s*(\\d{1,5})$"
                                                        options:NSRegularExpressionCaseInsensitive
                                                          error:nil];
    });
    if (!regex) return NO;
    NSTextCheckingResult *match = [regex firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!match || match.numberOfRanges < 3) return NO;

    NSInteger cur = [[text substringWithRange:[match rangeAtIndex:1]] integerValue];
    NSInteger tot = [[text substringWithRange:[match rangeAtIndex:2]] integerValue];
    if (cur < 1 || tot < 1 || cur > tot || tot > 50000) return NO;
    if (outCur) *outCur = (size_t)cur;
    if (outTotal) *outTotal = (size_t)tot;
    return YES;
}

static BOOL PRFindPageIndicatorInView(UIView *view, NSInteger depth, size_t *outCur, size_t *outTotal) {
    if (!view || view.hidden || view.alpha < 0.05 || depth > 14) return NO;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *lbl = (UILabel *)view;
        CGFloat fs = lbl.font.pointSize;
        if (fs >= 8.0 && fs <= 22.0) {
            if (PRParsePageIndicatorText(lbl.text, outCur, outTotal)) {
                return YES;
            }
        }
        return NO;
    }
    NSArray<UIView *> *subs = view.subviews;
    for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
        if (PRFindPageIndicatorInView(subs[i], depth + 1, outCur, outTotal)) {
            return YES;
        }
    }
    return NO;
}

static void PRRefreshVisiblePageIndicator(void) {
    void (^scanBlock)(void) = ^{
        size_t foundCur = 0;
        size_t foundTotal = 0;
        BOOL found = NO;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *win in [ws.windows reverseObjectEnumerator]) {
                if (win.hidden || win.alpha < 0.05) continue;
                if (PRFindPageIndicatorInView(win, 0, &foundCur, &foundTotal)) {
                    found = YES;
                    break;
                }
            }
            if (found) break;
        }
        if (found) {
            os_unfair_lock_lock(&gPRLock);
            gHasDisplayIndicator = YES;
            gLastDisplayCurrent = foundCur;
            gLastDisplayTotal = foundTotal;
            os_unfair_lock_unlock(&gPRLock);
        }
    };

    if ([NSThread isMainThread]) {
        scanBlock();
    } else {
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_main_queue(), ^{
            scanBlock();
            dispatch_semaphore_signal(sem);
        });
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)));
    }
}

static CGImageRef PRSnapshotActiveWindowCenterCGImage(void) {
    __block CGImageRef result = NULL;
    void (^captureBlock)(void) = ^{
        UIWindow *targetWin = nil;
        CGFloat bestArea = 0.0;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *win in ws.windows) {
                if (win.hidden || win.alpha < 0.05) continue;
                CGFloat area = win.bounds.size.width * win.bounds.size.height;
                if (area > bestArea) {
                    bestArea = area;
                    targetWin = win;
                }
            }
        }
        if (!targetWin || targetWin.bounds.size.width < 120.0 || targetWin.bounds.size.height < 120.0) {
            return;
        }

        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
        fmt.scale = 1.0;
        fmt.opaque = YES;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetWin.bounds.size format:fmt];
        BOOL prevOwn = gPRInOwnRender;
        gPRInOwnRender = YES;
        UIImage *img = nil;
        @try {
            img = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull rendererContext) {
                [targetWin drawViewHierarchyInRect:targetWin.bounds afterScreenUpdates:NO];
            }];
        } @catch (NSException *ex) {
            (void)ex;
            img = nil;
        } @finally {
            gPRInOwnRender = prevOwn;
        }

        CGImageRef full = img.CGImage;
        if (!full) return;

        size_t fullW = CGImageGetWidth(full);
        size_t fullH = CGImageGetHeight(full);
        if (fullW < 64 || fullH < 64) return;

        // Crop center band to exclude top toolbar, page pill, and peeking adjacent pages
        CGRect crop = CGRectMake(floor((CGFloat)fullW * 0.06),
                                 floor((CGFloat)fullH * 0.20),
                                 floor((CGFloat)fullW * 0.88),
                                 floor((CGFloat)fullH * 0.58));
        crop = CGRectIntersection(CGRectIntegral(crop), CGRectMake(0, 0, (CGFloat)fullW, (CGFloat)fullH));
        if (CGRectIsEmpty(crop) || crop.size.width < 32.0 || crop.size.height < 32.0) return;

        result = CGImageCreateWithImageInRect(full, crop);
    };

    if ([NSThread isMainThread]) {
        captureBlock();
    } else {
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_main_queue(), ^{
            captureBlock();
            dispatch_semaphore_signal(sem);
        });
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)));
    }
    return result;
}

static NSSet<NSString *> *PRTokenizeWordsForMatching(NSString *text, NSUInteger minLen) {
    if (text.length == 0) return [NSSet set];
    NSString *lower = text.lowercaseString;
    NSCharacterSet *splitSet = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    NSArray<NSString *> *parts = [lower componentsSeparatedByCharactersInSet:splitSet];
    NSMutableSet<NSString *> *tokens = [NSMutableSet set];
    for (NSString *part in parts) {
        if (part.length >= minLen) {
            [tokens addObject:part];
        }
    }
    return tokens;
}

static NSString *PRRecognizeFastTextFromCGImage(CGImageRef image) {
    if (!image) return @"";
    Class reqClass = NSClassFromString(@"VNRecognizeTextRequest");
    Class handlerClass = NSClassFromString(@"VNImageRequestHandler");
    if (!reqClass || !handlerClass) return @"";

    VNRecognizeTextRequest *request = (VNRecognizeTextRequest *)[[reqClass alloc] init];
    request.recognitionLevel = VNRequestTextRecognitionLevelFast;
    request.usesLanguageCorrection = NO;
    if (@available(iOS 16.0, *)) {
        if ([request respondsToSelector:@selector(setAutomaticallyDetectsLanguage:)]) {
            request.automaticallyDetectsLanguage = YES;
        }
    }

    NSError *err = nil;
    VNImageRequestHandler *handler = [(VNImageRequestHandler *)[handlerClass alloc] initWithCGImage:image options:@{}];
    BOOL ok = [handler performRequests:@[request] error:&err];
    if (!ok || err) return @"";

    NSArray<VNRecognizedTextObservation *> *obs = request.results;
    if (obs.count == 0) return @"";

    NSMutableString *out = [NSMutableString string];
    for (VNRecognizedTextObservation *item in obs) {
        VNRecognizedText *top = [[item topCandidates:1] firstObject];
        if (top.string.length > 0) {
            if (out.length > 0) [out appendString:@" "];
            [out appendString:top.string];
        }
    }
    return out;
}

static void PRScheduleAutoOffsetCalibration(void) {
    if (!gExtractQueue) return;

    os_unfair_lock_lock(&gPRLock);
    BOOL hasDoc = gActiveHasDoc;
    NSURL *urlCopy = [gActiveURL copy];
    CGDataProviderRef provCopy = gActiveProvider ? CGDataProviderRetain(gActiveProvider) : NULL;
    size_t pdfTotal = gActiveTotalPages;
    size_t drawCur = gActiveCurrentPage;
    BOOL hasGN = gHasDisplayIndicator;
    size_t gnCur = gLastDisplayCurrent;
    size_t gnTotal = gLastDisplayTotal;
    uint32_t docGen = gDocGeneration;
    BOOL alreadyCalibrated = (gHasAutoOffset &&
                              gLastCalibratedDocGen == docGen &&
                              gLastCalibratedGNCur == gnCur &&
                              gLastCalibratedGNTotal == gnTotal);
    os_unfair_lock_unlock(&gPRLock);

    if (!hasDoc || (!urlCopy && !provCopy) || !hasGN || gnTotal <= pdfTotal || gnCur < 1 || pdfTotal == 0) {
        if (provCopy) CGDataProviderRelease(provCopy);
        return;
    }
    if (alreadyCalibrated || atomic_load(&gIsExtracting)) {
        if (provCopy) CGDataProviderRelease(provCopy);
        return;
    }
    BOOL expected = false;
    if (!atomic_compare_exchange_strong(&gIsCalibratingOffset, &expected, true)) {
        if (provCopy) CGDataProviderRelease(provCopy);
        return;
    }

    dispatch_async(gExtractQueue, ^{
        CGImageRef snapImg = NULL;
        @try {
            if (atomic_load(&gIsExtracting)) return;

            size_t maxExtra = gnTotal - pdfTotal;
            size_t maxCheck = MIN(maxExtra, (size_t)25);
            BOOL foundMatch = NO;
            size_t bestOffset = 0;

            snapImg = PRSnapshotActiveWindowCenterCGImage();
            NSString *screenText = snapImg ? PRRecognizeFastTextFromCGImage(snapImg) : @"";
            NSSet<NSString *> *screenTokens = PRTokenizeWordsForMatching(screenText, 4);
            NSUInteger minTokenLen = 4;
            if (screenTokens.count < 5) {
                screenTokens = PRTokenizeWordsForMatching(screenText, 3);
                minTokenLen = 3;
            }

            Class pdfDocCls = NSClassFromString(@"PDFDocument");
            PDFDocument *pdfDoc = nil;
            if (pdfDocCls) {
                BOOL prevOwn = gPRInOwnRender;
                gPRInOwnRender = YES;
                @try {
                    if (urlCopy) {
                        pdfDoc = [(PDFDocument *)[pdfDocCls alloc] initWithURL:urlCopy];
                    } else if (provCopy) {
                        CFDataRef data = CGDataProviderCopyData(provCopy);
                        if (data) {
                            pdfDoc = [(PDFDocument *)[pdfDocCls alloc] initWithData:(__bridge NSData *)data];
                            CFRelease(data);
                        }
                    }
                } @finally {
                    gPRInOwnRender = prevOwn;
                }
            }

            BOOL anyCandidateHasEmbeddedText = NO;
            if (pdfDoc) {
                size_t docPages = (size_t)pdfDoc.pageCount;
                NSUInteger bestScore = 0;
                NSUInteger secondScore = 0;
                size_t bestK = 0;

                for (size_t k = 0; k <= maxCheck; k++) {
                    if (k >= gnCur) break;
                    size_t pdfPageNum = gnCur - k;
                    if (pdfPageNum < 1 || pdfPageNum > docPages) continue;

                    NSString *pageStr = nil;
                    BOOL prevOwn = gPRInOwnRender;
                    gPRInOwnRender = YES;
                    @try {
                        PDFPage *p = [pdfDoc pageAtIndex:(NSUInteger)(pdfPageNum - 1)];
                        pageStr = p.string;
                    } @finally {
                        gPRInOwnRender = prevOwn;
                    }

                    NSString *trimmed = [pageStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (trimmed.length >= 10) {
                        anyCandidateHasEmbeddedText = YES;
                    }
                    if (screenTokens.count == 0 || trimmed.length == 0) continue;

                    NSSet<NSString *> *pageTokens = PRTokenizeWordsForMatching(trimmed, minTokenLen);
                    NSUInteger score = 0;
                    for (NSString *tok in screenTokens) {
                        if ([pageTokens containsObject:tok]) {
                            score += 1;
                        }
                    }

                    if (score > bestScore) {
                        secondScore = bestScore;
                        bestScore = score;
                        bestK = k;
                    } else if (score > secondScore) {
                        secondScore = score;
                    }
                }

                // Require a clear lead (>= 3 matching tokens, +2 over runner-up, and >= 1.25x runner-up)
                if (bestScore >= 3 &&
                    bestScore >= secondScore + 2 &&
                    (secondScore == 0 || bestScore * 4 >= secondScore * 5)) {
                    foundMatch = YES;
                    bestOffset = bestK;
                }
            }

            // Fallback for scanned PDFs with no embedded text
            if (!foundMatch && !anyCandidateHasEmbeddedText && drawCur >= 1 && drawCur <= gnCur) {
                size_t drawOffset = gnCur - drawCur;
                if (drawOffset <= maxExtra) {
                    foundMatch = YES;
                    bestOffset = drawOffset;
                }
            }

            if (foundMatch && bestOffset <= 255) {
                BOOL shouldPost = NO;
                size_t curGN = 0;
                size_t curGNTot = 0;
                size_t curPDFTot = 0;
                BOOL curHasGN = NO;

                os_unfair_lock_lock(&gPRLock);
                if (gDocGeneration == docGen && gHasDisplayIndicator && gLastDisplayTotal > gActiveTotalPages) {
                    size_t liveMaxExtra = gLastDisplayTotal - gActiveTotalPages;
                    if (bestOffset <= liveMaxExtra) {
                        gHasAutoOffset = YES;
                        gLastAutoOffset = (uint8_t)bestOffset;
                        gLastCalibratedDocGen = docGen;
                        gLastCalibratedGNCur = gnCur;
                        gLastCalibratedGNTotal = gnTotal;
                        curGN = gLastDisplayCurrent;
                        curGNTot = gLastDisplayTotal;
                        curPDFTot = gActiveTotalPages;
                        curHasGN = gHasDisplayIndicator;
                        shouldPost = YES;
                    }
                }
                os_unfair_lock_unlock(&gPRLock);

                if (shouldPost) {
                    PRPostPageInfo(curGN, curGNTot, curPDFTot, curHasGN, (uint8_t)bestOffset, YES);
                }
            }
        } @catch (NSException *ex) {
            NSLog(@"[PomodoroRing GN5] Auto-offset calibration exception: %@", ex);
        } @finally {
            if (snapImg) CGImageRelease(snapImg);
            if (provCopy) CGDataProviderRelease(provCopy);
            atomic_store(&gIsCalibratingOffset, false);
        }
    });
}

static void PRPostSnapshotIdleState(BOOL allowFallbackScan) {
    os_unfair_lock_lock(&gPRLock);
    BOOL hasUsable = (gActiveHasDoc && (gActiveURL != nil || gActiveProvider != NULL));
    os_unfair_lock_unlock(&gPRLock);

    if (allowFallbackScan && !hasUsable) {
        PRScanOpenPDFFileDescriptors();
        PRRefreshAttachmentsPDFCount();
    }
    if (allowFallbackScan) {
        PRRefreshVisiblePageIndicator();
    }

    os_unfair_lock_lock(&gPRLock);
    BOOL hasDoc = gActiveHasDoc;
    size_t total = gActiveTotalPages;
    size_t current = gActiveCurrentPage;
    BOOL hasURL = (gActiveURL != nil);
    BOOL hasProv = (gActiveProvider != NULL);
    BOOL hasGN = gHasDisplayIndicator;
    size_t gnCur = gLastDisplayCurrent;
    size_t gnTotal = gLastDisplayTotal;
    BOOL hasAuto = gHasAutoOffset;
    uint8_t autoOff = gLastAutoOffset;
    os_unfair_lock_unlock(&gPRLock);

    if (atomic_load(&gIsExtracting)) {
        return;
    }

    BOOL sendAuto = (hasAuto && hasGN && gnTotal > total && (size_t)autoOff <= (gnTotal - total));

    // If GoodNotes's displayed total matches the PDF page count (no added custom pages),
    // trust its exact "X of Y" indicator as the current viewing page!
    size_t reportedCurrent = current;
    if (hasGN && total > 0 && gnTotal == total && gnCur >= 1 && gnCur <= total) {
        reportedCurrent = gnCur;
    } else if (reportedCurrent > total && total > 0) {
        reportedCurrent = 1;
    }

    PRPostDiag();
    PRPostPageInfo(gnCur, gnTotal, total, hasGN, sendAuto ? autoOff : 0, sendAuto);
    PRGN5Status status = hasDoc ? PRGN5StatusReady : PRGN5StatusNoPDF;
    PRPostState(status, PRGN5ErrorNone, total, reportedCurrent, 0, hasURL, hasProv);
}

static void PRScheduleIdleStateBroadcast(void) {
    if (!gNotifyQueue) return;
    dispatch_async(gNotifyQueue, ^{
        PRPostSnapshotIdleState(NO);
    });
}

static void PRRecordURLForDoc(CGPDFDocumentRef doc, NSURL *url) {
    if (!doc || !url || !url.isFileURL) return;
    CGDataProviderRef provToRelease = NULL;
    os_unfair_lock_lock(&gPRLock);
    PRInitMapsLocked();
    if (CFDictionaryGetCount(gDocToURL) > 128) {
        CFDictionaryRemoveAllValues(gDocToURL);
    }
    CFDictionarySetValue(gDocToURL, doc, (__bridge const void *)url);
    if (gDocToProvider) {
        CGDataProviderRef existingProv = (CGDataProviderRef)CFDictionaryGetValue(gDocToProvider, doc);
        if (existingProv) {
            provToRelease = CGDataProviderRetain(existingProv);
            CFDictionaryRemoveValue(gDocToProvider, doc);
        }
    }
    os_unfair_lock_unlock(&gPRLock);
    if (provToRelease) {
        CGDataProviderRelease(provToRelease);
    }
}

static void PRRecordURLForProvider(CGDataProviderRef provider, NSURL *url) {
    if (!provider || !url || !url.isFileURL) return;
    os_unfair_lock_lock(&gPRLock);
    PRInitMapsLocked();
    if (CFDictionaryGetCount(gProviderToURL) > 128) {
        CFDictionaryRemoveAllValues(gProviderToURL);
    }
    CFDictionarySetValue(gProviderToURL, provider, (__bridge const void *)url);
    os_unfair_lock_unlock(&gPRLock);
}

static void PRConsiderDocument(CGPDFDocumentRef doc,
                               NSURL *explicitURL,
                               CGDataProviderRef explicitProv,
                               size_t pageNum,
                               BOOL isExplicitDraw,
                               BOOL isLargeDraw) {
    if (!doc) return;

    size_t totalPages = CGPDFDocumentGetNumberOfPages(doc);
    if (totalPages == 0) return;

    CGFloat maxMediaDim = 0.0;
    BOOL prevOwn = gPRInOwnRender;
    gPRInOwnRender = YES;
    @try {
        CGPDFPageRef probePage = (pageNum >= 1 && pageNum <= totalPages)
            ? CGPDFDocumentGetPage(doc, pageNum)
            : CGPDFDocumentGetPage(doc, 1);
        if (probePage) {
            CGRect mediaBox = CGPDFPageGetBoxRect(probePage, kCGPDFMediaBox);
            maxMediaDim = MAX(fabs(mediaBox.size.width), fabs(mediaBox.size.height));
        }
    } @finally {
        gPRInOwnRender = prevOwn;
    }

    // Ignore tiny vector icons (< 120pt) unless multi-page
    if (totalPages == 1 && maxMediaDim > 0.0 && maxMediaDim < 120.0) {
        return;
    }

    CGDataProviderRef oldActiveProv = NULL;
    BOOL shouldNotify = NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    os_unfair_lock_lock(&gPRLock);
    PRInitMapsLocked();
    NSURL *mappedURL = explicitURL ?: (__bridge NSURL *)CFDictionaryGetValue(gDocToURL, doc);
    CGDataProviderRef mappedProv = explicitProv ?: (CGDataProviderRef)CFDictionaryGetValue(gDocToProvider, doc);
    BOOL candidateUsable = (mappedURL != nil || mappedProv != NULL);
    BOOL currentUsable = (gActiveURL != nil || gActiveProvider != NULL);

    BOOL shouldPromote = NO;
    if (!gActiveHasDoc) {
        shouldPromote = YES;
    } else if (doc == gActiveDocPtr) {
        shouldPromote = YES;
    } else if (isExplicitDraw && isLargeDraw && (totalPages >= 2 || maxMediaDim >= 180.0)) {
        if (candidateUsable || !currentUsable) {
            shouldPromote = YES;
        }
    } else if (candidateUsable && !currentUsable) {
        shouldPromote = YES;
    } else if (candidateUsable && totalPages >= 2 && gActiveTotalPages <= 1) {
        shouldPromote = YES;
    }

    if (shouldPromote) {
        BOOL docChanged = (doc != gActiveDocPtr) || (!gActiveHasDoc);
        if (docChanged) {
            gActiveDocPtr = doc;
            gActiveURL = mappedURL;
            if (mappedProv != gActiveProvider) {
                oldActiveProv = gActiveProvider;
                gActiveProvider = mappedProv ? CGDataProviderRetain(mappedProv) : NULL;
            }
            gActiveTotalPages = totalPages;
            gActiveHasDoc = YES;
            gActiveCurrentPage = (pageNum >= 1 && pageNum <= totalPages && isExplicitDraw && isLargeDraw) ? pageNum : 0;
            gHasDisplayIndicator = NO;
            gLastDisplayCurrent = 0;
            gLastDisplayTotal = 0;
            gDocGeneration += 1;
            gHasAutoOffset = NO;
            gLastAutoOffset = 0;
            gLastCalibratedGNCur = 0;
            gLastCalibratedGNTotal = 0;
            gLastCalibratedDocGen = 0;
        } else {
            if (!gActiveURL && mappedURL) gActiveURL = mappedURL;
            if (!gActiveProvider && mappedProv) {
                gActiveProvider = CGDataProviderRetain(mappedProv);
            }
            if (totalPages > 0) gActiveTotalPages = totalPages;
        }

        // Only update current page from real large page draws (never from prefetch/GetPage/thumbnails)
        if (pageNum >= 1 && pageNum <= totalPages) {
            if (isExplicitDraw && isLargeDraw) {
                gActiveCurrentPage = pageNum;
            } else if (gActiveCurrentPage == 0) {
                gActiveCurrentPage = pageNum;
            }
        } else if (gActiveCurrentPage == 0) {
            gActiveCurrentPage = 1;
        }

        BOOL stateChanged = (gLastPostedHasDoc != gActiveHasDoc) ||
                            (gLastPostedDocPages != gActiveTotalPages) ||
                            (gLastPostedCurrentPage != gActiveCurrentPage);
        if (stateChanged && (docChanged || (now - gLastStatePostTime) >= 0.25)) {
            gLastStatePostTime = now;
            gLastPostedHasDoc = gActiveHasDoc;
            gLastPostedDocPages = gActiveTotalPages;
            gLastPostedCurrentPage = gActiveCurrentPage;
            shouldNotify = YES;
        }
    }
    os_unfair_lock_unlock(&gPRLock);

    if (oldActiveProv) {
        CGDataProviderRelease(oldActiveProv);
    }
    if (shouldNotify) {
        PRScheduleIdleStateBroadcast();
    }
}

static void PRHandleDrawnPDFPage(CGContextRef ctx, CGPDFPageRef page) {
    if (gPRInOwnRender || !page) return;
    CGPDFDocumentRef doc = CGPDFPageGetDocument(page);
    if (!doc) return;

    BOOL isLarge = YES;
    if (ctx && CGBitmapContextGetData(ctx) != NULL) {
        size_t bw = CGBitmapContextGetWidth(ctx);
        size_t bh = CGBitmapContextGetHeight(ctx);
        isLarge = (bw >= 420 || bh >= 420);
    }

    size_t pageNum = CGPDFPageGetPageNumber(page);
    PRConsiderDocument(doc, nil, NULL, pageNum, YES, isLarge);
}

#pragma mark - PDF Rendering & Vision OCR

static CGImageRef PRRenderPDFPageToImage(CGPDFPageRef page, CGFloat maxDimension) {
    if (!page) return NULL;
    CGRect box = CGPDFPageGetBoxRect(page, kCGPDFCropBox);
    if (CGRectIsEmpty(box) || box.size.width <= 0 || box.size.height <= 0) {
        box = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
    }
    if (CGRectIsEmpty(box) || box.size.width <= 0 || box.size.height <= 0) {
        return NULL;
    }

    int rot = CGPDFPageGetRotationAngle(page) % 360;
    if (rot < 0) rot += 360;
    BOOL swapped = (rot == 90 || rot == 270);
    CGFloat logicalW = swapped ? box.size.height : box.size.width;
    CGFloat logicalH = swapped ? box.size.width : box.size.height;

    CGFloat longest = MAX(logicalW, logicalH);
    CGFloat scale = (longest > 0.0) ? (maxDimension / longest) : 2.0;
    scale = fmin(4.0, fmax(1.0, scale));

    size_t pixelW = (size_t)MAX(1.0, ceil(logicalW * scale));
    size_t pixelH = (size_t)MAX(1.0, ceil(logicalH * scale));
    if (pixelW > 3200 || pixelH > 3200) {
        CGFloat clampFactor = 3200.0 / (CGFloat)MAX(pixelW, pixelH);
        pixelW = (size_t)MAX(1.0, floor((CGFloat)pixelW * clampFactor));
        pixelH = (size_t)MAX(1.0, floor((CGFloat)pixelH * clampFactor));
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return NULL;

    CGContextRef ctx = CGBitmapContextCreate(NULL,
                                             pixelW,
                                             pixelH,
                                             8,
                                             0,
                                             cs,
                                             (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, (CGFloat)pixelW, (CGFloat)pixelH));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);

    CGRect targetRect = CGRectMake(0, 0, (CGFloat)pixelW, (CGFloat)pixelH);
    CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFCropBox, targetRect, 0, true);
    CGContextSaveGState(ctx);
    CGContextConcatCTM(ctx, xform);

    gPRInOwnRender = YES;
    @try {
        CGContextDrawPDFPage(ctx, page);
    } @finally {
        gPRInOwnRender = NO;
    }
    CGContextRestoreGState(ctx);

    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return image;
}

static NSString *PRRecognizeTextFromCGImage(CGImageRef image, BOOL *visionAvailableOut) {
    Class reqClass = NSClassFromString(@"VNRecognizeTextRequest");
    Class handlerClass = NSClassFromString(@"VNImageRequestHandler");
    if (!reqClass || !handlerClass) {
        if (visionAvailableOut) *visionAvailableOut = NO;
        return @"";
    }
    if (visionAvailableOut) *visionAvailableOut = YES;
    if (!image) return @"";

    VNRecognizeTextRequest *request = (VNRecognizeTextRequest *)[[reqClass alloc] init];
    request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    request.usesLanguageCorrection = YES;
    if (@available(iOS 16.0, *)) {
        if ([request respondsToSelector:@selector(setAutomaticallyDetectsLanguage:)]) {
            request.automaticallyDetectsLanguage = YES;
        }
    }

    NSError *err = nil;
    VNImageRequestHandler *handler = [(VNImageRequestHandler *)[handlerClass alloc] initWithCGImage:image options:@{}];
    BOOL ok = [handler performRequests:@[request] error:&err];
    if (!ok || err) {
        NSLog(@"[PomodoroRing GN5] Vision OCR error: %@", err);
        return @"";
    }

    NSArray<VNRecognizedTextObservation *> *obs = request.results;
    if (obs.count == 0) return @"";

    NSArray<VNRecognizedTextObservation *> *sorted = [obs sortedArrayUsingComparator:^NSComparisonResult(VNRecognizedTextObservation *a, VNRecognizedTextObservation *b) {
        CGFloat ay = CGRectGetMidY(a.boundingBox);
        CGFloat by = CGRectGetMidY(b.boundingBox);
        if (fabs(ay - by) > 0.015) {
            return (ay > by) ? NSOrderedAscending : NSOrderedDescending;
        }
        CGFloat ax = CGRectGetMinX(a.boundingBox);
        CGFloat bx = CGRectGetMinX(b.boundingBox);
        if (fabs(ax - bx) > 0.001) {
            return (ax < bx) ? NSOrderedAscending : NSOrderedDescending;
        }
        return NSOrderedSame;
    }];

    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:sorted.count];
    for (VNRecognizedTextObservation *item in sorted) {
        VNRecognizedText *top = [[item topCandidates:1] firstObject];
        NSString *str = [top.string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (str.length > 0) {
            [lines addObject:str];
        }
    }
    return [lines componentsJoinedByString:@"\n"];
}

#pragma mark - Extraction Runner

static void PRRunExtractionCommand(PRGN5Command cmd) {
    uint32_t reqId = atomic_fetch_add(&gActiveRequestId, 1) + 1;

    os_unfair_lock_lock(&gPRLock);
    BOOL hasUsable = (gActiveHasDoc && (gActiveURL != nil || gActiveProvider != NULL));
    os_unfair_lock_unlock(&gPRLock);

    if (!hasUsable) {
        PRScanOpenPDFFileDescriptors();
    }

    os_unfair_lock_lock(&gPRLock);
    BOOL hasDoc = gActiveHasDoc;
    NSURL *urlCopy = [gActiveURL copy];
    CGDataProviderRef provCopy = gActiveProvider ? CGDataProviderRetain(gActiveProvider) : NULL;
    size_t knownTotal = gActiveTotalPages;
    os_unfair_lock_unlock(&gPRLock);

    BOOL hadURL = (urlCopy != nil);
    BOOL hadProv = (provCopy != NULL);

    if (!hasDoc || (!hadURL && !hadProv)) {
        if (provCopy) CGDataProviderRelease(provCopy);
        PRPostDiag();
        PRPostState(PRGN5StatusError, PRGN5ErrorNoPDF, knownTotal, 0, 0, hadURL, hadProv);
        return;
    }

    if (!gExtractQueue) {
        if (provCopy) CGDataProviderRelease(provCopy);
        PRPostState(PRGN5StatusError, PRGN5ErrorReadFailed, knownTotal, 0, 0, hadURL, hadProv);
        return;
    }

    dispatch_async(gExtractQueue, ^{
        if (reqId != atomic_load(&gActiveRequestId)) {
            if (provCopy) CGDataProviderRelease(provCopy);
            return;
        }

        atomic_store(&gIsExtracting, true);
        PDFDocument *pdfDoc = nil;
        CGPDFDocumentRef cgDoc = NULL;

        @try {
            Class pdfDocCls = NSClassFromString(@"PDFDocument");
            gPRInOwnRender = YES;
            @try {
                if (urlCopy) {
                    cgDoc = CGPDFDocumentCreateWithURL((__bridge CFURLRef)urlCopy);
                    if (pdfDocCls && !cmd.useOCR) {
                        pdfDoc = [(PDFDocument *)[pdfDocCls alloc] initWithURL:urlCopy];
                    }
                } else if (provCopy) {
                    cgDoc = CGPDFDocumentCreateWithProvider(provCopy);
                    if (pdfDocCls && !cmd.useOCR) {
                        CFDataRef data = CGDataProviderCopyData(provCopy);
                        if (data) {
                            pdfDoc = [(PDFDocument *)[pdfDocCls alloc] initWithData:(__bridge NSData *)data];
                            CFRelease(data);
                        }
                    }
                }
            } @finally {
                gPRInOwnRender = NO;
            }

            size_t totalPages = 0;
            if (cgDoc) {
                totalPages = CGPDFDocumentGetNumberOfPages(cgDoc);
            } else if (pdfDoc) {
                totalPages = (size_t)pdfDoc.pageCount;
            }
            if (totalPages == 0) {
                totalPages = knownTotal;
            }

            if (totalPages == 0 || (!cgDoc && !pdfDoc)) {
                PRPostState(PRGN5StatusError, PRGN5ErrorReadFailed, totalPages, 0, 0, hadURL, hadProv);
                return;
            }

            size_t startPage = 1;
            size_t endPage = totalPages;
            if (!cmd.allPages) {
                if (cmd.startPage < 1 || cmd.endPage < 1 || cmd.startPage > totalPages || cmd.startPage > cmd.endPage) {
                    PRPostState(PRGN5StatusError, PRGN5ErrorInvalidRange, totalPages, 0, 0, hadURL, hadProv);
                    return;
                }
                startPage = cmd.startPage;
                endPage = MIN((size_t)cmd.endPage, totalPages);
            }

            if (cmd.useOCR && !cgDoc) {
                PRPostState(PRGN5StatusError, PRGN5ErrorReadFailed, totalPages, 0, 0, hadURL, hadProv);
                return;
            }
            if (cmd.useOCR && (!NSClassFromString(@"VNRecognizeTextRequest") || !NSClassFromString(@"VNImageRequestHandler"))) {
                PRPostState(PRGN5StatusError, PRGN5ErrorVisionUnavailable, totalPages, 0, 0, hadURL, hadProv);
                return;
            }

            size_t totalToExtract = (endPage - startPage) + 1;
            NSMutableString *combined = [NSMutableString string];
            BOOL multiPage = (totalToExtract > 1);
            size_t extractedCount = 0;
            BOOL cancelled = NO;

            PRPostState(PRGN5StatusWorking, PRGN5ErrorNone, totalPages, startPage, 0, hadURL, hadProv);

            for (size_t p = startPage; p <= endPage; p++) {
                if (reqId != atomic_load(&gActiveRequestId)) {
                    cancelled = YES;
                    break;
                }

                @autoreleasepool {
                    NSString *pageText = nil;
                    if (cmd.useOCR) {
                        gPRInOwnRender = YES;
                        CGPDFPageRef cgPage = CGPDFDocumentGetPage(cgDoc, p);
                        gPRInOwnRender = NO;
                        CGImageRef img = PRRenderPDFPageToImage(cgPage, 2200.0);
                        BOOL visionOK = YES;
                        if (img) {
                            pageText = PRRecognizeTextFromCGImage(img, &visionOK);
                            CGImageRelease(img);
                        }
                        if (!visionOK) {
                            PRPostState(PRGN5StatusError, PRGN5ErrorVisionUnavailable, totalPages, p, extractedCount, hadURL, hadProv);
                            return;
                        }
                    } else if (pdfDoc) {
                        gPRInOwnRender = YES;
                        @try {
                            PDFPage *pdfPage = [pdfDoc pageAtIndex:(NSUInteger)(p - 1)];
                            pageText = pdfPage.string;
                        } @finally {
                            gPRInOwnRender = NO;
                        }
                    }

                    NSString *trimmed = [pageText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (trimmed.length > 0) {
                        if (combined.length > 0) {
                            [combined appendString:@"\n\n"];
                        }
                        if (multiPage) {
                            [combined appendFormat:@"--- Page %zu ---\n", p];
                        }
                        [combined appendString:trimmed];
                    }

                    extractedCount += 1;
                    BOOL shouldPostProgress = cmd.useOCR || (extractedCount == 1) || (extractedCount == totalToExtract) || ((extractedCount % 5) == 0);
                    if (shouldPostProgress) {
                        PRPostState(PRGN5StatusWorking, PRGN5ErrorNone, totalPages, p, extractedCount, hadURL, hadProv);
                    }
                }
            }

            if (cancelled) {
                PRPostState(PRGN5StatusCancelled, PRGN5ErrorNone, totalPages, 0, extractedCount, hadURL, hadProv);
                return;
            }

            NSString *finalText = [combined stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (finalText.length == 0) {
                PRPostState(PRGN5StatusError, PRGN5ErrorEmptyText, totalPages, endPage, extractedCount, hadURL, hadProv);
                return;
            }

            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_main_queue(), ^{
                [UIPasteboard generalPasteboard].string = finalText;
                dispatch_semaphore_signal(sem);
            });
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)));

            uint32_t charCount = (uint32_t)MIN(finalText.length, (NSUInteger)UINT32_MAX);
            PRPostResult(charCount, (uint16_t)MIN(extractedCount, (size_t)0xFFFF), cmd.useOCR, (uint16_t)MIN(totalToExtract, (size_t)0x7FFF));
            PRPostState(PRGN5StatusDone, PRGN5ErrorNone, totalPages, endPage, extractedCount, hadURL, hadProv);
        } @catch (NSException *ex) {
            NSLog(@"[PomodoroRing GN5] Extraction exception: %@", ex);
            PRPostState(PRGN5StatusError, PRGN5ErrorReadFailed, knownTotal, 0, 0, hadURL, hadProv);
        } @finally {
            gPRInOwnRender = YES;
            if (cgDoc) CGPDFDocumentRelease(cgDoc);
            gPRInOwnRender = NO;
            if (provCopy) CGDataProviderRelease(provCopy);
            atomic_store(&gIsExtracting, false);
        }
    });
}

static void PRGN5StartBridge(void) {
    if (gBridgeStarted) return;
    gBridgeStarted = YES;

    gExtractQueue = dispatch_queue_create("com.codmd.pomodororing.pdf-extract", DISPATCH_QUEUE_SERIAL);
    gNotifyQueue = dispatch_queue_create("com.codmd.pomodororing.pdf-notify", DISPATCH_QUEUE_SERIAL);

    notify_register_check(kPRGN5StateNotification.UTF8String, &gStateNotifyToken);
    notify_register_check(kPRGN5ResultNotification.UTF8String, &gResultNotifyToken);
    notify_register_check(kPRGN5DiagNotification.UTF8String, &gDiagNotifyToken);
    notify_register_check(kPRGN5PageInfoNotification.UTF8String, &gPageInfoNotifyToken);

    notify_register_dispatch(kPRGN5CommandNotification.UTF8String, &gCmdNotifyToken, gNotifyQueue, ^(int token) {
        uint64_t raw = 0;
        if (notify_get_state(token, &raw) != NOTIFY_STATUS_OK) return;
        PRGN5Command cmd = PRGN5UnpackCommand(raw);
        switch (cmd.action) {
            case PRGN5ActionPing:
                PRPostSnapshotIdleState(YES);
                PRScheduleAutoOffsetCalibration();
                break;
            case PRGN5ActionExtract:
                PRRunExtractionCommand(cmd);
                break;
            case PRGN5ActionCancel:
                atomic_fetch_add(&gActiveRequestId, 1);
                break;
            default:
                break;
        }
    });

    PRPostSnapshotIdleState(NO);
}

#pragma mark - CoreGraphics Hooks (GoodNotes 5 Only)

%group PRGoodNotesHooks

%hookf(CGDataProviderRef, CGDataProviderCreateWithURL, CFURLRef url) {
    CGDataProviderRef prov = %orig;
    if (prov && url && !gPRInOwnRender) {
        PRRecordURLForProvider(prov, (__bridge NSURL *)url);
    }
    return prov;
}

%hookf(CGDataProviderRef, CGDataProviderCreateWithFilename, const char *filename) {
    CGDataProviderRef prov = %orig;
    if (prov && filename && filename[0] != '\0' && !gPRInOwnRender) {
        NSString *path = [NSString stringWithUTF8String:filename];
        if (path.length > 0) {
            PRRecordURLForProvider(prov, [NSURL fileURLWithPath:path]);
        }
    }
    return prov;
}

%hookf(void, CGDataProviderRelease, CGDataProviderRef provider) {
    if (provider && !gPRInOwnRender) {
        NSURL *removedURL = nil;
        os_unfair_lock_lock(&gPRLock);
        if (gProviderToURL && CFGetRetainCount(provider) <= 1) {
            const void *val = CFDictionaryGetValue(gProviderToURL, provider);
            if (val) {
                removedURL = (__bridge NSURL *)val;
                CFDictionaryRemoveValue(gProviderToURL, provider);
            }
        }
        os_unfair_lock_unlock(&gPRLock);
        (void)removedURL;
    }
    %orig;
}

%hookf(CGPDFDocumentRef, CGPDFDocumentCreateWithURL, CFURLRef url) {
    CGPDFDocumentRef doc = %orig;
    if (doc && url && !gPRInOwnRender) {
        atomic_fetch_add(&gHitCreateURL, 1);
        NSURL *nsURL = (__bridge NSURL *)url;
        PRRecordURLForDoc(doc, nsURL);
        PRConsiderDocument(doc, nsURL, NULL, 0, NO, NO);
    }
    return doc;
}

%hookf(CGPDFDocumentRef, CGPDFDocumentCreateWithProvider, CGDataProviderRef provider) {
    CGPDFDocumentRef doc = %orig;
    if (doc && provider && !gPRInOwnRender) {
        atomic_fetch_add(&gHitCreateProv, 1);
        CGDataProviderRef provToRelease = NULL;
        NSURL *mappedURL = nil;
        CGDataProviderRef mappedProv = NULL;

        os_unfair_lock_lock(&gPRLock);
        PRInitMapsLocked();
        const void *urlVal = CFDictionaryGetValue(gProviderToURL, provider);
        if (urlVal) {
            if (CFDictionaryGetCount(gDocToURL) > 128) {
                CFDictionaryRemoveAllValues(gDocToURL);
            }
            CFDictionarySetValue(gDocToURL, doc, urlVal);
            mappedURL = (__bridge NSURL *)urlVal;
            CGDataProviderRef existingProv = (CGDataProviderRef)CFDictionaryGetValue(gDocToProvider, doc);
            if (existingProv) {
                provToRelease = CGDataProviderRetain(existingProv);
                CFDictionaryRemoveValue(gDocToProvider, doc);
            }
        } else if (CFDictionaryGetCount(gDocToProvider) < 24) {
            CFDictionarySetValue(gDocToProvider, doc, provider);
            mappedProv = provider;
        }
        os_unfair_lock_unlock(&gPRLock);

        if (provToRelease) {
            CGDataProviderRelease(provToRelease);
        }
        PRConsiderDocument(doc, mappedURL, mappedProv, 0, NO, NO);
    }
    return doc;
}

%hookf(CGPDFPageRef, CGPDFDocumentGetPage, CGPDFDocumentRef document, size_t pageNumber) {
    CGPDFPageRef page = %orig;
    if (page && document && !gPRInOwnRender) {
        atomic_fetch_add(&gHitGetPage, 1);
        PRConsiderDocument(document, nil, NULL, pageNumber, NO, NO);
    }
    return page;
}

%hookf(void, CGPDFDocumentRelease, CGPDFDocumentRef document) {
    CGDataProviderRef provToRelease = NULL;
    if (document && !gPRInOwnRender) {
        os_unfair_lock_lock(&gPRLock);
        if (CFGetRetainCount(document) <= 1) {
            if (gDocToURL) {
                CFDictionaryRemoveValue(gDocToURL, document);
            }
            if (gDocToProvider) {
                CGDataProviderRef mappedProv = (CGDataProviderRef)CFDictionaryGetValue(gDocToProvider, document);
                if (mappedProv) {
                    provToRelease = CGDataProviderRetain(mappedProv);
                    CFDictionaryRemoveValue(gDocToProvider, document);
                }
            }
            if (gActiveDocPtr == document) {
                gActiveDocPtr = NULL;
            }
        }
        os_unfair_lock_unlock(&gPRLock);
    }
    if (provToRelease) {
        CGDataProviderRelease(provToRelease);
    }
    %orig;
}

%hookf(void, CGContextDrawPDFPage, CGContextRef c, CGPDFPageRef page) {
    if (!gPRInOwnRender && page) {
        atomic_fetch_add(&gHitDraw, 1);
        PRHandleDrawnPDFPage(c, page);
    }
    %orig;
}

%end

#pragma mark - Optional PDFKit Hooks

%group PRGoodNotesPDFKitHooks

%hook PDFDocument

- (instancetype)initWithURL:(NSURL *)url {
    PDFDocument *res = (PDFDocument *)%orig;
    if (res && url && !gPRInOwnRender) {
        atomic_fetch_add(&gHitPDFKit, 1);
        CGPDFDocumentRef ref = res.documentRef;
        if (ref) {
            PRRecordURLForDoc(ref, url);
            PRConsiderDocument(ref, url, NULL, 0, NO, NO);
        }
    }
    return res;
}

- (PDFPage *)pageAtIndex:(NSUInteger)index {
    PDFPage *page = %orig;
    if (page && !gPRInOwnRender) {
        atomic_fetch_add(&gHitPDFKit, 1);
        CGPDFDocumentRef ref = [self documentRef];
        NSURL *url = [self documentURL];
        if (ref) {
            if (url) PRRecordURLForDoc(ref, url);
            PRConsiderDocument(ref, url, NULL, (size_t)index + 1, NO, NO);
        }
    }
    return page;
}

%end

%end

#pragma mark - Dynamic CoreGraphics Options Hook

typedef void (*PRDrawPDFOptsFn)(CGContextRef c, CGPDFPageRef page, CFDictionaryRef options);
static PRDrawPDFOptsFn orig_CGContextDrawPDFPageWithOptions = NULL;

static void hook_CGContextDrawPDFPageWithOptions(CGContextRef c, CGPDFPageRef page, CFDictionaryRef options) {
    if (!gPRInOwnRender && page) {
        atomic_fetch_add(&gHitDraw, 1);
        PRHandleDrawnPDFPage(c, page);
    }
    if (orig_CGContextDrawPDFPageWithOptions) {
        orig_CGContextDrawPDFPageWithOptions(c, page, options);
    }
}

static void PRInstallDynamicCoreGraphicsHooks(void) {
    void *sym = dlsym(RTLD_DEFAULT, "CGContextDrawPDFPageWithOptions");
    void *msHook = dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (sym && msHook) {
        ((void (*)(void *, void *, void **))msHook)(sym, (void *)hook_CGContextDrawPDFPageWithOptions, (void **)&orig_CGContextDrawPDFPageWithOptions);
    }
}

%ctor {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if ([bundleID isEqualToString:kPRGN5BundleIdentifier]) {
        PRGN5StartBridge();
        %init(PRGoodNotesHooks);
        PRInstallDynamicCoreGraphicsHooks();
        if (objc_getClass("PDFDocument") != nil) {
            %init(PRGoodNotesPDFKitHooks);
        }
    }
}
