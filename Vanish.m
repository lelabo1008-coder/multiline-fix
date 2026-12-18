//
//  Vanish.m  —  VanishTalk (카카오톡 전용 자체 패치)  v3
//
//  카카오톡(iOS) 안에서만 동작하는 dylib 소스. 라인(jp.naver.line) 패치는
//  같은 저장소의 MultiLineFix.m 이 그대로 담당하며, 이 파일은 서로 건드리지 않는다.
//
//  1) 광고 숨김  : AdFitPM 프레임워크의 광고 로더 호출 + 카카오톡 쪽 수신 콜백을
//                  런타임에서 무력화한다(네트워크 요청도 나가지 않는다).
//                  · v3: BizBoardProvider -loadWithUserObject:contentBlock 훅 제거
//                        ('지금 → 카톡이벤트' 탭이 빈 화면이 되던 원인)
//                        ThreadAdLoader 맹글 이름 오타 수정(17자 → 14자)
//                        비즈보드 셀(채팅 목록 상단 자리) 접기
//  2) 삭제된 메시지 보기 : GRDB.framework(및 앱 본문)의 sqlite3_* GOT 엔트리를
//                  Mach-O 심볼 포인터 리바인딩(fishhook 방식 자체 구현)으로 바꿔,
//                  삭제 비트(0x4000) 필터를 SQL 단계에서 무력화하고 type 컬럼을
//                  원래 메시지 타입으로 투영(projection)한다.
//                  · 근거: reports/vanish_26.11.0_v2_root_cause.md
//  3) 흔들기 메뉴: 기기 흔들기(UIEventSubtypeMotionShake)로 Vanish 설정 시트를 연다.
//                  다크/라이트 자동 대응, UISwitch 토글, 설정은 NSUserDefaults 에 저장.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <ctype.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

#pragma mark - 활성 조건

static NSString *const kVanishPrefix   = @"vanish.";
static NSString *const kKeyAdsHidden   = @"vanish.ads.hidden";
static NSString *const kKeyShakeMenu   = @"vanish.shake.enabled";
static NSString *const kKeyHaptics     = @"vanish.shake.haptics";
static NSString *const kKeySetupDone   = @"vanish.setup.done";
static NSString *const kKeyProjection  = @"vanish.deleted.projection";

static BOOL VNIsKakaoTalk(void) {
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"";
    // 일반판(com.iwilab.KakaoTalk) 및 공존판(com.iwilab.KakaoTalk3 …) 모두 포함.
    return [bid hasPrefix:@"com.iwilab.KakaoTalk"];
}

static BOOL VNBool(NSString *key, BOOL fallback) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return v ? [v boolValue] : fallback;
}

static void VNSetBool(NSString *key, BOOL value) {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:key];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static IMP VNAddOverride(Class cls, SEL sel, IMP newIMP);   // 아래(흔들기 절)에서 정의

#pragma mark - 1) 광고 숨김

static void VNNoopIMP(id self, SEL _cmd, ...) {
    // 인자·반환값을 모두 무시한다(void 반환 셀렉터 전용).
}

static BOOL VNNoopBoolIMP(id self, SEL _cmd, ...) {
    return NO;
}

static BOOL VNHookNoop(NSString *className, SEL sel, BOOL returnsBool) {
    Class cls = NSClassFromString(className);
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    method_setImplementation(m, returnsBool ? (IMP)VNNoopBoolIMP : (IMP)VNNoopIMP);
    return YES;
}

static NSMutableArray<NSString *> *VNHookedLog(void) {
    static NSMutableArray *log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = [NSMutableArray array]; });
    return log;
}

static void VNHideAds(void) {
    // (a) SDK 로더: 요청 자체를 막는다(트래킹/과금 요청 없음).
    //     ※ 항목 = @[클래스, 셀렉터, @"B"(BOOL 반환) 또는 @"v"(void)]
    //     ※ BizBoardProvider -loadWithUserObject:contentObject:duplicateKey: /
    //        -firstLoadWithDuplicateKey: 는 v3 에서 뺐다. 이 둘을 막으면 비즈보드
    //        기반 화면(카톡이벤트·지역 비즈보드)의 콘텐츠 로딩 자체가 시작되지 않아
    //        "알 수 없는 오류로 페이지를 로딩할 수 없습니다." 가 떴다.
    NSArray *loaderHooks = @[
        // AdFit 네이티브/배너 계열
        @[@"_TtC7AdFitPM19AdFitNativeAdLoader",    @"loadAdWithKeyword:regionId:duplicateKey:", @"v"],
        @[@"_TtC7AdFitPM18FriendFeedAdLoader",     @"loadAdWithPosition:",                     @"v"],
        @[@"_TtC7AdFitPM23ShortFormNativeAdLoader", @"loadAdWithPosition:",                    @"v"],
        @[@"_TtC7AdFitPM22AdFitQuickViewAdLoader", @"loadAdWithKeyword:regionId:",             @"v"],
        @[@"_TtC7AdFitPM11NasAdLoader",            @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM14ThreadAdLoader",         @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM17BrandChipAdLoader",      @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM18AdFitFocusAdLoader",     @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM17AdFitBannerAdView",      @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM23AdFitGlobalBannerAdView", @"loadAd",                                 @"v"],
        @[@"_TtC7AdFitPM14BizBoardAdView",         @"loadAd",                                  @"v"],
    ];
    // (b) 카카오톡·각 모듈 델리게이트: 혹시 다른 경로로 광고가 와도 화면에 붙이지 않는다.
    NSArray *appHooks = @[
        // 채팅 탭
        @[@"_TtC9KakaoTalk18ChatsListAdService",                     @"nativeAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC9KakaoTalk20ChatsBizboardManager",                   @"bizBoardProviderDidReceiveAd:", @"v"],
        @[@"_TtC11TalkAppBase15BizboardManager",                     @"bizBoardProviderDidReceiveAd:", @"v"],
        // 오픈채팅 탭
        @[@"_TtC9KakaoTalk24OpenChatsBizboardManager",               @"bizBoardProviderDidReceiveAd:", @"v"],
        @[@"_TtC9KakaoTalk27OpenChatsTabBizboardManager",            @"bizBoardProviderDidReceiveAd:", @"v"],
        @[@"_TtC8OpenLinkP33_1DB0A36F79B52207651242425005DB9B27OpenChatListBannerAdService", @"nativeAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC8OpenLink27OpenChatFeedAdCellViewModel",             @"threadAdLoaderDidReceiveAd:", @"v"],
        // 친구 탭 / 친구 피드
        @[@"_TtC23FriendsFeedPresentation32FriendsListGlobalBizboardManager", @"adViewDidReceiveAd:", @"v"],
        @[@"_TtC23FriendsFeedPresentation34FriendsBirthdayListBizboardManager", @"nativeAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC17FriendsFeedDomain21FriendBizboardManager",         @"bizBoardProviderDidReceiveAd:", @"v"],
        @[@"_TtC17FriendsFeedDomain25FriendListBizboardManager",     @"bizBoardProviderDidReceiveAd:", @"v"],
        @[@"_TtC15FriendsFeedDataP33_833E56AAC4A2454FD0B5AFA8BEFB5F9517FeedADLoadHandler", @"friendFeedAdLoaderDidReceiveAd:", @"v"],
        // 더보기 탭
        @[@"_TtC9KakaoTalk30MoreTabLocalBizboardADProvider",         @"nativeAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC9KakaoTalk30MoreTabLocalBizboardADProvider",         @"nativeAdLoaderDidReceiveAds:", @"v"],
        @[@"_TtC9KakaoTalk23MoreTabNativeADProvider",                @"nativeAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC9KakaoTalk23MoreTabNativeADProvider",                @"nativeAdLoaderDidReceiveAds:", @"v"],
        // 전역 배너 / 기타 탭
        @[@"_TtC9KakaoTalk21GlobalBizboardManager",                  @"adViewDidReceiveAd:", @"v"],
        @[@"_TtC16ShortFormTabDataP33_3084A0625F7B2C07971A8A4421FE874E17ShortFormADLoader", @"shortFormNativeAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC11TalkAppBaseP33_65BFABE6C24503B800EA911456D182DF27BrandChipADLoaderSDKWrapper", @"brandChipAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC10PlusFriend24PlusFriendDataController",             @"nativeAdLoaderDidReceiveAds:", @"v"],
        @[@"_TtC9VoiceTalk17VTNativeAdManager",                      @"nativeAdLoaderDidReceiveAd:", @"v"],
        @[@"_TtC9VoiceTalk8VTAdView",                                @"adViewDidReceiveAd:", @"v"],
    ];

    for (NSArray *hook in [loaderHooks arrayByAddingObjectsFromArray:appHooks]) {
        BOOL isBool = [hook[2] isEqualToString:@"B"];
        if (VNHookNoop(hook[0], NSSelectorFromString(hook[1]), isBool)) {
            [VNHookedLog() addObject:[NSString stringWithFormat:@"%@ -%@", hook[0], hook[1]]];
        }
    }
    NSLog(@"[Vanish] ads hidden — hooks: %lu (%lu loader / %lu app)",
          (unsigned long)VNHookedLog().count,
          (unsigned long)loaderHooks.count, (unsigned long)appHooks.count);
}

#pragma mark - 1-b) 광고 뷰·비즈보드 셀 접기 (채팅 목록 상단 여백)

static NSMutableDictionary<NSString *, NSValue *> *VNOrigIMPMap(void) {
    static NSMutableDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [NSMutableDictionary dictionary]; });
    return m;
}

static IMP VNOrigFor(id obj, SEL sel) {
    // 훅을 건 클래스를 찾아 그 클래스의 원래 IMP 를 돌려준다.
    // (서브클래스가 상속해서 부르는 경우까지 대응하려고 체인을 따라 올라간다)
    for (Class c = object_getClass(obj); c; c = class_getSuperclass(c)) {
        NSString *k = [NSString stringWithFormat:@"%p|%@", (void *)c, NSStringFromSelector(sel)];
        NSValue *v = VNOrigIMPMap()[k];
        if (v) return [v pointerValue];
    }
    return NULL;
}

static BOOL VNViewContainsWebView(UIView *v, int depth) {
    if (!v || depth > 6) return NO;
    NSString *cn = NSStringFromClass([v class]);
    if ([cn containsString:@"WebView"] || [cn containsString:@"WebContent"]) return YES;
    for (UIView *sub in v.subviews) {
        if (VNViewContainsWebView(sub, depth + 1)) return YES;
    }
    return NO;
}

static BOOL VNIsBizboardCell(UIView *v) {
    NSString *cn = NSStringFromClass([v class]);
    return [[cn lowercaseString] containsString:@"bizboard"];
}

static void VNHookMethod(Class cls, SEL sel, IMP newIMP) {
    if (!cls) return;
    IMP prev = VNAddOverride(cls, sel, newIMP);
    if (prev) {
        VNOrigIMPMap()[[NSString stringWithFormat:@"%p|%@", (void *)cls, NSStringFromSelector(sel)]]
            = [NSValue valueWithPointer:prev];
    }
}

static char kVBizCollapsedKey;

static BOOL VNViewContainsAdFit(UIView *v, int depth) {
    if (!v || depth > 6) return NO;
    NSString *cn = NSStringFromClass([v class]);
    if ([cn hasPrefix:@"_TtC7AdFitPM"]) return YES;
    for (UIView *sub in v.subviews) {
        if (VNViewContainsAdFit(sub, depth + 1)) return YES;
    }
    return NO;
}

static void VNBizCollapse(UIView *v) {
    if (!v) return;
    // 비즈보드(배너 광고) 셀만 접는다. 웹뷰를 품은 셀(이벤트/콘텐츠)은 절대 건드리지 않는다.
    if (!objc_getAssociatedObject(v, &kVBizCollapsedKey)) {
        if (VNViewContainsWebView(v, 0)) return;
        if (!VNIsBizboardCell(v) && !VNViewContainsAdFit(v, 0)) return;
    }
    v.hidden = YES;
    v.alpha = 0.0;
    if (!objc_getAssociatedObject(v, &kVBizCollapsedKey)) {
        objc_setAssociatedObject(v, &kVBizCollapsedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLayoutConstraint *c = [v.heightAnchor constraintEqualToConstant:0];
        c.priority = 999.0;   // 자체 사이징 테이블/컬렉션에서 행 높이를 0 으로 당긴다
        c.active = YES;
    }
}

static void VNBizCellLayout(id self, SEL _cmd) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    VNBizCollapse((UIView *)self);
}

static void VNBizCellDidMove(id self, SEL _cmd) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    VNBizCollapse((UIView *)self);
}

static id VNBizCellFitting(id self, SEL _cmd, UICollectionViewLayoutAttributes *attrs) {
    IMP orig = VNOrigFor(self, _cmd);
    id ret = attrs;
    if (orig) ret = ((id (*)(id, SEL, id))orig)(self, _cmd, attrs);
    if ([ret isKindOfClass:[UICollectionViewLayoutAttributes class]]) {
        UICollectionViewLayoutAttributes *a = (UICollectionViewLayoutAttributes *)ret;
        CGRect f = a.frame;
        f.size.height = 0;
        a.frame = f;
        a.size = CGSizeMake(a.size.width, 0);
    }
    return ret;
}

static void VNAdViewDidMoveToSuperview(id self, SEL _cmd) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    UIView *v = (UIView *)self;
    v.hidden = YES;
    v.alpha = 0.0;
    if (!objc_getAssociatedObject(v, &kVBizCollapsedKey)) {
        objc_setAssociatedObject(v, &kVBizCollapsedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLayoutConstraint *c = [v.heightAnchor constraintEqualToConstant:0];
        c.priority = 999.0;
        c.active = YES;
    }
}

static void VNCollapseAdViews(void) {
    // 광고 뷰 자체(배너·비즈보드)
    NSArray *viewNames = @[
        @"_TtC7AdFitPM23AdFitGlobalBannerAdView",
        @"_TtC7AdFitPM17AdFitBannerAdView",
        @"_TtC7AdFitPM14BizBoardAdView",
    ];
    for (NSString *name in viewNames) {
        Class cls = NSClassFromString(name);
        if (cls) VNHookMethod(cls, @selector(didMoveToSuperview), (IMP)VNAdViewDidMoveToSuperview);
    }
    // 비즈보드 셀 — 채팅 목록/친구 목록 위쪽에 남는 "빈 자리"의 주인.
    // 셀 선택자 layoutSubviews / didMoveToSuperview 는 광고 뷰를 품고 있을 때만 접는다.
    NSArray *cellNames = @[
        @"_TtC11TalkAppBase23ChatsGlobalBizboardCell",
        @"_TtC11TalkAppBase22BizboardCollectionCell",
        @"_TtC11TalkAppBase41BizboardCollectionCellWithoutSoundManager",
        @"_TtC11TalkAppBase28GlobalBizboardCollectionCell",
        @"_TtC11TalkAppBase12BizboardCell",
        @"_TtC9KakaoTalk18GlobalBizBoardCell",
        @"_TtC23FriendsFeedPresentation29FriendsListGlobalBizboardCell",
        @"_TtC23FriendsFeedPresentation31FriendsBirthdayListBizboardCell",
    ];
    int hooked = 0;
    for (NSString *name in cellNames) {
        Class cls = NSClassFromString(name);
        if (!cls) continue;
        VNHookMethod(cls, @selector(layoutSubviews), (IMP)VNBizCellLayout);
        VNHookMethod(cls, @selector(didMoveToSuperview), (IMP)VNBizCellDidMove);
        if ([cls isSubclassOfClass:[UICollectionViewCell class]]) {
            VNHookMethod(cls, @selector(preferredLayoutAttributesFittingAttributes:),
                         (IMP)VNBizCellFitting);
        }
        hooked++;
    }
    NSLog(@"[Vanish] ad views/cells collapsed — views %lu / cells %d",
          (unsigned long)viewNames.count, hooked);
}

#pragma mark - 2) 삭제된 메시지 읽기 투영 (SQLite GOT 리바인딩)

// 카카오톡은 시스템 libsqlite3 가 아니라 번들 SQLCipher 를 쓴다.
//   · 앱 본문  → Frameworks/SQLCipher.framework/SQLCipher
//   · GRDB     → Frameworks/GRDBSQLCipher.framework/GRDBSQLCipher
// 따라서 "진짜 함수" 주소는 각 라이브러리 핸들에서 dlsym 으로 얻고,
// 그 주소와 일치하는 GOT 슬롯만 우리 함수로 바꾼다(라이브러리별 lane).
typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;

typedef struct {
    void *handle;
    const char *libName;
    int (*prepare)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    int (*prepare_v2)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    int (*prepare_v3)(sqlite3 *, const char *, int, unsigned int, sqlite3_stmt **, const char **);
    int (*bind_int64)(sqlite3_stmt *, int, long long);
    long long (*column_int64)(sqlite3_stmt *, int);
    const char *(*sql)(sqlite3_stmt *);
    const char *(*column_name)(sqlite3_stmt *, int);
} vn_lane;

static vn_lane vnLaneGRDB;
static vn_lane vnLaneMain;

static BOOL vnProjectionEnabled = YES;
static int vnPrepareRewrites = 0;
static int vnPrepareLogs = 0;
static int vnColumnMasked = 0;
static int vnBindNeutralized = 0;

static int vn_lc(int c) { return (c >= 'A' && c <= 'Z') ? (c + 32) : c; }

static BOOL vn_memmem(const char *hay, size_t hn, const char *needle, size_t nn) {
    if (nn == 0 || hn < nn) return NO;
    for (size_t i = 0; i + nn <= hn; i++) {
        if (hay[i] == needle[0] && memcmp(hay + i, needle, nn) == 0) return YES;
    }
    return NO;
}

static BOOL vn_has_ci(const char *s, size_t n, const char *lower) {
    size_t m = strlen(lower);
    if (n < m) return NO;
    for (size_t i = 0; i + m <= n; i++) {
        size_t k = 0;
        while (k < m && vn_lc((unsigned char)s[i + k]) == lower[k]) k++;
        if (k == m) return YES;
    }
    return NO;
}

static BOOL vn_sql_is_select(const char *s, size_t n) {
    size_t i = 0;
    while (i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' ||
                     s[i] == '(')) i++;
    if (i + 6 <= n) {
        static const char *sel = "select";
        size_t k = 0;
        while (k < 6 && vn_lc((unsigned char)s[i + k]) == sel[k]) k++;
        if (k == 6) return YES;
    }
    if (i + 4 <= n) {
        static const char *wit = "with";
        size_t k = 0;
        while (k < 4 && vn_lc((unsigned char)s[i + k]) == wit[k]) k++;
        if (k == 4) return YES;
    }
    return NO;
}

// 메시지 테이블을 읽는 SELECT 인지 (SELECT/WITH 로 시작 + 본문에 message 테이블)
static BOOL vn_sql_is_message_read(const char *sql) {
    if (!sql) return NO;
    size_t n = strlen(sql);
    if (!vn_sql_is_select(sql, n)) return NO;
    return vn_has_ci(sql, n, "message");
}

#define VN_DELETED_MASK_TEXT "16384"

// SELECT 안의  "type & 16384"  →  "type & 0"  로 바꾼다.
//   · 앞 글자가 식별자 문자면 건너뛴다(type2, subtype 등 보호)
//   · & 와 숫자 사이 공백/줄바꿈은 몇 개든 허용
//   · 반환값은 malloc 한 새 문자열(호출자가 free). 바뀐 게 없으면 NULL.
static char *vn_rewrite_delete_mask(const char *zSql, int nByte, int *outLen) {
    if (!zSql) return NULL;
    size_t n = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
    if (n == 0 || n > (1u << 20)) return NULL;   // 비정상적으로 긴 SQL 은 건드리지 않는다

    size_t hits[8];
    int count = 0;
    for (size_t i = 0; i + 4 <= n && count < 8; i++) {
        if (vn_lc((unsigned char)zSql[i]) != 't') continue;
        if (vn_lc((unsigned char)zSql[i + 1]) != 'y') continue;
        if (vn_lc((unsigned char)zSql[i + 2]) != 'p') continue;
        if (vn_lc((unsigned char)zSql[i + 3]) != 'e') continue;
        if (i > 0) {
            unsigned char p = (unsigned char)zSql[i - 1];
            if (isalnum(p) || p == '_') continue;
        }
        size_t j = i + 4;
        while (j < n && isspace((unsigned char)zSql[j])) j++;
        if (j >= n || zSql[j] != '&') continue;
        j++;
        while (j < n && isspace((unsigned char)zSql[j])) j++;
        size_t d0 = j;
        while (j < n && zSql[j] >= '0' && zSql[j] <= '9') j++;
        if (j - d0 != 5) continue;
        if (memcmp(zSql + d0, VN_DELETED_MASK_TEXT, 5) != 0) continue;
        if (j < n && zSql[j] >= '0' && zSql[j] <= '9') continue;
        hits[count++] = d0;
        i = j - 1;
    }
    if (count == 0) return NULL;

    size_t newLen = n - (size_t)count * 4;   // "16384" → "0"
    char *out = (char *)malloc(newLen + 1);
    if (!out) return NULL;
    size_t src = 0, dst = 0;
    for (int k = 0; k < count; k++) {
        size_t h = hits[k];
        size_t chunk = h - src;
        memcpy(out + dst, zSql + src, chunk);
        dst += chunk;
        out[dst++] = '0';
        src = h + 5;
    }
    size_t rest = n - src;
    memcpy(out + dst, zSql + src, rest);
    dst += rest;
    out[dst] = '\0';
    if (outLen) *outLen = (int)dst;
    return out;
}

// "type & ?" 형태로 마스크가 바인드되는 경우, 그 ? 의 파라미터 번호(1부터)를 돌려준다.
static int vn_mask_param_index(const char *sql) {
    if (!sql) return 0;
    size_t n = strlen(sql);
    for (size_t i = 0; i + 4 <= n; i++) {
        if (vn_lc((unsigned char)sql[i]) == 't' && vn_lc((unsigned char)sql[i + 1]) == 'y' &&
            vn_lc((unsigned char)sql[i + 2]) == 'p' && vn_lc((unsigned char)sql[i + 3]) == 'e') {
            if (i > 0) {
                unsigned char p = (unsigned char)sql[i - 1];
                if (isalnum(p) || p == '_') continue;
            }
            size_t j = i + 4;
            while (j < n && isspace((unsigned char)sql[j])) j++;
            if (j >= n || sql[j] != '&') continue;
            j++;
            while (j < n && isspace((unsigned char)sql[j])) j++;
            if (j >= n || sql[j] != '?') continue;
            int idx = 0;
            BOOL inStr = NO;
            char quote = 0;
            for (size_t k = 0; k < j; k++) {
                char c = sql[k];
                if (inStr) {
                    if (c == quote) inStr = NO;
                } else if (c == '\'' || c == '"') {
                    inStr = YES; quote = c;
                } else if (c == '?') {
                    idx++;
                }
            }
            return idx + 1;
        }
    }
    return 0;
}

static const char *vn_stmt_sql(vn_lane *L, sqlite3_stmt *stmt) {
    if (!stmt || !L || !L->sql) return NULL;
    return L->sql(stmt);
}

// kind: 0 = sqlite3_prepare, 1 = sqlite3_prepare_v2, 2 = sqlite3_prepare_v3
static int vn_prepare_impl(vn_lane *L, int kind, sqlite3 *db, const char *zSql, int nByte,
                           unsigned int flags, sqlite3_stmt **ppStmt, const char **pzTail) {
    char *tmp = NULL;
    int newLen = 0;
    const char *use = zSql;
    int useLen = nByte;

    if (zSql && vnProjectionEnabled) {
        size_t n = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
        // 빠른 사전 필터: delete mask 문자열이 없으면 아무 것도 하지 않는다.
        if (n > 0 && n < (1u << 20) && vn_memmem(zSql, n, VN_DELETED_MASK_TEXT, 5) &&
            vn_sql_is_message_read(zSql)) {
            tmp = vn_rewrite_delete_mask(zSql, nByte, &newLen);
            if (tmp) {
                use = tmp;
                useLen = newLen;
                int k = __atomic_fetch_add(&vnPrepareRewrites, 1, __ATOMIC_RELAXED);
                if (k < 6) NSLog(@"[Vanish][SQL] delete-filter neutralized: %.160s", tmp);
            }
        }
        // 진단: 메시지 SELECT 에 type & 가 있는데 우리 패턴과 달랐던 경우
        if (!tmp && n > 0 && n < (1u << 20) && __atomic_load_n(&vnPrepareLogs, __ATOMIC_RELAXED) < 4 &&
            vn_has_ci(zSql, n, "type &") && vn_sql_is_message_read(zSql)) {
            __atomic_fetch_add(&vnPrepareLogs, 1, __ATOMIC_RELAXED);
            NSLog(@"[Vanish][SQL] unrewritten type-filter: %.200s", zSql);
        }
    }

    int rc = 0;
    if (kind == 2 && L->prepare_v3) {
        rc = L->prepare_v3(db, use, useLen, flags, ppStmt, pzTail);
    } else if (kind == 0 && L->prepare) {
        rc = L->prepare(db, use, useLen, ppStmt, pzTail);
    } else if (L->prepare_v2) {
        rc = L->prepare_v2(db, use, useLen, ppStmt, pzTail);
    } else if (L->prepare_v3) {
        rc = L->prepare_v3(db, use, useLen, flags, ppStmt, pzTail);
    }

    if (tmp) {
        // pzTail 은 호출자가 준 원본 버퍼를 가리켜야 한다(우리 버퍼는 곧 해제된다).
        if (pzTail && *pzTail) {
            size_t origLen = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
            *pzTail = zSql + origLen;
        }
        free(tmp);
    }
    return rc;
}

static int vn_bind_impl(vn_lane *L, sqlite3_stmt *stmt, int idx, long long value) {
    if (!L->bind_int64) return 0;
    if (value == 0x4000 && vnProjectionEnabled && stmt) {
        const char *sql = vn_stmt_sql(L, stmt);
        if (sql && vn_sql_is_message_read(sql)) {
            int maskIdx = vn_mask_param_index(sql);
            if (maskIdx > 0 && maskIdx == idx) {
                int k = __atomic_fetch_add(&vnBindNeutralized, 1, __ATOMIC_RELAXED);
                if (k < 4) NSLog(@"[Vanish][SQL] deletedMask bind #%d 16384 -> 0", idx);
                return L->bind_int64(stmt, idx, 0);
            }
        }
    }
    return L->bind_int64(stmt, idx, value);
}

static long long vn_column_impl(vn_lane *L, sqlite3_stmt *stmt, int iCol) {
    if (!L->column_int64) return 0;
    long long v = L->column_int64(stmt, iCol);
    if (!vnProjectionEnabled || !stmt) return v;
    if ((v & 0x4000LL) == 0) return v;
    long long base = v & ~0x4000LL;      // 0x8000(illegalBlinded)은 그대로 둔다
    if (base <= 0 || base >= 0x4000) return v;
    const char *cn = L->column_name ? L->column_name(stmt, iCol) : NULL;
    if (!cn || strcmp(cn, "type") != 0) return v;
    const char *sql = vn_stmt_sql(L, stmt);
    if (!sql || !vn_sql_is_message_read(sql)) return v;
    int k = __atomic_fetch_add(&vnColumnMasked, 1, __ATOMIC_RELAXED);
    if (k < 6) NSLog(@"[Vanish][SQL] type %lld -> %lld (col %d)", v, base, iCol);
    return base;
}

// 라이브러리(lane)별 훅 함수 — GOT 슬롯마다 서로 다른 원본을 불러야 하므로 2벌을 만든다.
#define VN_LANE_HOOKS(tag, lane)                                                                   \
static int vn_##tag##_prepare(sqlite3 *db, const char *z, int n, sqlite3_stmt **pp,               \
                              const char **pt) {                                                   \
    return vn_prepare_impl(&lane, 0, db, z, n, 0, pp, pt);                                         \
}                                                                                                  \
static int vn_##tag##_prepare_v2(sqlite3 *db, const char *z, int n, sqlite3_stmt **pp,            \
                                 const char **pt) {                                                \
    return vn_prepare_impl(&lane, 1, db, z, n, 0, pp, pt);                                         \
}                                                                                                  \
static int vn_##tag##_prepare_v3(sqlite3 *db, const char *z, int n, unsigned int fl,              \
                                 sqlite3_stmt **pp, const char **pt) {                             \
    return vn_prepare_impl(&lane, 2, db, z, n, fl, pp, pt);                                        \
}                                                                                                  \
static int vn_##tag##_bind_int64(sqlite3_stmt *st, int i, long long v) {                           \
    return vn_bind_impl(&lane, st, i, v);                                                          \
}                                                                                                  \
static long long vn_##tag##_column_int64(sqlite3_stmt *st, int i) {                                \
    return vn_column_impl(&lane, st, i);                                                           \
}

VN_LANE_HOOKS(grdb, vnLaneGRDB)
VN_LANE_HOOKS(main, vnLaneMain)

#pragma mark 2-b) Mach-O 심볼 포인터(GOT) 리바인딩

static BOOL vn_section_is_pointer_table(const char *name) {
    static const char *names[] = {
        "__got", "__auth_got", "__nl_symbol_ptr", "__la_symbol_ptr", "__auth_ptr"
    };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        if (strcmp(name, names[i]) == 0) return YES;
    }
    return NO;
}

static const char *vn_base_name(const char *path) {
    if (!path) return "";
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

// 슬롯 값이 (a) 라이브러리에서 dlsym 한 주소와 같거나 (b) dladdr 로 보면 그 라이브러리의
// 같은 이름 심볼이면 그 슬롯을 우리 함수로 바꾼다. (b)는 주소 비교가 빗나가도 잡아 준다.
// 처음 만난 원본 주소는 realOut 으로 돌려준다(그 이미지가 실제로 부르던 함수).
static int vn_rebind_in_image(const struct mach_header_64 *mh, const char *symName,
                              void *replacement, void *realHint, const char *libPath,
                              void **realOut, int isConstProtect) {
    if (!mh || !replacement) return 0;
    const uint8_t *base = (const uint8_t *)mh;
    int rebound = 0;
    uintptr_t textVmaddr = 0;
    BOOL haveText = NO;
    const char *baseName = vn_base_name(libPath);

    for (uint32_t i = 0, off = 0; i < mh->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(base + sizeof(struct mach_header_64) + off);
        off += c->cmdsize;
        if (c->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)c;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                textVmaddr = (uintptr_t)seg->vmaddr;
                haveText = YES;
                break;
            }
        }
    }
    if (!haveText) return 0;

    uintptr_t realMasked = (uintptr_t)realHint & 0x0000FFFFFFFFFFFFULL;

    for (uint32_t i = 0, off = 0; i < mh->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(base + sizeof(struct mach_header_64) + off);
        off += c->cmdsize;
        if (c->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *seg = (const struct segment_command_64 *)c;
        BOOL isConst = isConstProtect &&
                       (strncmp(seg->segname, "__DATA_CONST", 16) == 0 ||
                        strncmp(seg->segname, "__AUTH_CONST", 16) == 0);
        const struct section_64 *sec = (const struct section_64 *)((const uint8_t *)seg +
                                                                   sizeof(struct segment_command_64));
        for (uint32_t s = 0; s < seg->nsects; s++, sec++) {
            char sname[17];
            memcpy(sname, sec->sectname, 16);
            sname[16] = '\0';
            if (!vn_section_is_pointer_table(sname)) continue;
            if (sec->size < 8) continue;

            uintptr_t start = (uintptr_t)base + ((uintptr_t)sec->addr - textVmaddr);
            size_t count = (size_t)(sec->size / 8);
            BOOL didProtect = NO;
            vm_size_t pageSize = vm_page_size;
            vm_address_t pg = (vm_address_t)start & ~((vm_address_t)pageSize - 1);
            vm_address_t pgEnd = ((vm_address_t)start + (vm_address_t)sec->size + pageSize - 1) &
                                 ~((vm_address_t)pageSize - 1);
            for (size_t k = 0; k < count; k++) {
                uintptr_t *slot = (uintptr_t *)(start + k * 8);
                uintptr_t cur = 0;
                memcpy(&cur, slot, sizeof(cur));
                if (cur == 0) continue;

                BOOL hit = NO;
                if (realHint && (cur == (uintptr_t)realHint ||
                                 (cur & 0x0000FFFFFFFFFFFFULL) == realMasked)) {
                    hit = YES;
                }
                if (!hit && baseName && baseName[0]) {
                    Dl_info info;
                    if (dladdr((const void *)cur, &info) && info.dli_sname &&
                        strcmp(info.dli_sname, symName) == 0 && info.dli_fname &&
                        strcmp(vn_base_name(info.dli_fname), baseName) == 0) {
                        hit = YES;
                    }
                }
                if (!hit) continue;

                if (realOut && *realOut == NULL) *realOut = (void *)cur;
                if (isConst && !didProtect) {
                    kern_return_t kr = vm_protect(mach_task_self(), pg, (vm_size_t)(pgEnd - pg),
                                                  FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                    if (kr != KERN_SUCCESS) {
                        NSLog(@"[Vanish][SQL] vm_protect fail %s/%s kr=%d", seg->segname, sname, kr);
                        break;
                    }
                    didProtect = YES;
                }
                uintptr_t newv = (uintptr_t)replacement;
                memcpy(slot, &newv, sizeof(newv));
                rebound++;
            }
            if (didProtect) {
                vm_protect(mach_task_self(), pg, (vm_size_t)(pgEnd - pg), FALSE, VM_PROT_READ);
            }
        }
    }
    if (rebound > 0) {
        NSLog(@"[Vanish][SQL] %s rebound %d slot(s) in %s", symName, rebound, baseName);
    }
    return rebound;
}

static BOOL vn_lane_load(vn_lane *L, const char *imagePath) {
    if (!L || !imagePath) return NO;
    memset(L, 0, sizeof(*L));
    L->libName = imagePath;
    // 이미 로드된 이미지의 핸들만 얻는다(새로 dlopen 하지 않는다).
    L->handle = dlopen(imagePath, RTLD_NOLOAD | RTLD_NOW);
    if (!L->handle) {
        NSLog(@"[Vanish][SQL] dlopen(NOLOAD) fail: %s", imagePath);
        return NO;
    }
    L->prepare      = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))
                      dlsym(L->handle, "sqlite3_prepare");
    L->prepare_v2   = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))
                      dlsym(L->handle, "sqlite3_prepare_v2");
    L->prepare_v3   = (int (*)(sqlite3 *, const char *, int, unsigned int, sqlite3_stmt **, const char **))
                      dlsym(L->handle, "sqlite3_prepare_v3");
    L->bind_int64   = (int (*)(sqlite3_stmt *, int, long long))
                      dlsym(L->handle, "sqlite3_bind_int64");
    L->column_int64 = (long long (*)(sqlite3_stmt *, int))
                      dlsym(L->handle, "sqlite3_column_int64");
    L->sql          = (const char *(*)(sqlite3_stmt *))dlsym(L->handle, "sqlite3_sql");
    L->column_name  = (const char *(*)(sqlite3_stmt *, int))dlsym(L->handle, "sqlite3_column_name");
    NSLog(@"[Vanish][SQL] lane %s — prepare_v3=%d bind_int64=%d column_int64=%d sql=%d colname=%d",
          imagePath, L->prepare_v3 != NULL, L->bind_int64 != NULL, L->column_int64 != NULL,
          L->sql != NULL, L->column_name != NULL);
    return (L->prepare_v2 || L->prepare_v3) && L->column_int64 && L->sql && L->column_name;
}

static void vn_lane_rebind(vn_lane *L, const struct mach_header_64 *mh,
                           void *hookPrepare, void *hookV2, void *hookV3,
                           void *hookBind, void *hookColumn) {
    if (!L || !mh) return;
    void *cap = NULL;
    if (L->prepare_v2) {
        cap = NULL;
        vn_rebind_in_image(mh, "sqlite3_prepare_v2", hookV2, (void *)L->prepare_v2, L->libName, &cap, 1);
        if (cap) L->prepare_v2 = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))cap;
    }
    if (L->prepare_v3) {
        cap = NULL;
        vn_rebind_in_image(mh, "sqlite3_prepare_v3", hookV3, (void *)L->prepare_v3, L->libName, &cap, 1);
        if (cap) L->prepare_v3 = (int (*)(sqlite3 *, const char *, int, unsigned int,
                                          sqlite3_stmt **, const char **))cap;
    }
    if (L->prepare) {
        cap = NULL;
        vn_rebind_in_image(mh, "sqlite3_prepare", hookPrepare, (void *)L->prepare, L->libName, &cap, 1);
        if (cap) L->prepare = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))cap;
    }
    if (L->bind_int64) {
        cap = NULL;
        vn_rebind_in_image(mh, "sqlite3_bind_int64", hookBind, (void *)L->bind_int64, L->libName, &cap, 1);
        if (cap) L->bind_int64 = (int (*)(sqlite3_stmt *, int, long long))cap;
    }
    if (L->column_int64) {
        cap = NULL;
        vn_rebind_in_image(mh, "sqlite3_column_int64", hookColumn, (void *)L->column_int64, L->libName, &cap, 1);
        if (cap) L->column_int64 = (long long (*)(sqlite3_stmt *, int))cap;
    }
}

static void VNInstallSQLHooks(void) {
    uint32_t total = _dyld_image_count();
    const char *pathGRDBSQLCipher = NULL;   // GRDB 가 쓰는 SQLite
    const char *pathSQLCipher = NULL;       // 앱 본문이 쓰는 SQLite
    const struct mach_header *hdrGRDB = NULL;
    const struct mach_header *hdrMain = NULL;

    for (uint32_t i = 0; i < total; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        const struct mach_header *h = _dyld_get_image_header(i);
        if (strstr(name, "GRDBSQLCipher.framework")) {
            pathGRDBSQLCipher = name;
        } else if (strstr(name, "/SQLCipher.framework/SQLCipher")) {
            pathSQLCipher = name;
        } else if (strstr(name, "GRDB.framework/GRDB")) {
            hdrGRDB = h;
        } else if (i == 0) {
            hdrMain = h;
        }
    }
    if (!hdrMain) hdrMain = _dyld_get_image_header(0);

    BOOL okGRDB = (hdrGRDB && pathGRDBSQLCipher) ? vn_lane_load(&vnLaneGRDB, pathGRDBSQLCipher) : NO;
    BOOL okMain = pathSQLCipher ? vn_lane_load(&vnLaneMain, pathSQLCipher) : NO;

    if (okGRDB && hdrGRDB && hdrGRDB->magic == MH_MAGIC_64) {
        vn_lane_rebind(&vnLaneGRDB, (const struct mach_header_64 *)hdrGRDB,
                       (void *)vn_grdb_prepare, (void *)vn_grdb_prepare_v2,
                       (void *)vn_grdb_prepare_v3, (void *)vn_grdb_bind_int64,
                       (void *)vn_grdb_column_int64);
    }
    if (okMain && hdrMain && hdrMain->magic == MH_MAGIC_64) {
        vn_lane_rebind(&vnLaneMain, (const struct mach_header_64 *)hdrMain,
                       (void *)vn_main_prepare, (void *)vn_main_prepare_v2,
                       (void *)vn_main_prepare_v3, (void *)vn_main_bind_int64,
                       (void *)vn_main_column_int64);
    }
    NSLog(@"[Vanish][SQL] projection %@ — GRDB %@ / main %@",
          vnProjectionEnabled ? @"on" : @"off",
          okGRDB ? @"hooked" : @"skipped", okMain ? @"hooked" : @"skipped");
}

#pragma mark - 3) 설정 화면

@interface VNSettingsViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *table;
@end

@implementation VNSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Vanish";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.table.translatesAutoresizingMaskIntoConstraints = NO;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self.view addSubview:self.table];
    [NSLayoutConstraint activateConstraints:@[
        [self.table.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(close)];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"보호";
        case 1: return @"제스처";
        default: return @"정보";
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return @"광고 숨김과 삭제 메시지 보기는 앱을 완전히 종료했다가 다시 켜야 적용됩니다.";
    }
    if (section == 1) return @"카카오톡 화면 아무 곳에서나 기기를 흔들면 이 메뉴가 열립니다.";
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 2;
        case 1: return 2;
        default: return 2;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuse = @"vanish.cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuse];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    }
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"광고 숨김";
            cell.detailTextLabel.text = @"채팅목록·친구피드 광고를 불러오지 않습니다";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = VNBool(kKeyAdsHidden, YES);
            sw.tag = 100;
            [sw addTarget:self action:@selector(adsChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else {
            cell.textLabel.text = @"삭제된 메시지 보기";
            cell.detailTextLabel.text = @"상대가 삭제한 텍스트·사진·동영상을 원문 그대로 표시";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = VNBool(kKeyProjection, YES);
            sw.tag = 101;
            [sw addTarget:self action:@selector(projectionChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"흔들어서 메뉴 열기";
            cell.detailTextLabel.text = @"기기를 흔들면 이 화면이 열립니다";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = VNBool(kKeyShakeMenu, YES);
            [sw addTarget:self action:@selector(shakeChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else {
            cell.textLabel.text = @"진동 피드백";
            cell.detailTextLabel.text = @"흔들었을 때 짧게 진동";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = VNBool(kKeyHaptics, YES);
            [sw addTarget:self action:@selector(hapticsChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
    } else {
        cell.textLabel.text = (indexPath.row == 0) ? @"버전" : @"적용 중인 패치";
        cell.detailTextLabel.text = (indexPath.row == 0)
            ? @"Vanish 0.3 (SQL 읽기 투영)"
            : @"MultiKaTalkFix · Vanish(SQL 투영) · 삭제메시지 바이너리 패치";
        cell.textLabel.textColor = [UIColor labelColor];
    }
    return cell;
}

- (void)adsChanged:(UISwitch *)sw {
    VNSetBool(kKeyAdsHidden, sw.on);
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"광고 숨김"
        message:@"앱을 완전히 종료했다가 다시 켜면 적용됩니다."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)projectionChanged:(UISwitch *)sw {
    VNSetBool(kKeyProjection, sw.on);
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"삭제된 메시지 보기"
        message:@"앱을 완전히 종료했다가 다시 켜면 적용됩니다."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)shakeChanged:(UISwitch *)sw { VNSetBool(kKeyShakeMenu, sw.on); }
- (void)hapticsChanged:(UISwitch *)sw { VNSetBool(kKeyHaptics, sw.on); }

@end

#pragma mark - 4) 흔들기 감지

static BOOL VNIsPresenting(void) {
    UIWindow *win = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { win = w; break; }
            }
            if (win) break;
        }
    }
    if (!win) win = [UIApplication sharedApplication].keyWindow;
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return [vc isKindOfClass:[VNSettingsViewController class]] ||
           ([vc isKindOfClass:[UINavigationController class]] &&
            [((UINavigationController *)vc).topViewController isKindOfClass:[VNSettingsViewController class]]);
}

static UIViewController *VNTopViewController(void) {
    UIWindow *win = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { win = w; break; }
            }
            if (win) break;
        }
    }
    if (!win) win = [UIApplication sharedApplication].keyWindow;
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void VNPresentSettings(void) {
    if (VNIsPresenting()) return;
    UIViewController *top = VNTopViewController();
    if (!top) return;

    if (VNBool(kKeyHaptics, YES)) {
        UIImpactFeedbackGenerator *g =
            [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [g impactOccurred];
    }

    VNSettingsViewController *settings = [[VNSettingsViewController alloc] initWithNibName:nil bundle:nil];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        sheet.detents = @[[UISheetPresentationControllerDetent mediumDetent],
                          [UISheetPresentationControllerDetent largeDetent]];
        sheet.prefersGrabberVisible = YES;
        sheet.preferredCornerRadius = 22.0;
    }
    [top presentViewController:nav animated:YES completion:nil];
}

static NSTimeInterval gLastShake = 0;
static void (*gOrigWindowMotion)(id, SEL, UIEventSubtype, UIEvent *) = NULL;
static void (*gOrigAppMotion)(id, SEL, UIEventSubtype, UIEvent *) = NULL;

static void VNWindowMotion(id self, SEL _cmd, UIEventSubtype subtype, UIEvent *event) {
    if (subtype == UIEventSubtypeMotionShake && VNBool(kKeyShakeMenu, YES)) {
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (now - gLastShake > 0.8) {
            gLastShake = now;
            VNPresentSettings();
            return;
        }
    }
    if (gOrigWindowMotion) gOrigWindowMotion(self, _cmd, subtype, event);
}

static void VNAppMotion(id self, SEL _cmd, UIEventSubtype subtype, UIEvent *event) {
    if (subtype == UIEventSubtypeMotionShake && VNBool(kKeyShakeMenu, YES)) {
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (now - gLastShake > 0.8) {
            gLastShake = now;
            VNPresentSettings();
            return;
        }
    }
    if (gOrigAppMotion) gOrigAppMotion(self, _cmd, subtype, event);
}

// UIResponder 에 선언된 motionEnded:withEvent: 를 UIWindow / UIApplication 에만
// "override" 로 얹는다. 슈퍼클래스(UIResponder) 구현은 건드리지 않는다.
static IMP VNAddOverride(Class cls, SEL sel, IMP newIMP) {
    Method inherited = class_getInstanceMethod(cls, sel);
    if (!inherited) return NULL;
    IMP superIMP = method_getImplementation(inherited);
    const char *types = method_getTypeEncoding(inherited);
    if (class_addMethod(cls, sel, newIMP, types)) {
        return superIMP;                  // 새로 얹었으니 원래(상속) 구현을 그대로 호출
    }
    Method own = class_getInstanceMethod(cls, sel);
    IMP prev = method_getImplementation(own);
    method_setImplementation(own, newIMP);
    return prev;
}

static void VNInstallShakeHooks(void) {
    SEL sel = @selector(motionEnded:withEvent:);
    gOrigWindowMotion = (void *)VNAddOverride([UIWindow class], sel, (IMP)VNWindowMotion);
    gOrigAppMotion    = (void *)VNAddOverride([UIApplication class], sel, (IMP)VNAppMotion);
    NSLog(@"[Vanish] shake hooks installed (window=%d app=%d)",
          gOrigWindowMotion != NULL, gOrigAppMotion != NULL);
}

#pragma mark - 진입점

__attribute__((constructor))
static void VanishInit(void) {
    if (!VNIsKakaoTalk()) return;   // 라인·다른 앱에서는 아무 것도 하지 않는다

    // 기본값 1회 저장(설정 화면이 첫 실행에서도 일관되게 보이도록)
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d objectForKey:kKeySetupDone]) {
        VNSetBool(kKeyAdsHidden, YES);
        VNSetBool(kKeyShakeMenu, YES);
        VNSetBool(kKeyHaptics, YES);
        VNSetBool(kKeyProjection, YES);
        [d setObject:@(1) forKey:kKeySetupDone];
        [d synchronize];
    }
    vnProjectionEnabled = VNBool(kKeyProjection, YES);

    NSLog(@"[Vanish] loaded — %@", [NSBundle mainBundle].bundleIdentifier);
    VNInstallShakeHooks();
    if (VNBool(kKeyAdsHidden, YES)) { VNHideAds(); VNCollapseAdViews(); }
    if (vnProjectionEnabled) { VNInstallSQLHooks(); }
}
