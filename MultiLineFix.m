#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <Intents/Intents.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#include <string.h>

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
    if (![types isKindOfClass:[NSArray class]]) return;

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
        if (rewritten) return rewritten;
    }
    // NSURLComponents rejects a few odd strings; splice the scheme by hand then.
    NSString *absolute = [url absoluteString];
    NSRange colon = [absolute rangeOfString:@":"];
    if (colon.location != NSNotFound) {
        NSString *spliced = [[target stringByAppendingString:@":"]
                             stringByAppendingString:[absolute substringFromIndex:NSMaxRange(colon)]];
        NSURL *fallback = [NSURL URLWithString:spliced];
        if (fallback) return fallback;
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
    // UIKit is linked by the main binary, so a missing class is only a timing guard;
    // the launch notification retries once.
    if (!appClass) return;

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
static NSString *mlf_probeAccessGroup(NSString *account, NSString *service, NSString *requestedAG) {
    NSString *ag = mlf_probeReadAG(account, service, requestedAG);
    if (!ag) {
        OSStatus st = mlf_probeWrite(account, service, requestedAG);
        if (st == errSecSuccess) {
            ag = mlf_probeReadAG(account, service, requestedAG);
            if (!ag) {
                // The item was created and the group was accepted; a read-back that is
                // not available yet still lets us trust the group we asked for.
                ag = requestedAG;
            }
        }
    }
    return ag;
}

static NSString *getDynamicAccessGroup(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *baseAG = mlf_probeAccessGroup(@"MultiLineFix_TeamID_Probe",
                                                @"MultiLineFix_Probe_Service",
                                                nil);
        if (baseAG.length == 0) return;
        g_baseAccessGroup = [baseAG copy];

        NSRange dot = [baseAG rangeOfString:@"."];
        if (dot.location != NSNotFound) {
            g_teamIDPrefix = [[baseAG substringToIndex:dot.location + 1] copy];
        }

        if ([baseAG hasSuffix:@".*"] && g_teamIDPrefix.length > 0) {
            NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
            if (bundleID.length > 0) {
                NSString *specificAG = [g_teamIDPrefix stringByAppendingString:bundleID];
                NSString *landedAG = mlf_probeAccessGroup(@"MultiLineFix_AG_Probe",
                                                          @"MultiLineFix_AG_Probe_Service",
                                                          specificAG);
                if (landedAG.length > 0) {
                    g_targetAccessGroup = [landedAG copy];
                    g_agIsWildcard = NO;
                    g_specificAGConfirmed = YES;
                } else {
                    g_targetAccessGroup = [baseAG copy];
                    g_agIsWildcard = YES;
                    g_specificAGConfirmed = NO;
                }
            }
        }

        if (g_targetAccessGroup.length == 0) {
            g_targetAccessGroup = [baseAG copy];
            g_agIsWildcard = [baseAG hasSuffix:@".*"];
        }
    });
    return g_targetAccessGroup;
}

// --- Item-name namespace --------------------------------------------------
// The access-group split above needs the profile to grant "TEAMID.<bundle id>". When it
// only grants the wildcard drawer ("TEAMID.*"), every LINE copy still ends up in one
// physical drawer, and the item name is the only thing left that can keep them apart.
// So every generic-password item is stored under "mlf.<bundle id>::<service>":
// LINE2 asking for its own service name addresses "mlf.jp.naver.line2::<service>", which
// no other copy's add, read, update or delete can match - whatever certificate the build
// is signed with and whichever drawer it lands in.
static NSString *g_serviceNamespace = nil;

static NSString *mlf_serviceNamespace(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
        if (bundleID.length == 0) bundleID = @"unknown.bundle";
        g_serviceNamespace = [[NSString alloc] initWithFormat:@"mlf.%@::", bundleID];
    });
    return g_serviceNamespace;
}

// nil means "no class given". The other classes (key / certificate / identity) reject
// kSecAttrService with errSecParam, so those dictionaries are left untouched.
static BOOL mlf_isGenericPasswordClass(id cls) {
    if (cls == nil) return YES;
    if (![cls isKindOfClass:[NSString class]]) return NO;
    return [(NSString *)cls isEqualToString:(__bridge NSString *)kSecClassGenericPassword];
}

// Rewrites kSecAttrService to this copy's namespace. Returns YES when a name had to be
// filled in because the caller named none, so the caller can retry without it if the OS
// rejects the key.
static BOOL mlf_namespaceService(NSMutableDictionary *m, BOOL isQuery, BOOL allowInsert) {
    if (!mlf_isGenericPasswordClass(m[(__bridge id)kSecClass])) return NO;

    NSString *space = mlf_serviceNamespace();
    if (space.length == 0) return NO;

    id service = m[(__bridge id)kSecAttrService];
    if (service != nil) {
        if (![service isKindOfClass:[NSString class]]) return NO;
        NSString *name = (NSString *)service;
        if ([name hasPrefix:space]) return NO;          // already this copy's item
        m[(__bridge id)kSecAttrService] = [space stringByAppendingString:name];
        return NO;
    }

    // No service named: a search, update query or add still has to land on this copy's
    // own slot and never on a bare/shared one. Callers that name no service all share
    // the single "__default__" name, which the namespace keeps apart as well.
    if (!isQuery && !allowInsert) return NO;
    m[(__bridge id)kSecAttrService] = [space stringByAppendingString:@"__default__"];
    return YES;
}

// --- hidetalk signing-probe passthrough -----------------------------------
// hidetalk (KakaoTalkCustomizer.dylib, "svc.portable_keychain") proves at launch that a
// keychain item it adds lands in the access group it asked for: it hands SecItemAdd a
// service name of its own, then reads back and deletes the item with the group the add
// reported, and requires that group to equal the one it requested. Rewriting that
// dictionary - this copy's drawer plus the "mlf.<bundle id>::" item name - makes the
// group read back differ from the requested one, so the probe ends as "assigned !=
// group" and hidetalk switches all of its features off as a failed dependency.
// A probe item never holds app data, so a dictionary carrying this service name is
// passed to the real SecItem* call untouched, while every other keychain call keeps
// this copy's isolation.
static NSString *const kHidetalkProbeService = @"io.github.kakaotalkcustomizer.v2.signing-probe";

static BOOL mlf_isHidetalkProbe(CFDictionaryRef dict) {
    if (!dict) return NO;
    id service = ((__bridge NSDictionary *)dict)[(__bridge id)kSecAttrService];
    return [service isKindOfClass:[NSString class]] &&
           [(NSString *)service isEqualToString:kHidetalkProbeService];
}

// --- Keychain dictionary rewriting ---------------------------------------
// isQuery          : the dictionary is a search query (CopyMatching / Update query / Delete)
// allowAGInsert    : the access group may be filled in when the caller left it out
//                    (search query, or the attributes handed to SecItemAdd)
// namespaceService : the item name may be namespaced per bundle id (see above)
// addAuthSkip      : kSecUseAuthenticationUISkip may be added to a query
// outAddedSkip     : set when kSecUseAuthenticationUISkip was added, so the caller can
//                    retry without it if the platform rejects the key
// outFilledService : set when a service name was filled in (rather than replaced), for
//                    the same reason. A delete never uses that retry.
static CFDictionaryRef mlf_rewriteDict(CFDictionaryRef dict, BOOL isQuery, BOOL allowAGInsert,
                                       BOOL namespaceService, BOOL addAuthSkip,
                                       BOOL *outAddedSkip, BOOL *outFilledService) {
    if (outAddedSkip) *outAddedSkip = NO;
    if (outFilledService) *outFilledService = NO;
    if (!dict) return NULL;
    // hidetalk's signing probe must see the keychain as it really is; a NULL rewrite makes
    // every hooked_SecItem* call pass the caller's own dictionary through unchanged.
    if (mlf_isHidetalkProbe(dict)) return NULL;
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

    // Isolation of the item name itself, so the copies stay apart even when they share
    // one drawer. Applied to every call, including deletes.
    if (namespaceService) {
        BOOL filled = mlf_namespaceService(m, isQuery, allowAGInsert);
        if (outFilledService) *outFilledService = filled;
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
    if (addAuthSkip && isQuery && !hasPrompt && !hasAC && !hasAuthUI) {
        m[(__bridge id)kSecUseAuthenticationUI] = (__bridge id)kSecUseAuthenticationUISkip;
        if (outAddedSkip) *outAddedSkip = YES;
    }

    // Sideloaded apps have no iCloud keychain entitlement, so a query carrying
    // kSecAttrSynchronizable triggers a sync-access failure (password popup / error).
    // Drop it so the item is stored/queried as a local (non-synchronizable) keychain item.
    [m removeObjectForKey:(__bridge id)kSecAttrSynchronizable];
    return (__bridge_retained CFDictionaryRef)m;
}

// Keeps the signature the rest of the file and the notes refer to: namespace the item
// name, allow filling one in, and add the auth-UI safety key to queries.
static CFDictionaryRef rewriteKeychainDict(CFDictionaryRef dict, BOOL isQuery, BOOL allowAGInsert, BOOL *outAddedSkip) {
    return mlf_rewriteDict(dict, isQuery, allowAGInsert, YES, YES, outAddedSkip, NULL);
}

OSStatus hooked_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    CFDictionaryRef fixed = rewriteKeychainDict(attributes, NO, YES, NULL);
    OSStatus st = SecItemAdd(fixed ? fixed : attributes, result);
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    BOOL addedSkip = NO;
    BOOL filledService = NO;
    CFDictionaryRef fixed = mlf_rewriteDict(query, YES, YES, YES, YES, &addedSkip, &filledService);
    OSStatus st = SecItemCopyMatching(fixed ? fixed : query, result);
    if (st == errSecParam && addedSkip && (result == NULL || *result == NULL)) {
        // Never let the extra auth-UI key itself break a lookup; the item namespace stays.
        CFDictionaryRef retry = mlf_rewriteDict(query, YES, YES, YES, NO, NULL, NULL);
        st = SecItemCopyMatching(retry ? retry : query, result);
        if (retry) CFRelease(retry);
    }
    if (st == errSecParam && filledService && (result == NULL || *result == NULL)) {
        // Last resort for a caller that named no service at all: look it up without the
        // name we filled in. This is a read, so nothing of another copy can be lost.
        CFDictionaryRef retry = mlf_rewriteDict(query, YES, YES, NO, NO, NULL, NULL);
        st = SecItemCopyMatching(retry ? retry : query, result);
        if (retry) CFRelease(retry);
    }
    if (fixed) CFRelease(fixed);
    return st;
}

OSStatus hooked_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    BOOL addedSkip = NO;
    BOOL filledService = NO;
    CFDictionaryRef fixedQ = mlf_rewriteDict(query, YES, YES, YES, YES, &addedSkip, &filledService);
    CFDictionaryRef fixedA = rewriteKeychainDict(attributesToUpdate, NO, NO, NULL);
    OSStatus st = SecItemUpdate(fixedQ ? fixedQ : query, fixedA ? fixedA : attributesToUpdate);
    if (st == errSecParam && addedSkip) {
        // kSecUseAuthenticationUISkip is documented for matching only; if this OS
        // rejects it here, run the update with the namespace only.
        CFDictionaryRef retryQ = mlf_rewriteDict(query, YES, YES, YES, NO, NULL, NULL);
        st = SecItemUpdate(retryQ ? retryQ : query, fixedA ? fixedA : attributesToUpdate);
        if (retryQ) CFRelease(retryQ);
    }
    if (st == errSecParam && filledService) {
        CFDictionaryRef retryQ = mlf_rewriteDict(query, YES, YES, NO, NO, NULL, NULL);
        st = SecItemUpdate(retryQ ? retryQ : query, fixedA ? fixedA : attributesToUpdate);
        if (retryQ) CFRelease(retryQ);
    }
    if (fixedQ) CFRelease(fixedQ);
    if (fixedA) CFRelease(fixedA);
    return st;
}

// A delete is the one call that can log another copy out, so it is handled strictly: the
// query always carries this copy's namespace (class + service), and the namespace is
// never dropped for a retry. A query that named no service is answered with this copy's
// own "__default__" slot instead of a bare "all of them" delete, which is what used to
// wipe LINE2's tokens the first time a new copy was launched.
OSStatus hooked_SecItemDelete(CFDictionaryRef query) {
    BOOL addedSkip = NO;
    BOOL filledService = NO;
    CFDictionaryRef fixed = mlf_rewriteDict(query, YES, YES, YES, YES, &addedSkip, &filledService);
    OSStatus st = SecItemDelete(fixed ? fixed : query);
    if (fixed) CFRelease(fixed);
    if (st == errSecParam && addedSkip) {
        // Shed only the auth-UI key. Without it a delete can miss, never overreach.
        CFDictionaryRef retry = mlf_rewriteDict(query, YES, YES, YES, NO, NULL, NULL);
        st = SecItemDelete(retry ? retry : query);
        if (retry) CFRelease(retry);
    }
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
    // Resolve this app's keychain drawer before anything else.
    getDynamicAccessGroup();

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
