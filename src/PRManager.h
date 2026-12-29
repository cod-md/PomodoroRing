#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface PRManager : NSObject

+ (instancetype)shared;
- (void)start;
- (void)attachToActiveSceneIfNeeded;
- (void)reloadConfigFromDisk;
- (void)openSettingsPanel;
- (void)closeSettingsPanel;
- (void)resetCirclePosition;
- (void)toggleRingVisibility;
- (BOOL)isHomeHoldToggleEnabled;

@end

NS_ASSUME_NONNULL_END
