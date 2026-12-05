#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <Intents/Intents.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#include <string.h>
#include <stdarg.h>

// DYLD_INTERPOSE macro for pure non-jailbreak C function hooking
#define DYLD_INTERPOSE(_replacement, _replacee) \
__attribute__((used)) static struct { const void *replacement; const void *replacee; } _interpose_##_replacee \
__attribute__((section("__DATA,__interpose"))) = { (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

// Access group resolved once at launch.
//   g_baseAccessGroup   : whatever an unlabelled probe landed in (e.g. "M8CVQK8GFR.*")
//   g_targetAccessGroup : the group every keychain call is rewritten to
//   g_agIsWildcard      : g_targetAccessGroup still carries the "*" pattern, so it can only
//                         replace an explicit group, never be filled in for a new search
static NSString *g_teamIDPrefix = nil;
static NSString *g_baseAccessGroup = nil;
static NSString *g_targetAccessGroup = nil;
static BOOL g_agIsWildcard = NO;
static BOOL g_specificAGConfirmed = NO;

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

// --- LINE internal URL scheme redirection ---------------------------------
// run_line.ps1 renames the app's own "line" schemes in Info.plist so several copies can
// live side by side: line -> line2, line-lmtg -> line-lmtg2, lineauth2 -> lineauth22.
// LINE's own code still asks for "line://...", and the bare schemes are no longer in
// CFBundleURLTypes / LSApplicationQueriesSchemes, so canOpenURL: answers NO and the
// sticker / theme / official-account buttons on the home tab do nothing. Read which
// schemes this build actually registered and point the outgoing URLs at them.
static NSString *g_myLineScheme = nil;       // line<N>
static NSString *g_myLineLmtgScheme = nil;   // line-lmtg<N>
static NSString *g_myLineAuthScheme = nil;   // lineauth2<N>
static BOOL g_lineSchemesResolved = NO;

static void mlf_resolveLineSchemes(void) {
    if (g_lineSchemesResolved) return;
    g_lineSchemesResolved = YES;

    id types = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleURLTypes"];
    if (![types isKindOfClass:[NSArray class]]) {
        mlf_log(@"URLSCHEME no CFBundleURLTypes");
        return;
    }
    for (id type in (NSArray *)types) {
        if (![type isKindOfClass:[NSDictionary class]]) continue;
        id schemes = ((NSDictionary *)type)[@"CFBundleURLSchemes"];
        if (![schemes isKindOfClass:[NSArray class]]) continue;
        for (id item in (NSArray *)schemes) {
            if (![item isKindOfClass:[NSString class]]) continue;
            NSString *scheme = [(NSString *)item lowercaseString];
            if (scheme.length == 0) continue;
            if ([scheme hasPrefix:@"line-lmtg"]) {
                if (!g_myLineLmtgScheme) g_myLineLmtgScheme = [scheme copy];
            } else if ([scheme hasPrefix:@"lineauth2"]) {
                if (!g_myLineAuthScheme) g_myLineAuthScheme = [scheme copy];
            } else if ([scheme hasPrefix:@"line"]) {
                // Only the copy marker counts: line2, line3, line100. A bare "line" is
                // the original app, and anything else (line3rdp...) needs no redirect.
                NSString *rest = [scheme substringFromIndex:4];
                if (rest.length == 0) continue;
                BOOL allDigits = YES;
                for (NSUInteger i = 0; i < rest.length; i++) {
                    unichar c = [rest characterAtIndex:i];
                    if (c < '0' || c > '9') { allDigits = NO; break; }
                }
                if (allDigits && !g_myLineScheme) g_myLineScheme = [scheme copy];
            }
        }
    }
    mlf_log(@"URLSCHEME line=%@ lmtg=%@ auth=%@",
            g_myLineScheme ?: @"(none)",
            g_myLineLmtgScheme ?: @"(none)",
            g_myLineAuthScheme ?: @"(none)");
}

// Returns url untouched unless it carries one of the bare LINE schemes this build had
// to rename, in which case the scheme is swapped for the registered one.
static NSURL *rewriteLineURL(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) return url;
    mlf_resolveLineSchemes();

    NSString *scheme = [[url scheme] lowercaseString];
    if (scheme.length == 0) return url;

    NSString *target = nil;
    if ([scheme isEqualToString:@"line"]) {
        target = g_myLineScheme;
    } else if ([scheme isEqualToString:@"line-lmtg"]) {
        target = g_myLineLmtgScheme;
    } else if ([scheme isEqualToString:@"lineauth2"]) {
        target = g_myLineAuthScheme;
    }
    if (target.length == 0 || [target isEqualToString:scheme]) return url;

    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (components) {
        components.scheme = target;
        NSURL *rewritten = [components URL];
        if (rewritten) {
            mlf_log(@"URLREWRITE %@:// -> %@://", scheme, target);
            return rewritten;
        }
    }
    // NSURLComponents rejects a few odd strings; splice the scheme by hand then.
    NSString *absolute = [url absoluteString];
    NSRange colon = [absolute rangeOfString:@":"];
    if (colon.location != NSNotFound) {
        NSString *spliced = [[target stringByAppendingString:@":"]
                             stringByAppendingString:[absolute substringFromIndex:NSMaxRange(colon)]];
        NSURL *fallback = [NSURL URLWithString:spliced];
        if (fallback) {
            mlf_log(@"URLREWRITE %@:// -> %@:// (fallback)", scheme, target);
            return fallback;
        }
    }
    return url;
}

// UIApplication is reached through NSClassFromString so this dylib needs no UIKit link.
static IMP g_origCanOpenURL = NULL;
static IMP g_origOpenURL = NULL;
static IMP g_origOpenURLWithOptions = NULL;
static BOOL g_urlHooksInstalled = NO;

static void mlf_installURLHooks(void) {
    if (g_urlHooksInstalled) return;
    Class appClass = NSClassFromString(@"UIApplication");
    if (!appClass) {
        // UIKit is linked by the main binary, so this is only a timing guard; the
        // launch notification retries once.
        mlf_log(@"URLHOOK UIApplication not loaded yet");
        return;
    }

    SEL canOpenSel = NSSelectorFromString(@"canOpenURL:");
    Method canOpen = class_getInstanceMethod(appClass, canOpenSel);
    if (canOpen) {
        IMP replacement = imp_implementationWithBlock(^BOOL(id app, NSURL *url) {
            NSURL *rewritten = rewriteLineURL(url);
            IMP original = g_origCanOpenURL;
            if (!original) return NO;
            return ((BOOL (*)(id, SEL, NSURL *))original)(app, canOpenSel, rewritten);
        });
        g_origCanOpenURL = method_setImplementation(canOpen, replacement);
    }

    SEL openSel = NSSelectorFromString(@"openURL:");
    Method open = class_getInstanceMethod(appClass, openSel);
    if (open) {
        IMP replacement = imp_implementationWithBlock(^BOOL(id app, NSURL *url) {
            NSURL *rewritten = rewriteLineURL(url);
            IMP original = g_origOpenURL;
            if (!original) return NO;
            return ((BOOL (*)(id, SEL, NSURL *))original)(app, openSel, rewritten);
        });
        g_origOpenURL = method_setImplementation(open, replacement);
    }

    SEL openOptionsSel = NSSelectorFromString(@"openURL:options:completionHandler:");
    Method openOptions = class_getInstanceMethod(appClass, openOptionsSel);
    if (openOptions) {
        IMP replacement = imp_implementationWithBlock(^void(id app, NSURL *url, NSDictionary *options, void (^completion)(BOOL)) {
            NSURL *rewritten = rewriteLineURL(url);
            IMP original = g_origOpenURLWithOptions;
            if (!original) {
                if (completion) completion(NO);
                return;
            }
            ((void (*)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL)))original)(app, openOptionsSel, rewritten, options, completion);
        });
        g_origOpenURLWithOptions = method_setImplementation(openOptions, replacement);
    }

    g_urlHooksInstalled = YES;
    mlf_log(@"URLHOOK installed canOpenURL=%d openURL=%d openURL:options:=%d",
            g_origCanOpenURL != NULL ? 1 : 0,
            g_origOpenURL != NULL ? 1 : 0,
            g_origOpenURLWithOptions != NULL ? 1 : 0);
}

// --- Access group discovery ----------------------------------------------
// Two probes are used. The first one asks for nothing in particular and reports the
// group the profile grants by default; on a wildcard profile ("TEAMID.*") that value
// is a pattern, which means every LINE copy shares one keychain drawer. The second
// probe asks for the concrete "<team>.<bundle id>" group of this app; when the profile
// allows it, SecItemAdd succeeds and the copies get physically separate drawers.

static NSMutableDictionary *mlf_probeQuery(NSString *account, NSString *service, NSString *accessGroup) {
    NSMutableDictionary *q = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
        (__bridge id)kSecReturnAttributes: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    } mutableCopy];
    if (accessGroup.length > 0) {
        q[(__bridge id)kSecAttrAccessGroup] = accessGroup;
    }
    return q;
}

// Returns the access group the probe item actually carries, or nil when it is absent.
static NSString *mlf_probeReadAG(NSString *account, NSString *service, NSString *accessGroup) {
    NSDictionary *q = mlf_probeQuery(account, service, accessGroup);
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &result);
    NSString *ag = nil;
    if (st == errSecSuccess && result != NULL) {
        NSDictionary *attributes = (__bridge_transfer NSDictionary *)result;
        id value = attributes[(__bridge id)kSecAttrAccessGroup];
        if ([value isKindOfClass:[NSString class]] && [value length] > 0) {
            ag = [value copy];
        }
    } else if (result != NULL) {
        CFRelease(result);
    }
    return ag;
}

// Writes the probe item for the given group. errSecDuplicateItem means the group is
// usable too (an earlier launch already stored the probe there).
static OSStatus mlf_probeWrite(NSString *account, NSString *service, NSString *accessGroup) {
    NSMutableDictionary *attributes = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock
    } mutableCopy];
    if (accessGroup.length > 0) {
        attributes[(__bridge id)kSecAttrAccessGroup] = accessGroup;
    }
    attributes[(__bridge id)kSecValueData] = [@"mlf-probe" dataUsingEncoding:NSUTF8StringEncoding];
    OSStatus st = SecItemAdd((__bridge CFDictionaryRef)attributes, NULL);
    if (st == errSecDuplicateItem) st = errSecSuccess;
    return st;
}

// Reads (or creates then reads) a probe item and returns the group it landed in.
static NSString *mlf_probeAccessGroup(NSString *account, NSString *service, NSString *requestedAG, OSStatus *outStatus) {
    NSString *ag = mlf_probeReadAG(account, service, requestedAG);
    OSStatus st = errSecSuccess;
    if (!ag) {
        st = mlf_probeWrite(account, service, requestedAG);
        if (st == errSecSuccess) {
            ag = mlf_probeReadAG(account, service, requestedAG);
            if (!ag) {
                // The item was created and the group was accepted; a read-back that is
                // not available yet still lets us trust the group we asked for.
                ag = requestedAG;
            }
        }
    }
    if (outStatus) *outStatus = st;
    return ag;
}

static NSString *getDynamicAccessGroup(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        OSStatus baseStatus = errSecSuccess;
        NSString *baseAG = mlf_probeAccessGroup(@"MultiLineFix_TeamID_Probe",
                                                @"MultiLineFix_Probe_Service",
                                                nil, &baseStatus);
        if (baseAG.length == 0) {
            mlf_log(@"AG_PROBE base failed st=%ld", (long)baseStatus);
            return;
        }
        g_baseAccessGroup = [baseAG copy];

        NSRange dot = [baseAG rangeOfString:@"."];
        if (dot.location != NSNotFound) {
            g_teamIDPrefix = [[baseAG substringToIndex:dot.location + 1] copy];
        }

        if ([baseAG hasSuffix:@".*"] && g_teamIDPrefix.length > 0) {
            NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
            if (bundleID.length > 0) {
                NSString *specificAG = [g_teamIDPrefix stringByAppendingString:bundleID];
                OSStatus specificStatus = errSecSuccess;
                NSString *landedAG = mlf_probeAccessGroup(@"MultiLineFix_AG_Probe",
                                                          @"MultiLineFix_AG_Probe_Service",
                                                          specificAG, &specificStatus);
                if (landedAG.length > 0) {
                    g_targetAccessGroup = [landedAG copy];
                    g_agIsWildcard = NO;
                    g_specificAGConfirmed = YES;
                    mlf_log(@"AG_PROBE base=%@ specific=%@ landed=%@ st=%ld OK",
                            baseAG, specificAG, landedAG, (long)specificStatus);
                } else {
                    g_targetAccessGroup = [baseAG copy];
                    g_agIsWildcard = YES;
                    g_specificAGConfirmed = NO;
                    mlf_log(@"AG_PROBE base=%@ specific=%@ st=%ld FAILED fallback=base",
                            baseAG, specificAG, (long)specificStatus);
                }
            }
        }

        if (g_targetAccessGroup.length == 0) {
            g_targetAccessGroup = [baseAG copy];
            g_agIsWildcard = [baseAG hasSuffix:@".*"];
        }
        mlf_log(@"AG_CHOSEN ag=%@ wildcard=%d specific=%d",
                g_targetAccessGroup, g_agIsWildcard ? 1 : 0, g_specificAGConfirmed ? 1 : 0);
    });
    return g_targetAccessGroup;
}

// --- Keychain dictionary rewriting ---------------------------------------
// isQuery       : the dictionary is a search query (CopyMatching/Update query/Delete)
// allowAGInsert : the access group may be filled in when the caller left it out
//                 (search query, or the attributes handed to SecItemAdd)
// outAddedSkip  : set when kSecUseAuthenticationUISkip was added, so the caller can
//                 retry without it if the platform rejects the key
static CFDictionaryRef rewriteKeychainDict(CFDictionaryRef dict, BOOL isQuery, BOOL allowAGInsert, BOOL *outAddedSkip) {
    if (outAddedSkip) *outAddedSkip = NO;
    if (!dict) return NULL;
    NSMutableDictionary *m = [(__bridge NSDictionary *)dict mutableCopy];

    // Isolation: point every call at this app's own drawer. A concrete group is written
    // in even when the caller left kSecAttrAccessGroup out, so a bare
    // "class=genp, service=(none)" search can no longer reach another copy's items.
    // A wildcard pattern cannot be used to store items, so in that fallback only an
    // explicit group is replaced (previous behaviour).
    NSString *ag = getDynamicAccessGroup();
    if (ag.length > 0) {
        id existing = m[(__bridge id)kSecAttrAccessGroup];
        if (!g_agIsWildcard) {
            if (allowAGInsert || existing != nil) {
                m[(__bridge id)kSecAttrAccessGroup] = ag;
            }
        } else if (existing != nil) {
            m[(__bridge id)kSecAttrAccessGroup] = ag;
        }
    }

    // Safety net against the "암호 입력" prompt: when the caller asked for no prompt,
    // no access control and no authentication UI policy, skip items that would need
    // interactive authentication instead of letting the system raise the dialog.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    BOOL hasPrompt = m[(__bridge id)kSecUseOperationPrompt] != nil;
#pragma clang diagnostic pop
    BOOL hasAC = m[(__bridge id)kSecAttrAccessControl] != nil;
    BOOL hasAuthUI = m[(__bridge id)kSecUseAuthenticationUI] != nil;
    if (isQuery && !hasPrompt && !hasAC && !hasAuthUI) {
        m[(__bridge id)kSecUseAuthenticationUI] = (__bridge id)kSecUseAuthenticationUISkip;
        if (outAddedSkip) *outAddedSkip = YES;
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
    CFDictionaryRef fixed = rewriteKeychainDict(attributes, NO, YES, NULL);
    OSStatus st = SecItemAdd(fixed ? fixed : attributes, result);
    mlf_log_keychain_call(@"SecItemAdd", attributes, fixed, st);
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    BOOL addedSkip = NO;
    CFDictionaryRef fixed = rewriteKeychainDict(query, YES, YES, &addedSkip);
    OSStatus st = SecItemCopyMatching(fixed ? fixed : query, result);
    if (st == errSecParam && addedSkip && (result == NULL || *result == NULL)) {
        // Never let the extra key itself break a lookup.
        CFDictionaryRef retry = rewriteKeychainDict(query, NO, YES, NULL);
        st = SecItemCopyMatching(retry ? retry : query, result);
        mlf_log(@"SecItemCopyMatching retry without auth UI skip st=%ld", (long)st);
        if (retry) CFRelease(retry);
    }
    mlf_log_keychain_call(@"SecItemCopyMatching", query, fixed, st);
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    BOOL addedSkip = NO;
    CFDictionaryRef fixedQ = rewriteKeychainDict(query, YES, YES, &addedSkip);
    CFDictionaryRef fixedA = rewriteKeychainDict(attributesToUpdate, NO, NO, NULL);
    OSStatus st = SecItemUpdate(fixedQ ? fixedQ : query, fixedA ? fixedA : attributesToUpdate);
    if (st == errSecParam && addedSkip) {
        // kSecUseAuthenticationUISkip is documented for matching only; if this OS
        // rejects it here, run the update exactly as before rather than fail it.
        CFDictionaryRef retryQ = rewriteKeychainDict(query, NO, YES, NULL);
        st = SecItemUpdate(retryQ ? retryQ : query, fixedA ? fixedA : attributesToUpdate);
        mlf_log(@"SecItemUpdate retry without auth UI skip st=%ld", (long)st);
        if (retryQ) CFRelease(retryQ);
    }
    mlf_log_keychain_call(@"SecItemUpdate", query, fixedQ, st);
    if (fixedQ) CFRelease(fixedQ);
    if (fixedA) CFRelease(fixedA);
    return st;
}

OSStatus hooked_SecItemDelete(CFDictionaryRef query) {
    BOOL addedSkip = NO;
    CFDictionaryRef fixed = rewriteKeychainDict(query, YES, YES, &addedSkip);
    OSStatus st = SecItemDelete(fixed ? fixed : query);
    if (st == errSecParam && addedSkip) {
        CFDictionaryRef retry = rewriteKeychainDict(query, NO, YES, NULL);
        st = SecItemDelete(retry ? retry : query);
        mlf_log(@"SecItemDelete retry without auth UI skip st=%ld", (long)st);
        if (retry) CFRelease(retry);
    }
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

@interface INVocabulary (MultiLineFix)
@end

@implementation INVocabulary (MultiLineFix)
- (void)mlf_setVocabularyStrings:(NSOrderedSet<NSString *> *)vocabulary ofType:(INVocabularyStringType)type {
    // Prevent Siri vocabulary crash on sideloaded bundle
}
@end

__attribute__((constructor))
static void MultiLineFixInit(void) {
    // Resolve this app's keychain drawer before anything else and open the log.
    getDynamicAccessGroup();
    mlf_log(@"=== LAUNCH bundle=%@ ag=%@ ===", [[NSBundle mainBundle] bundleIdentifier], getDynamicAccessGroup());

    // LINE's sticker / theme / official-account deep links keep using line://, which
    // this build no longer registers; point them at the renamed schemes.
    mlf_resolveLineSchemes();
    mlf_installURLHooks();
    [[NSNotificationCenter defaultCenter] addObserverForName:@"UIApplicationDidFinishLaunchingNotification"
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(NSNotification *note) {
        if (!g_lineSchemesResolved) mlf_resolveLineSchemes();
        mlf_installURLHooks();
    }];

    // Swizzle NSFileManager containerURLForSecurityApplicationGroupIdentifier:
    Class fmClass = [NSFileManager class];
    Method m1 = class_getInstanceMethod(fmClass, @selector(containerURLForSecurityApplicationGroupIdentifier:));
    Method m2 = class_getInstanceMethod(fmClass, @selector(mlf_containerURLForSecurityApplicationGroupIdentifier:));
    if (m1 && m2) method_exchangeImplementations(m1, m2);

    // Swizzle INVocabulary setVocabularyStrings:ofType:
    Class invClass = [INVocabulary class];
    if (invClass) {
        Method s1 = class_getInstanceMethod(invClass, @selector(setVocabularyStrings:ofType:));
        Method s2 = class_getInstanceMethod(invClass, @selector(mlf_setVocabularyStrings:ofType:));
        if (s1 && s2) method_exchangeImplementations(s1, s2);
    }
}
