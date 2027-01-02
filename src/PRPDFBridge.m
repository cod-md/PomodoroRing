#import "PRPDFBridge.h"

NSString * const kPRGN5BundleIdentifier = @"com.goodnotesapp.x";
NSString * const kPRGN5CommandNotification = @"com.codmd.pomodororing/gn5-cmd";
NSString * const kPRGN5StateNotification = @"com.codmd.pomodororing/gn5-state";
NSString * const kPRGN5ResultNotification = @"com.codmd.pomodororing/gn5-result";
NSString * const kPRGN5DiagNotification = @"com.codmd.pomodororing/gn5-diag";
NSString * const kPRGN5PageInfoNotification = @"com.codmd.pomodororing/gn5-pageinfo";
NSString * const kPRPDFUseOCRDefaultsKey = @"com.codmd.pomodororing.pdfUseOCR";

uint64_t PRGN5PackCommand(PRGN5Command cmd) {
    uint64_t raw = 0;
    if (cmd.useOCR) raw |= (1ULL << 0);
    if (cmd.allPages) raw |= (1ULL << 1);
    raw |= ((uint64_t)cmd.startPage & 0xFFFFULL) << 2;
    raw |= ((uint64_t)cmd.endPage & 0xFFFFULL) << 18;
    raw |= ((uint64_t)cmd.action & 0x1FULL) << 34;
    if (cmd.useGNPageNumbers) raw |= (1ULL << 39);
    raw |= ((uint64_t)cmd.requestId & 0xFFFFFFULL) << 40;
    return raw;
}

PRGN5Command PRGN5UnpackCommand(uint64_t raw) {
    PRGN5Command cmd;
    cmd.useOCR = (raw & (1ULL << 0)) != 0;
    cmd.allPages = (raw & (1ULL << 1)) != 0;
    cmd.startPage = (uint16_t)((raw >> 2) & 0xFFFFULL);
    cmd.endPage = (uint16_t)((raw >> 18) & 0xFFFFULL);
    cmd.action = (PRGN5Action)((raw >> 34) & 0x1FULL);
    cmd.useGNPageNumbers = (raw & (1ULL << 39)) != 0;
    cmd.requestId = (uint32_t)((raw >> 40) & 0xFFFFFFULL);
    return cmd;
}

uint64_t PRGN5PackState(PRGN5State state) {
    uint64_t raw = 0;
    raw |= ((uint64_t)state.status & 0x7ULL) << 0;
    raw |= ((uint64_t)state.errorCode & 0xFULL) << 3;
    raw |= ((uint64_t)state.totalPages & 0xFFFFULL) << 7;
    raw |= ((uint64_t)state.currentPage & 0xFFFFULL) << 23;
    raw |= ((uint64_t)state.processedCount & 0xFFFFULL) << 39;
    if (state.hasURL) raw |= (1ULL << 55);
    if (state.hasProvider) raw |= (1ULL << 56);
    raw |= ((uint64_t)state.seq & 0x7FULL) << 57;
    return raw;
}

PRGN5State PRGN5UnpackState(uint64_t raw) {
    PRGN5State state;
    state.status = (PRGN5Status)(raw & 0x7ULL);
    state.errorCode = (PRGN5ErrorCode)((raw >> 3) & 0xFULL);
    state.totalPages = (uint16_t)((raw >> 7) & 0xFFFFULL);
    state.currentPage = (uint16_t)((raw >> 23) & 0xFFFFULL);
    state.processedCount = (uint16_t)((raw >> 39) & 0xFFFFULL);
    state.hasURL = (raw & (1ULL << 55)) != 0;
    state.hasProvider = (raw & (1ULL << 56)) != 0;
    state.seq = (uint8_t)((raw >> 57) & 0x7FULL);
    return state;
}

uint64_t PRGN5PackResult(PRGN5Result result) {
    uint64_t raw = 0;
    raw |= ((uint64_t)result.charCount & 0xFFFFFFFFULL) << 0;
    raw |= ((uint64_t)result.pagesExtracted & 0xFFFFULL) << 32;
    if (result.ocrUsed) raw |= (1ULL << 48);
    raw |= ((uint64_t)result.totalToExtract & 0x7FFFULL) << 49;
    return raw;
}

PRGN5Result PRGN5UnpackResult(uint64_t raw) {
    PRGN5Result result;
    result.charCount = (uint32_t)(raw & 0xFFFFFFFFULL);
    result.pagesExtracted = (uint16_t)((raw >> 32) & 0xFFFFULL);
    result.ocrUsed = (raw & (1ULL << 48)) != 0;
    result.totalToExtract = (uint16_t)((raw >> 49) & 0x7FFFULL);
    return result;
}

uint64_t PRGN5PackDiag(PRGN5Diag diag) {
    uint64_t raw = 0;
    raw |= ((uint64_t)diag.createURLHits & 0xFFULL) << 0;
    raw |= ((uint64_t)diag.createProvHits & 0xFFULL) << 8;
    raw |= ((uint64_t)diag.getPageHits & 0xFFULL) << 16;
    raw |= ((uint64_t)diag.drawHits & 0xFFULL) << 24;
    raw |= ((uint64_t)diag.pdfKitHits & 0xFFULL) << 32;
    raw |= ((uint64_t)diag.fdScanHits & 0xFFULL) << 40;
    raw |= ((uint64_t)diag.attachPDFCount & 0xFFFFULL) << 48;
    return raw;
}

PRGN5Diag PRGN5UnpackDiag(uint64_t raw) {
    PRGN5Diag diag;
    diag.createURLHits = (uint8_t)((raw >> 0) & 0xFFULL);
    diag.createProvHits = (uint8_t)((raw >> 8) & 0xFFULL);
    diag.getPageHits = (uint8_t)((raw >> 16) & 0xFFULL);
    diag.drawHits = (uint8_t)((raw >> 24) & 0xFFULL);
    diag.pdfKitHits = (uint8_t)((raw >> 32) & 0xFFULL);
    diag.fdScanHits = (uint8_t)((raw >> 40) & 0xFFULL);
    diag.attachPDFCount = (uint16_t)((raw >> 48) & 0xFFFFULL);
    return diag;
}

uint64_t PRGN5PackPageInfo(PRGN5PageInfo info) {
    uint64_t raw = 0;
    raw |= ((uint64_t)info.gnCurrentPage & 0xFFFFULL) << 0;
    raw |= ((uint64_t)info.gnTotalPages & 0xFFFFULL) << 16;
    raw |= ((uint64_t)info.pdfTotalPages & 0xFFFFULL) << 32;
    if (info.hasGNIndicator) raw |= (1ULL << 48);
    raw |= ((uint64_t)info.autoOffset & 0xFFULL) << 49;
    if (info.hasAutoOffset) raw |= (1ULL << 57);
    if (info.hasExactMap) raw |= (1ULL << 58);
    return raw;
}

PRGN5PageInfo PRGN5UnpackPageInfo(uint64_t raw) {
    PRGN5PageInfo info;
    info.gnCurrentPage = (uint16_t)((raw >> 0) & 0xFFFFULL);
    info.gnTotalPages = (uint16_t)((raw >> 16) & 0xFFFFULL);
    info.pdfTotalPages = (uint16_t)((raw >> 32) & 0xFFFFULL);
    info.hasGNIndicator = (raw & (1ULL << 48)) != 0;
    info.autoOffset = (uint8_t)((raw >> 49) & 0xFFULL);
    info.hasAutoOffset = (raw & (1ULL << 57)) != 0;
    info.hasExactMap = (raw & (1ULL << 58)) != 0;
    return info;
}
