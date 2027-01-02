#import <UIKit/UIKit.h>
#import "PRPDFBridge.h"

NS_ASSUME_NONNULL_BEGIN

@protocol PRPDFCopyViewDelegate <NSObject>
- (void)pdfCopyViewDidRequestClose;
- (void)pdfCopyViewDidRequestRefresh;
- (void)pdfCopyViewDidRequestExtractAllPages:(BOOL)allPages
                                   startPage:(NSInteger)startPage
                                     endPage:(NSInteger)endPage
                                      useOCR:(BOOL)useOCR
                            useGNPageNumbers:(BOOL)useGNPageNumbers;
- (void)pdfCopyViewDidRequestCancel;
@end

@interface PRPDFCopyView : UIView

@property (nonatomic, weak, nullable) id<PRPDFCopyViewDelegate> delegate;
@property (nonatomic, copy, nullable) void (^onPreferredHeightChanged)(CGFloat newHeight);

- (CGFloat)preferredHeight;
- (void)prepareForPresentation;
- (void)showPingInProgress;
- (void)showLocalError:(NSString *)message;
- (void)updateWithGoodNotesState:(PRGN5State)state reachable:(BOOL)reachable;
- (void)updateWithResult:(PRGN5Result)result state:(PRGN5State)state;
- (void)updateWithDiag:(PRGN5Diag)diag;
- (void)updateWithPageInfo:(PRGN5PageInfo)info;

@end

NS_ASSUME_NONNULL_END
