#import <Foundation/Foundation.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const kPRGN5BundleIdentifier;
FOUNDATION_EXPORT NSString * const kPRGN5CommandNotification;
FOUNDATION_EXPORT NSString * const kPRGN5StateNotification;
FOUNDATION_EXPORT NSString * const kPRGN5ResultNotification;
FOUNDATION_EXPORT NSString * const kPRGN5DiagNotification;
FOUNDATION_EXPORT NSString * const kPRGN5PageInfoNotification;
FOUNDATION_EXPORT NSString * const kPRPDFUseOCRDefaultsKey;

typedef NS_ENUM(uint8_t, PRGN5Action) {
    PRGN5ActionPing = 1,
    PRGN5ActionExtract = 2,
    PRGN5ActionCancel = 3,
};

typedef NS_ENUM(uint8_t, PRGN5Status) {
    PRGN5StatusNoPDF = 0,
    PRGN5StatusReady = 1,
    PRGN5StatusWorking = 2,
    PRGN5StatusDone = 3,
    PRGN5StatusError = 4,
    PRGN5StatusCancelled = 5,
};

typedef NS_ENUM(uint8_t, PRGN5ErrorCode) {
    PRGN5ErrorNone = 0,
    PRGN5ErrorNoPDF = 1,
    PRGN5ErrorInvalidRange = 2,
    PRGN5ErrorEmptyText = 3,
    PRGN5ErrorVisionUnavailable = 4,
    PRGN5ErrorReadFailed = 5,
    PRGN5ErrorBusy = 6,
};

typedef struct {
    BOOL useOCR;
    BOOL allPages;
    uint16_t startPage;
    uint16_t endPage;
    PRGN5Action action;
    BOOL useGNPageNumbers;
    uint32_t requestId; // lower 24 bits
} PRGN5Command;

typedef struct {
    PRGN5Status status;
    PRGN5ErrorCode errorCode;
    uint16_t totalPages;
    uint16_t currentPage;
    uint16_t processedCount;
    BOOL hasURL;
    BOOL hasProvider;
    uint8_t seq; // lower 7 bits
} PRGN5State;

typedef struct {
    uint32_t charCount;
    uint16_t pagesExtracted;
    BOOL ocrUsed;
    uint16_t totalToExtract; // lower 15 bits
} PRGN5Result;

typedef struct {
    uint8_t createURLHits;   // capped 0..255
    uint8_t createProvHits;  // capped 0..255
    uint8_t getPageHits;     // capped 0..255
    uint8_t drawHits;        // capped 0..255
    uint8_t pdfKitHits;      // capped 0..255
    uint8_t fdScanHits;      // capped 0..255
    uint16_t attachPDFCount; // capped 0..65535
} PRGN5Diag;

typedef struct {
    uint16_t gnCurrentPage;
    uint16_t gnTotalPages;
    uint16_t pdfTotalPages;
    BOOL hasGNIndicator;
    uint8_t autoOffset;
    BOOL hasAutoOffset;
    BOOL hasExactMap;
} PRGN5PageInfo;

#ifdef __cplusplus
extern "C" {
#endif

uint64_t PRGN5PackCommand(PRGN5Command cmd);
PRGN5Command PRGN5UnpackCommand(uint64_t raw);

uint64_t PRGN5PackState(PRGN5State state);
PRGN5State PRGN5UnpackState(uint64_t raw);

uint64_t PRGN5PackResult(PRGN5Result result);
PRGN5Result PRGN5UnpackResult(uint64_t raw);

uint64_t PRGN5PackDiag(PRGN5Diag diag);
PRGN5Diag PRGN5UnpackDiag(uint64_t raw);

uint64_t PRGN5PackPageInfo(PRGN5PageInfo info);
PRGN5PageInfo PRGN5UnpackPageInfo(uint64_t raw);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
