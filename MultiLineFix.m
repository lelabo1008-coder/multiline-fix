#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <Intents/Intents.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#include <string.h>

// DYLD_INTERPOSE macro for pure non-jailbreak C function hooking
#define DYLD_INTERPOSE(_replacement, _replacee) \
__attribute__((used)) static struct { const void *replacement; const void *replacee; } _interpose_##_replacee \
__attribute__((section("__DATA,__interpose"))) = { (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

static NSString *g_teamIDPrefix = nil;
static NSString *g_targetAccessGroup = nil;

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

OSStatus hooked_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    CFDictionaryRef fixed = rewriteKeychainDict(attributes);
    OSStatus st = SecItemAdd(fixed ? fixed : attributes, result);
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef fixed = rewriteKeychainDict(query);
    OSStatus st = SecItemCopyMatching(fixed ? fixed : query, result);
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    CFDictionaryRef fixedQ = rewriteKeychainDict(query);
    CFDictionaryRef fixedA = rewriteKeychainDict(attributesToUpdate);
    OSStatus st = SecItemUpdate(fixedQ ? fixedQ : query, fixedA ? fixedA : attributesToUpdate);
    if (fixedQ) CFRelease(fixedQ);
    if (fixedA) CFRelease(fixedA);
    return st;
}

OSStatus hooked_SecItemDelete(CFDictionaryRef query) {
    CFDictionaryRef fixed = rewriteKeychainDict(query);
    OSStatus st = SecItemDelete(fixed ? fixed : query);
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

@interface NSObject (MultiLineFixStoreKit)
@end

@implementation NSObject (MultiLineFixStoreKit)
// Replacement for -[SKReceiptRefreshRequest start]. The original asks the system for a
// fresh App Store receipt, which on a sideloaded bundle shows the "Enter password for
// 'LINE{N}'" sign-in prompt. Answer the request as failed instead so LINE carries on
// without the popup. The isKindOfClass guard keeps other SKRequest subclasses (such as
// SKProductsRequest) on their real -start.
- (void)mlf_receiptStart {
    Class receiptCls = NSClassFromString(@"SKReceiptRefreshRequest");
    if (receiptCls && [self isKindOfClass:receiptCls]) {
        id del = nil;
        if ([self respondsToSelector:@selector(delegate)]) {
            del = ((id (*)(id, SEL))objc_msgSend)(self, @selector(delegate));
        }
        if (del && [del respondsToSelector:@selector(request:didFailWithError:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSError *err = [NSError errorWithDomain:@"SKErrorDomain" code:0 userInfo:nil];
                ((void (*)(id, SEL, id, id))objc_msgSend)(del, @selector(request:didFailWithError:), self, err);
            });
        }
        return;
    }
    // Not a receipt refresh request: call through to the original -start.
    [self mlf_receiptStart];
}
@end

// StoreKit is not linked by this dylib and may only be loaded later (LINE pulls it in
// lazily), so the receipt swizzle is deferred: it runs once, whenever the class first
// becomes resolvable.
static BOOL g_storeKitHooked = NO;

static void hookStoreKitIfNeeded(void) {
    @synchronized([NSProcessInfo processInfo]) {
        if (g_storeKitHooked) return;
        Class skClass = NSClassFromString(@"SKReceiptRefreshRequest");
        if (!skClass) return;
        Method r1 = class_getInstanceMethod(skClass, @selector(start));
        Method r2 = class_getInstanceMethod(skClass, @selector(mlf_receiptStart));
        if (r1 && r2) {
            method_exchangeImplementations(r1, r2);
            g_storeKitHooked = YES;
        }
    }
}

// A later dlopen (StoreKit/MobileStore) is the other way the class arrives. dyld does not
// interpose calls made from the interposing image itself, so the dlopen below is the real
// one.
void *hooked_dlopen(const char *path, int mode) {
    void *res = dlopen(path, mode);
    if (res && !g_storeKitHooked) {
        hookStoreKitIfNeeded();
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
    // Initialize dynamic TeamID access group probe
    getDynamicAccessGroup();

    // Swizzle NSFileManager containerURLForSecurityApplicationGroupIdentifier:
    Class fmClass = [NSFileManager class];
    Method m1 = class_getInstanceMethod(fmClass, @selector(containerURLForSecurityApplicationGroupIdentifier:));
    Method m2 = class_getInstanceMethod(fmClass, @selector(mlf_containerURLForSecurityApplicationGroupIdentifier:));
    if (m1 && m2) method_exchangeImplementations(m1, m2);

    // Swizzle SKReceiptRefreshRequest -start so the receipt refresh prompt never appears.
    // Try now, then again on later dlopen and app lifecycle events in case StoreKit is
    // only loaded after launch.
    hookStoreKitIfNeeded();
    {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        void (^relaunchHookBlock)(NSNotification *) = ^(NSNotification *note) {
            hookStoreKitIfNeeded();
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
