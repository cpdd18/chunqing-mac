#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Adds LC_LOAD_DYLIB to the arm64 slice only in place.
///
/// The command is written into existing zero padding after the load commands,
/// so section and segment file offsets remain unchanged. Existing identical
/// load paths are accepted and leave the binary untouched.
BOOL CQInjectDylibLoadCommand(NSString *binaryPath,
                               NSString *loadPath,
                               NSError **error);

/// Reads the XML entitlements embedded in a supported slice's code signature.
/// Missing entitlements are returned as an empty dictionary.
BOOL CQReadExecutableEntitlements(NSString *binaryPath,
                                   NSDictionary<NSString *, id> * _Nullable * _Nonnull entitlements,
                                   NSError **error);

NS_ASSUME_NONNULL_END
