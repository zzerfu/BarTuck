#import "NativeMenuBarVisibility.h"

#import <dlfcn.h>
#import <objc/message.h>

// macOS 27 no longer reliably honors an oversized NSStatusItem. Its assessment
// mode exposes a menu-bar allow-list through this private framework. Resolve it
// at runtime so older macOS versions and future API changes fail safely.
static NSString *const BarTuckFrameworkPath = @"/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore";
static NSString *const BarTuckConfigurationClassName = @"MBAssessmentModeConfiguration";
static NSString *const BarTuckAssertionClassName = @"MBAssessmentModeAssertion";
static SEL BarTuckConfigurationInit(void) { return @selector(initWithAllowedSystemItems:allowedBundleIdentifiers:); }
static SEL BarTuckActivate(void) { return @selector(activateWithConfiguration:completionHandler:); }
static SEL BarTuckInvalidate(void) { return @selector(invalidate); }

static NSError *BarTuckVisibilityError(NSString *reason) {
    return [NSError errorWithDomain:@"BarTuckNativeMenuBarVisibility"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: reason}];
}

BOOL BarTuckNativeMenuBarVisibilityIsAvailable(void) {
    if (!dlopen(BarTuckFrameworkPath.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL)) {
        return NO;
    }
    Class configuration = NSClassFromString(BarTuckConfigurationClassName);
    Class assertion = NSClassFromString(BarTuckAssertionClassName);
    return configuration && assertion
        && [configuration instancesRespondToSelector:BarTuckConfigurationInit()]
        && [assertion instancesRespondToSelector:BarTuckActivate()]
        && [assertion instancesRespondToSelector:BarTuckInvalidate()];
}

void BarTuckNativeMenuBarVisibilityActivate(
    NSArray<NSNumber *> *allowedSystemItems,
    NSArray<NSString *> *allowedBundleIdentifiers,
    void (^completion)(id _Nullable assertion, NSError *_Nullable error)
) {
    void (^finish)(id, NSError *) = ^(id assertion, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(assertion, error); });
    };
    if (!BarTuckNativeMenuBarVisibilityIsAvailable()) {
        finish(nil, BarTuckVisibilityError(@"Menu bar visibility is unavailable on this macOS"));
        return;
    }
    @try {
        id configuration = ((id (*)(id, SEL, NSArray *, NSArray *))objc_msgSend)(
            [NSClassFromString(BarTuckConfigurationClassName) alloc],
            BarTuckConfigurationInit(),
            [allowedSystemItems copy],
            [allowedBundleIdentifiers copy]
        );
        id assertion = [[NSClassFromString(BarTuckAssertionClassName) alloc] init];
        if (!configuration || !assertion) {
            finish(nil, BarTuckVisibilityError(@"Could not create the menu-bar visibility configuration"));
            return;
        }
        ((void (*)(id, SEL, id, void (^)(NSError *)))objc_msgSend)(
            assertion,
            BarTuckActivate(),
            configuration,
            ^(NSError *error) { finish(error ? nil : assertion, error); }
        );
    } @catch (NSException *exception) {
        finish(nil, BarTuckVisibilityError([NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]));
    }
}

void BarTuckNativeMenuBarVisibilityInvalidate(id assertion) {
    @try {
        if ([assertion respondsToSelector:BarTuckInvalidate()]) {
            ((void (*)(id, SEL))objc_msgSend)(assertion, BarTuckInvalidate());
        }
    } @catch (NSException *exception) {
        NSLog(@"BarTuck menu-bar visibility invalidate raised %@: %@", exception.name, exception.reason);
    }
}
