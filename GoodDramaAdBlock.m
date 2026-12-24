/*
 * GoodDramaAdBlock.m
 * 目标 App: 人人好剧剧场 1.2.1 (com.avion24.crystal.bridge9)
 * 适用环境: LiveContainer / iOS 27 (纯 ObjC Runtime，零 CydiaSubstrate 依赖)
 *
 * 全广告拦截：
 *   1) 开屏广告 (TradPlusAdSplash / KSUSplashAd / BUSplashAd / GDT Splash)
 *   2) 视频前贴片、中插、暂停、角标、播后插屏、激励视频
 *   3) 信息流 / 原生 / 横幅等所有 TradPlus 聚合广告位
 *
 * 双重机制：
 *   A. ObjC 运行时：扫描广告 SDK 类，令 isAdReady/isReady 返回 NO，
 *      loadAd/showAd/requestAd 等空转 -> App 直接进正片，无等待无黑屏。
 *   B. 网络层：替换 NSURLSessionTask.resume 与 NSURLConnection 发送方法，
 *      命中广告域名直接丢弃，作为兜底。
 *
 * 仅针对广告 SDK 类与广告域名，不触碰视频播放、登录、投屏等业务接口。
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>

static NSMutableSet<NSString *> *GDHooked;

static NSArray<NSString *> *GDAdDomainSuffixes;
static NSArray<NSString *> *GDAdExactHosts;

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

static BOOL GDClassLooksLikeAd(const char *cname) {
    if (!cname) return NO;
    static const char *prefixes[] = {
        "TradPlus", "TPSplash", "TPAd", "TPNative", "TPInterstitial", "TPReward",
        "TPBanner", "TPADX", "TPCross", "TPNewInterstitial",
        "GDT", "KSAd", "KSU", "BUSplash", "BUAd", "BUInterstitial", "BUReward",
        "BUNative", "BUBanner", "BaiduMobAd", "BDMobAd",
        "SplashAd", "SplashView", "AdSplash", "InterstitialAd", "RewardedAd",
        "RewardVideoAd", "NativeAd", "BannerAd", "AdView", "AdManager", "AdLoader"
    };
    size_t count = sizeof(prefixes) / sizeof(prefixes[0]);
    for (size_t i = 0; i < count; i++) {
        if (strstr(cname, prefixes[i]) != NULL) return YES;
    }
    return NO;
}

static BOOL GDSelectorIsReady(const char *sel) {
    if (!sel) return NO;
    static const char *names[] = {
        "isAdReady", "isReady", "splashAdReady", "hasAd", "hasSplashAd",
        "isSplashAdReady", "isAdLoaded", "isReadyToShow", "adReady", "isLoaded"
    };
    size_t count = sizeof(names) / sizeof(names[0]);
    for (size_t i = 0; i < count; i++) {
        if (strcmp(sel, names[i]) == 0) return YES;
    }
    return NO;
}

static BOOL GDSelectorIsAdAction(const char *sel) {
    if (!sel) return NO;
    static const char *prefixes[] = {
        "loadAd", "showAd", "requestAd", "presentAd", "displayAd",
        "playAd", "startAd", "tryShowAd", "showAdIfNeeded", "canShowAd",
        "shouldShowAd", "needShowAd", "fetchAd", "preloadAd",
        "loadSplash", "showSplash", "requestSplash", "presentSplash",
        "loadInterstitial", "showInterstitial", "loadReward", "showReward",
        "loadBanner", "showBanner", "loadNative", "showNative",
        "showFrom", "showInWindow", "showWith", "loadWith"
    };
    size_t count = sizeof(prefixes) / sizeof(prefixes[0]);
    for (size_t i = 0; i < count; i++) {
        if (strncmp(sel, prefixes[i], strlen(prefixes[i])) == 0) return YES;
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
        // 未知返回类型（结构体/浮点等）不替换，避免破坏 ABI
        return;
    }

    method_setImplementation(method, stub);
    [GDHooked addObject:key];
}

static BOOL GDDiagWritten = NO;

static void GDWriteDiagnostics(NSString *text) {
    if (GDDiagWritten || text.length == 0) return;
    GDDiagWritten = YES;
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (paths.count == 0) return;
    NSString *p = [paths[0] stringByAppendingPathComponent:@"gdadblock_diag.txt"];
    [text writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSLog(@"[GoodDramaAdBlock] diagnostics -> %@", p);
}

static void GDScanClasses(void) {
    @autoreleasepool {
        int count = objc_getClassList(NULL, 0);
        if (count <= 0) return;
        Class *list = (Class *)malloc(sizeof(Class) * (size_t)count);
        if (!list) return;
        count = objc_getClassList(list, count);
        NSMutableString *diag = [NSMutableString string];

        for (int i = 0; i < count; i++) {
            Class cls = list[i];
            const char *cname = class_getName(cls);
            BOOL interesting = GDClassLooksLikeAd(cname) ||
                strstr(cname, "VIP") || strstr(cname, "Vip") || strstr(cname, "vip") ||
                strstr(cname, "Member") || strstr(cname, "member");
            if (interesting) {
                [diag appendFormat:@"CLASS: %s\n", cname];
                unsigned int ac = 0;
                Method *am = class_copyMethodList(cls, &ac);
                for (unsigned int k = 0; k < ac; k++) {
                    [diag appendFormat:@"  - %s\n", sel_getName(method_getName(am[k]))];
                }
                free(am);
            }
            if (!GDClassLooksLikeAd(cname)) continue;

            unsigned int mcount = 0;
            Method *methods = class_copyMethodList(cls, &mcount);
            for (unsigned int j = 0; j < mcount; j++) {
                SEL sel = method_getName(methods[j]);
                const char *sname = sel_getName(sel);
                if (GDSelectorIsReady(sname) || GDSelectorIsAdAction(sname)) {
                    GDNeutralizeMethod(cls, methods[j], NO, sname);
                }
            }
            free(methods);

            // 类方法（如 +isReady）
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
        GDWriteDiagnostics(diag);
        NSLog(@"[GoodDramaAdBlock] scan done, total hooks: %lu", (unsigned long)GDHooked.count);
    }
}

#pragma mark - Network hooks (pure ObjC runtime, no Substrate)

static IMP GDOrigResume = NULL;

static void GDHookResume(id self, SEL _cmd) {
    NSURL *url = nil;
    if ([self respondsToSelector:@selector(currentRequest)]) {
        url = ((NSURLSessionTask *)self).currentRequest.URL;
    }
    if (url.host && GDHostIsAd(url.host)) {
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

static void GDInstallNetworkHooks(void) {
    Method resumeMethod = class_getInstanceMethod([NSURLSessionTask class], @selector(resume));
    if (resumeMethod) {
        GDOrigResume = method_setImplementation(resumeMethod, (IMP)GDHookResume);
    }

    Method asyncMethod = class_getClassMethod([NSURLConnection class],
                                              @selector(sendAsynchronousRequest:queue:completionHandler:));
    if (asyncMethod) {
        GDOrigSendAsync = method_setImplementation(asyncMethod, (IMP)GDHookSendAsync);
    }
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

        GDInstallNetworkHooks();
        GDScanClasses();

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            GDScanClasses();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ GDScanClasses(); });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ GDScanClasses(); });
        }];
    }
    NSLog(@"[GoodDramaAdBlock] loaded (no-substrate)");
}
