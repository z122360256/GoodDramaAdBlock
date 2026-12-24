/*
 * GoodDramaAdBlock.xm
 * 目标 App: 人人好剧剧场 1.2.1 (com.avion24.crystal.bridge9)
 * 适用环境: LiveContainer / 其他支持 Ellekit(Substrate) 的 iOS 27 容器插件
 *
 * 全广告拦截：
 *   1) 开屏广告 (TradPlusAdSplash / KSUSplashAd / BUSplashAd / GDT Splash)
 *   2) 视频播放过程中的广告（前贴片、中插、暂停、角标、插屏、激励）
 *   3) 信息流 / 原生 / 横幅 / 激励视频等所有 TradPlus 聚合广告位
 *
 * 双重机制：
 *   A. ObjC 运行时：扫描所有广告 SDK 类，令 isAdReady/isReady 返回 NO，
 *      loadAd/showAd/requestAd 等直接空转，App 直接进入正片，无等待无黑屏。
 *   B. 网络层：阻断 NSURLSessionDataTask 发往广告平台的请求，作为兜底。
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
        NSLog(@"[GoodDramaAdBlock] scan done, total hooks: %lu", (unsigned long)GDHooked.count);
    }
}

%hook NSURLSessionDataTask
- (void)resume {
    NSURL *url = self.currentRequest.URL;
    NSString *host = url.host;
    if (host && GDHostIsAd(host)) {
        NSLog(@"[GoodDramaAdBlock] network blocked: %@", url.absoluteString);
        return;
    }
    %orig;
}
%end

%hook NSURLConnection
+ (void)sendAsynchronousRequest:(NSURLRequest *)request
                          queue:(NSOperationQueue *)queue
              completionHandler:(void (^)(NSURLResponse *, NSData *, NSError *))handler {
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
    %orig;
}
%end

%ctor {
    %init;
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
    NSLog(@"[GoodDramaAdBlock] loaded");
}
