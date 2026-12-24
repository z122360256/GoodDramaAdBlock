/*
 * GoodDramaAdBlock.m  (v2 - diagnostics-driven)
 * 目标 App: 人人好剧剧场 1.2.1 (com.avion24.crystal.bridge9)
 * 适用环境: LiveContainer / iOS 27 (纯 ObjC Runtime，零 CydiaSubstrate 依赖)
 *
 * 依据运行时诊断 (3163 类 / 54506 方法) 精进：
 *   1) 严格识别广告 SDK 类，排除 App 自身混淆类 GoodDramaTheatre.*
 *   2) 补全漏网入口：show / showInView: / showInSubView: / load /
 *      loadBiddingAd: / refreshShow / startLoad / autoLoadWithType: 等
 *   3) 补全 Sigmob(Wind/SMSigmob)、穿山甲(CSJ)、PodKSAdSDK、TPADX 等前缀
 *   4) 空转 TradPlus 频控配置 setter（frequency / request_interval / countdown_time）
 *   5) UI 层兜底：阻止广告视图 addSubview 与广告控制器 present
 *   6) 隐藏「X分钟后播放广告」类提示文案
 *   7) 网络层兜底：拦截 NSURLSessionTask.resume / NSURLConnection 广告域名请求
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>

static NSMutableSet<NSString *> *GDHooked;
static NSArray<NSString *> *GDAdDomainSuffixes;
static NSArray<NSString *> *GDAdExactHosts;
static BOOL GDDiagWritten = NO;
static int GDBlockedViews = 0;
static int GDBlockedPresent = 0;
static int GDBlockedLabels = 0;
static int GDBlockedNetwork = 0;

static BOOL GDHostIsAd(NSString *host) {
    if (!host || host.length == 0) return NO;
    NSString *lower = host.lowercaseString;
    for (NSString *exact in GDAdExactHosts) {
        if ([lower isEqualToString:exact]) return YES;
    }
    for (NSString *suffix in GDAdDomainSuffixes) {
        if ([lower isEqualToString:suffix] ||
            [lower hasSuffix:[@"." stringByAppendingString:suffix]]) {
            return YES;
        }
    }
    return NO;
}

/* 严格前缀匹配：只用 SDK 前缀开头，并显式排除 App 自身混淆类 */
static BOOL GDIsAdClass(const char *cname) {
    if (!cname || cname[0] == '\0') return NO;
    if (strstr(cname, "GoodDramaTheatre") != NULL) return NO;
    static const char *prefixes[] = {
        "TradPlus", "TPSplash", "TPAd", "TPNative", "TPInterstitial", "TPReward",
        "TPBanner", "TPADX", "TPCross", "TPNewInterstitial",
        "GDT", "KSAd", "KSU", "KSSplash", "PodKSAdSDK",
        "BUSplash", "BUAd", "BUInterstitial", "BUReward", "BUNative", "BUBanner", "CSJ",
        "BaiduMobAd", "BDMobAd", "Wind", "SMSigmob",
        "SplashAd", "SplashView", "AdSplash", "InterstitialAd", "RewardedAd",
        "RewardVideoAd", "NativeAd", "BannerAd", "AdView", "AdManager", "AdLoader"
    };
    size_t count = sizeof(prefixes) / sizeof(prefixes[0]);
    for (size_t i = 0; i < count; i++) {
        if (strncmp(cname, prefixes[i], strlen(prefixes[i])) == 0) return YES;
    }
    return NO;
}

static BOOL GDSelectorIsReady(const char *sel) {
    if (!sel) return NO;
    static const char *names[] = {
        "isAdReady", "isReady", "splashAdReady", "hasAd", "hasSplashAd",
        "isSplashAdReady", "isAdLoaded", "isReadyToShow", "adReady", "isLoaded",
        "checkReady", "getReadyAdInfo"
    };
    size_t count = sizeof(names) / sizeof(names[0]);
    for (size_t i = 0; i < count; i++) {
        if (strcmp(sel, names[i]) == 0) return YES;
    }
    return NO;
}

static BOOL GDSelectorIsAdAction(const char *sel) {
    if (!sel) return NO;
    static const char *exact[] = {
        "show", "load", "startLoad", "stopLoad", "refreshShow", "reload",
        "openAutoLoadCallback", "loadFinsh", "loadFinish"
    };
    size_t ec = sizeof(exact) / sizeof(exact[0]);
    for (size_t i = 0; i < ec; i++) {
        if (strcmp(sel, exact[i]) == 0) return YES;
    }
    static const char *prefixes[] = {
        "loadAd", "showAd", "requestAd", "presentAd", "displayAd",
        "playAd", "startAd", "tryShowAd", "showAdIfNeeded", "canShowAd",
        "shouldShowAd", "needShowAd", "fetchAd", "preloadAd", "loadBiddingAd",
        "loadSplash", "showSplash", "requestSplash", "presentSplash",
        "loadInterstitial", "showInterstitial", "loadReward", "showReward",
        "loadBanner", "showBanner", "loadNative", "showNative",
        "showFrom", "showInWindow", "showInView", "showInSubView", "showWith",
        "loadWith", "showCNSplash", "showCNInterstitial", "showCNRewarded",
        "showNativeSplash", "showInterstitialSplash", "autoLoadWithType",
        "reloadAdWithType", "startLoadWith", "startLoadEvent", "loadAdWith"
    };
    size_t count = sizeof(prefixes) / sizeof(prefixes[0]);
    for (size_t i = 0; i < count; i++) {
        if (strncmp(sel, prefixes[i], strlen(prefixes[i])) == 0) return YES;
    }
    return NO;
}

static BOOL GDSelectorIsFrequencySetter(const char *sel) {
    if (!sel) return NO;
    static const char *names[] = {
        "setFrequency:", "setFrequencyTime:", "setFrequencyLimit:", "setIsNewFrequency:",
        "setRequest_interval:", "setRequest_interval_config:", "setCountdown_time:",
        "setAd_auto_close_second:", "setSharedPool_request_interval:",
        "setSharedPool_request_interval_status:", "setCustom_cache_second:"
    };
    size_t count = sizeof(names) / sizeof(names[0]);
    for (size_t i = 0; i < count; i++) {
        if (strcmp(sel, names[i]) == 0) return YES;
    }
    return NO;
}

static void GDNeutralizeMethod(Class cls, Method method, BOOL isMeta, const char *sel) {
    NSString *key = [NSString stringWithFormat:@"%s|%s|%d", class_getName(cls), sel, isMeta];
    if ([GDHooked containsObject:key]) return;

    const char *enc = method_getTypeEncoding(method);
    if (!enc || enc[0] == '\0') return;
    char ret = enc[0];

    IMP stub = NULL;
    if (ret == 'B' || ret == 'c') {
        stub = imp_implementationWithBlock(^BOOL(id self) { return NO; });
    } else if (ret == 'v') {
        stub = imp_implementationWithBlock(^void(id self) { });
    } else if (ret == '@' || ret == '#') {
        stub = imp_implementationWithBlock(^id(id self) { return nil; });
    } else {
        // 未知返回类型（结构体/浮点/整型等）不替换，避免破坏 ABI
        return;
    }

    method_setImplementation(method, stub);
    [GDHooked addObject:key];
}

static void GDScanClasses(void) {
    @autoreleasepool {
        int count = objc_getClassList(NULL, 0);
        if (count <= 0) return;
        Class *list = (Class *)malloc(sizeof(Class) * (size_t)count);
        if (!list) return;
        count = objc_getClassList(list, count);

        for (int i = 0; i < count; i++) {
            Class cls = list[i];
            const char *cname = class_getName(cls);
            if (!GDIsAdClass(cname)) continue;

            unsigned int mcount = 0;
            Method *methods = class_copyMethodList(cls, &mcount);
            for (unsigned int j = 0; j < mcount; j++) {
                SEL sel = method_getName(methods[j]);
                const char *sname = sel_getName(sel);
                if (GDSelectorIsReady(sname) || GDSelectorIsAdAction(sname) ||
                    GDSelectorIsFrequencySetter(sname)) {
                    GDNeutralizeMethod(cls, methods[j], NO, sname);
                }
            }
            free(methods);

            Class meta = objc_getMetaClass(cname);
            if (meta) {
                unsigned int cmcount = 0;
                Method *cmethods = class_copyMethodList(meta, &cmcount);
                for (unsigned int j = 0; j < cmcount; j++) {
                    SEL sel = method_getName(cmethods[j]);
                    const char *sname = sel_getName(sel);
                    if (GDSelectorIsReady(sname)) {
                        GDNeutralizeMethod(meta, cmethods[j], YES, sname);
                    }
                }
                free(cmethods);
            }
        }
        free(list);
        NSLog(@"[GoodDramaAdBlock] scan done, total hooks: %lu", (unsigned long)GDHooked.count);
    }
}

#pragma mark - Network hooks

static IMP GDOrigResume = NULL;

static void GDHookResume(id self, SEL _cmd) {
    NSURL *url = nil;
    if ([self respondsToSelector:@selector(currentRequest)]) {
        url = ((NSURLSessionTask *)self).currentRequest.URL;
    }
    if (url.host && GDHostIsAd(url.host)) {
        GDBlockedNetwork++;
        NSLog(@"[GoodDramaAdBlock] network blocked: %@", url.absoluteString);
        return;
    }
    if (GDOrigResume) {
        ((void (*)(id, SEL))GDOrigResume)(self, _cmd);
    }
}

static IMP GDOrigSendAsync = NULL;

static void GDHookSendAsync(id self, SEL _cmd, NSURLRequest *request,
                            NSOperationQueue *queue,
                            void (^handler)(NSURLResponse *, NSData *, NSError *)) {
    NSString *host = request.URL.host;
    if (host && GDHostIsAd(host)) {
        GDBlockedNetwork++;
        NSLog(@"[GoodDramaAdBlock] connection blocked: %@", request.URL.absoluteString);
        if (handler) {
            NSError *err = [NSError errorWithDomain:NSURLErrorDomain
                                               code:NSURLErrorCancelled
                                           userInfo:nil];
            handler(nil, nil, err);
        }
        return;
    }
    if (GDOrigSendAsync) {
        ((void (*)(id, SEL, NSURLRequest *, NSOperationQueue *,
                   void (^)(NSURLResponse *, NSData *, NSError *)))GDOrigSendAsync)
            (self, _cmd, request, queue, handler);
    }
}

#pragma mark - UI fallback hooks

static IMP GDOrigAddSubview = NULL;

static void GDHookAddSubview(id self, SEL _cmd, UIView *view) {
    if (view) {
        const char *cn = class_getName([view class]);
        if (GDIsAdClass(cn)) {
            GDBlockedViews++;
            NSLog(@"[GoodDramaAdBlock] blocked ad subview: %s", cn);
            return;
        }
    }
    if (GDOrigAddSubview) {
        ((void (*)(id, SEL, UIView *))GDOrigAddSubview)(self, _cmd, view);
    }
}

static IMP GDOrigPresent = NULL;

static void GDHookPresent(id self, SEL _cmd, UIViewController *vc,
                          BOOL animated, void (^completion)(void)) {
    if (vc) {
        const char *cn = class_getName([vc class]);
        if (GDIsAdClass(cn)) {
            GDBlockedPresent++;
            NSLog(@"[GoodDramaAdBlock] blocked ad controller: %s", cn);
            if (completion) completion();
            return;
        }
    }
    if (GDOrigPresent) {
        ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))GDOrigPresent)
            (self, _cmd, vc, animated, completion);
    }
}

static BOOL GDLooksLikeAdNotice(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length < 4 || text.length > 80) return NO;
    return [text containsString:@"广告"] &&
           ([text containsString:@"分钟后"] || [text containsString:@"秒后"] ||
            [text containsString:@"播放广告"]);
}

static IMP GDOrigLabelSetText = NULL;

static void GDHookLabelSetText(id self, SEL _cmd, NSString *text) {
    if (GDLooksLikeAdNotice(text)) {
        GDBlockedLabels++;
        [(UILabel *)self setHidden:YES];
        text = @"";
    }
    if (GDOrigLabelSetText) {
        ((void (*)(id, SEL, NSString *))GDOrigLabelSetText)(self, _cmd, text);
    }
}

static IMP GDOrigButtonSetTitle = NULL;

static void GDHookButtonSetTitle(id self, SEL _cmd, NSString *title, UIControlState state) {
    if (GDLooksLikeAdNotice(title)) {
        GDBlockedLabels++;
        [(UIButton *)self setHidden:YES];
        title = @"";
    }
    if (GDOrigButtonSetTitle) {
        ((void (*)(id, SEL, NSString *, UIControlState))GDOrigButtonSetTitle)
            (self, _cmd, title, state);
    }
}

static void GDWriteDiagnostics(void) {
    if (GDDiagWritten) return;
    GDDiagWritten = YES;
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (paths.count == 0) return;
    NSString *p = [paths[0] stringByAppendingPathComponent:@"gdadblock_status.txt"];
    NSString *s = [NSString stringWithFormat:
        @"[GoodDramaAdBlock] v2 loaded\nhooks=%lu\nblocked_views=%d\nblocked_present=%d\nblocked_labels=%d\nblocked_network=%d\n",
        (unsigned long)GDHooked.count, GDBlockedViews, GDBlockedPresent,
        GDBlockedLabels, GDBlockedNetwork];
    [s writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void GDInstallHooks(void) {
    Method m;
    m = class_getInstanceMethod([NSURLSessionTask class], @selector(resume));
    if (m) GDOrigResume = method_setImplementation(m, (IMP)GDHookResume);

    m = class_getClassMethod([NSURLConnection class],
                             @selector(sendAsynchronousRequest:queue:completionHandler:));
    if (m) GDOrigSendAsync = method_setImplementation(m, (IMP)GDHookSendAsync);

    m = class_getInstanceMethod([UIView class], @selector(addSubview:));
    if (m) GDOrigAddSubview = method_setImplementation(m, (IMP)GDHookAddSubview);

    m = class_getInstanceMethod([UIViewController class],
                                @selector(presentViewController:animated:completion:));
    if (m) GDOrigPresent = method_setImplementation(m, (IMP)GDHookPresent);

    m = class_getInstanceMethod([UILabel class], @selector(setText:));
    if (m) GDOrigLabelSetText = method_setImplementation(m, (IMP)GDHookLabelSetText);

    m = class_getInstanceMethod([UIButton class], @selector(setTitle:forState:));
    if (m) GDOrigButtonSetTitle = method_setImplementation(m, (IMP)GDHookButtonSetTitle);
}

__attribute__((constructor)) static void GDInit(void) {
    @autoreleasepool {
        GDHooked = [NSMutableSet new];
        GDAdExactHosts = @[
            @"pangolin.snssdk.com", @"pangolin16.isnssdk.com",
            @"ads5-normal-lq.zijieapi.com",
            @"open.e.kuaishou.com", @"api.e.kuaishou.com", @"e.kuaishou.com"
        ];
        GDAdDomainSuffixes = @[
            @"tradplusad.com",
            @"pangolin-sdk-toutiao.com", @"pangolin-sdk-toutiao1.com",
            @"pangolin-sdk-toutiao2.com", @"pangolin-sdk-toutiao3.com",
            @"pangolin-sdk-toutiao4.com", @"pangolin-sdk-toutiao-b.com",
            @"pangolin-dsp-toutiao.com", @"pangolin-x.com",
            @"csjplatform.com", @"pangle.io",
            @"gdt.qq.com", @"e.qq.com", @"pgdt.gtimg.cn", @"pgdt.gtimg.com",
            @"adkwai.com", @"adukwai.com",
            @"mobads.baidu.com", @"mobads-logs.baidu.com", @"pos.baidu.com",
            @"cpro.baidu.com", @"cpro.baidustatic.com",
            @"sigmob.cn", @"anythinktech.com", @"tanx.com",
            @"mintegral.com", @"applovin.com", @"unityads.net",
            @"googleadservices.com", @"googlesyndication.com",
            @"doubleclick.net", @"facebook.net"
        ];

        GDInstallHooks();
        GDScanClasses();

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            GDScanClasses();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ GDScanClasses(); });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                GDScanClasses();
                GDWriteDiagnostics();
            });
        }];
    }
    NSLog(@"[GoodDramaAdBlock] loaded v2 (no-substrate)");
}
