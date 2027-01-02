#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <PDFKit/PDFKit.h>
#import <Vision/Vision.h>
#import <notify.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <math.h>
#import "PRPDFBridge.h"

#pragma mark - Shared Tracking State (GoodNotes 5 Process Only)

static os_unfair_lock gPRLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gDocToURL = NULL;       // CGPDFDocumentRef -> NSURL*
static CFMutableDictionaryRef gDocToProvider = NULL;  // CGPDFDocumentRef -> CGDataProviderRef
static CFMutableDictionaryRef gProviderToURL = NULL;  // CGDataProviderRef -> NSURL*

static CGPDFDocumentRef gActiveDocPtr = NULL; // identity pointer only; NEVER dereference outside draw hook
static NSURL *gActiveURL = nil;
static CGDataProviderRef gActiveProvider = NULL; // retained
static size_t gActiveTotalPages = 0;
static size_t gActiveCurrentPage = 0;
static BOOL gActiveHasDoc = NO;
static CFAbsoluteTime gLastStatePostTime = 0.0;
static size_t gLastPostedDocPages = 0;
static size_t gLastPostedCurrentPage = 0;
static BOOL gLastPostedHasDoc = NO;

static __thread BOOL gPRInOwnRender = NO;

static int gCmdNotifyToken = 0;
static int gStateNotifyToken = 0;
static int gResultNotifyToken = 0;
static dispatch_queue_t gExtractQueue = nil;
static dispatch_queue_t gNotifyQueue = nil;
static _Atomic(uint32_t) gActiveRequestId = 0;
static _Atomic(BOOL) gIsExtracting = false;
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

static void PRPostSnapshotIdleState(void) {
    os_unfair_lock_lock(&gPRLock);
    BOOL hasDoc = gActiveHasDoc;
    size_t total = gActiveTotalPages;
    size_t current = gActiveCurrentPage;
    BOOL hasURL = (gActiveURL != nil);
    BOOL hasProv = (gActiveProvider != NULL);
    os_unfair_lock_unlock(&gPRLock);

    if (atomic_load(&gIsExtracting)) {
        return;
    }
    PRGN5Status status = hasDoc ? PRGN5StatusReady : PRGN5StatusNoPDF;
    PRPostState(status, PRGN5ErrorNone, total, current, 0, hasURL, hasProv);
}

static void PRScheduleIdleStateBroadcast(void) {
    if (!gNotifyQueue) return;
    dispatch_async(gNotifyQueue, ^{
        PRPostSnapshotIdleState();
    });
}

static void PRRecordURLForDoc(CGPDFDocumentRef doc, NSURL *url) {
    if (!doc || !url) return;
    if (!url.isFileURL) return;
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
    if (!provider || !url) return;
    if (!url.isFileURL) return;
    os_unfair_lock_lock(&gPRLock);
    PRInitMapsLocked();
    if (CFDictionaryGetCount(gProviderToURL) > 128) {
        CFDictionaryRemoveAllValues(gProviderToURL);
    }
    CFDictionarySetValue(gProviderToURL, provider, (__bridge const void *)url);
    os_unfair_lock_unlock(&gPRLock);
}

static void PRHandleDrawnPDFPage(CGContextRef ctx, CGPDFPageRef page) {
    if (gPRInOwnRender || !page) return;
    CGPDFDocumentRef doc = CGPDFPageGetDocument(page);
    if (!doc) return;

    CGRect mediaBox = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
    CGFloat maxMediaDim = MAX(fabs(mediaBox.size.width), fabs(mediaBox.size.height));
    if (maxMediaDim < 120.0) {
        // Ignore tiny vector PDF icons/badges
        return;
    }

    BOOL isLarge = YES;
    if (ctx && CGBitmapContextGetData(ctx) != NULL) {
        size_t bw = CGBitmapContextGetWidth(ctx);
        size_t bh = CGBitmapContextGetHeight(ctx);
        isLarge = (bw >= 350 || bh >= 350);
    }

    size_t pageNum = CGPDFPageGetPageNumber(page);
    size_t totalPages = CGPDFDocumentGetNumberOfPages(doc);
    if (totalPages == 0) return;

    CGDataProviderRef oldActiveProv = NULL;
    BOOL shouldNotify = NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    os_unfair_lock_lock(&gPRLock);
    PRInitMapsLocked();
    NSURL *mappedURL = (__bridge NSURL *)CFDictionaryGetValue(gDocToURL, doc);
    CGDataProviderRef mappedProv = (CGDataProviderRef)CFDictionaryGetValue(gDocToProvider, doc);
    BOOL candidateUsable = (mappedURL != nil || mappedProv != NULL);
    BOOL currentUsable = (gActiveURL != nil || gActiveProvider != NULL);

    BOOL shouldPromote = NO;
    if (!gActiveHasDoc) {
        shouldPromote = (maxMediaDim >= 180.0);
    } else if (doc == gActiveDocPtr) {
        shouldPromote = YES;
    } else if (isLarge && maxMediaDim >= 200.0) {
        if (candidateUsable || !currentUsable) {
            shouldPromote = YES;
        }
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
        } else {
            // Backfill URL/provider if captured later
            if (!gActiveURL && mappedURL) {
                gActiveURL = mappedURL;
            }
            if (!gActiveProvider && mappedProv) {
                gActiveProvider = CGDataProviderRetain(mappedProv);
            }
            if (totalPages > 0) {
                gActiveTotalPages = totalPages;
            }
        }

        if (isLarge && pageNum >= 1 && pageNum <= totalPages) {
            gActiveCurrentPage = pageNum;
        } else if (gActiveCurrentPage == 0 && pageNum >= 1) {
            gActiveCurrentPage = pageNum;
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
    // Guard against huge allocations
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
            // Vision origin is bottom-left: higher Y comes first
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
    BOOL hasDoc = gActiveHasDoc;
    NSURL *urlCopy = [gActiveURL copy];
    CGDataProviderRef provCopy = gActiveProvider ? CGDataProviderRetain(gActiveProvider) : NULL;
    size_t knownTotal = gActiveTotalPages;
    os_unfair_lock_unlock(&gPRLock);

    BOOL hadURL = (urlCopy != nil);
    BOOL hadProv = (provCopy != NULL);

    if (!hasDoc || (!hadURL && !hadProv)) {
        if (provCopy) CGDataProviderRelease(provCopy);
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
                        CGPDFPageRef cgPage = CGPDFDocumentGetPage(cgDoc, p);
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
                        PDFPage *pdfPage = [pdfDoc pageAtIndex:(NSUInteger)(p - 1)];
                        pageText = pdfPage.string;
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

    notify_register_dispatch(kPRGN5CommandNotification.UTF8String, &gCmdNotifyToken, gNotifyQueue, ^(int token) {
        uint64_t raw = 0;
        if (notify_get_state(token, &raw) != NOTIFY_STATUS_OK) return;
        PRGN5Command cmd = PRGN5UnpackCommand(raw);
        switch (cmd.action) {
            case PRGN5ActionPing:
                PRPostSnapshotIdleState();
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

    PRPostSnapshotIdleState();
}

#pragma mark - CoreGraphics Hooks (GoodNotes 5 Only)

%group PRGoodNotesHooks

%hookf(CGDataProviderRef, CGDataProviderCreateWithURL, CFURLRef url) {
    CGDataProviderRef prov = %orig;
    if (prov && url) {
        PRRecordURLForProvider(prov, (__bridge NSURL *)url);
    }
    return prov;
}

%hookf(CGDataProviderRef, CGDataProviderCreateWithFilename, const char *filename) {
    CGDataProviderRef prov = %orig;
    if (prov && filename && filename[0] != '\0') {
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
    if (doc && url) {
        PRRecordURLForDoc(doc, (__bridge NSURL *)url);
    }
    return doc;
}

%hookf(CGPDFDocumentRef, CGPDFDocumentCreateWithProvider, CGDataProviderRef provider) {
    CGPDFDocumentRef doc = %orig;
    if (doc && provider && !gPRInOwnRender) {
        CGDataProviderRef provToRelease = NULL;
        os_unfair_lock_lock(&gPRLock);
        PRInitMapsLocked();
        const void *urlVal = CFDictionaryGetValue(gProviderToURL, provider);
        if (urlVal) {
            if (CFDictionaryGetCount(gDocToURL) > 128) {
                CFDictionaryRemoveAllValues(gDocToURL);
            }
            CFDictionarySetValue(gDocToURL, doc, urlVal);
            CGDataProviderRef existingProv = (CGDataProviderRef)CFDictionaryGetValue(gDocToProvider, doc);
            if (existingProv) {
                provToRelease = CGDataProviderRetain(existingProv);
                CFDictionaryRemoveValue(gDocToProvider, doc);
            }
        } else if (CFDictionaryGetCount(gDocToProvider) < 24) {
            CFDictionarySetValue(gDocToProvider, doc, provider);
        }
        os_unfair_lock_unlock(&gPRLock);
        if (provToRelease) {
            CGDataProviderRelease(provToRelease);
        }
    }
    return doc;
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
                // Keep gActiveURL/gActiveProvider alive if still valid so user can copy even if doc reloaded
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
        PRHandleDrawnPDFPage(c, page);
    }
    %orig;
}

%end

%ctor {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if ([bundleID isEqualToString:kPRGN5BundleIdentifier]) {
        PRGN5StartBridge();
        %init(PRGoodNotesHooks);
    }
}
