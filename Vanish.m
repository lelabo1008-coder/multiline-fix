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

static BOOL VNHookNoop(NSString *className, SEL sel) {
    Class cls = NSClassFromString(className);
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    method_setImplementation(m, (IMP)VNNoopIMP);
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
    NSArray *loaderHooks = @[
        @[@"_TtC7AdFitPM19AdFitNativeAdLoader",  @"loadAdWithKeyword:regionId:duplicateKey:"],
        @[@"_TtC7AdFitPM18FriendFeedAdLoader",    @"loadAdWithPosition:"],
        @[@"_TtC7AdFitPM17AdFitBannerAdView",     @"loadAd"],
    ];
    // (b) 카카오톡 델리게이트: 혹시 다른 경로로 광고가 와도 화면에 붙이지 않는다.
    NSArray *appHooks = @[
        @[@"_TtC9KakaoTalk18ChatsListAdService",                     @"nativeAdLoaderDidReceiveAd:"],
        @[@"_TtC9KakaoTalk20ChatsBizboardManager",                   @"bizBoardProviderDidReceiveAd:"],
        @[@"_TtC9KakaoTalk24OpenChatsBizboardManager",               @"bizBoardProviderDidReceiveAd:"],
        @[@"_TtC9KakaoTalk21GlobalBizboardManager",                  @"adViewDidReceiveAd:"],
        @[@"_TtC23FriendsFeedPresentation32FriendsListGlobalBizboardManager", @"adViewDidReceiveAd:"],
    ];

    for (NSArray *pair in [loaderHooks arrayByAddingObjectsFromArray:appHooks]) {
        if (VNHookNoop(pair[0], NSSelectorFromString(pair[1]))) {
            [VNHookedLog() addObject:[NSString stringWithFormat:@"%@ -%@", pair[0], pair[1]]];
        }
    }
    NSLog(@"[Vanish] ads hidden — hooks: %@", VNHookedLog());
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
    if (VNBool(kKeyAdsHidden, YES)) VNHideAds();
}
