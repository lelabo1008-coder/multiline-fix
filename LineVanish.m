//
//  LineVanish.m — LINE 26.20.0용 "보내기 취소(unsend)" 진단 + 차단 가드 + [취소됨] 표시 (LineVanish v3)
//  v3: (1) 셀의 messageViewModel 은 Swift weak 프로토콜 existential(16B) 이라 v2 의 직접 포인터 읽기로는
//          nil 이었다 → swift_unknownObjectWeakLoadStrong(dlsym) 으로 실제 뷰모델 객체를 꺼내고,
//          그 안의 weak `message`(offset 16) 에서 ManagedMessage(id/ts) 를 추출해 [취소됨] 배지를 100% 표시.
//      (2) 수신측 보내기 취소는 LINE 이 ctype=101(0x65, UNSEND placeholder) ManagedMessage 를 새로 insert 한 뒤
//          deleteMessages 에서 deleteObject: 를 부른다(hasTemporaryID=id 가 '_' 로 시작 && sendStatus==1 일 때만
//          setContentType:101 이고 그 외는 deleteObject). placeholder 는 본문이 없어( text="" ) LINE UI 가 그리지
//          않으므로, GUARD-SKIP 후 ctype 101 → 0(TEXT) + text="[취소됨]" 로 바꿔 말풍선으로 보이게 한다.
//          또 실제 내용이 있는 메시지를 101 로 바꾸는 setContentType: 호출은 가드 ON 일 때 차단한다.
//
//  · 라인 패치 전용 dylib. MultiLineFix.m(키체인·URL 스킴)과는 별개 파일이며 서로 건드리지 않는다.
//  · LINE 계열 번들(jp.naver.line*)에서만 동작한다.
//  · v1은 "진단 우선 + 가드 스위치(기본 ON)" 이다.
//      - 인메모리 링 버퍼 200줄(타임스탬프 없음). NSLog 폭주 없음(설치 1회만 NSLog).
//      - 기기 흔들기(UIEventSubtypeMotionShake) → "LineVanish v2" 메뉴:
//            [진단 로그 복사] (UIPasteboard), [보내기 취소 차단 가드 켜기/끄기], [닫기]
//      - NSUserDefaults 키: linevanish.unsend.guard (없으면 YES = ON)
//
//  기록 항목 (work_line2620/unsend_analysis.md 5장 설계안):
//   1) CoreData: NSManagedObjectContextObjectsDidChangeNotification / DidSaveNotification
//      → ManagedMessage / ManagedChat 의 deleted / updated(changedValues: text, contentMetadata,
//        messageType, sendStatus …) / inserted
//   2) LINE 알림: chatUtilWillDeleteMessagesNotification 등
//   3) ObjC/CoreData 훅:
//      - -[NSManagedObjectContext deleteObject:] / deleteObjects: (ManagedMessage 로그 + 가드 ON 이면 skip)
//      - -[ManagedMessage prepareForDeletion] 로그
//      - -[NSPersistentStoreCoordinator executeRequest:withContext:error:] (배치 삭제/수정 로그)
//      - -[ManagedChat deleteAndAllMessages] (채팅방 전체 삭제 중에는 가드를 우회)
//      - -[ManagedChat prepareForDeletion], -[ManagedChat canUnsendMessage] (로그)
//      - LineCoreDataManager / TalkCoreDataManager performBlock: 계열 (로그, 상한)
//   4) UI: UIWindow -sendEvent: (말풍선 셀 터치 시 ManagedMessage 탐색)
//          UIAlertAction +actionWithTitle:style:handler:, UIAlertController -addAction:,
//          UIViewController -presentViewController:animated:completion:
//
//  안전 수칙: 모든 훅은 @try/@catch 로 격리하고, 링 버퍼는 뮤텍스로 보호한다.
//             채팅방 전체 삭제(-deleteAndAllMessages / ManagedChat 삭제), 다수 일괄 삭제(버스트),
//             고아 메시지(채팅 없는 메시지)는 가드를 우회한다.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
// CoreData 심볼은 "-framework CoreData" 없이도 링크되도록 전부 런타임(NSClassFromString/문자열)으로 접근한다.

#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <pthread.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <dlfcn.h>

// iOS SDK 는 mach/mach_vm.h 헤더를 막아두므로 필요한 함수를 직접 선언한다(libSystem 에 내보내짐).
extern kern_return_t mach_vm_region(vm_map_t target_task, mach_vm_address_t *address, mach_vm_size_t *size,
                                   vm_region_flavor_t flavor, vm_region_info_t info,
                                   mach_msg_type_number_t *infoCnt, mach_port_t *object_name);

#pragma mark - 상수

static NSString *const kLVGuardKey = @"linevanish.unsend.guard";
static NSString *const kLVVersion  = @"LineVanish v3";
static NSString *const kLVUnsentStoreKey = @"linevanish.unsent.ids.v1";
static NSString *const kLVUnsentPrefix   = @"[취소됨] ";
#define LV_DIAG_MAX 200
#define LV_UNSENT_MAX 2000
#define LV_BADGE_TAG 2620001
#define LV_WILLDEL_NOTIF @"chatUtilWillDeleteMessagesNotification"

// CoreData 알림 이름/ userInfo 키 (CoreData.framework 상수와 같은 문자열 값)
#define LV_CD_CHANGE_NOTIF  @"NSManagedObjectContextObjectsDidChangeNotification"
#define LV_CD_SAVE_NOTIF    @"NSManagedObjectContextDidSaveNotification"
#define LV_CD_DELETED_KEY   @"deleted"
#define LV_CD_UPDATED_KEY   @"updated"
#define LV_CD_INSERTED_KEY  @"inserted"

#pragma mark - 기본 도우미

static BOOL LVIsLineApp(void) {
    NSString *bid = @"";
    @try { bid = [NSBundle mainBundle].bundleIdentifier ?: @""; } @catch (NSException *e) { bid = @""; }
    return [bid hasPrefix:@"jp.naver.line"];
}

static NSTimeInterval LVNow(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (NSTimeInterval)tv.tv_sec + (NSTimeInterval)tv.tv_usec / 1000000.0;
}

// 문자열/데이터/기타 객체를 로그 한 줄에 들어가게 짧게 줄인다. (줄바꿈·따옴표 정리)
static NSString *LVTrunc(id obj, NSUInteger max) {
    if (!obj) return @"";
    NSString *s = nil;
    @try {
        if ([obj isKindOfClass:[NSString class]]) {
            s = (NSString *)obj;
        } else if ([obj isKindOfClass:[NSData class]]) {
            return [NSString stringWithFormat:@"<NSData %luB>", (unsigned long)[(NSData *)obj length]];
        } else {
            s = [obj description];
        }
    } @catch (NSException *e) { return @"?"; }
    if (!s) return @"";
    NSUInteger len = s.length;
    NSUInteger lim = len < max ? len : max;
    NSMutableString *m = [NSMutableString stringWithCapacity:lim + 2];
    for (NSUInteger i = 0; i < lim; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '\n' || c == '\r' || c == '\t') c = ' ';
        else if (c == '"') c = '\'';
        [m appendFormat:@"%C", c];
    }
    if (len > max) [m appendString:@"…"];
    return m;
}

// 선언 없이 런타임으로만 아는 선택자 호출 (CoreData 등)
static id LVInvoke0(id obj, NSString *selName) {
    @try {
        SEL sel = NSSelectorFromString(selName);
        if (sel && [obj respondsToSelector:sel]) {
            IMP imp = [obj methodForSelector:sel];
            if (imp) return ((id (*)(id, SEL))imp)(obj, sel);
        }
    } @catch (NSException *e) {}
    return nil;
}

static BOOL LVInvokeBool0(id obj, NSString *selName, BOOL fallback) {
    @try {
        SEL sel = NSSelectorFromString(selName);
        if (sel && [obj respondsToSelector:sel]) {
            IMP imp = [obj methodForSelector:sel];
            if (imp) return ((BOOL (*)(id, SEL))imp)(obj, sel);
        }
    } @catch (NSException *e) {}
    return fallback;
}

#pragma mark - 0) 진단 로그 링 버퍼 (200줄)

static pthread_mutex_t gLvDiagLock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableArray<NSString *> *gLvDiagLines = nil;

static void LVAddLog(NSString *line) {
    if (line.length == 0) return;
    NSString *s = nil;
    @try { s = [line copy]; } @catch (NSException *e) { return; }
    if (!s) return;
    pthread_mutex_lock(&gLvDiagLock);
    if (!gLvDiagLines) gLvDiagLines = [NSMutableArray arrayWithCapacity:LV_DIAG_MAX + 8];
    [gLvDiagLines addObject:s];
    NSUInteger n = gLvDiagLines.count;
    if (n > LV_DIAG_MAX) [gLvDiagLines removeObjectsInRange:NSMakeRange(0, n - LV_DIAG_MAX)];
    pthread_mutex_unlock(&gLvDiagLock);
}

static void LVLogFormat(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void LVLogFormat(NSString *fmt, ...) {
    if (!fmt) return;
    NSString *line = nil;
    va_list ap;
    va_start(ap, fmt);
    @try {
        line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    } @catch (NSException *e) { line = nil; }
    va_end(ap);
    if (line) LVAddLog(line);
}

static NSUInteger LVLogCount(void) {
    pthread_mutex_lock(&gLvDiagLock);
    NSUInteger n = gLvDiagLines ? gLvDiagLines.count : 0;
    pthread_mutex_unlock(&gLvDiagLock);
    return n;
}

static NSString *LVLogText(void) {
    pthread_mutex_lock(&gLvDiagLock);
    NSString *text = gLvDiagLines ? [gLvDiagLines componentsJoinedByString:@"\n"] : @"";
    pthread_mutex_unlock(&gLvDiagLock);
    return text ?: @"";
}

#pragma mark - 가드 스위치

static BOOL LVGuardOn(void) {
    @try {
        id v = [[NSUserDefaults standardUserDefaults] objectForKey:kLVGuardKey];
        return v ? [v boolValue] : YES;     // 기본값 ON
    } @catch (NSException *e) { return YES; }
}

static void LVSetGuard(BOOL on) {
    @try {
        [[NSUserDefaults standardUserDefaults] setBool:on forKey:kLVGuardKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
    } @catch (NSException *e) {}
}

#pragma mark - 취소된 메시지 영구 저장 (linevanish.unsent.ids.v1, 최대 2000건)

static id LVVal(id obj, NSString *key);
static id LVMsgChatObject(id obj);
static void LVRefreshVisibleChatCells(void);

static pthread_mutex_t gLvUnsentLock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableArray<NSDictionary *> *gLvUnsentEntries = nil;
static NSMutableSet<NSString *> *gLvUnsentIdSet = nil;
static NSMutableSet<NSString *> *gLvUnsentTsSet = nil;
static BOOL gLvUnsentLoaded = NO;

static NSString *LVStrOf(id v) {
    if (!v) return @"";
    @try {
        if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
        return [v description] ?: @"";
    } @catch (NSException *e) { return @""; }
}

static void LVUnsentRebuildSetsLocked(void) {
    if (!gLvUnsentIdSet) gLvUnsentIdSet = [NSMutableSet set];
    if (!gLvUnsentTsSet) gLvUnsentTsSet = [NSMutableSet set];
    [gLvUnsentIdSet removeAllObjects];
    [gLvUnsentTsSet removeAllObjects];
    for (NSDictionary *d in gLvUnsentEntries) {
        NSString *i = LVStrOf(d[@"id"]);
        NSString *t = LVStrOf(d[@"ts"]);
        if (i.length > 0) [gLvUnsentIdSet addObject:i];
        if (t.length > 0 && ![t isEqualToString:@"0"]) [gLvUnsentTsSet addObject:t];
    }
}

// 잠금 상태에서 호출
static void LVUnsentPersistLocked(void) {
    @try {
        NSArray *copy = [gLvUnsentEntries copy];
        [[NSUserDefaults standardUserDefaults] setObject:copy forKey:kLVUnsentStoreKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
    } @catch (NSException *e) {}
}

static void LVUnsentLoadIfNeeded(void) {
    pthread_mutex_lock(&gLvUnsentLock);
    if (!gLvUnsentLoaded) {
        gLvUnsentLoaded = YES;
        if (!gLvUnsentEntries) gLvUnsentEntries = [NSMutableArray array];
        @try {
            id raw = [[NSUserDefaults standardUserDefaults] objectForKey:kLVUnsentStoreKey];
            if ([raw isKindOfClass:[NSArray class]]) {
                for (id e in (NSArray *)raw) {
                    if ([e isKindOfClass:[NSDictionary class]]) {
                        NSDictionary *d = (NSDictionary *)e;
                        if (d[@"id"] || d[@"ts"]) [gLvUnsentEntries addObject:d];
                    }
                }
            }
        } @catch (NSException *e) {}
        if (gLvUnsentEntries.count > LV_UNSENT_MAX) {
            [gLvUnsentEntries removeObjectsInRange:NSMakeRange(0, gLvUnsentEntries.count - LV_UNSENT_MAX)];
        }
        LVUnsentRebuildSetsLocked();
    }
    pthread_mutex_unlock(&gLvUnsentLock);
}

static NSUInteger LVUnsentCount(void) {
    LVUnsentLoadIfNeeded();
    pthread_mutex_lock(&gLvUnsentLock);
    NSUInteger n = gLvUnsentEntries ? gLvUnsentEntries.count : 0;
    pthread_mutex_unlock(&gLvUnsentLock);
    return n;
}

// id(없으면 ts 값) 를 영구 저장한다. 반환 YES = 새로 추가.
static BOOL LVUnsentRecord(NSString *idStr, long long ts, NSString *midStr) {
    LVUnsentLoadIfNeeded();
    if (idStr.length == 0 && ts <= 0) return NO;
    NSString *tsStr = (ts > 0) ? [NSString stringWithFormat:@"%lld", ts] : @"";
    idStr = idStr ?: @"";
    midStr = midStr ?: @"";
    BOOL added = NO;
    pthread_mutex_lock(&gLvUnsentLock);
    BOOL exists = NO;
    if (idStr.length > 0 && [gLvUnsentIdSet containsObject:idStr]) exists = YES;
    if (!exists && tsStr.length > 0 && [gLvUnsentTsSet containsObject:tsStr]) exists = YES;
    if (!exists) {
        NSDictionary *d = @{@"id": idStr, @"ts": tsStr, @"mid": midStr};
        [gLvUnsentEntries addObject:d];
        if (idStr.length > 0) [gLvUnsentIdSet addObject:idStr];
        if (tsStr.length > 0) [gLvUnsentTsSet addObject:tsStr];
        if (gLvUnsentEntries.count > LV_UNSENT_MAX) {
            NSUInteger cut = gLvUnsentEntries.count - LV_UNSENT_MAX;
            [gLvUnsentEntries removeObjectsInRange:NSMakeRange(0, cut)];
            LVUnsentRebuildSetsLocked();
        }
        LVUnsentPersistLocked();
        added = YES;
    }
    pthread_mutex_unlock(&gLvUnsentLock);
    return added;
}

static BOOL LVUnsentHasId(NSString *idStr) {
    if (idStr.length == 0) return NO;
    LVUnsentLoadIfNeeded();
    pthread_mutex_lock(&gLvUnsentLock);
    BOOL hit = [gLvUnsentIdSet containsObject:idStr];
    pthread_mutex_unlock(&gLvUnsentLock);
    return hit;
}

static BOOL LVUnsentHasTs(long long ts) {
    if (ts <= 0) return NO;
    LVUnsentLoadIfNeeded();
    NSString *tsStr = [NSString stringWithFormat:@"%lld", ts];
    pthread_mutex_lock(&gLvUnsentLock);
    BOOL hit = [gLvUnsentTsSet containsObject:tsStr];
    pthread_mutex_unlock(&gLvUnsentLock);
    return hit;
}

static BOOL LVUnsentHasMessage(id msg) {
    if (!msg) return NO;
    NSString *idStr = LVStrOf(LVVal(msg, @"id"));
    if (LVUnsentHasId(idStr)) return YES;
    id tsv = LVVal(msg, @"timestamp");
    long long ts = [tsv respondsToSelector:@selector(longLongValue)] ? [tsv longLongValue] : 0;
    return LVUnsentHasTs(ts);
}

static void LVRefreshVisibleChatCells(void);
static id LVMsgChatObject(id obj);

// GUARD-SKIP 한 ManagedMessage 를 저장하고 text 앞에 "[취소됨] " 를 붙인다.
static void LVMarkMessageUnsent(id msg) {
    if (!msg) return;
    NSString *idStr = @"", *midStr = @"", *textBefore = @"";
    long long ts = 0;
    @try {
        idStr = LVStrOf(LVVal(msg, @"id"));
        id tsv = LVVal(msg, @"timestamp");
        if ([tsv respondsToSelector:@selector(longLongValue)]) ts = [tsv longLongValue];
        id chat = LVMsgChatObject(msg);
        if (chat) midStr = LVStrOf(LVVal(chat, @"mid"));
        id tv = LVVal(msg, @"text");
        if ([tv isKindOfClass:[NSString class]]) textBefore = (NSString *)tv;
    } @catch (NSException *e) {}
    BOOL added = LVUnsentRecord(idStr, ts, midStr);
    BOOL prefixed = NO;
    @try {
        if (![textBefore hasPrefix:kLVUnsentPrefix]) {
            NSString *newText = [kLVUnsentPrefix stringByAppendingString:textBefore ?: @""];
            [msg setValue:newText forKey:@"text"];
            prefixed = YES;
        }
    } @catch (NSException *e) {}
    LVLogFormat(@"[LV][D] UNSENT-RECORD added=%d id=%@ ts=%lld mid=%@ prefix=%d textBefore=\"%@\" total=%lu",
                added ? 1 : 0, LVTrunc(idStr, 40), ts, LVTrunc(midStr, 40), prefixed ? 1 : 0,
                LVTrunc(textBefore, 60), (unsigned long)LVUnsentCount());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LVRefreshVisibleChatCells();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LVRefreshVisibleChatCells();
    });
}

#pragma mark - 일반 '삭제' vs '보내기 취소' 구분

static NSTimeInterval gLvLocalDeleteUntil = 0;   // '삭제' 탭 후 5초간은 로컬 삭제로 간주
static NSTimeInterval gLvUnsendTapAt = 0;

static BOOL LVIsLocalDeleteTitle(NSString *t) {
    if (![t isKindOfClass:[NSString class]]) return NO;
    NSString *s = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return NO;
    if ([s isEqualToString:@"삭제"]) return YES;
    if ([s rangeOfString:@"삭제"].location != NSNotFound &&
        [s rangeOfString:@"모두"].location == NSNotFound &&
        [s rangeOfString:@"보내기"].location == NSNotFound &&
        [s rangeOfString:@"취소"].location == NSNotFound) return YES;
    return NO;
}

static BOOL LVInLocalDeleteWindow(void) {
    return (gLvLocalDeleteUntil > 0 && LVNow() < gLvLocalDeleteUntil);
}

#pragma mark - CoreData 객체 판별/요약

static Class LVManagedMessageClass(void) {
    static Class c = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = NSClassFromString(@"ManagedMessage"); });
    return c;
}

static Class LVManagedChatClass(void) {
    static Class c = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = NSClassFromString(@"ManagedChat"); });
    return c;
}

static BOOL LVIsManagedMessage(id obj) {
    if (!obj) return NO;
    @try {
        Class c = LVManagedMessageClass();
        if (c) return [obj isKindOfClass:c];
    } @catch (NSException *e) {}
    return NO;
}

static BOOL LVIsManagedChat(id obj) {
    if (!obj) return NO;
    @try {
        Class c = LVManagedChatClass();
        if (c) return [obj isKindOfClass:c];
    } @catch (NSException *e) {}
    return NO;
}

static NSString *LVOIDShort(id obj) {
    @try {
        SEL oidSel = NSSelectorFromString(@"objectID");
        if (![obj respondsToSelector:oidSel]) return @"?";
        IMP imp = [obj methodForSelector:oidSel];
        id oid = imp ? ((id (*)(id, SEL))imp)(obj, oidSel) : nil;
        if (!oid) return @"?";
        id uri = nil;
        SEL uriSel = NSSelectorFromString(@"URIRepresentation");
        if ([oid respondsToSelector:uriSel]) {
            IMP uimp = [oid methodForSelector:uriSel];
            uri = uimp ? ((id (*)(id, SEL))uimp)(oid, uriSel) : nil;
        }
        NSString *u = [uri isKindOfClass:[NSURL class]] ? [(NSURL *)uri absoluteString] : @"";
        if (u.length > 0) {
            NSString *last = u.lastPathComponent;
            if (last.length > 0) return last;
            return LVTrunc(u, 60);
        }
        return LVTrunc(oid, 60);
    } @catch (NSException *e) { return @"?"; }
}

static id LVVal(id obj, NSString *key) {
    if (!obj || key.length == 0) return nil;
    @try {
        // v2: 값이 fault 상태여도 실제 값을 읽도록 valueForKey: 를 먼저 쓴다.
        // (v1 은 primitiveValueForKey: 를 먼저 써서 fault 인 ManagedMessage 의 text 가 nil 로 찍혔다)
        id v = [obj valueForKey:key];
        if (v) return v;
    } @catch (NSException *e) {}
    @try {
        SEL pv = NSSelectorFromString(@"primitiveValueForKey:");
        if ([obj respondsToSelector:pv]) {
            IMP imp = [obj methodForSelector:pv];
            if (imp) return ((id (*)(id, SEL, NSString *))imp)(obj, pv, key);
        }
    } @catch (NSException *e) {}
    return nil;
}

static NSString *LVChatSummary(id obj) {
    NSMutableString *s = [NSMutableString string];
    @try {
        [s appendFormat:@"oid=%@", LVOIDShort(obj)];
        id mid = LVVal(obj, @"mid");
        if (mid) [s appendFormat:@" mid=%@", LVTrunc(mid, 40)];
        id unread = LVVal(obj, @"unread");
        if (unread) [s appendFormat:@" unread=%@", LVTrunc(unread, 10)];
        id typ = LVVal(obj, @"type");
        if (typ) [s appendFormat:@" type=%@", LVTrunc(typ, 10)];
    } @catch (NSException *e) {}
    return s;
}

static id LVMsgChatObject(id obj) {
    @try {
        SEL sel = NSSelectorFromString(@"managedChat");
        if ([obj respondsToSelector:sel]) {
            IMP imp = [obj methodForSelector:sel];
            if (imp) {
                id chat = ((id (*)(id, SEL))imp)(obj, sel);
                if (chat) return chat;
            }
        }
        return LVVal(obj, @"chat");
    } @catch (NSException *e) { return nil; }
}

static NSString *LVMsgSummary(id obj) {
    NSMutableString *s = [NSMutableString string];
    @try {
        [s appendFormat:@"oid=%@", LVOIDShort(obj)];
        id idv = LVVal(obj, @"id");
        if (idv) [s appendFormat:@" id=%@", LVTrunc(idv, 40)];
        id mt = LVVal(obj, @"messageType");
        if (mt) [s appendFormat:@" type=%@", LVTrunc(mt, 12)];
        id ct = LVVal(obj, @"contentType");
        if (ct) [s appendFormat:@" ctype=%@", LVTrunc(ct, 12)];
        id ss = LVVal(obj, @"sendStatus");
        if (ss) [s appendFormat:@" send=%@", LVTrunc(ss, 12)];
        id txt = LVVal(obj, @"text");
        if (txt) [s appendFormat:@" text=\"%@\"", LVTrunc(txt, 80)];
        id cm = LVVal(obj, @"contentMetadata");
        if (cm) [s appendFormat:@" cm=%@", LVTrunc(cm, 24)];
        id chat = LVMsgChatObject(obj);
        if (chat) {
            id mid = LVVal(chat, @"mid");
            if (mid) [s appendFormat:@" mid=%@", LVTrunc(mid, 40)];
        }
        id ts = LVVal(obj, @"timestamp");
        if (ts) [s appendFormat:@" ts=%@", LVTrunc(ts, 24)];
    } @catch (NSException *e) {}
    return s;
}

static NSString *LVDescribeObj(id v, NSUInteger max) {
    if (!v) return @"nil";
    @try {
        if ([v isKindOfClass:[NSString class]]) {
            return [NSString stringWithFormat:@"\"%@\"", LVTrunc(v, max)];
        }
        if ([v isKindOfClass:[NSData class]]) {
            return [NSString stringWithFormat:@"<NSData %luB>", (unsigned long)[(NSData *)v length]];
        }
        if (LVIsManagedMessage(v)) {
            return [NSString stringWithFormat:@"{%@}", LVMsgSummary(v)];
        }
        if (LVIsManagedChat(v)) {
            return [NSString stringWithFormat:@"{%@}", LVChatSummary(v)];
        }
        if ([v isKindOfClass:[NSArray class]]) {
            NSArray *a = (NSArray *)v;
            NSMutableArray *p = [NSMutableArray array];
            NSUInteger n = a.count < 3 ? a.count : 3;
            for (NSUInteger i = 0; i < n; i++) [p addObject:LVDescribeObj(a[i], 50)];
            return [NSString stringWithFormat:@"[%lu|%@%@]", (unsigned long)a.count,
                    [p componentsJoinedByString:@","], a.count > n ? @",…" : @""];
        }
        if ([v isKindOfClass:[NSSet class]]) {
            NSSet *st = (NSSet *)v;
            id any = [st anyObject];
            return [NSString stringWithFormat:@"{%lu|%@}", (unsigned long)st.count,
                    any ? LVDescribeObj(any, 50) : @"-"];
        }
        return LVTrunc(v, max);
    } @catch (NSException *e) { return @"?"; }
}

static NSString *LVUserInfoSummary(NSDictionary *ui) {
    if (![ui isKindOfClass:[NSDictionary class]] || ui.count == 0) return @"{}";
    NSMutableArray *parts = [NSMutableArray array];
    NSUInteger n = 0;
    @try {
        for (id k in ui) {
            if (n >= 6) { [parts addObject:@"…"]; break; }
            id v = ui[k];
            [parts addObject:[NSString stringWithFormat:@"%@=%@", LVTrunc(k, 30), LVDescribeObj(v, 60)]];
            n++;
        }
    } @catch (NSException *e) {}
    return [parts componentsJoinedByString:@" "];
}

#pragma mark - 런타임 훅 도우미

// cls 자신의 method list 안에서만 교체한다(상속된 메서드를 가진 상위 클래스를 건드리지 않음).
// 클래스에 구현이 없으면 class_addMethod 로 override 를 얹고, 그 상속 구현(prev)을 돌려준다.
static IMP LVHookMethod(Class cls, SEL sel, IMP newIMP) {
    if (!cls || !sel || !newIMP) return NULL;
    @try {
        Method mine = NULL;
        unsigned int n = 0;
        Method *ms = class_copyMethodList(cls, &n);
        if (ms) {
            for (unsigned int i = 0; i < n; i++) {
                if (method_getName(ms[i]) == sel) { mine = ms[i]; break; }
            }
            free(ms);
        }
        if (mine) {
            IMP prev = method_getImplementation(mine);
            if (prev == newIMP) return prev;
            method_setImplementation(mine, newIMP);
            return prev;
        }
        Method inherited = class_getInstanceMethod(cls, sel);
        if (!inherited) return NULL;
        IMP prev = method_getImplementation(inherited);
        class_addMethod(cls, sel, newIMP, method_getTypeEncoding(inherited));
        return prev;
    } @catch (NSException *e) { return NULL; }
}

#pragma mark - 훅 상태/전역

static void (*gLvOrigDeleteObject)(id, SEL, id) = NULL;
static void (*gLvOrigDeleteObjects)(id, SEL, NSArray *) = NULL;
static void (*gLvOrigPrepareForDeletion)(id, SEL) = NULL;
static void (*gLvOrigSetContentType)(id, SEL, short) = NULL;   // v3: ManagedMessage -setContentType:
static BOOL gLvSetContentTypeHooked = NO;
static void (*gLvOrigChatPrepareForDeletion)(id, SEL) = NULL;
static void (*gLvOrigDeleteAndAllMessages)(id, SEL) = NULL;
static BOOL (*gLvOrigCanUnsendMessage)(id, SEL) = NULL;
static id (*gLvOrigExecuteRequest)(id, SEL, id, id, NSError **) = NULL;

static void (*gLvOrigLinePB)(id, SEL, id) = NULL;
static void (*gLvOrigLinePBW)(id, SEL, id) = NULL;
static void (*gLvOrigTalkPB)(id, SEL, id) = NULL;
static void (*gLvOrigTalkPBW)(id, SEL, id) = NULL;

static void (*gLvOrigWindowSendEvent)(id, SEL, UIEvent *) = NULL;
static void (*gLvOrigWindowMotion)(id, SEL, UIEventSubtype, UIEvent *) = NULL;
static void (*gLvOrigAppMotion)(id, SEL, UIEventSubtype, UIEvent *) = NULL;
static void (*gLvOrigPresent)(id, SEL, UIViewController *, BOOL, void (^)(void)) = NULL;
static void (*gLvOrigAddAction)(id, SEL, UIAlertAction *) = NULL;
static IMP gLvOrigAlertActionWithTitle = NULL;

static BOOL gLvH1DeleteObject = NO;
static BOOL gLvH1DeleteObjects = NO;
static BOOL gLvH2Batch = NO;
static BOOL gLvH3Prepare = NO;
static BOOL gLvH6Perform = NO;
static BOOL gLvH8Chat = NO;
static BOOL gLvUIWindow = NO;
static BOOL gLvUIMotion = NO;
static BOOL gLvUIAlertAction = NO;
static BOOL gLvUIAddAction = NO;
static BOOL gLvUIPresent = NO;
static BOOL gLvNCHook = NO;
static BOOL gLvCellHook = NO;

static void (*gLvOrigPostNameObjInfo)(id, SEL, NSString *, id, NSDictionary *) = NULL;
static void (*gLvOrigPostNameObj)(id, SEL, NSString *, id) = NULL;
static void (*gLvOrigPostNotification)(id, SEL, NSNotification *) = NULL;
static void (*gLvOrigCellLayoutSubviews)(id, SEL) = NULL;
static void (*gLvOrigCellPrepareForReuse)(id, SEL) = NULL;

static int gLvSkipCount = 0;
static __thread int tLvChatDeleteDepth = 0;

static pthread_mutex_t gLvBurstLock = PTHREAD_MUTEX_INITIALIZER;
static NSTimeInterval gLvDelTimes[8] = {0};
static int gLvDelTimeIdx = 0;
static NSTimeInterval gLvBulkBypassUntil = 0;
static NSTimeInterval gLvChatDeleteBypassUntil = 0;

#pragma mark - 3-a) CoreData 삭제 훅 + 가드

// 최근 1.5초 안에 단건 메시지 삭제가 6건 이상 몰리면 "일괄 삭제"로 보고 3초간 가드를 우회한다.
static BOOL LVBurstBypass(void) {
    NSTimeInterval now = LVNow();
    BOOL bypass = NO;
    int cnt = 0;
    pthread_mutex_lock(&gLvBurstLock);
    if (now < gLvBulkBypassUntil) {
        bypass = YES;
    } else {
        gLvDelTimes[gLvDelTimeIdx & 7] = now;
        gLvDelTimeIdx++;
        for (int i = 0; i < 8; i++) {
            if (gLvDelTimes[i] > 0 && now - gLvDelTimes[i] < 1.5) cnt++;
        }
        if (cnt >= 6) {
            gLvBulkBypassUntil = now + 3.0;
            bypass = YES;
        }
    }
    pthread_mutex_unlock(&gLvBurstLock);
    if (cnt >= 6 && bypass) {
        static int burstLogs = 0;
        if (__atomic_fetch_add(&burstLogs, 1, __ATOMIC_RELAXED) < 5) {
            LVLogFormat(@"[LV][D] GUARD-BURST count=%d → bulk bypass 3s", cnt);
        }
    }
    return bypass;
}

// 이 메시지 삭제를 가드가 막지 않고 통과시켜야 하는가? (채팅방 전체 삭제·버스트·고아 메시지)
static BOOL LVShouldBypassGuardForMessage(id msg) {
    if (tLvChatDeleteDepth > 0) return YES;
    NSTimeInterval now = LVNow();
    if (now < gLvChatDeleteBypassUntil) return YES;
    if (now < gLvBulkBypassUntil) return YES;
    @try {
        id chat = LVMsgChatObject(msg);
        if (!chat) return YES;
        Class mo = NSClassFromString(@"NSManagedObject");
        if (mo && [chat isKindOfClass:mo]) {
            id c = chat;
            if (LVInvokeBool0(c, @"isDeleted", NO)) return YES;
            id ctx = LVInvoke0(c, @"managedObjectContext");
            if (!ctx) return YES;
            id dels = LVInvoke0(ctx, @"deletedObjects");
            if ([dels isKindOfClass:[NSSet class]] && [(NSSet *)dels containsObject:c]) return YES;
        }
    } @catch (NSException *e) {}
    return LVBurstBypass();
}

// v3: 수신측 보내기 취소 placeholder(ctype=101)는 LINE UI 가 그리지 않는다(v2 로그: text="", cm=nil).
// GUARD-SKIP 으로 DB 에는 남겼으므로, 텍스트 말풍선(ctype 0)으로 바꿔 화면에 "[취소됨]" 이 보이게 한다.
static void LVConvertUnsentPlaceholderIfNeeded(id msg) {
    if (!msg) return;
    @try {
        id ctv = LVVal(msg, @"contentType");
        long long ct = [ctv respondsToSelector:@selector(longLongValue)] ? [ctv longLongValue] : 0;
        if (ct != 101) return;
        NSString *tv = LVVal(msg, @"text");
        if (![tv isKindOfClass:[NSString class]]) tv = @"";
        if (tv.length == 0 || [tv isEqualToString:kLVUnsentPrefix]) {
            // v2 는 빈 텍스트에 "[취소됨] " 를 붙였지만 화면에 그려지지 않았다
            [msg setValue:@"[취소됨]" forKey:@"text"];
        }
        if (gLvOrigSetContentType) {
            gLvOrigSetContentType(msg, NSSelectorFromString(@"setContentType:"), 0);
            LVLogFormat(@"[LV][D] CTYPE-101-CONVERT oid=%@ → ctype=0 text=\"%@\"",
                        LVOIDShort(msg), LVTrunc(LVVal(msg, @"text"), 60));
        } else {
            // setContentType 원본 IMP 가 없어도 KVC 로 시도
            [msg setValue:@(0) forKey:@"contentType"];
            LVLogFormat(@"[LV][D] CTYPE-101-CONVERT-KVC oid=%@ → ctype=0", LVOIDShort(msg));
        }
    } @catch (NSException *e) {}
}

// v3: 실제 내용이 있는 메시지를 101(취소됨 placeholder)로 바꾸는 호출은 가드 ON 일 때 막는다.
// (deleteMessages 의 hasTemporaryID && sendStatus==1 분기에서 setContentType:101 을 쓰는 경우 대비)
static void LVHookSetContentType(id self, SEL _cmd, short val) {
    BOOL block = NO;
    if (val == 101 && LVGuardOn() && !LVInLocalDeleteWindow()) {
        @try {
            long long old = 0;
            id ov = LVVal(self, @"contentType");
            if ([ov respondsToSelector:@selector(longLongValue)]) old = [ov longLongValue];
            id tv = LVVal(self, @"text");
            BOOL hasText = ([tv isKindOfClass:[NSString class]] && [(NSString *)tv length] > 0);
            id cm = LVVal(self, @"contentMetadata");
            BOOL hasCM = (cm != nil);
            if (old != 101 && (old != 0 || hasText || hasCM)) {
                block = YES;
                LVLogFormat(@"[LV][D] CTYPE-BLOCK oid=%@ old=%lld hasText=%d hasCM=%d → 101 차단",
                            LVOIDShort(self), old, hasText ? 1 : 0, hasCM ? 1 : 0);
                LVMarkMessageUnsent(self);
            }
        } @catch (NSException *e) {}
    }
    if (block) return;
    if (gLvOrigSetContentType) gLvOrigSetContentType(self, _cmd, val);
}

static void LVEnsureSetContentTypeHook(id msg) {
    if (gLvSetContentTypeHooked || !msg) return;
    @try {
        Class cls = object_getClass(msg);
        if (!cls) return;
        SEL sel = NSSelectorFromString(@"setContentType:");
        Method m = class_getInstanceMethod(cls, sel);
        if (!m) return;
        IMP cur = method_getImplementation(m);
        if (cur == (IMP)LVHookSetContentType) { gLvSetContentTypeHooked = YES; return; }
        gLvOrigSetContentType = (void (*)(id, SEL, short))cur;
        method_setImplementation(m, (IMP)LVHookSetContentType);
        gLvSetContentTypeHooked = YES;
        LVLogFormat(@"[LV][I] CTYPE-HOOK installed cls=%@", NSStringFromClass(cls) ?: @"?");
    } @catch (NSException *e) {}
}

static void LVHookDeleteObject(id self, SEL _cmd, id obj) {
    BOOL skip = NO;
    @try {
        if (LVIsManagedMessage(obj)) {
            LVEnsureSetContentTypeHook(obj);
            LVLogFormat(@"[LV][D] HOOK-DELOBJ %@ main=%d", LVMsgSummary(obj), [NSThread isMainThread] ? 1 : 0);
            if (LVGuardOn()) {
                if (LVInLocalDeleteWindow()) {
                    // '삭제' 탭 직후: 내 화면에서만 지우는 로컬 삭제 → 정상 삭제 통과
                    LVLogFormat(@"[LV][D] LOCALDEL-PASS deleteObject oid=%@", LVOIDShort(obj));
                } else if (LVShouldBypassGuardForMessage(obj)) {
                    LVLogFormat(@"[LV][D] GUARD-BYPASS deleteObject oid=%@", LVOIDShort(obj));
                } else {
                    skip = YES;
                    __atomic_fetch_add(&gLvSkipCount, 1, __ATOMIC_RELAXED);
                    LVLogFormat(@"[LV][D] GUARD-SKIP deleteObject oid=%@ text=\"%@\"",
                                LVOIDShort(obj), LVTrunc(LVVal(obj, @"text"), 80));
                    LVMarkMessageUnsent(obj);
                    LVConvertUnsentPlaceholderIfNeeded(obj);
                }
            }
        } else if (LVIsManagedChat(obj)) {
            LVLogFormat(@"[LV][D] HOOK-DELOBJ CHAT %@", LVChatSummary(obj));
        }
    } @catch (NSException *e) {}
    if (skip) return;
    if (gLvOrigDeleteObject) gLvOrigDeleteObject(self, _cmd, obj);
}

static void LVHookDeleteObjects(id self, SEL _cmd, NSArray *objects) {
    NSArray *pass = objects;
    @try {
        if (![objects isKindOfClass:[NSArray class]] || objects.count == 0) {
            if (gLvOrigDeleteObjects) gLvOrigDeleteObjects(self, _cmd, objects);
            return;
        }
        NSUInteger msgCount = 0;
        for (id o in objects) if (LVIsManagedMessage(o)) msgCount++;
        if (msgCount == 0) {
            for (id o in objects) {
                if (LVIsManagedChat(o)) {
                    static int chatDelObjsLogs = 0;
                    if (__atomic_fetch_add(&chatDelObjsLogs, 1, __ATOMIC_RELAXED) < 10)
                        LVLogFormat(@"[LV][D] HOOK-DELOBJS CHAT %@", LVChatSummary(o));
                }
            }
            if (gLvOrigDeleteObjects) gLvOrigDeleteObjects(self, _cmd, objects);
            return;
        }
        NSUInteger shown = 0;
        for (id o in objects) {
            if (LVIsManagedMessage(o)) {
                if (shown < 10) { LVLogFormat(@"[LV][D] HOOK-DELOBJS %@", LVMsgSummary(o)); shown++; }
            }
        }
        if (shown < msgCount)
            LVLogFormat(@"[LV][D] HOOK-DELOBJS count=%lu (shown %lu)", (unsigned long)msgCount, (unsigned long)shown);
        if (LVGuardOn()) {
            if (LVInLocalDeleteWindow()) {
                LVLogFormat(@"[LV][D] LOCALDEL-PASS deleteObjects count=%lu", (unsigned long)msgCount);
            } else {
            BOOL bulk = (msgCount >= 5) || (tLvChatDeleteDepth > 0) ||
                        (LVNow() < gLvChatDeleteBypassUntil) || (LVNow() < gLvBulkBypassUntil);
            if (bulk) {
                LVLogFormat(@"[LV][D] GUARD-BYPASS deleteObjects count=%lu (bulk/chatdel)", (unsigned long)msgCount);
            } else {
                NSMutableArray *kept = [NSMutableArray arrayWithCapacity:objects.count];
                NSUInteger skipped = 0;
                for (id o in objects) {
                    if (LVIsManagedMessage(o)) {
                        if (LVShouldBypassGuardForMessage(o)) {
                            [kept addObject:o];
                        } else {
                            skipped++;
                            LVMarkMessageUnsent(o);
                            LVConvertUnsentPlaceholderIfNeeded(o);
                        }
                    } else {
                        [kept addObject:o];
                    }
                }
                if (skipped > 0) {
                    __atomic_fetch_add(&gLvSkipCount, (int)skipped, __ATOMIC_RELAXED);
                    LVLogFormat(@"[LV][D] GUARD-SKIP deleteObjects skipped=%lu passed=%lu",
                                (unsigned long)skipped, (unsigned long)kept.count);
                    if (kept.count == 0) return;
                    pass = kept;
                }
            }
            }
        }
    } @catch (NSException *e) { pass = objects; }
    if (gLvOrigDeleteObjects) gLvOrigDeleteObjects(self, _cmd, pass);
}

static void LVHookPrepareForDeletion(id self, SEL _cmd) {
    @try {
        LVLogFormat(@"[LV][D] HOOK-PFD %@%@", LVMsgSummary(self),
                    tLvChatDeleteDepth > 0 ? @" ctx=chatdel" : @"");
    } @catch (NSException *e) {}
    if (gLvOrigPrepareForDeletion) gLvOrigPrepareForDeletion(self, _cmd);
}

static void LVHookChatPrepareForDeletion(id self, SEL _cmd) {
    @try {
        gLvChatDeleteBypassUntil = LVNow() + 5.0;
        static int logs = 0;
        if (__atomic_fetch_add(&logs, 1, __ATOMIC_RELAXED) < 30)
            LVLogFormat(@"[LV][D] HOOK-PFD CHAT %@", LVChatSummary(self));
    } @catch (NSException *e) {}
    if (gLvOrigChatPrepareForDeletion) gLvOrigChatPrepareForDeletion(self, _cmd);
}

static void LVHookDeleteAndAllMessages(id self, SEL _cmd) {
    tLvChatDeleteDepth++;
    gLvChatDeleteBypassUntil = LVNow() + 5.0;
    @try { LVLogFormat(@"[LV][D] HOOK-CHATDEL begin %@", LVChatSummary(self)); } @catch (NSException *e) {}
    @try {
        if (gLvOrigDeleteAndAllMessages) gLvOrigDeleteAndAllMessages(self, _cmd);
    } @finally {
        tLvChatDeleteDepth--;
    }
}

static BOOL LVHookCanUnsendMessage(id self, SEL _cmd) {
    BOOL r = NO;
    @try { if (gLvOrigCanUnsendMessage) r = gLvOrigCanUnsendMessage(self, _cmd); } @catch (NSException *e) { r = NO; }
    @try {
        static int logs = 0;
        if (__atomic_fetch_add(&logs, 1, __ATOMIC_RELAXED) < 20)
            LVLogFormat(@"[LV][D] HOOK-CANUNSEND %@ → %d", LVChatSummary(self), r ? 1 : 0);
    } @catch (NSException *e) {}
    return r;
}

static id LVHookExecuteRequest(id self, SEL _cmd, id req, id ctx, NSError **err) {
    @try {
        Class cDel = NSClassFromString(@"NSBatchDeleteRequest");
        Class cUpd = NSClassFromString(@"NSBatchUpdateRequest");
        if (cDel && [req isKindOfClass:cDel]) {
            id fr = LVInvoke0(req, @"fetchRequest");
            id en = LVInvoke0(fr, @"entityName");
            id pred = LVInvoke0(fr, @"predicate");
            LVLogFormat(@"[LV][D] HOOK-BATCH delete entity=%@ pred=%@",
                        LVTrunc(en, 40), LVTrunc(pred, 100));
        } else if (cUpd && [req isKindOfClass:cUpd]) {
            id en = LVInvoke0(req, @"entityName");
            id props = LVInvoke0(req, @"propertiesToUpdate");
            id pred = LVInvoke0(req, @"predicate");
            NSMutableArray *keys = [NSMutableArray array];
            if ([props isKindOfClass:[NSDictionary class]]) {
                for (id k in (NSDictionary *)props) { if (keys.count < 8) [keys addObject:LVTrunc(k, 30)]; }
            }
            LVLogFormat(@"[LV][D] HOOK-BATCH update entity=%@ keys=[%@] pred=%@",
                        LVTrunc(en, 40), [keys componentsJoinedByString:@","], LVTrunc(pred, 100));
        }
    } @catch (NSException *e) {}
    if (gLvOrigExecuteRequest) return gLvOrigExecuteRequest(self, _cmd, req, ctx, err);
    return nil;
}

#pragma mark - 3-b) CoreDataManager performBlock 계열 (H6, 로그 상한)

static void LVLogPerform(NSString *tag, id self, int *counter) {
    int k = __atomic_fetch_add(counter, 1, __ATOMIC_RELAXED);
    if (k >= 8) return;
    LVLogFormat(@"[LV][D] H6 %@ cls=%@ main=%d", tag, NSStringFromClass([self class]) ?: @"?",
                [NSThread isMainThread] ? 1 : 0);
}

static void LVHookLinePB(id self, SEL _cmd, id block) {
    @try { static int c = 0; LVLogPerform(@"Line.performBlock", self, &c); } @catch (NSException *e) {}
    if (gLvOrigLinePB) gLvOrigLinePB(self, _cmd, block);
}
static void LVHookLinePBW(id self, SEL _cmd, id block) {
    @try { static int c = 0; LVLogPerform(@"Line.performBlockAndWait", self, &c); } @catch (NSException *e) {}
    if (gLvOrigLinePBW) gLvOrigLinePBW(self, _cmd, block);
}
static void LVHookTalkPB(id self, SEL _cmd, id block) {
    @try { static int c = 0; LVLogPerform(@"Talk.performBlock", self, &c); } @catch (NSException *e) {}
    if (gLvOrigTalkPB) gLvOrigTalkPB(self, _cmd, block);
}
static void LVHookTalkPBW(id self, SEL _cmd, id block) {
    @try { static int c = 0; LVLogPerform(@"Talk.performBlockAndWait", self, &c); } @catch (NSException *e) {}
    if (gLvOrigTalkPBW) gLvOrigTalkPBW(self, _cmd, block);
}

#pragma mark - 4) UI 훅

static int gLvSuppressUILog = 0;   // 우리 메뉴(LineVanish)의 액션/화면은 로그하지 않는다.

static void LVPresentMenu(void);
static void LVShowCopiedAlert(void);
static void LVToggleGuardAndShow(void);

static UIViewController *LVTopViewController(void) {
    UIWindow *win = nil;
    @try {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { win = w; break; }
            }
            if (win) break;
        }
        if (!win) win = [UIApplication sharedApplication].keyWindow;
        UIViewController *vc = win.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;
        return vc;
    } @catch (NSException *e) { return nil; }
}

// 뷰(또는 상위 뷰)에서 ManagedMessage 객체를 찾아본다. 실패는 정상(로그용 보조).
static id LVFindMessageInView(UIView *view) {
    Class mm = LVManagedMessageClass();
    if (!mm || !view) return nil;
    UIView *v = view;
    for (int depth = 0; depth < 7 && v; depth++) {
        @try {
            NSArray<NSString *> *sels = @[@"message", @"managedMessage", @"messageItem", @"messageModel"];
            for (NSString *sn in sels) {
                id x = LVInvoke0(v, sn);
                if (!x) continue;
                if ([x isKindOfClass:mm]) return x;
                // 래퍼(뷰모델 등)면 그 안의 message/managedMessage 를 한 단계 더 본다
                for (NSString *sn2 in @[@"message", @"managedMessage"]) {
                    id y = LVInvoke0(x, sn2);
                    if (y && [y isKindOfClass:mm]) return y;
                }
            }
        } @catch (NSException *e) {}
        v = v.superview;
    }
    return nil;
}

static NSString *LVViewChain(UIView *view, int maxDepth) {
    NSMutableArray *parts = [NSMutableArray array];
    UIView *v = view;
    for (int i = 0; i < maxDepth && v; i++) {
        NSString *cn = nil;
        @try { cn = NSStringFromClass([v class]) ?: @"?"; } @catch (NSException *e) { cn = @"?"; }
        [parts addObject:cn];
        v = v.superview;
    }
    return [parts componentsJoinedByString:@"<"];
}

static void LVHookWindowSendEvent(id self, SEL _cmd, UIEvent *event) {
    @try {
        if (event && event.type == UIEventTypeTouches) {
            static int touchLogs = 0;
            if (__atomic_load_n(&touchLogs, __ATOMIC_RELAXED) < 60) {
                NSSet<UITouch *> *touches = event.allTouches;
                for (UITouch *t in touches) {
                    if (t.phase != UITouchPhaseBegan) continue;
                    UIView *v = t.view;
                    if (!v) continue;
                    NSString *chain = LVViewChain(v, 6);
                    NSString *lc = chain.lowercaseString ?: @"";
                    BOOL bubble = [lc rangeOfString:@"bubble"].location != NSNotFound ||
                                  [lc rangeOfString:@"message"].location != NSNotFound;
                    if (!bubble) continue;
                    id msg = LVFindMessageInView(v);
                    int k = __atomic_fetch_add(&touchLogs, 1, __ATOMIC_RELAXED);
                    if (k >= 60) break;
                    if (msg) {
                        LVLogFormat(@"[LV][D] TOUCH chain=%@ msg=%@", chain, LVMsgSummary(msg));
                    } else {
                        LVLogFormat(@"[LV][D] TOUCH chain=%@", chain);
                    }
                }
            }
        }
    } @catch (NSException *e) {}
    if (gLvOrigWindowSendEvent) gLvOrigWindowSendEvent(self, _cmd, event);
}

static NSTimeInterval gLvLastShake = 0;

static void LVHandleShake(void) {
    NSTimeInterval now = LVNow();
    if (now - gLvLastShake < 0.8) return;
    gLvLastShake = now;
    LVPresentMenu();
}

static void LVHookWindowMotion(id self, SEL _cmd, UIEventSubtype subtype, UIEvent *event) {
    if (subtype == UIEventSubtypeMotionShake) { LVHandleShake(); return; }
    if (gLvOrigWindowMotion) gLvOrigWindowMotion(self, _cmd, subtype, event);
}

static void LVHookAppMotion(id self, SEL _cmd, UIEventSubtype subtype, UIEvent *event) {
    if (subtype == UIEventSubtypeMotionShake) { LVHandleShake(); return; }
    if (gLvOrigAppMotion) gLvOrigAppMotion(self, _cmd, subtype, event);
}

static void LVHookPresent(id self, SEL _cmd, UIViewController *vc, BOOL animated, void (^completion)(void)) {
    @try {
        if (!gLvSuppressUILog && vc) {
            static int presentLogs = 0;
            if (__atomic_fetch_add(&presentLogs, 1, __ATOMIC_RELAXED) < 100) {
                if ([vc isKindOfClass:[UIAlertController class]]) {
                    UIAlertController *ac = (UIAlertController *)vc;
                    NSMutableArray *acts = [NSMutableArray array];
                    for (UIAlertAction *a in ac.actions) {
                        [acts addObject:[NSString stringWithFormat:@"%@(%ld)", LVTrunc(a.title, 30), (long)a.style]];
                    }
                    LVLogFormat(@"[LV][D] ALERT-PRESENT title=\"%@\" msg=\"%@\" actions=[%@]",
                                LVTrunc(ac.title, 60), LVTrunc(ac.message, 120),
                                [acts componentsJoinedByString:@", "]);
                } else {
                    LVLogFormat(@"[LV][D] PRESENT cls=%@", NSStringFromClass([vc class]) ?: @"?");
                }
            }
        }
    } @catch (NSException *e) {}
    if (gLvOrigPresent) gLvOrigPresent(self, _cmd, vc, animated, completion);
}

static void LVHookAddAction(id self, SEL _cmd, UIAlertAction *action) {
    @try {
        if (!gLvSuppressUILog && action) {
            static int logs = 0;
            if (__atomic_fetch_add(&logs, 1, __ATOMIC_RELAXED) < 100) {
                LVLogFormat(@"[LV][D] ALERT-ADD title=\"%@\" style=%ld",
                            LVTrunc(action.title, 60), (long)action.style);
            }
        }
    } @catch (NSException *e) {}
    if (gLvOrigAddAction) gLvOrigAddAction(self, _cmd, action);
}

typedef void (^LVAlertHandlerBlock)(UIAlertAction *action);
typedef void *(*LVAlertActionWithTitleIMP)(id, SEL, NSString *, NSInteger, void *);

static void *LVHookAlertActionWithTitle(id self, SEL _cmd, NSString *title, NSInteger style, void *handlerRaw) {
    LVAlertActionWithTitleIMP fn = (LVAlertActionWithTitleIMP)gLvOrigAlertActionWithTitle;
    if (!fn) return NULL;
    LVAlertHandlerBlock handler = handlerRaw ? (__bridge LVAlertHandlerBlock)handlerRaw : nil;
    LVAlertHandlerBlock wrapped = nil;
    BOOL own = (gLvSuppressUILog > 0);
    @try {
        NSString *t = [title isKindOfClass:[NSString class]] ? [title copy] : @"";
        if (!own) {
            static int createLogs = 0;
            if (__atomic_fetch_add(&createLogs, 1, __ATOMIC_RELAXED) < 100) {
                LVLogFormat(@"[LV][D] ALERT-ACT title=\"%@\" style=%ld", LVTrunc(t, 60), (long)style);
            }
        }
        if (handler) {
            wrapped = ^(UIAlertAction *action) {
                @try {
                    if (!own) {
                        static int tapLogs = 0;
                        if (__atomic_fetch_add(&tapLogs, 1, __ATOMIC_RELAXED) < 100) {
                            LVLogFormat(@"[LV][D] ALERT-TAP title=\"%@\" style=%ld main=%d", LVTrunc(t, 60), (long)style, [NSThread isMainThread] ? 1 : 0);
                        }
                        if (LVIsLocalDeleteTitle(t)) {
                            gLvLocalDeleteUntil = LVNow() + 5.0;
                            LVLogFormat(@"[LV][D] LOCALDEL-WINDOW 5s by tap \"%@\"", LVTrunc(t, 40));
                        } else if ([t rangeOfString:@"보내기 취소"].location != NSNotFound) {
                            gLvUnsendTapAt = LVNow();
                        }
                    }
                } @catch (NSException *e) {}
                handler(action);
            };
        }
    } @catch (NSException *e) { wrapped = nil; }
    if (wrapped) return fn(self, _cmd, title, style, (__bridge void *)wrapped);
    return fn(self, _cmd, title, style, handlerRaw);
}

#pragma mark - 4-b) NSNotificationCenter 글삭제 알림 차단 (가드 ON)

// deleteMessages 루틴은 deleteObject: 호출 전에 chatUtilWillDeleteMessagesNotification(objectIDs)을
// 포스트한다. 채팅 화면(ChatViewController 등)은 이 알림을 받고 DB 와 무관하게 셀을 즉시 제거하므로,
// v2에서는 가드 ON 이고 로컬 '삭제' 윈도우가 아닐 때 이 알림을 포스트 단계에서 막는다.
static __thread int tLvNCDepth = 0;

static BOOL LVShouldSuppressDeleteNotification(NSString *name, NSDictionary *userInfo) {
    if (![name isKindOfClass:[NSString class]]) return NO;
    if (![name isEqualToString:LV_WILLDEL_NOTIF]) return NO;
    if (!LVGuardOn()) return NO;
    if (LVInLocalDeleteWindow()) return NO;
    if (LVNow() < gLvChatDeleteBypassUntil) return NO;
    return YES;
}

static void LVLogSuppressedNotif(NSString *name, NSDictionary *ui) {
    static int supLogs = 0;
    if (__atomic_fetch_add(&supLogs, 1, __ATOMIC_RELAXED) < 80) {
        LVLogFormat(@"[LV][D] NOTIF-SUPPRESS name=%@ info=%@", LVTrunc(name, 60), LVUserInfoSummary(ui));
    }
}

static void LVHookPostNameObjInfo(id self, SEL _cmd, NSString *name, id object, NSDictionary *userInfo) {
    if (tLvNCDepth == 0 && LVShouldSuppressDeleteNotification(name, userInfo)) {
        tLvNCDepth++;
        LVLogSuppressedNotif(name, userInfo);
        tLvNCDepth--;
        return;
    }
    if (gLvOrigPostNameObjInfo) gLvOrigPostNameObjInfo(self, _cmd, name, object, userInfo);
}

static void LVHookPostNameObj(id self, SEL _cmd, NSString *name, id object) {
    if (tLvNCDepth == 0 && LVShouldSuppressDeleteNotification(name, nil)) {
        tLvNCDepth++;
        LVLogSuppressedNotif(name, nil);
        tLvNCDepth--;
        return;
    }
    if (gLvOrigPostNameObj) gLvOrigPostNameObj(self, _cmd, name, object);
}

static void LVHookPostNotification(id self, SEL _cmd, NSNotification *note) {
    NSString *name = nil;
    NSDictionary *ui = nil;
    @try {
        if ([note isKindOfClass:[NSNotification class]]) { name = note.name; ui = note.userInfo; }
    } @catch (NSException *e) {}
    if (tLvNCDepth == 0 && LVShouldSuppressDeleteNotification(name, ui)) {
        tLvNCDepth++;
        LVLogSuppressedNotif(name, ui);
        tLvNCDepth--;
        return;
    }
    if (gLvOrigPostNotification) gLvOrigPostNotification(self, _cmd, note);
}

#pragma mark - 4-c) [취소됨] 셀 배지 (ChatBaseMessageCell layoutSubviews 훅)

static BOOL LVIsReadableAddr(const void *p) {
    uintptr_t u = (uintptr_t)p;
    if (u < 0x100000000ULL || (u & 7ULL) != 0) return NO;
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static uintptr_t keys[128];
    static BOOL vals[128];
    static int next = 0;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < 128; i++) {
        if (keys[i] == u) { BOOL r = vals[i]; pthread_mutex_unlock(&lock); return r; }
    }
    pthread_mutex_unlock(&lock);
    mach_vm_address_t addr = (mach_vm_address_t)u;
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&info, &count, &obj);
    BOOL ok = (kr == KERN_SUCCESS && (info.protection & VM_PROT_READ) != 0);
    pthread_mutex_lock(&lock);
    keys[next] = u; vals[next] = ok; next = (next + 1) & 127;
    pthread_mutex_unlock(&lock);
    return ok;
}

static BOOL LVLooksLikeObjectPtr(const void *p) {
    if (!LVIsReadableAddr(p)) return NO;
    uintptr_t isa = 0;
    memcpy(&isa, p, sizeof(isa));
    if (!LVIsReadableAddr((const void *)isa)) return NO;
    return YES;
}

static BOOL LVIvarOffset(id obj, const char *name, ptrdiff_t *outOff) {
    if (!obj || !name) return NO;
    @try {
        Class c = object_getClass(obj);
        if (!c) return NO;
        Ivar iv = class_getInstanceVariable(c, name);
        if (!iv) return NO;
        if (outOff) *outOff = ivar_getOffset(iv);
        return YES;
    } @catch (NSException *e) { return NO; }
}

static id LVIvarObject(id obj, const char *name) {
    ptrdiff_t off = 0;
    if (!LVIvarOffset(obj, name, &off)) return nil;
    void *p = NULL;
    memcpy(&p, (const uint8_t *)(__bridge void *)obj + off, sizeof(void *));
    if (!p || !LVLooksLikeObjectPtr(p)) return nil;
    return (__bridge id)p;
}

static BOOL LVIvarRawPointer(id obj, const char *name, void **out) {
    ptrdiff_t off = 0;
    if (!LVIvarOffset(obj, name, &off)) return NO;
    void *p = NULL;
    memcpy(&p, (const uint8_t *)(__bridge void *)obj + off, sizeof(void *));
    if (out) *out = p;
    return YES;
}

static BOOL LVIvarInt64(id obj, const char *name, long long *out) {
    ptrdiff_t off = 0;
    if (!LVIvarOffset(obj, name, &off)) return NO;
    long long v = 0;
    memcpy(&v, (const uint8_t *)(__bridge void *)obj + off, sizeof(v));
    if (out) *out = v;
    return YES;
}

// ---- v3: Swift weak 참조 로더 ----------------------------------------------------------
// 정적 분석(work_line2620): ChatBaseMessageCell.messageViewModel 은 offset 688, 크기 16B 의
// Swift weak 프로토콜 existential 이다(0: weak 저장 슬롯, 8: witness/type). v2 처럼 슬롯을 그대로
// 객체 포인터로 읽으면 nil 이 나온다. Swift 런타임의 swift_unknownObjectWeakLoadStrong 을 dlsym 으로
// 불러 실제 객체를 꺼낸다. 꺼낸 객체는 +1 이므로 다 쓰면 swift_unknownObjectRelease 로 해제한다.
typedef id (*LVWeakLoadStrongFn)(void *);
typedef void (*LVWeakReleaseFn)(id);
static LVWeakLoadStrongFn gLvWeakLoadStrong = NULL;
static LVWeakReleaseFn gLvWeakRelease = NULL;

static void LVLoadSwiftWeakRuntime(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLvWeakLoadStrong = (LVWeakLoadStrongFn)dlsym(RTLD_DEFAULT, "swift_unknownObjectWeakLoadStrong");
        gLvWeakRelease = (LVWeakReleaseFn)dlsym(RTLD_DEFAULT, "swift_unknownObjectRelease");
        if (!gLvWeakLoadStrong) {
            void *h = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_NOW | RTLD_GLOBAL);
            if (h) {
                gLvWeakLoadStrong = (LVWeakLoadStrongFn)dlsym(h, "swift_unknownObjectWeakLoadStrong");
                gLvWeakRelease = (LVWeakReleaseFn)dlsym(h, "swift_unknownObjectRelease");
            }
        }
    });
}

// weak 저장 슬롯 주소에서 객체 로드(+1). 실패면 nil
static id LVWeakLoadStrongAt(void *slot) {
    if (!slot) return nil;
    LVLoadSwiftWeakRuntime();
    if (!gLvWeakLoadStrong) return nil;
    id obj = nil;
    @try { obj = gLvWeakLoadStrong(slot); } @catch (NSException *e) { obj = nil; }
    return obj;
}

static void LVWeakReleaseObj(id obj) {
    if (!obj || !gLvWeakRelease) return;
    @try { gLvWeakRelease(obj); } @catch (NSException *e) {}
}

// 객체의 ivar 슬롯 주소 (없으면 NULL)
static void *LVIvarSlotAddress(id obj, const char *name) {
    ptrdiff_t off = 0;
    if (!LVIvarOffset(obj, name, &off)) return NULL;
    return (void *)((uint8_t *)(__bridge void *)obj + off);
}

static UILabel *LVBadgeMake(UIView *container) {
    UILabel *b = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 54.0, 18.0)];
    b.text = @"[취소됨]";
    b.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
    b.textColor = [UIColor whiteColor];
    b.backgroundColor = [UIColor colorWithRed:0.86 green:0.14 blue:0.14 alpha:0.92];
    b.textAlignment = NSTextAlignmentCenter;
    b.adjustsFontSizeToFitWidth = YES;
    b.minimumScaleFactor = 0.7;
    b.layer.cornerRadius = 5.0;
    b.layer.masksToBounds = YES;
    b.layer.zPosition = 9999.0;
    b.userInteractionEnabled = NO;
    b.tag = LV_BADGE_TAG;
    b.isAccessibilityElement = YES;
    b.accessibilityLabel = @"취소된 메시지";
    b.translatesAutoresizingMaskIntoConstraints = YES;
    b.hidden = YES;
    [container addSubview:b];
    return b;
}

static UIView *LVFindMessageStatusView(id cell, UIView *container) {
    UIView *sv = LVIvarObject(cell, "messageStatusView");
    if ([sv isKindOfClass:[UIView class]] && sv.bounds.size.width > 1.0) return sv;
    UIView *queue[128];
    int tail = 0;
    if (container) queue[tail++] = container;
    for (int head = 0; head < tail && head < 128; head++) {
        UIView *v = queue[head];
        NSString *cn = NSStringFromClass([v class]) ?: @"";
        if ([cn rangeOfString:@"MessageStatus"].location != NSNotFound && v.bounds.size.width > 1.0) return v;
        NSArray<UIView *> *subs = v.subviews;
        NSUInteger n = subs.count < 16 ? subs.count : 16;
        for (NSUInteger i = 0; i < n && tail < 128; i++) queue[tail++] = subs[i];
    }
    return nil;
}

static void LVBadgePlace(UIView *cell, UIView *container, UILabel *badge) {
    if (!container || !badge) return;
    const CGFloat bw = 54.0, bh = 18.0;
    CGFloat cw = container.bounds.size.width;
    CGFloat ch = container.bounds.size.height;
    CGFloat x = cw - bw - 8.0;
    CGFloat y = 6.0;
    UIView *sv = LVFindMessageStatusView(cell, container);
    if (sv) {
        CGRect sr = [sv convertRect:sv.bounds toView:container];
        if (sr.size.width > 1.0 && sr.size.height > 1.0) {
            y = sr.origin.y - bh - 2.0;
            if (sr.origin.x > cw * 0.5) x = sr.origin.x + sr.size.width - bw;   // 보낸(오른쪽)
            else x = sr.origin.x;                                                 // 받은(왼쪽)
        }
    }
    if (x < 4.0) x = 4.0;
    if (x + bw > cw - 4.0) x = cw - bw - 4.0;
    if (x < 4.0) x = 4.0;
    if (y < 2.0) y = 2.0;
    if (y + bh > ch - 2.0) y = ch - bh - 2.0;
    if (y < 2.0) y = 2.0;
    badge.frame = CGRectMake(x, y, bw, bh);
    badge.hidden = NO;
    badge.alpha = 1.0;
    badge.layer.zPosition = 9999.0;
    [container bringSubviewToFront:badge];
}

static void LVBadgeUpdateOnCell(id cell) {
    if (!cell) return;
    UIView *view = (UIView *)cell;
    UIView *container = view;
    if ([cell respondsToSelector:@selector(contentView)]) container = [(UICollectionViewCell *)cell contentView];
    if (!container) return;
    NSString *cn = NSStringFromClass([cell class]) ?: @"";
    if ([cn rangeOfString:@"MessageCell"].location == NSNotFound) return;

    BOOL hit = NO;
    NSString *idStr = nil;
    long long ts = 0;
    id msgObj = nil;
    BOOL msgOwned = NO;   // weak load 로 +1 된 경우 해제 필요
    id vm = nil;
    BOOL vmOwned = NO;
    NSString *vmClass = @"nil";
    int vmWeak = -1;      // -1 슬롯 없음, 0 weak load 실패, 1 weak load 성공

    // v3: ChatBaseMessageCell.messageViewModel (offset 688, 16B weak 프로토콜 existential)
    void *vmSlot = LVIvarSlotAddress(cell, "messageViewModel");
    if (vmSlot) {
        vm = LVWeakLoadStrongAt(vmSlot);
        if (vm) { vmOwned = YES; vmWeak = 1; }
        else {
            vmWeak = 0;
            // v2 방식(슬롯을 그대로 객체 포인터로 읽기) 보조 시도
            void *p = NULL;
            memcpy(&p, vmSlot, sizeof(void *));
            if (p && LVLooksLikeObjectPtr(p)) vm = (__bridge id)p;
        }
    }
    if (vm) {
        vmClass = NSStringFromClass(object_getClass(vm)) ?: @"?";
        @try {
            // 1) ChatMessageViewModel.message (offset 16, Swift weak) → ManagedMessage
            void *msgSlot = LVIvarSlotAddress(vm, "message");
            if (msgSlot) {
                id cand = LVWeakLoadStrongAt(msgSlot);
                if (cand) {
                    if (LVIsManagedMessage(cand)) { msgObj = cand; msgOwned = YES; }
                    else LVWeakReleaseObj(cand);
                }
                if (!msgObj) {
                    void *mp = NULL;
                    memcpy(&mp, msgSlot, sizeof(void *));
                    if (mp && LVLooksLikeObjectPtr(mp)) {
                        id c2 = (__bridge id)mp;
                        if (LVIsManagedMessage(c2)) msgObj = c2;
                    }
                }
            }
            if (!msgObj) {
                @try {
                    id v = [vm valueForKey:@"message"];
                    if (v && LVIsManagedMessage(v)) msgObj = v;
                } @catch (NSException *e) {}
            }
            if (msgObj) {
                idStr = LVStrOf(LVVal(msgObj, @"id"));
                id tsv = LVVal(msgObj, @"timestamp");
                if ([tsv respondsToSelector:@selector(longLongValue)]) ts = [tsv longLongValue];
                hit = LVUnsentHasMessage(msgObj);
            }
            if (!hit) {
                long long vt = 0;
                if (LVIvarInt64(vm, "timestamp", &vt) && vt > 100000000000LL) {
                    if (ts <= 0) ts = vt;
                    if (LVUnsentHasTs(vt)) hit = YES;
                }
            }
            if (!hit) {
                void *ip = NULL;
                if (LVIvarRawPointer(vm, "messageIdentifier", &ip) && ip && LVLooksLikeObjectPtr(ip)) {
                    id io = (__bridge id)ip;
                    if ([io isKindOfClass:[NSString class]]) idStr = (NSString *)io;
                    else if ([io isKindOfClass:[NSNumber class]]) idStr = [(NSNumber *)io stringValue];
                    else if (io) idStr = [io description];
                    if (idStr.length > 0 && LVUnsentHasId(idStr)) hit = YES;
                }
            }
        } @catch (NSException *e) {}
    }
    static int probeLogs = 0;
    if (__atomic_load_n(&probeLogs, __ATOMIC_RELAXED) < 28) {
        int k = __atomic_fetch_add(&probeLogs, 1, __ATOMIC_RELAXED);
        if (k < 28) {
            LVLogFormat(@"[LV][D] CELL-PROBE cls=%@ vm=%@ weak=%d ts=%lld id=%@ hit=%d msg=%@",
                        cn, vmClass, vmWeak, ts, LVTrunc(idStr ?: @"", 30), hit ? 1 : 0, msgObj ? @"yes" : @"no");
        }
    }

    UILabel *badge = nil;
    for (UIView *v in container.subviews) { if (v.tag == LV_BADGE_TAG) { badge = (UILabel *)v; break; } }
    if (!hit) {
        if (badge) badge.hidden = YES;
    } else {
        if (!badge) badge = LVBadgeMake(container);
        LVBadgePlace(view, container, badge);
        static int shownLogs = 0;
        if (__atomic_fetch_add(&shownLogs, 1, __ATOMIC_RELAXED) < 20) {
            LVLogFormat(@"[LV][D] BADGE shown cls=%@ ts=%lld id=%@", cn, ts, LVTrunc(idStr ?: @"", 30));
        }
    }
    if (msgOwned && msgObj) LVWeakReleaseObj(msgObj);
    if (vmOwned && vm) LVWeakReleaseObj(vm);
}

static void LVHookCellLayoutSubviews(id self, SEL _cmd) {
    if (gLvOrigCellLayoutSubviews) gLvOrigCellLayoutSubviews(self, _cmd);
    @try { LVBadgeUpdateOnCell(self); } @catch (NSException *e) {}
}

static void LVHookCellPrepareForReuse(id self, SEL _cmd) {
    if (gLvOrigCellPrepareForReuse) gLvOrigCellPrepareForReuse(self, _cmd);
    @try {
        UIView *view = (UIView *)self;
        UIView *container = [self respondsToSelector:@selector(contentView)] ? [(UICollectionViewCell *)self contentView] : view;
        for (UIView *v in container.subviews) { if (v.tag == LV_BADGE_TAG) { v.hidden = YES; break; } }
    } @catch (NSException *e) {}
}

static void LVRefreshWalkView(UIView *v, int depth, int *visited) {
    if (!v || depth > 14 || *visited > 6000) return;
    (*visited)++;
    NSString *cn = NSStringFromClass([v class]) ?: @"";
    if ([cn rangeOfString:@"MessageCell"].location != NSNotFound) {
        [v setNeedsLayout];
        [v layoutIfNeeded];
    }
    NSArray<UIView *> *subs = v.subviews;
    NSUInteger n = subs.count;
    if (n > 24) n = 24;
    for (NSUInteger i = 0; i < n; i++) LVRefreshWalkView(subs[i], depth + 1, visited);
}

static void LVRefreshVisibleChatCells(void) {
    @try {
        if (![NSThread isMainThread]) {
            dispatch_async(dispatch_get_main_queue(), ^{ LVRefreshVisibleChatCells(); });
            return;
        }
        int visited = 0;
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            LVRefreshWalkView(w, 0, &visited);
            if (visited > 6000) break;
        }
    } @catch (NSException *e) {}
}

#pragma mark - 흔들기 메뉴

static NSString *LVHookSummary(void) {
    return [NSString stringWithFormat:@"del=%@ dels=%@ batch=%@ pfd=%@ h6=%@ chat=%@ win=%@ motion=%@ alert=%@ add=%@ present=%@ nc=%@ cell=%@ skip=%d",
            gLvH1DeleteObject ? @"OK" : @"-", gLvH1DeleteObjects ? @"OK" : @"-",
            gLvH2Batch ? @"OK" : @"-", gLvH3Prepare ? @"OK" : @"-", gLvH6Perform ? @"OK" : @"-",
            gLvH8Chat ? @"OK" : @"-", gLvUIWindow ? @"OK" : @"-", gLvUIMotion ? @"OK" : @"-",
            gLvUIAlertAction ? @"OK" : @"-", gLvUIAddAction ? @"OK" : @"-", gLvUIPresent ? @"OK" : @"-",
            gLvNCHook ? @"OK" : @"-", gLvCellHook ? @"OK" : @"-",
            __atomic_load_n(&gLvSkipCount, __ATOMIC_RELAXED)];
}

static void LVShowCopiedAlert(void) {
    NSUInteger n = LVLogCount();
    NSString *text = LVLogText();
    @try { [UIPasteboard generalPasteboard].string = text ?: @""; } @catch (NSException *e) {}
    UIViewController *top = LVTopViewController();
    if (!top) return;
    gLvSuppressUILog++;
    @try {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:kLVVersion
                                message:[NSString stringWithFormat:@"복사 완료 (%lu줄)", (unsigned long)n]
                                preferredStyle:UIAlertControllerStyleAlert];
        UIAlertAction *ok = [UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:nil];
        [a addAction:ok];
        [top presentViewController:a animated:YES completion:nil];
    } @catch (NSException *e) {}
    gLvSuppressUILog--;
}

static void LVToggleGuardAndShow(void) {
    BOOL nv = !LVGuardOn();
    LVSetGuard(nv);
    LVLogFormat(@"[LV][I] GUARD toggled %@ by user", nv ? @"ON" : @"OFF");
    UIViewController *top = LVTopViewController();
    if (!top) return;
    gLvSuppressUILog++;
    @try {
        UIAlertController *b = [UIAlertController alertControllerWithTitle:kLVVersion
                                message:[NSString stringWithFormat:@"보내기 취소 차단 가드: %@\n(즉시 적용)", nv ? @"ON" : @"OFF"]
                                preferredStyle:UIAlertControllerStyleAlert];
        UIAlertAction *ok = [UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:nil];
        [b addAction:ok];
        [top presentViewController:b animated:YES completion:nil];
    } @catch (NSException *e) {}
    gLvSuppressUILog--;
}

static void LVPresentMenu(void) {
    UIViewController *top = LVTopViewController();
    if (!top) return;
    @try {
        BOOL guard = LVGuardOn();
        NSUInteger n = LVLogCount();
        NSString *msg = [NSString stringWithFormat:@"버전: %@\n보내기 취소 차단 가드: %@\n훅: %@\n로그: %lu줄 (최대 %d)\n취소됨 기록: %lu건",
                         kLVVersion, guard ? @"ON" : @"OFF", LVHookSummary(),
                         (unsigned long)n, LV_DIAG_MAX, (unsigned long)LVUnsentCount()];
        NSString *toggleTitle = guard ? @"보내기 취소 차단 가드 끄기 (현재 ON)"
                                      : @"보내기 취소 차단 가드 켜기 (현재 OFF)";
        gLvSuppressUILog++;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:[kLVVersion stringByAppendingString:@" 진단"]
                                message:msg preferredStyle:UIAlertControllerStyleAlert];
        UIAlertAction *copy = [UIAlertAction actionWithTitle:@"진단 로그 복사"
                              style:UIAlertActionStyleDefault handler:^(UIAlertAction *act) {
            dispatch_async(dispatch_get_main_queue(), ^{ LVShowCopiedAlert(); });
        }];
        UIAlertAction *toggle = [UIAlertAction actionWithTitle:toggleTitle
                                style:UIAlertActionStyleDefault handler:^(UIAlertAction *act) {
            dispatch_async(dispatch_get_main_queue(), ^{ LVToggleGuardAndShow(); });
        }];
        UIAlertAction *close = [UIAlertAction actionWithTitle:@"닫기"
                               style:UIAlertActionStyleCancel handler:nil];
        [a addAction:copy];
        [a addAction:toggle];
        [a addAction:close];
        [top presentViewController:a animated:YES completion:nil];
        gLvSuppressUILog--;
    } @catch (NSException *e) { gLvSuppressUILog = 0; }
}

#pragma mark - 1) CoreData 알림 옵저버

static NSMutableArray *gLvObservers = nil;

static void LVAddObserver(NSString *name, void (^handler)(NSNotification *)) {
    if (name.length == 0 || !handler) return;
    @try {
        id tok = [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil
                                                               usingBlock:^(NSNotification *note) {
            @try { handler(note); } @catch (NSException *e) {}
        }];
        if (tok) {
            if (!gLvObservers) gLvObservers = [NSMutableArray array];
            [gLvObservers addObject:tok];
        }
    } @catch (NSException *e) {}
}

static NSArray<NSString *> *LVChangedKeysOf(id obj) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    @try {
        SEL cvSel = NSSelectorFromString(@"changedValues");
        if ([obj respondsToSelector:cvSel]) {
            IMP imp = [obj methodForSelector:cvSel];
            id cv = imp ? ((id (*)(id, SEL))imp)(obj, cvSel) : nil;
            if ([cv isKindOfClass:[NSDictionary class]]) {
                for (id k in (NSDictionary *)cv) {
                    if ([k isKindOfClass:[NSString class]]) [out addObject:(NSString *)k];
                }
            }
        }
    } @catch (NSException *e) {}
    return out;
}

static void LVHandleCDChange(NSNotification *note) {
    NSDictionary *ui = note.userInfo;
    if (![ui isKindOfClass:[NSDictionary class]]) return;

    // 삭제
    id del = ui[LV_CD_DELETED_KEY];
    if ([del isKindOfClass:[NSSet class]] && [(NSSet *)del count] > 0) {
        NSSet *set = (NSSet *)del;
        NSUInteger msgN = 0, shown = 0, chatN = 0;
        for (id o in set) {
            @try {
                if (LVIsManagedMessage(o)) {
                    msgN++;
                    if (shown < 12) {
                        shown++;
                        LVLogFormat(@"[LV][D] CD-DEL %@", LVMsgSummary(o));
                    }
                } else if (LVIsManagedChat(o)) {
                    chatN++;
                    if (chatN <= 4) LVLogFormat(@"[LV][D] CD-DEL CHAT %@", LVChatSummary(o));
                }
            } @catch (NSException *e) {}
        }
        if (msgN > shown)
            LVLogFormat(@"[LV][D] CD-DEL more count=%lu (shown %lu)",
                        (unsigned long)msgN, (unsigned long)shown);
    }

    // 갱신
    id upd = ui[LV_CD_UPDATED_KEY];
    if ([upd isKindOfClass:[NSSet class]] && [(NSSet *)upd count] > 0) {
        NSSet *set = (NSSet *)upd;
        NSUInteger msgShown = 0;
        for (id o in set) {
            @try {
                if (LVIsManagedMessage(o)) {
                    NSArray<NSString *> *keys = LVChangedKeysOf(o);
                    if (msgShown < 12) {
                        msgShown++;
                        LVLogFormat(@"[LV][D] CD-UPD entity=ManagedMessage keys=[%@] %@",
                                    [keys componentsJoinedByString:@","], LVMsgSummary(o));
                    }
                } else if (LVIsManagedChat(o)) {
                    static int chatUpdLogs = 0;
                    NSArray<NSString *> *keys = LVChangedKeysOf(o);
                    if (__atomic_load_n(&chatUpdLogs, __ATOMIC_RELAXED) < 15) {
                        int k = __atomic_fetch_add(&chatUpdLogs, 1, __ATOMIC_RELAXED);
                        if (k < 15) {
                            LVLogFormat(@"[LV][D] CD-UPD entity=ManagedChat keys=[%@] %@",
                                        [keys componentsJoinedByString:@","], LVChatSummary(o));
                        }
                    }
                }
            } @catch (NSException *e) {}
        }
    }

    // 삽입
    id ins = ui[LV_CD_INSERTED_KEY];
    if ([ins isKindOfClass:[NSSet class]] && [(NSSet *)ins count] > 0) {
        NSSet *set = (NSSet *)ins;
        for (id o in set) {
            @try {
                if (LVIsManagedMessage(o)) {
                    static int insLogs = 0;
                    if (__atomic_load_n(&insLogs, __ATOMIC_RELAXED) < 30) {
                        int k = __atomic_fetch_add(&insLogs, 1, __ATOMIC_RELAXED);
                        if (k < 30) LVLogFormat(@"[LV][D] CD-INS %@", LVMsgSummary(o));
                    }
                } else if (LVIsManagedChat(o)) {
                    static int chatInsLogs = 0;
                    if (__atomic_load_n(&chatInsLogs, __ATOMIC_RELAXED) < 10) {
                        int k = __atomic_fetch_add(&chatInsLogs, 1, __ATOMIC_RELAXED);
                        if (k < 10) LVLogFormat(@"[LV][D] CD-INS CHAT %@", LVChatSummary(o));
                    }
                }
            } @catch (NSException *e) {}
        }
    }
}

static void LVHandleCDSave(NSNotification *note) {
    NSDictionary *ui = note.userInfo;
    if (![ui isKindOfClass:[NSDictionary class]]) return;
    NSUInteger mDel = 0, mUpd = 0, mIns = 0, cDel = 0, cUpd = 0, cIns = 0;
    id v = ui[LV_CD_DELETED_KEY];
    if ([v isKindOfClass:[NSSet class]]) {
        for (id o in (NSSet *)v) {
            @try { if (LVIsManagedMessage(o)) mDel++; else if (LVIsManagedChat(o)) cDel++; } @catch (NSException *e) {}
        }
    }
    v = ui[LV_CD_UPDATED_KEY];
    if ([v isKindOfClass:[NSSet class]]) {
        for (id o in (NSSet *)v) {
            @try { if (LVIsManagedMessage(o)) mUpd++; else if (LVIsManagedChat(o)) cUpd++; } @catch (NSException *e) {}
        }
    }
    v = ui[LV_CD_INSERTED_KEY];
    if ([v isKindOfClass:[NSSet class]]) {
        for (id o in (NSSet *)v) {
            @try { if (LVIsManagedMessage(o)) mIns++; else if (LVIsManagedChat(o)) cIns++; } @catch (NSException *e) {}
        }
    }
    if (mDel + mUpd + mIns + cDel + cUpd + cIns == 0) return;
    static int saveLogs = 0;
    if (__atomic_fetch_add(&saveLogs, 1, __ATOMIC_RELAXED) >= 60) return;
    LVLogFormat(@"[LV][D] CD-SAVE msg(del=%lu upd=%lu ins=%lu) chat(del=%lu upd=%lu ins=%lu)",
                (unsigned long)mDel, (unsigned long)mUpd, (unsigned long)mIns,
                (unsigned long)cDel, (unsigned long)cUpd, (unsigned long)cIns);
}

#pragma mark - 2) LINE 알림 옵저버

static void LVLogManagedChangeDetail(NSString *tag, id o) {
    @try {
        if (LVIsManagedMessage(o)) {
            LVEnsureSetContentTypeHook(o);
            NSArray<NSString *> *keys = LVChangedKeysOf(o);
            LVLogFormat(@"[LV][D] %@ MSG %@ keys=[%@]", tag, LVMsgSummary(o), [keys componentsJoinedByString:@","]);
        } else if (LVIsManagedChat(o)) {
            NSArray<NSString *> *keys = LVChangedKeysOf(o);
            LVLogFormat(@"[LV][D] %@ CHAT %@ keys=[%@]", tag, LVChatSummary(o), [keys componentsJoinedByString:@","]);
        }
    } @catch (NSException *e) {}
}

static void LVLogNotifObjects(NSString *tag, id v) {
    if (!v) return;
    @try {
        if ([v isKindOfClass:[NSSet class]]) {
            NSInteger i = 0;
            for (id o in (NSSet *)v) {
                if (i >= 12) { LVLogFormat(@"[LV][D] %@ more count=%lu", tag, (unsigned long)[(NSSet *)v count]); break; }
                i++;
                LVLogManagedChangeDetail(tag, o);
            }
        } else if ([v isKindOfClass:[NSArray class]]) {
            NSInteger i = 0;
            for (id o in (NSArray *)v) {
                if (i >= 12) { LVLogFormat(@"[LV][D] %@ more count=%lu", tag, (unsigned long)[(NSArray *)v count]); break; }
                i++;
                LVLogManagedChangeDetail(tag, o);
            }
        }
    } @catch (NSException *e) {}
}

static void LVHandleLineNotif(NSNotification *note) {
    NSString *name = note.name ?: @"?";
    NSDictionary *ui = [note.userInfo isKindOfClass:[NSDictionary class]] ? note.userInfo : nil;
    BOOL always = [name isEqualToString:@"chatUtilWillDeleteMessagesNotification"];
    BOOL isView = [name rangeOfString:@"ViewContextObjectsDidChange"].location != NSNotFound;
    BOOL isBg = [name rangeOfString:@"BackgroundContextDidSave"].location != NSNotFound;
    static int updLogs = 0, insLogs = 0, obsLogs = 0, sqLogs = 0, viewLogs = 0, bgLogs = 0, otherLogs = 0;
    if (!always) {
        int *ctr = &otherLogs;
        if ([name rangeOfString:@"updateSentMessage"].location != NSNotFound) ctr = &updLogs;
        else if ([name rangeOfString:@"chatDidInsertReceivedMessage"].location != NSNotFound) ctr = &insLogs;
        else if ([name rangeOfString:@"managedSquareMessageOBSContentDeleted"].location != NSNotFound) ctr = &sqLogs;
        else if ([name rangeOfString:@"managedMessageOBSContentDeleted"].location != NSNotFound) ctr = &obsLogs;
        else if (isView) ctr = &viewLogs;
        else if (isBg) ctr = &bgLogs;
        if (__atomic_fetch_add(ctr, 1, __ATOMIC_RELAXED) >= (isView || isBg ? 120 : 25)) return;
    }
    NSMutableArray *keys = [NSMutableArray array];
    if (ui) {
        NSUInteger i = 0;
        for (id k in ui) {
            if (i >= 8) break;
            [keys addObject:LVTrunc(k, 40)];
            i++;
        }
    }
    LVLogFormat(@"[LV][D] NOTIF name=%@ keys=[%@] info=%@",
                name, [keys componentsJoinedByString:@","], LVUserInfoSummary(ui));
    if ((isView || isBg) && ui) {
        @try {
            NSString *tag = isView ? @"LNOTIF-V" : @"LNOTIF-B";
            static const char *ck[] = {"updated", "inserted", "deleted", "refreshed"};
            for (int ci = 0; ci < 4; ci++) {
                NSString *k = [NSString stringWithUTF8String:ck[ci]];
                id v = ui[k];
                if (!v) continue;
                LVLogFormat(@"[LV][D] %@ key=%@", tag, k);
                LVLogNotifObjects([NSString stringWithFormat:@"%@/%@", tag, k], v);
            }
        } @catch (NSException *e) {}
    }
}

static void LVRegisterObservers(void) {
    LVAddObserver(LV_CD_CHANGE_NOTIF, ^(NSNotification *note) {
        LVHandleCDChange(note);
    });
    LVAddObserver(LV_CD_SAVE_NOTIF, ^(NSNotification *note) {
        LVHandleCDSave(note);
    });
    NSArray<NSString *> *names = @[
        @"chatUtilWillDeleteMessagesNotification",
        @"line.message.updateSentMessageNotification",
        @"updateSentMessageNotification",
        @"line.message.chatDidInsertReceivedMessageNotification",
        @"chatDidInsertReceivedMessageNotification",
        @"line.message.managedMessageOBSContentDeletedNotification",
        @"managedMessageOBSContentDeletedNotification",
        @"line.message.managedSquareMessageOBSContentDeletedNotification",
        @"LineCoreDataManagerViewContextObjectsDidChangeNotification",
        @"LineCoreDataManagerBackgroundContextDidSaveNotification"
    ];
    for (NSString *n in names) {
        LVAddObserver(n, ^(NSNotification *note) { LVHandleLineNotif(note); });
    }
}

#pragma mark - 설치

static void LVInstallCoreDataHooks(void) {
    Class ctx = NSClassFromString(@"NSManagedObjectContext");
    if (ctx) {
        gLvOrigDeleteObject = (void (*)(id, SEL, id))LVHookMethod(ctx, NSSelectorFromString(@"deleteObject:"),
                                                                  (IMP)LVHookDeleteObject);
        gLvH1DeleteObject = (gLvOrigDeleteObject != NULL);
        gLvOrigDeleteObjects = (void (*)(id, SEL, NSArray *))LVHookMethod(ctx, NSSelectorFromString(@"deleteObjects:"),
                                                                          (IMP)LVHookDeleteObjects);
        gLvH1DeleteObjects = (gLvOrigDeleteObjects != NULL);
    }
    Class psc = NSClassFromString(@"NSPersistentStoreCoordinator");
    if (psc) {
        gLvOrigExecuteRequest = (id (*)(id, SEL, id, id, NSError **))
            LVHookMethod(psc, NSSelectorFromString(@"executeRequest:withContext:error:"), (IMP)LVHookExecuteRequest);
        gLvH2Batch = (gLvOrigExecuteRequest != NULL);
    }
    Class mm = LVManagedMessageClass();
    if (mm) {
        gLvOrigPrepareForDeletion = (void (*)(id, SEL))
            LVHookMethod(mm, NSSelectorFromString(@"prepareForDeletion"), (IMP)LVHookPrepareForDeletion);
        gLvH3Prepare = (gLvOrigPrepareForDeletion != NULL);
        // v3: setContentType: 는 CoreData 동적 접근자라 설치 시점에 없을 수 있다 → 있으면 지금, 없으면 첫 메시지에서
        Method ctM = class_getInstanceMethod(mm, NSSelectorFromString(@"setContentType:"));
        if (ctM && method_getImplementation(ctM) != (IMP)LVHookSetContentType) {
            gLvOrigSetContentType = (void (*)(id, SEL, short))method_getImplementation(ctM);
            method_setImplementation(ctM, (IMP)LVHookSetContentType);
            gLvSetContentTypeHooked = YES;
        }
    }
    Class mc = LVManagedChatClass();
    if (mc) {
        gLvOrigChatPrepareForDeletion = (void (*)(id, SEL))
            LVHookMethod(mc, NSSelectorFromString(@"prepareForDeletion"), (IMP)LVHookChatPrepareForDeletion);
        gLvOrigDeleteAndAllMessages = (void (*)(id, SEL))
            LVHookMethod(mc, NSSelectorFromString(@"deleteAndAllMessages"), (IMP)LVHookDeleteAndAllMessages);
        gLvOrigCanUnsendMessage = (BOOL (*)(id, SEL))
            LVHookMethod(mc, NSSelectorFromString(@"canUnsendMessage"), (IMP)LVHookCanUnsendMessage);
        gLvH8Chat = (gLvOrigDeleteAndAllMessages != NULL);
    }
    // H6: LineCoreDataManager / TalkCoreDataManager performBlock: 계열
    int h6 = 0;
    Class lineMgr = NSClassFromString(@"_TtC21LineCoreDataSubsystem19LineCoreDataManager");
    if (lineMgr) {
        gLvOrigLinePB = (void (*)(id, SEL, id))LVHookMethod(lineMgr, NSSelectorFromString(@"performBlock:"), (IMP)LVHookLinePB);
        gLvOrigLinePBW = (void (*)(id, SEL, id))LVHookMethod(lineMgr, NSSelectorFromString(@"performBlockAndWait:"), (IMP)LVHookLinePBW);
        if (gLvOrigLinePB) h6++; if (gLvOrigLinePBW) h6++;
    }
    Class talkMgr = NSClassFromString(@"_TtC21LineCoreDataSubsystem19TalkCoreDataManager");
    if (talkMgr) {
        gLvOrigTalkPB = (void (*)(id, SEL, id))LVHookMethod(talkMgr, NSSelectorFromString(@"performBlock:"), (IMP)LVHookTalkPB);
        gLvOrigTalkPBW = (void (*)(id, SEL, id))LVHookMethod(talkMgr, NSSelectorFromString(@"performBlockAndWait:"), (IMP)LVHookTalkPBW);
        if (gLvOrigTalkPB) h6++; if (gLvOrigTalkPBW) h6++;
    }
    gLvH6Perform = (h6 > 0);
}

static void LVInstallUIHooks(void) {
    Class win = NSClassFromString(@"UIWindow");
    if (win) {
        gLvOrigWindowSendEvent = (void (*)(id, SEL, UIEvent *))
            LVHookMethod(win, NSSelectorFromString(@"sendEvent:"), (IMP)LVHookWindowSendEvent);
        gLvUIWindow = (gLvOrigWindowSendEvent != NULL);
        SEL motion = NSSelectorFromString(@"motionEnded:withEvent:");
        gLvOrigWindowMotion = (void (*)(id, SEL, UIEventSubtype, UIEvent *))
            LVHookMethod(win, motion, (IMP)LVHookWindowMotion);
        Class app = NSClassFromString(@"UIApplication");
        if (app) {
            gLvOrigAppMotion = (void (*)(id, SEL, UIEventSubtype, UIEvent *))
                LVHookMethod(app, motion, (IMP)LVHookAppMotion);
        }
        gLvUIMotion = (gLvOrigWindowMotion != NULL);
    }
    Class vcc = NSClassFromString(@"UIViewController");
    if (vcc) {
        gLvOrigPresent = (void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))
            LVHookMethod(vcc, NSSelectorFromString(@"presentViewController:animated:completion:"), (IMP)LVHookPresent);
        gLvUIPresent = (gLvOrigPresent != NULL);
    }
    Class ac = NSClassFromString(@"UIAlertController");
    if (ac) {
        gLvOrigAddAction = (void (*)(id, SEL, UIAlertAction *))
            LVHookMethod(ac, NSSelectorFromString(@"addAction:"), (IMP)LVHookAddAction);
        gLvUIAddAction = (gLvOrigAddAction != NULL);
    }
    Class aa = NSClassFromString(@"UIAlertAction");
    if (aa) {
        Class meta = object_getClass(aa);
        gLvOrigAlertActionWithTitle = LVHookMethod(meta, NSSelectorFromString(@"actionWithTitle:style:handler:"),
                                                   (IMP)LVHookAlertActionWithTitle);
        gLvUIAlertAction = (gLvOrigAlertActionWithTitle != NULL);
    }
}

static void LVInstallNotificationCenterHooks(void) {
    Class nc = NSClassFromString(@"NSNotificationCenter");
    if (!nc) return;
    id center = nil;
    @try { center = [NSNotificationCenter defaultCenter]; } @catch (NSException *e) {}
    if (center) {
        Class cc = object_getClass(center);
        if (cc && cc != nc) nc = cc;   // 클러스터 실제 클래스에 직접 건다
    }
    int ok = 0;
    gLvOrigPostNameObjInfo = (void (*)(id, SEL, NSString *, id, NSDictionary *))
        LVHookMethod(nc, NSSelectorFromString(@"postNotificationName:object:userInfo:"), (IMP)LVHookPostNameObjInfo);
    if (gLvOrigPostNameObjInfo) ok++;
    gLvOrigPostNameObj = (void (*)(id, SEL, NSString *, id))
        LVHookMethod(nc, NSSelectorFromString(@"postNotificationName:object:"), (IMP)LVHookPostNameObj);
    if (gLvOrigPostNameObj) ok++;
    gLvOrigPostNotification = (void (*)(id, SEL, NSNotification *))
        LVHookMethod(nc, NSSelectorFromString(@"postNotification:"), (IMP)LVHookPostNotification);
    if (gLvOrigPostNotification) ok++;
    gLvNCHook = (ok > 0);
}

static void LVInstallCellHooks(void) {
    Class cell = NSClassFromString(@"_TtC17LineMessagingUIV219ChatBaseMessageCell");
    if (!cell) return;
    gLvOrigCellLayoutSubviews = (void (*)(id, SEL))
        LVHookMethod(cell, NSSelectorFromString(@"layoutSubviews"), (IMP)LVHookCellLayoutSubviews);
    gLvOrigCellPrepareForReuse = (void (*)(id, SEL))
        LVHookMethod(cell, NSSelectorFromString(@"prepareForReuse"), (IMP)LVHookCellPrepareForReuse);
    gLvCellHook = (gLvOrigCellLayoutSubviews != NULL);
}

static void LVInstallAll(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLvObservers = [NSMutableArray array];
        LVUnsentLoadIfNeeded();
        @try { LVInstallCoreDataHooks(); } @catch (NSException *e) {}
        @try { LVInstallNotificationCenterHooks(); } @catch (NSException *e) {}
        @try { LVInstallUIHooks(); } @catch (NSException *e) {}
        @try { LVInstallCellHooks(); } @catch (NSException *e) {}
        @try { LVRegisterObservers(); } @catch (NSException *e) {}
        LVLogFormat(@"[LV][I] %@ ready bundle=%@ hook [%@] guard=%@ unsent=%lu",
                    kLVVersion, [[NSBundle mainBundle].bundleIdentifier ?: @"?" copy],
                    LVHookSummary(), LVGuardOn() ? @"ON" : @"OFF", (unsigned long)LVUnsentCount());
        NSLog(@"[LineVanish] %@ ready (%@) guard=%@", kLVVersion, LVHookSummary(), LVGuardOn() ? @"ON" : @"OFF");
    });
}

#pragma mark - 진입점

__attribute__((constructor))
static void LineVanishInit(void) {
    if (!LVIsLineApp()) return;   // 라인 계열이 아니면 아무 것도 하지 않는다
    LVLogFormat(@"[LV][I] %@ init bundle=%@", kLVVersion,
                [[NSBundle mainBundle].bundleIdentifier ?: @"?" copy]);
    dispatch_async(dispatch_get_main_queue(), ^{
        LVInstallAll();
    });
}
