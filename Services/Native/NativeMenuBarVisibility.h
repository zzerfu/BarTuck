#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL BarTuckNativeMenuBarVisibilityIsAvailable(void);

/// Keeps only the listed system items and app bundles visible. The returned
/// assertion must be retained; hiding ends when it is invalidated or the process exits.
void BarTuckNativeMenuBarVisibilityActivate(
    NSArray<NSNumber *> *allowedSystemItems,
    NSArray<NSString *> *allowedBundleIdentifiers,
    void (^completion)(id _Nullable assertion, NSError *_Nullable error)
);

void BarTuckNativeMenuBarVisibilityInvalidate(id assertion);

NS_ASSUME_NONNULL_END
