#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CQInstallProgressBlock)(NSString *message);

/// Copies WeChat to destination, adds Chunqing.dylib, then ad-hoc signs
/// the copy. The source application is never modified.
BOOL CQInstallEnhancedCopy(NSURL *sourceApp,
                            NSURL *destinationApp,
                            NSString *dylibPath,
                            BOOL replaceExisting,
                            CQInstallProgressBlock _Nullable progress,
                            NSError **error);

/// Same as CQInstallEnhancedCopy, with optional overrides for building
/// 多开 (multi-instance) copies. A distinct CFBundleIdentifier makes macOS
/// assign the copy its own sandbox container, so it can run alongside the
/// original WeChat and the main copy without contending for the same data
/// directory. Pass nil/empty to keep the source bundle identifier and the
/// default "纯情助手微信" display name (main-copy behavior).
BOOL CQInstallEnhancedCopyWithOptions(NSURL *sourceApp,
                                       NSURL *destinationApp,
                                       NSString *dylibPath,
                                       NSString * _Nullable bundleIdentifier,
                                       NSString * _Nullable displayName,
                                       BOOL replaceExisting,
                                       CQInstallProgressBlock _Nullable progress,
                                       NSError **error);

NSURL *CQDefaultEnhancedAppURL(void);

/// ~/Applications/Chunqing-WeChat-<instanceNumber>.app
NSURL *CQDefaultMultiInstanceAppURL(NSUInteger instanceNumber);

/// com.tencent.xinWeChat.WCRefineMulti<instanceNumber>
NSString *CQMultiInstanceBundleIdentifier(NSUInteger instanceNumber);

/// Smallest unused instance number (>= 2), judged by the copies already
/// present in ~/Applications; 0 when none is available.
NSUInteger CQNextMultiInstanceNumber(void);

NS_ASSUME_NONNULL_END
