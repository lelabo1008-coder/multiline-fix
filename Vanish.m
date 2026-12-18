//
//  Vanish.m  —  VanishTalk (카카오톡 전용 자체 패치)
//
//  카카오톡(iOS) 안에서만 동작하는 dylib 소스. 라인(jp.naver.line) 패치는
//  같은 저장소의 MultiLineFix.m 이 그대로 담당하며, 이 파일은 서로 건드리지 않는다.
//
//  1) 광고 숨김  : AdFitPM 프레임워크의 광고 로더 호출 + 카카오톡 쪽 수신 콜백을
//                  런타임에서 무력화한다(네트워크 요청도 나가지 않는다).
//  2) 흔들기 메뉴: 기기 흔들기(UIEventSubtypeMotionShake)로 Vanish 설정 시트를 연다.
//                  다크/라이트 자동 대응, UISwitch 토글, 설정은 NSUserDefaults 에 저장.
//
//  삭제된 메시지 차단은 이 dylib 이 아니라 실행 파일(ARM64) 패치가 담당한다
//  (work_kt2611/patch_deleted_msg.py). 설정 화면에서는 그 상태를 안내만 한다.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#pragma mark - 활성 조건

static NSString *const kVanishPrefix   = @"vanish.";
static NSString *const kKeyAdsHidden   = @"vanish.ads.hidden";
static NSString *const kKeyShakeMenu   = @"vanish.shake.enabled";
static NSString *const kKeyHaptics     = @"vanish.shake.haptics";
static NSString *const kKeySetupDone   = @"vanish.setup.done";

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

#pragma mark - 1) 광고 숨김

static void VNNoopIMP(id self, SEL _cmd, ...) {
    // 인자·반환값을 모두 무시한다(void 반환 셀렉터 전용).
}

static BOOL VNNoopBoolIMP(id self, SEL _cmd, ...) {
    // BOOL 을 돌려주는 로더(예: BizBoardProvider -loadWithUserObject:...)는 "실패"로 응답한다.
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
    NSArray *loaderHooks = @[
        // AdFit 네이티브/배너 계열
        @[@"_TtC7AdFitPM19AdFitNativeAdLoader",    @"loadAdWithKeyword:regionId:duplicateKey:", @"v"],
        @[@"_TtC7AdFitPM18FriendFeedAdLoader",     @"loadAdWithPosition:",                     @"v"],
        @[@"_TtC7AdFitPM23ShortFormNativeAdLoader", @"loadAdWithPosition:",                    @"v"],
        @[@"_TtC7AdFitPM22AdFitQuickViewAdLoader", @"loadAdWithKeyword:regionId:",             @"v"],
        @[@"_TtC7AdFitPM11NasAdLoader",            @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM17ThreadAdLoader",         @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM17BrandChipAdLoader",      @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM18AdFitFocusAdLoader",     @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM17AdFitBannerAdView",      @"loadAd",                                  @"v"],
        @[@"_TtC7AdFitPM23AdFitGlobalBannerAdView", @"loadAd",                                 @"v"],
        @[@"_TtC7AdFitPM14BizBoardAdView",         @"loadAd",                                  @"v"],
        // 비즈보드(채팅목록·오픈채팅 탭 상단) — 이걸 막아야 광고 "자리(여백)" 자체가 생기지 않는다.
        @[@"_TtC7AdFitPM16BizBoardProvider",       @"loadWithUserObject:contentObject:duplicateKey:", @"B"],
        @[@"_TtC7AdFitPM16BizBoardProvider",       @"firstLoadWithDuplicateKey:",              @"v"],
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
    NSLog(@"[Vanish] ads hidden — hooks: %@", VNHookedLog());
}

static IMP VNAddOverride(Class cls, SEL sel, IMP newIMP);   // 아래(진입점 앞)에서 정의

static NSMutableDictionary<NSString *, NSValue *> *VNOrigAdMove(void) {
    static NSMutableDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [NSMutableDictionary dictionary]; });
    return m;
}

static void VNAdViewDidMoveToSuperview(id self, SEL _cmd) {
    NSString *key = NSStringFromClass([self class]);
    NSValue *boxed = VNOrigAdMove()[key];
    if (boxed) { IMP orig = [boxed pointerValue]; ((void (*)(id, SEL))orig)(self, _cmd); }
    // 광고를 못 받은 빈 뷰가 레이아웃 높이를 잡고 있으면 "여백"만 남는다 → 0으로 접는다.
    UIView *v = (UIView *)self;
    v.hidden = YES;
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [v.heightAnchor constraintEqualToConstant:0].active = YES;
}

static void VNCollapseAdViews(void) {
    //※ 셀(CollectionCell/TableCell)에는 적용하지 않는다. 목록 레이아웃을 깨뜨릴 수 있다.
    NSArray *names = @[
        @"_TtC7AdFitPM23AdFitGlobalBannerAdView",
        @"_TtC7AdFitPM17AdFitBannerAdView",
        @"_TtC7AdFitPM14BizBoardAdView",
    ];
    for (NSString *name in names) {
        Class cls = NSClassFromString(name);
        if (!cls) continue;
        IMP orig = VNAddOverride(cls, @selector(didMoveToSuperview), (IMP)VNAdViewDidMoveToSuperview);
        if (orig) VNOrigAdMove()[name] = [NSValue valueWithPointer:orig];
    }
    NSLog(@"[Vanish] ad views collapsed — %@", VNOrigAdMove().allKeys);
}

#pragma mark - 2) 설정 화면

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
        return @"광고 숨김은 앱을 다시 켠 뒤부터 적용됩니다. 삭제된 메시지 보존은 실행 파일 패치로 "
               @"동작하므로 항상 켜져 있습니다.";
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
            cell.textLabel.text = @"삭제된 메시지 보존";
            cell.detailTextLabel.text = @"실행 파일 패치 적용 — 텍스트·사진·동영상 모두 유지";
            cell.textLabel.textColor = [UIColor labelColor];
            UIImageView *check = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"checkmark.seal.fill"]];
            check.tintColor = [UIColor systemGreenColor];
            cell.accessoryView = check;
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
            ? @"Vanish 0.1 (자체 구현)"
            : @"MultiKaTalkFix · Vanish · 삭제메시지 바이너리 패치";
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

- (void)shakeChanged:(UISwitch *)sw { VNSetBool(kKeyShakeMenu, sw.on); }
- (void)hapticsChanged:(UISwitch *)sw { VNSetBool(kKeyHaptics, sw.on); }

@end

#pragma mark - 3) 흔들기 감지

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
        [d setObject:@(1) forKey:kKeySetupDone];
        [d synchronize];
    }

    NSLog(@"[Vanish] loaded — %@", [NSBundle mainBundle].bundleIdentifier);
    VNInstallShakeHooks();
    if (VNBool(kKeyAdsHidden, YES)) { VNHideAds(); VNCollapseAdViews(); }
}
