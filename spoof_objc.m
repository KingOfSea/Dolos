/*
 * spoof_objc.m —— libspoof 的 Objective-C 附加钩子
 *
 * 处理无法用 C ABI interpose 的字段：
 *   - CoreWLAN 的 CWInterface.supportedWLANChannels /
 *     hwSupportedWLANChannels 追加 6GHz 信道（Wi-Fi 6E）
 *   - ConfigurationProfiles 的 CPMCXToolsInterface -getManagementStatus:
 *     以及 -mdmOrgInfoWithOptions: 置空（让 profiles 报告「未注册 MDM」）
 *
 * 通过 __attribute__((constructor)) 在 dylib 载入时运行。
 */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#include <stdlib.h>
#include <string.h>

static int env_on(const char *k) {
    const char *v = getenv(k);
    return v && strcmp(v, "0") != 0;
}

/* 本机验证：CWChannel 的 CHANNEL_FLAGS 位 13（0x2000）表示 6GHz band。
 * 2GHz=0x8A(138)，5GHz=0x890(2192)，6GHz 波段位=0x2000。 */
static NSArray *sixGHzChannels(void) {
    Class CWChannel = NSClassFromString(@"CWChannel");
    if (!CWChannel) return nil;
    /* 6GHz 20MHz 信道（含 PSC 1/5/9/…/233，间隔 4）*/
    static const int nums[] = {
        1,5,9,13,17,21,25,29,33,37,41,45,49,53,57,61,65,69,73,77,
        81,85,89,93,97,101,105,109,113,117,121,125,129,133,137,141,
        145,149,153,157,161,165,169,173,177,181,185,189,193,197,201,
        205,209,213,217,221,225,229,233
    };
    SEL alloc = sel_registerName("alloc");
    SEL initWithInfo = sel_registerName("initWithInfo:");
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:(sizeof nums/sizeof(int))];
    for (size_t i = 0; i < sizeof nums/sizeof(int); i++) {
        NSDictionary *info = @{@"CHANNEL": @(nums[i]),
                               @"CHANNEL_FLAGS": @(0x2000u)};
        id ch = ((id(*)(id,SEL,id))objc_msgSend)(((id(*)(id,SEL))objc_msgSend)(CWChannel, alloc),
                                                  initWithInfo, info);
        if (ch) [arr addObject:ch];
    }
    return arr.count ? arr : nil;
}

/* 5GHz UNII-2c / UNII-3 信道 100–144（DFS 信道，部分机型/地区不支持）。
 * CHANNEL_FLAGS 使用 5GHz 波段位 0x890。间隔 4（20MHz）。 */
static NSArray *fiveGHzExtChannels(void) {
    Class CWChannel = NSClassFromString(@"CWChannel");
    if (!CWChannel) return nil;
    static const int nums[] = {100,104,108,112,116,120,124,128,132,136,140,144};
    SEL alloc = sel_registerName("alloc");
    SEL initWithInfo = sel_registerName("initWithInfo:");
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:(sizeof nums/sizeof(int))];
    for (size_t i = 0; i < sizeof nums/sizeof(int); i++) {
        NSDictionary *info = @{@"CHANNEL": @(nums[i]),
                               @"CHANNEL_FLAGS": @(0x890u)};
        id ch = ((id(*)(id,SEL,id))objc_msgSend)(((id(*)(id,SEL))objc_msgSend)(CWChannel, alloc),
                                                  initWithInfo, info);
        if (ch) [arr addObject:ch];
    }
    return arr.count ? arr : nil;
}

/* ---- CoreWLAN: supportedWLANChannels ---- */
static NSSet *(*orig_supportedWLANChannels)(id, SEL);
static NSSet *spoof_supportedWLANChannels(id self, SEL _cmd) {
    NSSet *orig = orig_supportedWLANChannels ? orig_supportedWLANChannels(self, _cmd) : nil;
    NSMutableSet *out = orig ? [orig mutableCopy] : [NSMutableSet set];
    if (env_on("SPOOF_WIFI_6GHZ")) {
        NSArray *six = sixGHzChannels();
        if (six) { for (id c in six) [out addObject:c]; }
    }
    if (env_on("SPOOF_WIFI_5GHZ_EXT")) {
        NSArray *five = fiveGHzExtChannels();
        if (five) { for (id c in five) [out addObject:c]; }
    }
    if (out.count == (orig ? orig.count : 0)) return orig;
    return out;
}

static NSSet *(*orig_hwSupportedWLANChannels)(id, SEL);
static NSSet *spoof_hwSupportedWLANChannels(id self, SEL _cmd) {
    NSSet *orig = orig_hwSupportedWLANChannels ? orig_hwSupportedWLANChannels(self, _cmd) : nil;
    NSMutableSet *out = orig ? [orig mutableCopy] : [NSMutableSet set];
    if (env_on("SPOOF_WIFI_6GHZ")) {
        NSArray *six = sixGHzChannels();
        if (six) { for (id c in six) [out addObject:c]; }
    }
    if (env_on("SPOOF_WIFI_5GHZ_EXT")) {
        NSArray *five = fiveGHzExtChannels();
        if (five) { for (id c in five) [out addObject:c]; }
    }
    if (out.count == (orig ? orig.count : 0)) return orig;
    return out;
}

/* ---- CoreWLAN: countryCode ---- */
static id (*orig_countryCode)(id, SEL);
static id spoof_countryCode(id self, SEL _cmd) {
    const char *v = getenv("SPOOF_WIFI_COUNTRY_CODE");
    if (v && *v) {
        return [[NSString alloc] initWithUTF8String:v];
    }
    return orig_countryCode ? orig_countryCode(self, _cmd) : nil;
}

static void swizzle(Class c, SEL sel, IMP imp, void **orig) {
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    if (orig) *orig = (void *)method_getImplementation(m);
    method_setImplementation(m, imp);
}

static void install_corewlan(void) {
    Class c = NSClassFromString(@"CWInterface");
    if (!c) return;
    swizzle(c, @selector(supportedWLANChannels), (IMP)spoof_supportedWLANChannels, (void**)&orig_supportedWLANChannels);
    swizzle(c, @selector(hwSupportedWLANChannels), (IMP)spoof_hwSupportedWLANChannels, (void**)&orig_hwSupportedWLANChannels);
    swizzle(c, @selector(countryCode), (IMP)spoof_countryCode, (void**)&orig_countryCode);
}

/* ---- MDM 相关：真正落地的屏蔽路径 ----
 *
 * 调研结论：`profiles status -type enrollment`（以及多数 MDM 查询）最终
 * 会经 ConfigurationProfiles 的 CPMCXToolsInterface 拿状态。其中
 * `-[CPMCXToolsInterface getManagementStatus:]` 返回一个字典，里面含
 *   ManagedViaMDM / MDMs(ServerURL 等) / UserApprovedMDMs / DeviceIsSupervised /
 *   EnrolledInDEP ...
 * 直接改这个字典即可让 `profiles status` 报告「未注册 MDM」「无服务器」，
 * 而不是去拦截 mdmd 守护进程的 XPC 响应。
 *
 * 该类的二进制只在 dyld 共享缓存里，NSClassFromString 不能稳定拿到；
 * 通过 LoadMCXToolsInterface() 拿到实例，再用 object_getClass 得到类，
 * 然后 method_setImplementation 替换 getManagementStatus:。
 */
static id (*orig_getManagementStatus)(id, SEL, id);

static id spoof_getManagementStatus(id self, SEL _cmd, id arg) {
    id orig = orig_getManagementStatus ? orig_getManagementStatus(self, _cmd, arg) : nil;
    if (!env_on("SPOOF_MDM_EMPTY")) return orig;
    return @{
        @"DeviceIsSupervised": @NO,
        @"EnrolledInDEP": @NO,
        @"ManagedViaMDM": @NO,
        @"MDMs": @{},
        @"UserApprovedMDMs": @[],
        @"MDMDeniesActivationLock": @NO,
        @"MajorOSUpdatesManaged": @NO,
    };
}

static id (*orig_mdmOrgInfo)(id, SEL, id);
static id spoof_mdmOrgInfo(id self, SEL _cmd, id arg) {
    id orig = orig_mdmOrgInfo ? orig_mdmOrgInfo(self, _cmd, arg) : nil;
    if (!env_on("SPOOF_MDM_EMPTY")) return orig;
    return @{};
}

/* 屏蔽 profiles show/list 与 system_profiler SPConfigurationProfileDataType 的
 * 配置列表枚举。这三个参数/两个参数版本均返回空 NSArray。
 * SPOOF_MDM_EMPTY=0 时 install_mdm 根本不会执行，不存在降级路径。 */
static id spoof_emptyArray3(id self __unused, SEL _cmd __unused, id a1 __unused, id a2 __unused, id a3 __unused) { return @[]; }
static id spoof_emptyArray2(id self __unused, SEL _cmd __unused, id a1 __unused, id a2 __unused) { return @[]; }

/* ---- MDM XPC 屏蔽 ----
 * system_profiler SPConfigurationProfileDataType 通过 NSXPCConnection 连接
 * com.apple.mdmclient.agent / .daemon（含 .unrestricted 变体）读取配置。
 * 把这个连接的服务名替换成不存在的假名，让 reporter 拿不到任何 MDM 数据，
 * 于是整个「Device Configuration Profiles」区块变空。 */
static id (*orig_initWithMachServiceName)(id, SEL, NSString *, unsigned long);

static id spoof_initWithMachServiceName(id self, SEL _cmd, NSString *name, unsigned long opts) {
    if (env_on("SPOOF_MDM_EMPTY") && name &&
        [name rangeOfString:@"mdmclient" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        if (env_on("SPOOF_VERBOSE"))
            fprintf(stderr, "[spoof] MDM XPC 屏蔽：%s\n", [name UTF8String]);
        NSString *fake = @"com.apple.dolos.blocked.missing";
        return orig_initWithMachServiceName ? orig_initWithMachServiceName(self, _cmd, fake, opts) : nil;
    }
    return orig_initWithMachServiceName ? orig_initWithMachServiceName(self, _cmd, name, opts) : nil;
}

static void install_mdm(void) {
    if (!env_on("SPOOF_MDM_EMPTY")) return;

    /* 1) 屏蔽 mdmclient XPC（NSXPCConnection 在 Foundation，运行时必已加载） */
    Class xpc = NSClassFromString(@"NSXPCConnection");
    if (xpc) {
        Method xm = class_getInstanceMethod(xpc, @selector(initWithMachServiceName:options:));
        if (xm) {
            orig_initWithMachServiceName = (void *)method_getImplementation(xm);
            method_setImplementation(xm, (IMP)spoof_initWithMachServiceName);
            if (env_on("SPOOF_VERBOSE"))
                fprintf(stderr, "[spoof] MDM XPC 屏蔽已挂到 NSXPCConnection\n");
        }
    }

    const char *cpcp =
        "/System/Library/PrivateFrameworks/ConfigurationProfiles.framework/ConfigurationProfiles";
    if (!dlopen(cpcp, RTLD_NOW | RTLD_GLOBAL)) return;

    typedef id (*load_iface_fn)(void);
    load_iface_fn loadIface = (load_iface_fn)dlsym(RTLD_DEFAULT, "LoadMCXToolsInterface");
    if (!loadIface) return;

    id iface = loadIface();
    if (!iface) return;
    Class c = object_getClass(iface);

    Method m = class_getInstanceMethod(c, sel_registerName("getManagementStatus:"));
    if (m) {
        orig_getManagementStatus = (void *)method_getImplementation(m);
        method_setImplementation(m, (IMP)spoof_getManagementStatus);
        if (env_on("SPOOF_VERBOSE"))
            fprintf(stderr, "[spoof] MDM status 屏蔽已挂到 %s -getManagementStatus:\n", class_getName(c));
    }

    Method mo = class_getInstanceMethod(c, sel_registerName("mdmOrgInfoWithOptions:"));
    if (mo) {
        orig_mdmOrgInfo = (void *)method_getImplementation(mo);
        method_setImplementation(mo, (IMP)spoof_mdmOrgInfo);
        if (env_on("SPOOF_VERBOSE"))
            fprintf(stderr, "[spoof] MDM org-info 屏蔽已挂到 %s -mdmOrgInfoWithOptions:\n", class_getName(c));
    }

    /* 屏蔽配置文件列表枚举 —— system_profiler SPConfigurationProfileDataType
     * 以及 profiles show/list 都走这几个方法。全部改为返回空数组。 */
    static const struct { const char *sel; int arity; } lists[] = {
        {"getSystemProfileListForSource:options:error:", 3},
        {"getUserProfileListForSource:options:error:",   3},
        {"getSystemProfiles:returningError:",            2},
        {"getUserProfiles:returningError:",              2},
    };
    for (size_t i = 0; i < sizeof(lists)/sizeof(lists[0]); i++) {
        SEL sel = sel_registerName(lists[i].sel);
        Method ml = class_getInstanceMethod(c, sel);
        if (ml) {
            IMP imp = lists[i].arity == 3 ? (IMP)spoof_emptyArray3 : (IMP)spoof_emptyArray2;
            method_setImplementation(ml, imp);
            if (env_on("SPOOF_VERBOSE"))
                fprintf(stderr, "[spoof] MDM 配置列表屏蔽已挂到 %s -%s\n",
                        class_getName(c), lists[i].sel);
        }
    }
}

__attribute__((constructor)) static void spoof_objc_init(void) {
    install_corewlan();
    install_mdm();
}
