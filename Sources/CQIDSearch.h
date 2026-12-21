#import "CQPatchProfiles.h"

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL CQIDSearchSupportsProfile(const CQPatchProfile * _Nullable profile);
BOOL CQIDSearchInstall(const CQPatchProfile *profile, NSError **error);
BOOL CQIDSearchUninstall(NSError **error);
BOOL CQIDSearchIsInstalled(void);

/// Exposed for unit tests: returns YES if a query is eligible for raw wxid / group ID matching.
BOOL CQIDSearchQueryEligible(NSString *query);

/// Exposed for unit tests: case-insensitive match score (0 = no match, 1 = substring, 2 = prefix, 3 = exact).
NSInteger CQIDSearchMatchScore(NSString *username, NSString *query);

NS_ASSUME_NONNULL_END
