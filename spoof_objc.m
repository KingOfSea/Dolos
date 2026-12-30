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
#include "storefront.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int env_on(const char *k) {
    const char *v = getenv(k);
    return v && strcmp(v, "0") != 0;
}

/* 本机验证：CWChannel 的 CHANNEL_FLAGS 位 13（0x2000）表示 6GHz band。
 * 2GHz=0x8A(138)，5GHz=0x890(2192)，6GHz 波段位=0x2000。
 * 此处只注入 6GHz 低频段 5925–6425 MHz（UNII-5，PSC 信道 1/5/9/…/93，
 * 间隔 4），对应新加坡 / EU / 英国等多数地区的 6E 分配；不注入 6425 MHz
 * 以上的 UNII-7/8，避免在新加坡等地区列出当地未授权的信道。 */
static NSArray *sixGHzChannels(void) {
    Class CWChannel = NSClassFromString(@"CWChannel");
    if (!CWChannel) return nil;
    static const int nums[] = {
        1,5,9,13,17,21,25,29,33,37,41,45,49,53,57,61,65,69,73,77,
        81,85,89,93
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
    if (method_getImplementation(m) == imp) return;
    if (orig) *orig = (void *)method_getImplementation(m);
    method_setImplementation(m, imp);
}

/* Locale/TimeZone 是类簇，必须在具体实现类上替换，不能只改 NSLocale 门面。 */
static void swizzle_on_class_and_subclasses(Class base, SEL sel, IMP imp, void **orig) {
    if (!base) return;
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    Class *classes = (Class *)calloc((size_t)count, sizeof(Class));
    if (!classes) return;
    count = objc_getClassList(classes, count);
    for (int i = 0; i < count; i++) {
        Class c = classes[i];
        bool isSubclass = false;
        for (Class p = c; p; p = class_getSuperclass(p)) {
            if (p == base) { isSubclass = true; break; }
        }
        if (!isSubclass) continue;
        Method method = class_getInstanceMethod(c, sel);
        if (method && method_getImplementation(method) != imp) {
            if (orig && !*orig) *orig = (void *)method_getImplementation(method);
            method_setImplementation(method, imp);
        }
    }
    free(classes);
}

static id (*orig_ns_locale_current)(id, SEL);
static id spoof_ns_locale_current(id self, SEL _cmd) {
    const char *v = getenv("SPOOF_LOCALE");
    if (v && *v) {
        NSString *identifier = [NSString stringWithUTF8String:v];
        return ((id(*)(id,SEL,id))objc_msgSend)(self, @selector(localeWithLocaleIdentifier:), identifier);
    }
    return orig_ns_locale_current ? orig_ns_locale_current(self, _cmd) : nil;
}

static id (*orig_ns_time_zone_system)(id, SEL);
static id spoof_ns_time_zone_system(id self, SEL _cmd) {
    const char *v = getenv("SPOOF_TIMEZONE");
    if (v && *v) return [NSTimeZone timeZoneWithName:[NSString stringWithUTF8String:v]];
    return orig_ns_time_zone_system ? orig_ns_time_zone_system(self, _cmd) : nil;
}

static id (*orig_ns_time_zone_default)(id, SEL);
static id spoof_ns_time_zone_default(id self, SEL _cmd) {
    const char *v = getenv("SPOOF_TIMEZONE");
    if (v && *v) return [NSTimeZone timeZoneWithName:[NSString stringWithUTF8String:v]];
    return orig_ns_time_zone_default ? orig_ns_time_zone_default(self, _cmd) : nil;
}

/* Foundation 的 ObjC 路径接口不经过 C realpath 拦截。
 * Swift Foundation 的 URL struct 直接实现符号链接解析，不走此 ObjC 接口。 */
static id (*orig_url_resolving_symlinks)(id, SEL);
static id spoof_url_resolving_symlinks(id self, SEL _cmd) {
    if (getenv("SPOOF_TIMEZONE") && [self isKindOfClass:[NSURL class]] &&
        ([[self path] isEqualToString:@"/etc/localtime"] ||
         [[self path] isEqualToString:@"/private/etc/localtime"])) {
        const char *zone = getenv("SPOOF_TIMEZONE");
        NSString *path = [NSString stringWithFormat:@"/var/db/timezone/zoneinfo/%s", zone];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path])
            return [NSURL fileURLWithPath:path];
    }
    return orig_url_resolving_symlinks ? orig_url_resolving_symlinks(self, _cmd) : self;
}

static id (*orig_string_resolving_symlinks)(id, SEL);
static id spoof_string_resolving_symlinks(id self, SEL _cmd) {
    if (getenv("SPOOF_TIMEZONE") &&
        ([self isEqualToString:@"/etc/localtime"] || [self isEqualToString:@"/private/etc/localtime"])) {
        return [NSString stringWithFormat:@"/var/db/timezone/zoneinfo/%s", getenv("SPOOF_TIMEZONE")];
    }
    return orig_string_resolving_symlinks ? orig_string_resolving_symlinks(self, _cmd) : self;
}

static void install_timezone_paths(void) {
    if (!getenv("SPOOF_TIMEZONE")) return;
    swizzle(NSClassFromString(@"NSURL"), @selector(URLByResolvingSymlinksInPath),
        (IMP)spoof_url_resolving_symlinks, (void **)&orig_url_resolving_symlinks);
    swizzle(NSClassFromString(@"NSString"), @selector(stringByResolvingSymlinksInPath),
        (IMP)spoof_string_resolving_symlinks, (void **)&orig_string_resolving_symlinks);
}

static void install_localization(void) {
    /* 不写 defaults 文件，不改系统级设置。读取由 spoof.c 覆盖。 */
    if (getenv("SPOOF_LOCALE")) {
        Class locale = NSClassFromString(@"NSLocale");
        Method current = class_getClassMethod(locale, @selector(currentLocale));
        if (current) {
            orig_ns_locale_current = (void *)method_getImplementation(current);
            method_setImplementation(current, (IMP)spoof_ns_locale_current);
        }
        Method automatic = class_getClassMethod(locale, @selector(autoupdatingCurrentLocale));
        if (automatic) method_setImplementation(automatic, (IMP)spoof_ns_locale_current);
    }
    if (getenv("SPOOF_TIMEZONE")) {
        Class zone = NSClassFromString(@"NSTimeZone");
        swizzle(object_getClass(zone), @selector(systemTimeZone), (IMP)spoof_ns_time_zone_system, (void **)&orig_ns_time_zone_system);
        swizzle(object_getClass(zone), @selector(defaultTimeZone), (IMP)spoof_ns_time_zone_default, (void **)&orig_ns_time_zone_default);
        swizzle_on_class_and_subclasses(zone, @selector(systemTimeZone), (IMP)spoof_ns_time_zone_system, (void **)&orig_ns_time_zone_system);
        swizzle_on_class_and_subclasses(zone, @selector(defaultTimeZone), (IMP)spoof_ns_time_zone_default, (void **)&orig_ns_time_zone_default);
    }
}

static void install_corewlan(void) {
    Class c = NSClassFromString(@"CWInterface");
    if (!c) return;
    swizzle(c, @selector(supportedWLANChannels), (IMP)spoof_supportedWLANChannels, (void**)&orig_supportedWLANChannels);
    swizzle(c, @selector(hwSupportedWLANChannels), (IMP)spoof_hwSupportedWLANChannels, (void**)&orig_hwSupportedWLANChannels);
    swizzle(c, @selector(countryCode), (IMP)spoof_countryCode, (void**)&orig_countryCode);
}

static NSString *storefront_country_code(void) {
    const char *value = getenv("SPOOF_STOREFRONT_COUNTRY_CODE");
    /* StoreKit returns an ISO alpha-3 code. Reject other manual values instead
     * of truncating the inline Swift String representation. */
    if (!value) return nil;
    size_t length = strlen(value);
    if (length != 3) return nil;
    for (size_t i = 0; i < length; ++i) {
        if ((unsigned char)value[i] < 'A' || (unsigned char)value[i] > 'Z') return nil;
    }
    return [NSString stringWithUTF8String:value];
}

/* StoreKit's Swift bridge does not call the Objective-C getter. Interpose its
 * exported getter for new processes. Frida attaches the same exported hook;
 * SKPaymentQueue uses the Objective-C model getter below. */
struct spoof_swift_string { void *units; uintptr_t flags; };
// Both values are short ASCII strings (3-letter code or 6-digit number).
static struct spoof_swift_string storefront_string(const char *value) {
    size_t length = strlen(value);
    struct spoof_swift_string output = {0};
    memcpy(&output.units, value, length);
    output.flags = 0xe000000000000000ULL | (uint64_t)length << 56;
    return output;
}

__attribute__((visibility("default")))
struct spoof_swift_string (*orig_storefront_swift_country_code)(id self) = NULL;
extern struct spoof_swift_string SKStorefrontSwiftCountryCode(id self) __asm("_$s8StoreKit10StorefrontV11countryCodeSSvg");
__attribute__((visibility("default")))
struct spoof_swift_string spoof_storefront_swift_country_code(id self) {
    NSString *value = storefront_country_code();
    if (env_on("SPOOF_VERBOSE")) fprintf(stderr, "[spoof] StoreKit Swift 国家码 -> %s\n",
                                        value ? [value UTF8String] : "original");
    if (value) return storefront_string([value UTF8String]);
    return orig_storefront_swift_country_code ?
        orig_storefront_swift_country_code(self) : SKStorefrontSwiftCountryCode(self);
}

__attribute__((visibility("default")))
struct spoof_swift_string (*orig_storefront_swift_id)(id self) = NULL;
extern struct spoof_swift_string SKStorefrontSwiftID(id self) __asm("_$s8StoreKit10StorefrontV2idSSvg");
__attribute__((visibility("default")))
struct spoof_swift_string spoof_storefront_swift_id(id self) {
    const DolosStorefront *store = dolos_storefront([storefront_country_code() UTF8String]);
    if (store) return storefront_string(store->identifier);
    return orig_storefront_swift_id ? orig_storefront_swift_id(self) : SKStorefrontSwiftID(self);
}

#define SPOOF_OBJC_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static const struct { const void *replacement; const void *replacee; } \
    _interpose_objc_##_replacement __attribute__((section("__DATA,__interpose"))) = { \
    (const void *)&_replacement, (const void *)&_replacee \
    };
SPOOF_OBJC_INTERPOSE(spoof_storefront_swift_country_code, SKStorefrontSwiftCountryCode)
SPOOF_OBJC_INTERPOSE(spoof_storefront_swift_id, SKStorefrontSwiftID)

static id (*orig_storefront_country_code)(id, SEL);
static id spoof_storefront_country_code(id self, SEL _cmd) {
    NSString *code = storefront_country_code();
    return code ? code : (orig_storefront_country_code ? orig_storefront_country_code(self, _cmd) : nil);
}

// StoreKit 1 can append opaque metadata to its six-digit store number.
static id (*orig_storefront_identifier)(id, SEL);
static id spoof_storefront_identifier(id self, SEL _cmd) {
    NSString *original = orig_storefront_identifier ? orig_storefront_identifier(self, _cmd) : nil;
    const DolosStorefront *store = dolos_storefront([storefront_country_code() UTF8String]);
    if (!store || !original) return original;
    NSString *number = [NSString stringWithUTF8String:store->identifier];
    if (original.length > 6 && [original characterAtIndex:6] == '-')
        return [number stringByAppendingString:[original substringFromIndex:6]];
    return number;
}

void spoof_install_storefront(void) {
    if (!storefront_country_code()) return;
    Method existing = class_getInstanceMethod(NSClassFromString(@"SKStorefront"), @selector(countryCode));
    if (existing && method_getImplementation(existing) == (IMP)spoof_storefront_country_code) return;
    if (env_on("SPOOF_VERBOSE")) fprintf(stderr, "[spoof] StoreKit 国家码钩子已安装\n");
    const char *path = "/System/Library/Frameworks/StoreKit.framework/StoreKit";
    if (!dlopen(path, RTLD_NOW | RTLD_GLOBAL)) return;
    Class storefront = NSClassFromString(@"SKStorefront");
    if (!storefront) return;
    swizzle(storefront, @selector(countryCode), (IMP)spoof_storefront_country_code,
            (void **)&orig_storefront_country_code);
    swizzle(storefront, @selector(identifier), (IMP)spoof_storefront_identifier,
            (void **)&orig_storefront_identifier);
}

__attribute__((visibility("default")))
void spoof_uninstall_storefront(void) {
    Class storefront = NSClassFromString(@"SKStorefront");
    if (!storefront) return;
    Method method = class_getInstanceMethod(storefront, @selector(countryCode));
    if (method && orig_storefront_country_code &&
        method_getImplementation(method) == (IMP)spoof_storefront_country_code) {
        method_setImplementation(method, (IMP)orig_storefront_country_code);
    }
    Method identifier = class_getInstanceMethod(storefront, @selector(identifier));
    if (identifier && orig_storefront_identifier &&
        method_getImplementation(identifier) == (IMP)spoof_storefront_identifier) {
        method_setImplementation(identifier, (IMP)orig_storefront_identifier);
    }
    orig_storefront_identifier = NULL;
    orig_storefront_country_code = NULL;
    orig_storefront_swift_country_code = NULL;
    orig_storefront_swift_id = NULL;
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
    spoof_install_storefront();
    install_timezone_paths();
    install_localization();
    install_mdm();
}
