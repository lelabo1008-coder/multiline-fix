#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <Intents/Intents.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#include <string.h>
#include <stdarg.h>

// DYLD_INTERPOSE macro for pure non-jailbreak C function hooking
#define DYLD_INTERPOSE(_replacement, _replacee) \
__attribute__((used)) static struct { const void *replacement; const void *replacee; } _interpose_##_replacee \
__attribute__((section("__DATA,__interpose"))) = { (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

static NSString *g_teamIDPrefix = nil;
static NSString *g_targetAccessGroup = nil;

// --- Diagnostic log -------------------------------------------------------
// Writes to <Documents>/mlf_log.txt so the log is reachable from the Files app
// (UIFileSharingEnabled is set by run_line.ps1). Rotates (truncates) past 100KB.
// Must never log secrets: callers pass metadata only.
static void mlf_log(NSString *fmt, ...) {
    static __thread BOOL inLog = NO;
    if (inLog) return;
    inLog = YES;
    @autoreleasepool {
        va_list ap;
        va_start(ap, fmt);
        NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
        va_end(ap);
        @synchronized ([NSProcessInfo processInfo]) {
            NSString *docDir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
            if (docDir.length > 0) {
                NSString *path = [docDir stringByAppendingPathComponent:@"mlf_log.txt"];
                NSFileManager *fm = [NSFileManager defaultManager];
                NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
                if (attrs && [attrs[NSFileSize] unsignedLongLongValue] > (100ULL * 1024ULL)) {
                    [fm removeItemAtPath:path error:NULL];
                    attrs = nil;
                }
                static NSDateFormatter *df = nil;
                if (!df) {
                    df = [[NSDateFormatter alloc] init];
                    df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
                }
                NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [df stringFromDate:[NSDate date]], body];
                NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
                if (!attrs) {
                    [data writeToFile:path atomically:NO];
                } else {
                    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
                    if (fh) {
                        @try {
                            [fh seekToEndOfFile];
                            [fh writeData:data];
                        } @finally {
                            [fh closeFile];
                        }
                    }
                }
            }
        }
    }
    inLog = NO;
}

static NSString *getDynamicAccessGroup(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrAccount: @"MultiLineFix_TeamID_Probe",
            (__bridge id)kSecAttrService: @"MultiLineFix_Probe_Service",
            (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
            (__bridge id)kSecReturnAttributes: @YES
        };
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecItemNotFound) {
            NSMutableDictionary *addQuery = [query mutableCopy];
            addQuery[(__bridge id)kSecValueData] = [@"probe" dataUsingEncoding:NSUTF8StringEncoding];
            status = SecItemAdd((__bridge CFDictionaryRef)addQuery, &result);
        }
        if (status == errSecSuccess && result != NULL) {
            NSDictionary *attrs = (__bridge_transfer NSDictionary *)result;
            NSString *ag = attrs[(__bridge id)kSecAttrAccessGroup];
            if ([ag isKindOfClass:[NSString class]] && ag.length > 0) {
                g_targetAccessGroup = [ag copy];
                NSRange dot = [ag rangeOfString:@"."];
                if (dot.location != NSNotFound) {
                    g_teamIDPrefix = [[ag substringToIndex:dot.location + 1] copy];
                }
            }
        }
    });
    return g_targetAccessGroup;
}

static CFDictionaryRef rewriteKeychainDict(CFDictionaryRef dict) {
    if (!dict) return NULL;
    NSMutableDictionary *m = [(__bridge NSDictionary *)dict mutableCopy];
    // Preserve kSecAttrService (PoppiPudding method: never overwrite Service!)
    // Dynamically rewrite kSecAttrAccessGroup if present or needed
    NSString *ag = getDynamicAccessGroup();
    if (ag && m[(__bridge id)kSecAttrAccessGroup]) {
        m[(__bridge id)kSecAttrAccessGroup] = ag;
    }
    // Sideloaded apps have no iCloud keychain entitlement, so a query carrying
    // kSecAttrSynchronizable triggers a sync-access failure (password popup / error).
    // Drop it so the item is stored/queried as a local (non-synchronizable) keychain item.
    [m removeObjectForKey:(__bridge id)kSecAttrSynchronizable];
    return (__bridge_retained CFDictionaryRef)m;
}

// --- Keychain call logging ------------------------------------------------
// Logs only metadata (class / service / access group / presence flags), never
// kSecValueData or other secret payloads.
static NSString *mlf_access_group_str(NSDictionary *d) {
    id ag = d[(__bridge id)kSecAttrAccessGroup];
    if ([ag isKindOfClass:[NSString class]] && [ag length] > 0) return ag;
    return @"(none)";
}

static void mlf_log_keychain_call(NSString *fn, CFDictionaryRef original, CFDictionaryRef rewritten, OSStatus st) {
    NSDictionary *orig = original ? (__bridge NSDictionary *)original : @{};
    NSDictionary *rw = rewritten ? (__bridge NSDictionary *)rewritten : orig;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    BOOL hasPrompt = orig[(__bridge id)kSecUseOperationPrompt] != nil;
#pragma clang diagnostic pop
    BOOL hasAC = orig[(__bridge id)kSecAttrAccessControl] != nil;
    BOOL hasAuthUI = orig[(__bridge id)kSecUseAuthenticationUI] != nil;
    BOOL failed = (st != errSecSuccess && st != errSecItemNotFound);
    if (!failed && !hasPrompt && !hasAC && !hasAuthUI) return;
    id cls = orig[(__bridge id)kSecClass];
    id svc = orig[(__bridge id)kSecAttrService];
    mlf_log(@"%@ st=%ld class=%@ service=%@ ag=%@->%@ hasPrompt=%d hasAC=%d hasAuthUI=%d",
            fn, (long)st,
            [cls isKindOfClass:[NSString class]] ? cls : @"(none)",
            [svc isKindOfClass:[NSString class]] ? svc : @"(none)",
            mlf_access_group_str(orig), mlf_access_group_str(rw),
            hasPrompt ? 1 : 0, hasAC ? 1 : 0, hasAuthUI ? 1 : 0);
}

OSStatus hooked_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    CFDictionaryRef fixed = rewriteKeychainDict(attributes);
    OSStatus st = SecItemAdd(fixed ? fixed : attributes, result);
    mlf_log_keychain_call(@"SecItemAdd", attributes, fixed, st);
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef fixed = rewriteKeychainDict(query);
    OSStatus st = SecItemCopyMatching(fixed ? fixed : query, result);
    mlf_log_keychain_call(@"SecItemCopyMatching", query, fixed, st);
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    CFDictionaryRef fixedQ = rewriteKeychainDict(query);
    CFDictionaryRef fixedA = rewriteKeychainDict(attributesToUpdate);
    OSStatus st = SecItemUpdate(fixedQ ? fixedQ : query, fixedA ? fixedA : attributesToUpdate);
    mlf_log_keychain_call(@"SecItemUpdate", query, fixedQ, st);
    if (fixedQ) CFRelease(fixedQ);
    if (fixedA) CFRelease(fixedA);
    return st;
}

OSStatus hooked_SecItemDelete(CFDictionaryRef query) {
    CFDictionaryRef fixed = rewriteKeychainDict(query);
    OSStatus st = SecItemDelete(fixed ? fixed : query);
    mlf_log_keychain_call(@"SecItemDelete", query, fixed, st);
    if (fixed) CFRelease(fixed);
    return st;
}

DYLD_INTERPOSE(hooked_SecItemAdd, SecItemAdd)
DYLD_INTERPOSE(hooked_SecItemCopyMatching, SecItemCopyMatching)
DYLD_INTERPOSE(hooked_SecItemUpdate, SecItemUpdate)
DYLD_INTERPOSE(hooked_SecItemDelete, SecItemDelete)

// Some code (LINE included) resolves the keychain functions through dlsym instead of
// binding them at launch, which the __interpose section above cannot catch. Interposing
// dlsym itself closes that path. dyld does not interpose calls made from the interposing
// image itself, so the dlsym(handle, symbol) below reaches the real implementation.
void *hooked_dlsym(void *handle, const char *symbol) {
    if (symbol != NULL) {
        if (strcmp(symbol, "SecItemAdd") == 0) {
            return (void *)hooked_SecItemAdd;
        }
        if (strcmp(symbol, "SecItemCopyMatching") == 0) {
            return (void *)hooked_SecItemCopyMatching;
        }
        if (strcmp(symbol, "SecItemUpdate") == 0) {
            return (void *)hooked_SecItemUpdate;
        }
        if (strcmp(symbol, "SecItemDelete") == 0) {
            return (void *)hooked_SecItemDelete;
        }
    }
    return dlsym(handle, symbol);
}

DYLD_INTERPOSE(hooked_dlsym, dlsym)

@interface NSFileManager (MultiLineFix)
@end

@implementation NSFileManager (MultiLineFix)
- (NSURL *)mlf_containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    NSURL *orig = [self mlf_containerURLForSecurityApplicationGroupIdentifier:groupIdentifier];
    if (orig) return orig;

    NSArray<NSURL *> *libs = [self URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask];
    if (libs.count == 0) return nil;

    NSString *safeName = groupIdentifier.length > 0 ? groupIdentifier : @"default.group";
    NSURL *fakeDir = [[libs.firstObject URLByAppendingPathComponent:@"FakeGroupContainers"] URLByAppendingPathComponent:safeName];
    if (![self fileExistsAtPath:fakeDir.path]) {
        [self createDirectoryAtURL:fakeDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return fakeDir;
}
@end

// --- Lazy framework hooks -------------------------------------------------
// StoreKit, LocalAuthentication and AuthenticationServices are not linked by this
// dylib and may only be loaded after launch (LINE pulls them in lazily), so every
// replacement lives in an NSObject category and is swizzled onto the real class by
// selector name via NSClassFromString + objc runtime only.

@interface NSObject (MultiLineFixPaymentQueue)
@end

@implementation NSObject (MultiLineFixPaymentQueue)
// Restoring purchases on a sideloaded bundle raises the App Store sign-in prompt.
// Log and drop the request; LINE keeps running without it.
- (void)mlf_restoreCompletedTransactions {
    mlf_log(@"BLOCKED SKPaymentQueue restore");
}

- (void)mlf_restoreCompletedTransactionsWithApplicationUsername:(id)username {
    mlf_log(@"BLOCKED SKPaymentQueue restore");
}

// Observing the queue is harmless (no prompt) and needed for normal revenue flows,
// so only log it and pass through to the original implementation.
- (void)mlf_addTransactionObserver:(id)observer {
    mlf_log(@"SKPaymentQueue addTransactionObserver");
    ((void (*)(id, SEL, id))objc_msgSend)(self, @selector(mlf_addTransactionObserver:), observer);
}
@end

@interface NSObject (MultiLineFixLocalAuth)
@end

@implementation NSObject (MultiLineFixLocalAuth)
- (void)mlf_evaluatePolicy:(long)policy localizedReason:(id)reason reply:(id)reply {
    mlf_log(@"LAContext evaluatePolicy reason=%@", [reason isKindOfClass:[NSString class]] ? reason : @"(none)");
    ((void (*)(id, SEL, long, id, id))objc_msgSend)(self, @selector(mlf_evaluatePolicy:localizedReason:reply:), policy, reason, reply);
}
@end

@interface NSObject (MultiLineFixAppleSignIn)
@end

@implementation NSObject (MultiLineFixAppleSignIn)
- (void)mlf_performRequests {
    mlf_log(@"ASAuthorizationController performRequests");
    ((void (*)(id, SEL))objc_msgSend)(self, @selector(mlf_performRequests));
}
@end

// Duplicate-swizzle guards, one per framework hook.
static BOOL g_paymentQueueHooked = NO;
static BOOL g_localAuthHooked = NO;
static BOOL g_appleSignInHooked = NO;

static void mlf_swizzleIfNeeded(NSString *className, NSString *replacementName, BOOL *flag) {
    if (*flag) return;
    Class cls = NSClassFromString(className);
    if (!cls) return;
    SEL originalSel = NSSelectorFromString(replacementName);
    // The replacement also uses the mlf_ selector name; strip the prefix to get the original.
    NSString *origName = [replacementName hasPrefix:@"mlf_"] ? [replacementName substringFromIndex:4] : replacementName;
    SEL realSel = NSSelectorFromString(origName);
    Method r1 = class_getInstanceMethod(cls, realSel);
    Method r2 = class_getInstanceMethod(cls, originalSel);
    if (r1 && r2) {
        method_exchangeImplementations(r1, r2);
        *flag = YES;
    }
}

static void hookLazyFrameworksIfNeeded(void) {
    @synchronized([NSProcessInfo processInfo]) {
        if (!g_paymentQueueHooked) {
            Class pq = NSClassFromString(@"SKPaymentQueue");
            if (pq) {
                BOOL hookedAll = YES;
                Method a1 = class_getInstanceMethod(pq, @selector(restoreCompletedTransactions));
                Method a2 = class_getInstanceMethod(pq, NSSelectorFromString(@"mlf_restoreCompletedTransactions"));
                if (a1 && a2) method_exchangeImplementations(a1, a2); else hookedAll = NO;

                SEL uSel = NSSelectorFromString(@"restoreCompletedTransactionsWithApplicationUsername:");
                Method b1 = class_getInstanceMethod(pq, uSel);
                Method b2 = class_getInstanceMethod(pq, NSSelectorFromString(@"mlf_restoreCompletedTransactionsWithApplicationUsername:"));
                if (b1 && b2) method_exchangeImplementations(b1, b2);

                Method c1 = class_getInstanceMethod(pq, @selector(addTransactionObserver:));
                Method c2 = class_getInstanceMethod(pq, NSSelectorFromString(@"mlf_addTransactionObserver:"));
                if (c1 && c2) method_exchangeImplementations(c1, c2);

                if (hookedAll) g_paymentQueueHooked = YES;
            }
        }
        if (!g_localAuthHooked) {
            mlf_swizzleIfNeeded(@"LAContext", @"mlf_evaluatePolicy:localizedReason:reply:", &g_localAuthHooked);
        }
        if (!g_appleSignInHooked) {
            mlf_swizzleIfNeeded(@"ASAuthorizationController", @"mlf_performRequests", &g_appleSignInHooked);
        }
    }
}

// A later dlopen (StoreKit / LocalAuthentication / AuthenticationServices) is the other
// way the classes arrive. dyld does not interpose calls made from the interposing image
// itself, so the dlopen below is the real one.
void *hooked_dlopen(const char *path, int mode) {
    void *res = dlopen(path, mode);
    if (res) {
        hookLazyFrameworksIfNeeded();
    }
    return res;
}

DYLD_INTERPOSE(hooked_dlopen, dlopen)

@interface INVocabulary (MultiLineFix)
@end

@implementation INVocabulary (MultiLineFix)
- (void)mlf_setVocabularyStrings:(NSOrderedSet<NSString *> *)vocabulary ofType:(INVocabularyStringType)type {
    // Prevent Siri vocabulary crash on sideloaded bundle
}
@end

__attribute__((constructor))
static void MultiLineFixInit(void) {
    // Initialize dynamic TeamID access group probe and open the diagnostic log.
    getDynamicAccessGroup();
    mlf_log(@"=== LAUNCH bundle=%@ ag=%@ ===", [[NSBundle mainBundle] bundleIdentifier], getDynamicAccessGroup());

    // Swizzle NSFileManager containerURLForSecurityApplicationGroupIdentifier:
    Class fmClass = [NSFileManager class];
    Method m1 = class_getInstanceMethod(fmClass, @selector(containerURLForSecurityApplicationGroupIdentifier:));
    Method m2 = class_getInstanceMethod(fmClass, @selector(mlf_containerURLForSecurityApplicationGroupIdentifier:));
    if (m1 && m2) method_exchangeImplementations(m1, m2);

    // Hook lazily loaded StoreKit / LocalAuthentication / AuthenticationServices.
    // Try now, then again on later dlopen and on app lifecycle events in case a
    // framework is only loaded after launch.
    hookLazyFrameworksIfNeeded();
    {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        void (^relaunchHookBlock)(NSNotification *) = ^(NSNotification *note) {
            hookLazyFrameworksIfNeeded();
        };
        [nc addObserverForName:@"UIApplicationDidFinishLaunchingNotification"
                        object:nil
                         queue:nil
                    usingBlock:relaunchHookBlock];
        [nc addObserverForName:@"UIApplicationDidBecomeActiveNotification"
                        object:nil
                         queue:nil
                    usingBlock:relaunchHookBlock];
    }

    // Swizzle INVocabulary setVocabularyStrings:ofType:
    Class invClass = [INVocabulary class];
    if (invClass) {
        Method s1 = class_getInstanceMethod(invClass, @selector(setVocabularyStrings:ofType:));
        Method s2 = class_getInstanceMethod(invClass, @selector(mlf_setVocabularyStrings:ofType:));
        if (s1 && s2) method_exchangeImplementations(s1, s2);
    }
}
