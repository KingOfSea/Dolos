/*
 * spoof.c —— libspoof.dylib
 *
 * 通过 dyld 的 __DATA,__interpose 段在目标进程内替换以下 API：
 *
 *   IOKit:
 *     IORegistryEntryCreateCFProperty    UUID/序列号/主板序列号/型号/磁盘UUID/ECID/
 *                                        Wi-Fi出厂MAC/蓝牙MAC/部件序列号等
 *     IORegistryEntrySearchCFProperty    同上（很多工具走这个重载）
 *     IORegistryEntryCreateCFProperties  一次性取全部属性
 *
 *   libSystem / libc:
 *     getifaddrs / NET_RT_IFLIST* 默认保持原样；可选 ifconfig 输出视图
 *     sysctl(HW_MODEL)        hw.model / hw.machine
 *     sysctlbyname()          同上，字符串形式
 *     gethostuuid(2)          硬件 UUID 另一来源
 *     gethostname(2)          主机名
 *     getattrlist()           卷/分区 UUID (ATTR_VOL_UUID)
 *
 * 配置全部走环境变量：
 *   SPOOF_UUID               IOPlatformUUID / gethostuuid（XXXXXXXX-XXXX-...）
 *   SPOOF_SERIAL             IOPlatformSerialNumber
 *   SPOOF_MLB                mlb-serial-number（主板序列号）
 *   SPOOF_MODEL              hw.model / IOKit model（如 Mac15,7）
 *   SPOOF_HOSTNAME           gethostname / kern.hostname
 *   SPOOF_DISK_UUID          IOMedia UUID / ATTR_VOL_UUID（单个值覆盖所有磁盘）
 *   SPOOF_MAC                按网卡名稳定派生 MAC 的种子（aa:bb:cc:dd:ee:ff）
 *   SPOOF_MAC_en0            单网卡覆盖
 *   SPOOF_ECID               unique-chip-id（ECID，16 位十六进制）
 *   SPOOF_WIFI_MAC           Wi-Fi 出厂 MAC（覆盖 mac-address-wifi0 及 Wi-Fi local-mac-address）
 *   SPOOF_BT_MAC             蓝牙控制器公共 MAC（覆盖 mac-address-bluetooth0 及蓝牙 local-mac-address）
 *   SPOOF_SSD_SERIAL         SSD 序列号（AppleANS3CGv2Controller）
 *   SPOOF_BATTERY_SERIAL     电池序列号（AppleSmartBattery）
 *   SPOOF_COVERGLASS_SERIAL  屏幕盖板序列号
 *   SPOOF_PANEL_SERIAL       屏幕面板序列号
 *   SPOOF_ALS_SERIAL         环境光传感器序列号
 *   SPOOF_KBD_SERIAL         内置键盘/触控板序列号
 *   SPOOF_TOUCHID_SERIAL     Touch ID 传感器序列号
 *   SPOOF_VERBOSE=1          每次改写打到 stderr
 *   SPOOF_CALL_LOG_DIR       按天静默写 JSONL 调用记录，不污染目标控制台
 *   SPOOF_CALL_CONSOLE=1     可选调试：向 stderr 输出 [dolos] 调用记录
 *   SPOOF_CALLER             Dolos 原始目标程序，避免解释器脚本只显示 zsh/bash
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <pthread.h>
#include <stddef.h>
#include <errno.h>
#include <stdarg.h>
#include <fcntl.h>
/* Modern macOS builds map fopen to fopen$DARWIN_EXTSN in stdio.h. Keep the
 * header's declaration so the attach generator reuses exactly that ABI. */
#include <sys/stat.h>
/* attach 引擎会用 #define stat 重绑定符号，避免 struct stat 被宏破坏 */
typedef struct stat spoof_stat_t;
#include <dlfcn.h>
#include <CommonCrypto/CommonDigest.h>

#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <sys/attr.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <uuid/uuid.h>
#include <time.h>
#include <libproc.h>

#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

extern CFPropertyListRef CFPreferencesCopyValue(CFStringRef key, CFStringRef applicationID,
    CFStringRef userName, CFStringRef hostName);
extern void CFPreferencesSetAppValue(CFStringRef key, CFPropertyListRef value, CFStringRef applicationID);
extern CFTimeZoneRef CFTimeZoneCopySystem(void);
extern CFTimeZoneRef CFTimeZoneCopyDefault(void);
extern CFDictionaryRef CFPreferencesCopyMultiple(CFArrayRef keysToFetch, CFStringRef applicationID,
    CFStringRef userName, CFStringRef hostName);
extern CFArrayRef CFPreferencesCopyKeyList(CFStringRef applicationID,
    CFStringRef userName, CFStringRef hostName);
extern CFPropertyListRef CFPreferencesCopyAppValue(CFStringRef key, CFStringRef applicationID);
extern CFDictionaryRef _CFPreferencesCopyMultipleWithContainer(CFArrayRef keysToFetch,
    CFStringRef applicationID, CFStringRef userName, CFStringRef hostName, CFStringRef container)
    __asm("__CFPreferencesCopyMultipleWithContainer");
extern CFPropertyListRef _CFPreferencesCopyValueWithContainer(CFStringRef key,
    CFStringRef applicationID, CFStringRef userName, CFStringRef hostName, CFStringRef container)
    __asm("__CFPreferencesCopyValueWithContainer");
extern CFArrayRef CFLocaleCopyPreferredLanguages(void);
extern CFLocaleRef _CFLocaleCreateLikeCurrentWithBundleLocalizations(CFArrayRef localizations);

/* SIP 配置查询来自 libsystem_kernel，脚本里 interpose 这两个符号 */
extern int csr_get_active_config(uint32_t *config);
extern int csr_check(uint32_t mask);

/* MDM / DEP / 管理状态查询来自 ConfigurationProfiles（dyld 共享缓存）。
 * 这些符号不在任何默认链接库里，运行时才解析；用 weak_import + 链接期
 * -Wl,-U 声明，保证注入未加载该框架的进程时不会报符号缺失。 */
extern int CP_IsEnrolledWithMDMv1(void)        __attribute__((weak_import));
extern int CP_IsEnrolledWithRemoteManagement(void) __attribute__((weak_import));
extern int CP_DeviceIsSupervised(void)         __attribute__((weak_import));
extern int CP_DeviceIsEnrolledViaDEP(void)     __attribute__((weak_import));
extern int CP_DeviceIsUserEnrolled(void)       __attribute__((weak_import));
extern int CP_IsAwaitingConfiguration(void)    __attribute__((weak_import));
extern int CP_IsAccountManaged(void)           __attribute__((weak_import));
extern int CP_HasBootstrapTokenBeenReceivedByMDM(void) __attribute__((weak_import));
extern int CP_SupportsBootstrapToken(void)     __attribute__((weak_import));
extern int CPHasActivationRecord(int *out)     __attribute__((weak_import));

/* Apple80211 私有 API（IO80211 框架，dyld 共享缓存）。
 * system_profiler SPAirPortDataType 的 Country Code / Supported Channels
 * 走这条路，而不是 IOKit 的 IO80211CountryCode 属性。签名从
 * SPAirPortReporter 反汇编确定：
 *   Apple80211Get(ref, key, flags, out, outSize)
 *     key=0x33 -> 预分配 NSMutableString（Country Code）
 *     其余键不移交所有权（ref 引用），不能 CFRelease。 */
extern int Apple80211Get(void *ref, uint32_t key, uint32_t flags, void *out, uint32_t outSize) __attribute__((weak_import));
extern int Apple80211CopyValue(void *ref, uint32_t key, uint32_t flags, void *out) __attribute__((weak_import));

/* 文件操作拦截：屏蔽 MDM 配置目录的读写，让进程以为没有 MDM 配置。
 * open / stat / lstat / access 如果访问的是 ConfigurationProfiles 的
 * 数据库路径，返回 ENOENT（文件不存在）或拒绝访问。
 * fopen 内部走 open$NOCANCEL 而不是 open，因此一并拦截。 */
extern int open(const char *path, int flags, ...);
extern int stat(const char *path, spoof_stat_t *buf);
extern int lstat(const char *path, spoof_stat_t *buf);
extern int access(const char *path, int mode);
extern int faccessat(int dirfd, const char *path, int mode, int flags);
extern int fstatat(int dirfd, const char *path, spoof_stat_t *buf, int flags);
extern int openat(int dirfd, const char *path, int flags, ...);
extern int open_nocancel(const char *path, int flags, ...) __asm("_open$NOCANCEL");
extern int openat_nocancel(int dirfd, const char *path, int flags, ...) __asm("_openat$NOCANCEL");
extern FILE *fopen_legacy(const char *path, const char *mode) __asm("_fopen");
extern char *realpath(const char *path, char *resolved) __asm("_realpath$DARWIN_EXTSN");
extern char *realpath_legacy(const char *path, char *resolved) __asm("_realpath");

/* dyld 会把 __DATA,__interpose 段里的每一对 (替换实现, 被替换符号)
 * 用于重绑定所有其它 image 对该符号的引用。
 * 注意：interposing 只影响"其它" image，所以本文件里直接调用原函数
 * 拿到的是真正的实现，不需要 dlsym。 */
#define DYLD_INTERPOSE(_replacement, _replacee)                                \
    __attribute__((used)) static struct {                                      \
        const void *replacement;                                               \
        const void *replacee;                                                  \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)&_replacement, (const void *)&_replacee                  \
    };

/* ------------------------------------------------------- 调用日志
 * 只记录实际发生的设备指纹改写及其返回值，不记录改写前的真实值。GUI、
 * 终端与 Frida 共用此出口；JSONL 按本地日期静默追加，控制台调试默认关闭。 */
static char *call_log_json_string(const char *value)
{
    if (!value) value = "";
    size_t length = strlen(value);
    char *escaped = malloc(length * 6 + 1);
    if (!escaped) return NULL;
    char *out = escaped;
    for (size_t i = 0; i < length; ++i) {
        unsigned char c = (unsigned char)value[i];
        switch (c) {
        case '"': *out++ = '\\'; *out++ = '"'; break;
        case '\\': *out++ = '\\'; *out++ = '\\'; break;
        case '\b': *out++ = '\\'; *out++ = 'b'; break;
        case '\f': *out++ = '\\'; *out++ = 'f'; break;
        case '\n': *out++ = '\\'; *out++ = 'n'; break;
        case '\r': *out++ = '\\'; *out++ = 'r'; break;
        case '\t': *out++ = '\\'; *out++ = 't'; break;
        default:
            if (c < 0x20) {
                snprintf(out, 7, "\\u%04x", c);
                out += 6;
            } else *out++ = (char)c;
        }
    }
    *out = '\0';
    return escaped;
}

/* Shells and Apple system utilities are usually children of the CLI that
 * requested the work. If another launcher injected us without SPOOF_CALLER,
 * walk their parents to the nearest real command instead of reporting bash. */
static int call_caller_is_forwarder(const char *path)
{
    if (!path || !*path) return 0;
    const char *name = strrchr(path, '/');
    name = name ? name + 1 : path;
    static const char *shells[] = { "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish" };
    for (size_t i = 0; i < sizeof shells / sizeof shells[0]; ++i)
        if (strcmp(name, shells[i]) == 0) return 1;
    return strncmp(path, "/bin/", 5) == 0 || strncmp(path, "/sbin/", 6) == 0 ||
           strncmp(path, "/usr/bin/", 9) == 0 || strncmp(path, "/usr/sbin/", 10) == 0;
}

static const char *call_caller_path(char *path, size_t capacity)
{
    pid_t current = getpid();
    if (proc_pidpath(current, path, (uint32_t)capacity) <= 0) {
        const char *fallback = getprogname();
        return fallback && *fallback ? fallback : "unknown";
    }
    if (!call_caller_is_forwarder(path)) return path;
    pid_t parent = getppid();
    for (int depth = 0; depth < 32 && parent > 1; ++depth) {
        struct proc_bsdshortinfo info;
        if (proc_pidinfo(parent, PROC_PIDT_SHORTBSDINFO, 0, &info,
                         (int)sizeof info) != (int)sizeof info) break;
        char candidate[PROC_PIDPATHINFO_MAXSIZE];
        if (proc_pidpath(parent, candidate, sizeof candidate) > 0 &&
            !call_caller_is_forwarder(candidate)) {
            snprintf(path, capacity, "%s", candidate);
            return path;
        }
        pid_t next = (pid_t)info.pbsi_ppid;
        if (next == parent) break;
        parent = next;
    }
    return path;
}

static char g_call_caller[PROC_PIDPATHINFO_MAXSIZE];
static pthread_once_t g_call_caller_once = PTHREAD_ONCE_INIT;
static void cache_call_caller(void)
{
    const char *resolved = call_caller_path(g_call_caller, sizeof g_call_caller);
    if (resolved != g_call_caller) snprintf(g_call_caller, sizeof g_call_caller, "%s", resolved);
}

/* system_profiler forks a same-named worker and the intermediate parent may
 * exit before the worker's first hooked API. Capture ancestry before main(). */
__attribute__((constructor)) static void prime_call_caller(void)
{
    const char *directory = getenv("SPOOF_CALL_LOG_DIR");
    if (directory && *directory) pthread_once(&g_call_caller_once, cache_call_caller);
}

static void record_call(const char *method, const char *fingerprint, const char *value)
{
    const char *directory = getenv("SPOOF_CALL_LOG_DIR");
    if (!directory || !*directory) return;
    struct timespec now;
    if (clock_gettime(CLOCK_REALTIME, &now) != 0) return;
    time_t seconds = now.tv_sec;
    struct tm local;
    if (!localtime_r(&seconds, &local)) return;
    char day[16], stamp[40], zone[16];
    if (!strftime(day, sizeof day, "%Y-%m-%d", &local) ||
        !strftime(stamp, sizeof stamp, "%Y-%m-%dT%H:%M:%S", &local) ||
        !strftime(zone, sizeof zone, "%z", &local)) return;
    const char *process = getprogname();
    if (!process || !*process) process = "unknown";
    const char *caller = getenv("SPOOF_CALLER");
    if (!caller || !*caller) {
        pthread_once(&g_call_caller_once, cache_call_caller);
        caller = g_call_caller;
    }
    if (!value) value = "";
    int pid = (int)getpid();
    const char *console = getenv("SPOOF_CALL_CONSOLE");
    if (console && strcmp(console, "1") == 0)
        fprintf(stderr, "[dolos] %s.%03ld%s process=%s caller=%s pid=%d method=%s fingerprint=%s value=%s\n",
                stamp, now.tv_nsec / 1000000, zone, process, caller, pid, method, fingerprint, value);

    char *escaped_process = call_log_json_string(process);
    char *escaped_caller = call_log_json_string(caller);
    char *escaped_method = call_log_json_string(method);
    char *escaped_fingerprint = call_log_json_string(fingerprint);
    char *escaped_value = call_log_json_string(value);
    char *line = NULL;
    if (escaped_process && escaped_caller && escaped_method && escaped_fingerprint && escaped_value)
        asprintf(&line, "{\"timestamp\":\"%s.%03ld%s\",\"pid\":%d,\"process\":\"%s\",\"caller\":\"%s\",\"method\":\"%s\",\"fingerprint\":\"%s\",\"value\":\"%s\"}\n",
                 stamp, now.tv_nsec / 1000000, zone, pid, escaped_process, escaped_caller,
                 escaped_method, escaped_fingerprint, escaped_value);
    free(escaped_process);
    free(escaped_caller);
    free(escaped_method);
    free(escaped_fingerprint);
    free(escaped_value);
    if (!line) return;

    size_t path_length = strlen(directory) + sizeof day + 9;
    char *path = malloc(path_length);
    if (path) {
        snprintf(path, path_length, "%s/%s.jsonl", directory, day);
        mkdir(directory, 0700); /* The configuration directory already exists. */
        int fd = open(path, O_APPEND | O_CREAT | O_WRONLY | O_CLOEXEC, 0600);
        if (fd >= 0) {
            (void)write(fd, line, strlen(line)); /* One append per event, shared by processes. */
            close(fd);
        }
        free(path);
    }
    free(line);
}

static void record_mac_call(const char *method, const char *fingerprint, const unsigned char mac[6])
{
    char value[18];
    snprintf(value, sizeof value, "%02X:%02X:%02X:%02X:%02X:%02X",
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
    record_call(method, fingerprint, value);
}

/* ------------------------------------------------------------------ 配置 */

static struct {
    char uuid[64];
    char serial[64];
    char mlb[64];
    char model[64];
    char hostname[256];
    char disk_uuid[64];
    unsigned char mac[6];
    /* 新增：ECID、Wi-Fi出厂MAC、蓝牙MAC、部件序列号 */
    char ecid_hex[32];             /* ECID 的 16 位十六进制字符串（不含 0x） */
    unsigned char ecid_bin[8];     /* ECID 的 8 字节小端二进制 */
    unsigned char wifi_mac[6];     /* Wi-Fi 出厂 MAC（显式覆盖） */
    unsigned char bt_mac[6];       /* 蓝牙控制器公共 MAC */
    char ssd_serial[64];
    char battery_serial[64];
    char coverglass_serial[64];
    char panel_serial[256];
    char als_serial[64];
    char kbd_serial[64];
    char touchid_serial[64];
    unsigned char touchid_bin[32];  /* 解析后的二进制 Touch ID（最多 32 字节） */
    int touchid_bin_len;            /* 实际二进制长度 */
    /* 区域相关标识 */
    char region_info[64];           /* 如 CH/A、LL/A */
    char country_of_origin[64];     /* 如 CHN、USA */
    char model_number[64];          /* 如 MRW13 */
    char regulatory_model[64];      /* 如 A2991 */
    char product_description[256];  /* 如 MacBook Pro (16-inch, Nov 2023) */
    char timezone[128];             /* 进程级 IANA 时区，如 America/New_York */
    /* Wi-Fi 无线监管与信道 */
    char wifi_country_code[16];      /* IO80211CountryCode，如 CN */
    char wifi_locale[32];            /* IO80211Locale，如 Unknown */
    char wifi_phymodes[64];          /* SupportedPHYModes，如 a/b/g/n/ac/ax/be */
    unsigned char wifi_channels[64]; /* 拼接后的信道列表字节（49,1,2... 见下文） */
    int wifi_channels_len;
    /* 安全与管理 */
    char sip_status[16];             /* SIP 期望状态（仅 "Enabled" / "Disabled"） */
    int has_uuid;
    int has_serial;
    int has_mlb;
    int has_model;
    int has_hostname;
    int has_disk_uuid;
    int has_mac;
    int has_ecid;
    int has_wifi_mac;
    int has_bt_mac;
    int has_ssd_serial;
    int has_battery_serial;
    int has_coverglass_serial;
    int has_panel_serial;
    int has_als_serial;
    int has_kbd_serial;
    int has_touchid_serial;
    /* 区域 */
    int has_region_info;
    int has_country_of_origin;
    int has_model_number;
    int has_regulatory_model;
    int has_product_description;
    int has_timezone;
    /* Wi-Fi 无线监管 */
    int has_wifi_country_code;
    int has_wifi_locale;
    int has_wifi_phymodes;
    int has_six_ghz;          /* 是否在支持信道中注入 6GHz */
    int has_5ghz_ext;         /* 是否注入 5GHz 100–144 信道 */
    /* 安全与管理 */
    int spoof_sip;            /* 0=不改，1=Enabled，2=Disabled */
    int spoof_mdm_empty;      /* 是否把 MDM 相关返回置空 */
    int mac_prefix_length;
    int ifconfig_mac;
    int verbose;
} g_cfg;

static pthread_once_t g_once = PTHREAD_ONCE_INIT;

static CFArrayRef languages_array(const char *languages)
{
    if (!languages || !*languages) return NULL;
    CFStringRef text = CFStringCreateWithCString(kCFAllocatorDefault, languages, kCFStringEncodingUTF8);
    if (!text) return NULL;
    CFArrayRef items = CFStringCreateArrayBySeparatingStrings(kCFAllocatorDefault, text, CFSTR(","));
    CFRelease(text);
    return items;
}

static CFTypeRef locale_string(const char *locale)
{
    if (!locale || !*locale) return NULL;
    return CFStringCreateWithCString(kCFAllocatorDefault, locale, kCFStringEncodingUTF8);
}

static int parse_mac(const char *s, unsigned char out[6])
{
    unsigned int b[6];
    int n = 0;

    /* 支持 aa:bb:cc:dd:ee:ff / aa-bb-... / aabbccddeeff */
    if (s && strlen(s) == 12 && strchr(s, ':') == NULL && strchr(s, '-') == NULL) {
        for (int i = 0; i < 6; i++) {
            if (sscanf(s + i * 2, "%2x", &b[i]) != 1) return 0;
        }
        n = 6;
    } else if (s) {
        n = sscanf(s, "%2x:%2x:%2x:%2x:%2x:%2x",
                   &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]);
        if (n != 6) {
            n = sscanf(s, "%2x-%2x-%2x-%2x-%2x-%2x",
                       &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]);
        }
    }
    if (n != 6) return 0;
    for (int i = 0; i < 6; i++) {
        if (b[i] > 0xff) return 0;
        out[i] = (unsigned char)b[i];
    }
    return 1;
}

/* 解析 16 位十六进制 ECID 字符串为 8 字节小端二进制 */
static int parse_ecid(const char *s, unsigned char out[8])
{
    if (!s || strlen(s) != 16) return 0;
    unsigned long long v = 0;
    for (int i = 0; i < 16; i++) {
        char c = s[i];
        v <<= 4;
        if (c >= '0' && c <= '9')      v |= (unsigned long long)(c - '0');
        else if (c >= 'a' && c <= 'f') v |= (unsigned long long)(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') v |= (unsigned long long)(c - 'A' + 10);
        else return 0;
    }
    /* 小端存储，与设备树 unique-chip-id 一致 */
    for (int i = 0; i < 8; i++)
        out[i] = (unsigned char)((v >> (i * 8)) & 0xff);
    return 1;
}

/* 将十六进制字符串解析为字节数组，返回字节数，失败返回 0 */
static int parse_hex_bytes(const char *s, unsigned char *out, int maxout)
{
    if (!s) return 0;
    size_t slen = strlen(s);
    if (slen % 2 != 0 || slen == 0) return 0;
    size_t nbytes = slen / 2;
    if ((int)nbytes > maxout) return 0;
    for (size_t i = 0; i < nbytes; i++) {
        unsigned int b;
        if (sscanf(s + i * 2, "%2x", &b) != 1) return 0;
        out[i] = (unsigned char)b;
    }
    return (int)nbytes;
}

static void load_cfg(void)
{
    const char *v;

    if ((v = getenv("SPOOF_UUID")) && *v) {
        snprintf(g_cfg.uuid, sizeof g_cfg.uuid, "%s", v);
        g_cfg.has_uuid = 1;
    }
    if ((v = getenv("SPOOF_SERIAL")) && *v) {
        snprintf(g_cfg.serial, sizeof g_cfg.serial, "%s", v);
        g_cfg.has_serial = 1;
    }
    if ((v = getenv("SPOOF_MLB")) && *v) {
        snprintf(g_cfg.mlb, sizeof g_cfg.mlb, "%s", v);
        g_cfg.has_mlb = 1;
    }
    if ((v = getenv("SPOOF_MODEL")) && *v) {
        snprintf(g_cfg.model, sizeof g_cfg.model, "%s", v);
        g_cfg.has_model = 1;
    }
    if ((v = getenv("SPOOF_HOSTNAME")) && *v) {
        snprintf(g_cfg.hostname, sizeof g_cfg.hostname, "%s", v);
        g_cfg.has_hostname = 1;
    }
    if ((v = getenv("SPOOF_DISK_UUID")) && *v) {
        snprintf(g_cfg.disk_uuid, sizeof g_cfg.disk_uuid, "%s", v);
        g_cfg.has_disk_uuid = 1;
    }
    if ((v = getenv("SPOOF_MAC")) && *v) {
        g_cfg.has_mac = parse_mac(v, g_cfg.mac);
        if (!g_cfg.has_mac)
            fprintf(stderr, "[spoof] 忽略无法解析的 SPOOF_MAC=%s\n", v);
    }
    g_cfg.mac_prefix_length = 1;
    if ((v = getenv("SPOOF_MAC_PREFIX_LENGTH")) && v[0] >= '1' && v[0] <= '5' && v[1] == '\0')
        g_cfg.mac_prefix_length = v[0] - '0';
    g_cfg.ifconfig_mac = (v = getenv("SPOOF_IFCONFIG_MAC")) && strcmp(v, "1") == 0;

    /* 新增：ECID */
    if ((v = getenv("SPOOF_ECID")) && *v) {
        g_cfg.has_ecid = parse_ecid(v, g_cfg.ecid_bin);
        if (g_cfg.has_ecid)
            snprintf(g_cfg.ecid_hex, sizeof g_cfg.ecid_hex, "%s", v);
        else
            fprintf(stderr, "[spoof] 忽略无法解析的 SPOOF_ECID=%s（需要 16 位十六进制）\n", v);
    }
    /* 新增：Wi-Fi 出厂 MAC（显式覆盖） */
    if ((v = getenv("SPOOF_WIFI_MAC")) && *v) {
        g_cfg.has_wifi_mac = parse_mac(v, g_cfg.wifi_mac);
        if (!g_cfg.has_wifi_mac)
            fprintf(stderr, "[spoof] 忽略无法解析的 SPOOF_WIFI_MAC=%s\n", v);
    }
    /* 新增：蓝牙控制器公共 MAC */
    if ((v = getenv("SPOOF_BT_MAC")) && *v) {
        g_cfg.has_bt_mac = parse_mac(v, g_cfg.bt_mac);
        if (!g_cfg.has_bt_mac)
            fprintf(stderr, "[spoof] 忽略无法解析的 SPOOF_BT_MAC=%s\n", v);
    }
    /* 新增：部件序列号 */
    if ((v = getenv("SPOOF_SSD_SERIAL")) && *v) {
        snprintf(g_cfg.ssd_serial, sizeof g_cfg.ssd_serial, "%s", v);
        g_cfg.has_ssd_serial = 1;
    }
    if ((v = getenv("SPOOF_BATTERY_SERIAL")) && *v) {
        snprintf(g_cfg.battery_serial, sizeof g_cfg.battery_serial, "%s", v);
        g_cfg.has_battery_serial = 1;
    }
    if ((v = getenv("SPOOF_COVERGLASS_SERIAL")) && *v) {
        snprintf(g_cfg.coverglass_serial, sizeof g_cfg.coverglass_serial, "%s", v);
        g_cfg.has_coverglass_serial = 1;
    }
    if ((v = getenv("SPOOF_PANEL_SERIAL")) && *v) {
        snprintf(g_cfg.panel_serial, sizeof g_cfg.panel_serial, "%s", v);
        g_cfg.has_panel_serial = 1;
    }
    if ((v = getenv("SPOOF_ALS_SERIAL")) && *v) {
        snprintf(g_cfg.als_serial, sizeof g_cfg.als_serial, "%s", v);
        g_cfg.has_als_serial = 1;
    }
    if ((v = getenv("SPOOF_KBD_SERIAL")) && *v) {
        snprintf(g_cfg.kbd_serial, sizeof g_cfg.kbd_serial, "%s", v);
        g_cfg.has_kbd_serial = 1;
    }
    if ((v = getenv("SPOOF_TOUCHID_SERIAL")) && *v) {
        snprintf(g_cfg.touchid_serial, sizeof g_cfg.touchid_serial, "%s", v);
        g_cfg.touchid_bin_len = parse_hex_bytes(v, g_cfg.touchid_bin, (int)sizeof(g_cfg.touchid_bin));
        if (g_cfg.touchid_bin_len > 0) {
            g_cfg.has_touchid_serial = 1;
        } else {
            /* 非十六进制字符串，按 ASCII 文本处理 */
            g_cfg.has_touchid_serial = 1;
        }
    }
    /* 区域相关标识 */
    if ((v = getenv("SPOOF_REGION_INFO")) && *v) {
        snprintf(g_cfg.region_info, sizeof g_cfg.region_info, "%s", v);
        g_cfg.has_region_info = 1;
    }
    if ((v = getenv("SPOOF_COUNTRY_OF_ORIGIN")) && *v) {
        snprintf(g_cfg.country_of_origin, sizeof g_cfg.country_of_origin, "%s", v);
        g_cfg.has_country_of_origin = 1;
    }
    if ((v = getenv("SPOOF_MODEL_NUMBER")) && *v) {
        snprintf(g_cfg.model_number, sizeof g_cfg.model_number, "%s", v);
        g_cfg.has_model_number = 1;
    }
    if ((v = getenv("SPOOF_REGULATORY_MODEL")) && *v) {
        snprintf(g_cfg.regulatory_model, sizeof g_cfg.regulatory_model, "%s", v);
        g_cfg.has_regulatory_model = 1;
    }
    if ((v = getenv("SPOOF_PRODUCT_DESCRIPTION")) && *v) {
        snprintf(g_cfg.product_description, sizeof g_cfg.product_description, "%s", v);
        g_cfg.has_product_description = 1;
    }
    if ((v = getenv("SPOOF_TIMEZONE")) && *v) {
        snprintf(g_cfg.timezone, sizeof g_cfg.timezone, "%s", v);
        g_cfg.has_timezone = 1;
        /* 在 libSystem 首次读取 TZ 之前设置；后续 date/localtime 会沿用该进程值。 */
        setenv("TZ", v, 1);
    }
    /* Wi-Fi 无线监管与信道 */
    if ((v = getenv("SPOOF_WIFI_COUNTRY_CODE")) && *v) {
        snprintf(g_cfg.wifi_country_code, sizeof g_cfg.wifi_country_code, "%s", v);
        g_cfg.has_wifi_country_code = 1;
    }
    if ((v = getenv("SPOOF_WIFI_LOCALE")) && *v) {
        snprintf(g_cfg.wifi_locale, sizeof g_cfg.wifi_locale, "%s", v);
        g_cfg.has_wifi_locale = 1;
    }
    if ((v = getenv("SPOOF_WIFI_PHYMODES")) && *v) {
        snprintf(g_cfg.wifi_phymodes, sizeof g_cfg.wifi_phymodes, "%s", v);
        g_cfg.has_wifi_phymodes = 1;
    }
    g_cfg.has_six_ghz = (v = getenv("SPOOF_WIFI_6GHZ")) && strcmp(v, "0") != 0;
    g_cfg.has_5ghz_ext = (v = getenv("SPOOF_WIFI_5GHZ_EXT")) && strcmp(v, "0") != 0;
    /* 安全与管理 */
    if ((v = getenv("SPOOF_SIP")) && *v) {
        if (strcasecmp(v, "Enabled") == 0) g_cfg.spoof_sip = 1;
        else if (strcasecmp(v, "Disabled") == 0) g_cfg.spoof_sip = 2;
    }
    g_cfg.spoof_mdm_empty = (v = getenv("SPOOF_MDM_EMPTY")) && strcmp(v, "0") != 0;

    if ((v = getenv("SPOOF_VERBOSE")) && *v && strcmp(v, "0") != 0)
        g_cfg.verbose = 1;

    if (g_cfg.verbose) {
        fprintf(stderr, "[spoof] 已注入 libspoof"
                " uuid=%s serial=%s mlb=%s model=%s hostname=%s disk_uuid=%s"
                " mac=%s ecid=%s wifi_mac=%s bt_mac=%s"
                " ssd=%s battery=%s coverglass=%s panel=%s als=%s kbd=%s touchid=%s"
                " region=%s country=%s modelnum=%s regulatory=%s product=%s\n",
                g_cfg.has_uuid            ? g_cfg.uuid             : "-",
                g_cfg.has_serial          ? g_cfg.serial           : "-",
                g_cfg.has_mlb             ? g_cfg.mlb              : "-",
                g_cfg.has_model           ? g_cfg.model            : "-",
                g_cfg.has_hostname        ? g_cfg.hostname         : "-",
                g_cfg.has_disk_uuid       ? g_cfg.disk_uuid        : "-",
                g_cfg.has_mac             ? "set"                  : "-",
                g_cfg.has_ecid            ? g_cfg.ecid_hex         : "-",
                g_cfg.has_wifi_mac        ? "set"                  : "-",
                g_cfg.has_bt_mac          ? "set"                  : "-",
                g_cfg.has_ssd_serial      ? g_cfg.ssd_serial       : "-",
                g_cfg.has_battery_serial  ? g_cfg.battery_serial   : "-",
                g_cfg.has_coverglass_serial? g_cfg.coverglass_serial : "-",
                g_cfg.has_panel_serial    ? g_cfg.panel_serial     : "-",
                g_cfg.has_als_serial      ? g_cfg.als_serial       : "-",
                g_cfg.has_kbd_serial      ? g_cfg.kbd_serial       : "-",
                g_cfg.has_touchid_serial  ? g_cfg.touchid_serial   : "-",
                g_cfg.has_region_info     ? g_cfg.region_info      : "-",
                g_cfg.has_country_of_origin? g_cfg.country_of_origin : "-",
                g_cfg.has_model_number    ? g_cfg.model_number     : "-",
                g_cfg.has_regulatory_model? g_cfg.regulatory_model : "-",
                g_cfg.has_product_description? g_cfg.product_description : "-");
    }
}

static void spoof_init(void)
{
    pthread_once(&g_once, load_cfg);
}

/* ---- 进程级语言、地区和时区 ----
 * 仅覆盖当前进程看到的偏好与 CFTimeZone；不写用户 defaults，不改 /etc/localtime。
 * LANG/LC_ALL/TZ 由 GUI 在启动时传入，供 date、locale、Python、Node 使用。 */
static CFPropertyListRef localized_preference(CFStringRef key, CFStringRef app,
                                               CFStringRef user, CFStringRef host)
{
    char name[64];
    /* CopyAppValue 允许空参数；保留公共常量，避免 CFPreferences 崩溃。 */
    if (!app) app = kCFPreferencesCurrentApplication;
    if (!user) user = kCFPreferencesCurrentUser;
    if (!host) host = kCFPreferencesAnyHost;
    if (!key || !CFStringGetCString(key, name, sizeof name, kCFStringEncodingUTF8))
        return CFPreferencesCopyValue(key, app, user, host);
    const char *locale = getenv("SPOOF_LOCALE");
    const char *languages = getenv("SPOOF_LANGUAGES");
    if (locale && *locale && strcmp(name, "AppleLocale") == 0)
        return locale_string(locale);
    if (languages && *languages && strcmp(name, "AppleLanguages") == 0) {
        return languages_array(languages);
    }
    return CFPreferencesCopyValue(key, app, user, host);
}

static void my_CFPreferencesSetAppValue(CFStringRef key, CFPropertyListRef value, CFStringRef app)
{
    spoof_init();
    char name[64];
    if (key && CFStringGetCString(key, name, sizeof name, kCFStringEncodingUTF8)) {
        const char *locale = getenv("SPOOF_LOCALE");
        const char *languages = getenv("SPOOF_LANGUAGES");
        if ((locale && *locale && strcmp(name, "AppleLocale") == 0) ||
            (languages && *languages && strcmp(name, "AppleLanguages") == 0)) {
            /* Localization is read-side only. Never persist the configured
             * region into the app's or the user's real preference domain. */
            return;
        }
    }
    CFPreferencesSetAppValue(key, value, app);
}

static CFDictionaryRef localized_preferences_dictionary(CFDictionaryRef original)
{
    if (!original) return NULL;
    const char *locale = getenv("SPOOF_LOCALE");
    const char *languages = getenv("SPOOF_LANGUAGES");
    if ((!locale || !*locale) && (!languages || !*languages)) return original;
    CFMutableDictionaryRef result = original ? CFDictionaryCreateMutableCopy(NULL, 0, original) :
        CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (original) CFRelease(original);
    if (!result) return NULL;
    /* `defaults read -g` 和 Foundation 的批量偏好读取不会经过 CopyValue。 */
    if (locale && *locale) {
        CFTypeRef value = locale_string(locale);
        if (value) { CFDictionarySetValue(result, CFSTR("AppleLocale"), value); CFRelease(value); }
    }
    if (languages && *languages) {
        CFArrayRef value = languages_array(languages);
        if (value) { CFDictionarySetValue(result, CFSTR("AppleLanguages"), value); CFRelease(value); }
    }
    return result;
}

static CFDictionaryRef my_CFPreferencesCopyMultiple(CFArrayRef keys, CFStringRef app,
    CFStringRef user, CFStringRef host)
{
    spoof_init();
    return localized_preferences_dictionary(CFPreferencesCopyMultiple(keys, app, user, host));
}

static CFDictionaryRef my__CFPreferencesCopyMultipleWithContainer(CFArrayRef keys,
    CFStringRef app, CFStringRef user, CFStringRef host, CFStringRef container)
{
    spoof_init();
    /* macOS 的 defaults 命令使用这个容器变体，不调用公开 CopyMultiple。 */
    return localized_preferences_dictionary(
        _CFPreferencesCopyMultipleWithContainer(keys, app, user, host, container));
}

static CFPropertyListRef my_CFPreferencesCopyAppValue(CFStringRef key, CFStringRef app)
{
    spoof_init();
    return localized_preference(key, app, NULL, NULL);
}

static CFPropertyListRef my_CFPreferencesCopyValue(CFStringRef key, CFStringRef app,
    CFStringRef user, CFStringRef host)
{
    spoof_init();
    return localized_preference(key, app, user, host);
}

static CFPropertyListRef my__CFPreferencesCopyValueWithContainer(CFStringRef key,
    CFStringRef app, CFStringRef user, CFStringRef host, CFStringRef container)
{
    spoof_init();
    char name[64];
    const char *locale = getenv("SPOOF_LOCALE");
    const char *languages = getenv("SPOOF_LANGUAGES");
    if (key && CFStringGetCString(key, name, sizeof name, kCFStringEncodingUTF8)) {
        if (locale && *locale && strcmp(name, "AppleLocale") == 0) return locale_string(locale);
        if (languages && *languages && strcmp(name, "AppleLanguages") == 0) return languages_array(languages);
    }
    return _CFPreferencesCopyValueWithContainer(key, app, user, host, container);
}

static CFArrayRef my_CFPreferencesCopyKeyList(CFStringRef app, CFStringRef user, CFStringRef host)
{
    spoof_init();
    CFArrayRef original = CFPreferencesCopyKeyList(app, user, host);
    CFMutableArrayRef result = original ? CFArrayCreateMutableCopy(NULL, 0, original) :
        CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    if (original) CFRelease(original);
    if (!result) return NULL;
    const char *locale = getenv("SPOOF_LOCALE");
    const char *languages = getenv("SPOOF_LANGUAGES");
    if (locale && *locale && !CFArrayContainsValue(result, CFRangeMake(0, CFArrayGetCount(result)), CFSTR("AppleLocale")))
        CFArrayAppendValue(result, CFSTR("AppleLocale"));
    if (languages && *languages && !CFArrayContainsValue(result, CFRangeMake(0, CFArrayGetCount(result)), CFSTR("AppleLanguages")))
        CFArrayAppendValue(result, CFSTR("AppleLanguages"));
    return result;
}

static CFTimeZoneRef spoof_timezone(void)
{
    CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, g_cfg.timezone, kCFStringEncodingUTF8);
    if (!name) return NULL;
    CFTimeZoneRef zone = CFTimeZoneCreateWithName(kCFAllocatorDefault, name, true);
    CFRelease(name);
    return zone;
}

static CFTimeZoneRef my_CFTimeZoneCopySystem(void)
{
    spoof_init();
    if (g_cfg.has_timezone) return spoof_timezone();
    return CFTimeZoneCopySystem();
}

static CFTimeZoneRef my_CFTimeZoneCopyDefault(void)
{
    spoof_init();
    if (g_cfg.has_timezone) return spoof_timezone();
    return CFTimeZoneCopyDefault();
}

static CFArrayRef my_CFBundleCopyLocalizationsForPreferences(CFArrayRef localizations, CFArrayRef preferences)
{
    const char *languages = getenv("SPOOF_LANGUAGES");
    if (languages && *languages) {
        CFArrayRef replacement = languages_array(languages);
        if (replacement) return replacement;
    }
    return CFBundleCopyLocalizationsForPreferences(localizations, preferences);
}

static CFArrayRef my_CFLocaleCopyPreferredLanguages(void)
{
    spoof_init();
    const char *languages = getenv("SPOOF_LANGUAGES");
    if (languages && *languages) {
        CFArrayRef result = languages_array(languages);
        if (result) return result;
    }
    return CFLocaleCopyPreferredLanguages();
}

static int mac_for_if(const char *name, unsigned char out[6])
{
    char key[64];
    const char *v;

    if (name && *name) {
        snprintf(key, sizeof key, "SPOOF_MAC_%s", name);
        if ((v = getenv(key)) && *v && parse_mac(v, out)) return 1;
    }
    if (g_cfg.has_mac && name && *name) {
        /* Versioned, cross-process derivation. No new random value on launch.
         * The configured prefix is retained; only the remaining bytes vary. */
        static const char domain[] = "dolos/mac/v1";
        size_t length = strlen(name);
        if (length > IFNAMSIZ) return 0;
        unsigned char input[sizeof domain + 6 + IFNAMSIZ];
        memcpy(input, domain, sizeof domain);
        memcpy(input + sizeof domain, g_cfg.mac, 6);
        memcpy(input + sizeof domain + 6, name, length);
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(input, (CC_LONG)(sizeof domain + 6 + length), digest);
        int prefix = g_cfg.mac_prefix_length >= 1 && g_cfg.mac_prefix_length <= 5 ? g_cfg.mac_prefix_length : 1;
        memcpy(out, g_cfg.mac, (size_t)prefix);
        memcpy(out + prefix, digest + prefix, (size_t)(6 - prefix));
        out[0] = (out[0] | 2) & ~1; /* locally administered unicast */
        return 1;
    }
    return 0;
}


/* Privacy sentinel and invalid/unassigned addresses are not hardware identities. */
static int protected_mac(const unsigned char *bytes)
{
    static const unsigned char masked[6] = {2, 0, 0, 0, 0, 0};
    static const unsigned char zero[6] = {0};
    static const unsigned char broadcast[6] = {255, 255, 255, 255, 255, 255};
    return memcmp(bytes, masked, 6) == 0 || memcmp(bytes, zero, 6) == 0 ||
           memcmp(bytes, broadcast, 6) == 0;
}

static int mac_data_offset(CFTypeRef value)
{
    if (!value || CFGetTypeID(value) != CFDataGetTypeID()) return -1;
    CFIndex len = CFDataGetLength((CFDataRef)value);
    if (len == 6) return 0;
    /* Retain the existing length-prefixed IOMAC encoding, without guessing
     * that arbitrary eight-byte properties (e.g. EUI-64) are Ethernet MACs. */
    const UInt8 *bytes = CFDataGetBytePtr((CFDataRef)value);
    if (len == 8 && bytes[0] == 6 && bytes[7] == 0) return 1;
    return -1;
}

/* 检查 IOKit entry 的类名，用于区分同名字段所属的不同硬件。
 * 例如 "SerialNumber" 可能来自键盘、Touch ID 等多个设备，需要靠类名区分。 */
static int entry_has_class(io_registry_entry_t entry, const char *target)
{
    if (!entry || !target) return 0;
    io_name_t cn;
    if (IOObjectGetClass(entry, cn) != KERN_SUCCESS) return 0;
    size_t tlen = strlen(target);
    size_t clen = strnlen(cn, sizeof(cn));
    /* 支持类名包含匹配：AppleSmartBattery 包含 "Battery" 等 */
    if (tlen <= clen) {
        for (size_t i = 0; i <= clen - tlen; i++) {
            if (strncasecmp(cn + i, target, tlen) == 0) return 1;
        }
    }
    return 0;
}

static int read_bsd_name(io_registry_entry_t entry, char name[IFNAMSIZ + 1])
{
    if (!entry) return 0;
    CFTypeRef value = IORegistryEntryCreateCFProperty(entry, CFSTR("BSD Name"), NULL, 0);
    int found = value && CFGetTypeID(value) == CFStringGetTypeID() &&
        CFStringGetCString((CFStringRef)value, name, IFNAMSIZ + 1, kCFStringEncodingUTF8);
    if (value) CFRelease(value);
    return found && name[0];
}

/* 根据 entry 名称判断是否为 Wi-Fi / 蓝牙设备树节点。
 * wlan 和 bluetooth 节点的类名都是 AppleARMIODevice，靠节点名称区分。 */
static int entry_has_name(io_registry_entry_t entry, const char *target)
{
    if (!entry || !target) return 0;
    io_name_t nm;
    if (IORegistryEntryGetName(entry, nm) != KERN_SUCCESS) return 0;
    return strcasecmp(nm, target) == 0;
}

static int entry_is_bluetooth(io_registry_entry_t entry)
{
    if (!entry) return 0;
    /* 设备树 bluetooth 节点名称为 "bluetooth" */
    if (entry_has_name(entry, "bluetooth")) return 1;
    /* IOService 平面可能通过 provider 链关联蓝牙控制器 */
    io_registry_entry_t parent = IO_OBJECT_NULL;
    if (IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS) {
        if (entry_has_name(parent, "bluetooth")) { IOObjectRelease(parent); return 1; }
        io_registry_entry_t gp = IO_OBJECT_NULL;
        if (IORegistryEntryGetParentEntry(parent, kIOServicePlane, &gp) == KERN_SUCCESS) {
            if (entry_has_name(gp, "bluetooth")) { IOObjectRelease(gp); IOObjectRelease(parent); return 1; }
            IOObjectRelease(gp);
        }
        IOObjectRelease(parent);
    }
    return 0;
}

/* Calls within this image use the original IOKit functions (the attach build
 * routes them through original trampolines). No rewritten value is used to
 * decide which per-interface override applies. */
static int mac_for_entry(io_registry_entry_t entry, CFStringRef key,
                         CFTypeRef original, unsigned char mac[6])
{
    char direct[IFNAMSIZ + 1] = {0};
    if (read_bsd_name(entry, direct)) return mac_for_if(direct, mac);
    io_iterator_t iterator = IO_OBJECT_NULL;
    char match[IFNAMSIZ + 1] = {0};
    int ambiguous = 0;
    if (entry && IOServiceGetMatchingServices(kIOMainPortDefault,
            IOServiceMatching("IONetworkInterface"), &iterator) == KERN_SUCCESS) {
        io_registry_entry_t interface;
        while ((interface = IOIteratorNext(iterator))) {
            char name[IFNAMSIZ + 1] = {0};
            int same = 0;
            if (read_bsd_name(interface, name)) {
                {
                    /* Device-tree and service-plane nodes may expose the same
                     * hardware bytes under different property names. */
                    CFStringRef keys[] = {key, CFSTR("IOMACAddress"), CFSTR("local-mac-address")};
                    int originalOffset = mac_data_offset(original);
                    for (unsigned int i = 0; i < sizeof(keys)/sizeof(keys[0]); ++i) {
                        CFTypeRef value = IORegistryEntrySearchCFProperty(interface, kIOServicePlane,
                            keys[i], NULL, kIORegistryIterateRecursively | kIORegistryIterateParents);
                        int offset = mac_data_offset(value);
                        if (offset >= 0 && originalOffset >= 0 &&
                            memcmp(CFDataGetBytePtr((CFDataRef)value) + offset,
                                   CFDataGetBytePtr((CFDataRef)original) + originalOffset, 6) == 0)
                            same = 1;
                        if (value) CFRelease(value);
                        if (same) break;
                    }
                }
                if (same) {
                    if (match[0] && strcmp(match, name) != 0) ambiguous = 1;
                    else snprintf(match, sizeof match, "%s", name);
                }
            }
            IOObjectRelease(interface);
        }
        IOObjectRelease(iterator);
    }
    /* Unresolved or shared controllers retain their original value: never
     * assign the same default address to unrelated hardware. */
    return mac_for_if(!ambiguous && match[0] ? match : NULL, mac);
}

static const char *spoof_string_for_key(const char *key)
{
    if (g_cfg.has_uuid   && strcmp(key, "IOPlatformUUID") == 0)         return g_cfg.uuid;
    if (g_cfg.has_serial && strcmp(key, "IOPlatformSerialNumber") == 0) return g_cfg.serial;
    if (g_cfg.has_mlb    && strcmp(key, "mlb-serial-number") == 0)      return g_cfg.mlb;
    if (g_cfg.has_model  && strcmp(key, "model") == 0)                  return g_cfg.model;
    if (g_cfg.has_model  && strcmp(key, "model-number") == 0)           return g_cfg.model;
    /* IOMedia 上的磁盘/卷 UUID */
    if (g_cfg.has_disk_uuid && strcmp(key, "UUID") == 0)                return g_cfg.disk_uuid;
    /* Wi-Fi 无线监管（CFString 形态） */
    if (g_cfg.has_wifi_country_code && strcmp(key, "IO80211CountryCode") == 0) return g_cfg.wifi_country_code;
    if (g_cfg.has_wifi_locale       && strcmp(key, "IO80211Locale") == 0)      return g_cfg.wifi_locale;
    return NULL;
}

/* serial-number / mlb-serial-number 在 IOKit 里是 CFData（NUL 结尾的 ASCII），
 * 需要把伪造字符串封成等长的 CFData（不足则 NUL 填充，原样保留长度） */
/* ------------------------------------------------------------- IOKit 改写 */

static CFAllocatorRef alloc_or_default(CFAllocatorRef a)
{
    return a ? a : kCFAllocatorDefault;
}

static CFTypeRef rewrite_data_as_ascii(CFDataRef orig, const char *s, CFAllocatorRef alloc)
{
    size_t slen = strlen(s);
    /* 允许新值比原 CFData 长：用 max(orig_len, slen+1)，保留 NUL 结尾 */
    CFIndex orig_len = CFDataGetLength(orig);
    CFIndex out_len = orig_len > (CFIndex)(slen + 1) ? orig_len : (CFIndex)(slen + 1);
    UInt8 *buf = calloc(1, (size_t)out_len);
    if (!buf) return (CFTypeRef)orig;
    memcpy(buf, s, slen);          /* NUL padding 由 calloc 保证 */
    CFDataRef n = CFDataCreate(alloc_or_default(alloc), buf, out_len);
    free(buf);
    return n ? (CFTypeRef)n : (CFTypeRef)orig;
}

/* 这些键在 IOKit 里不是 CFString 而是 NUL 结尾的 CFData */
static const char *spoof_data_ascii_for_key(const char *key)
{
    if (g_cfg.has_serial && strcmp(key, "serial-number") == 0)     return g_cfg.serial;
    if (g_cfg.has_mlb    && strcmp(key, "mlb-serial-number") == 0) return g_cfg.mlb;
    if (g_cfg.has_model  && strcmp(key, "model") == 0)             return g_cfg.model;
    /* 区域标识（CFData 形态的 ASCII） */
    if (g_cfg.has_region_info      && strcmp(key, "region-info") == 0)      return g_cfg.region_info;
    if (g_cfg.has_country_of_origin && strcmp(key, "country-of-origin") == 0) return g_cfg.country_of_origin;
    if (g_cfg.has_model_number     && strcmp(key, "model-number") == 0)     return g_cfg.model_number;
    if (g_cfg.has_regulatory_model && strcmp(key, "regulatory-model-number") == 0) return g_cfg.regulatory_model;
    if (g_cfg.has_product_description && strcmp(key, "product-description") == 0) return g_cfg.product_description;
    return NULL;
}

/* 根据 key + entry class 返回部件序列号（CFData 形态的 ASCII） */
static const char *spoof_component_data_for(const char *key, io_registry_entry_t entry)
{
    if (!entry) return NULL;
    if (g_cfg.has_coverglass_serial &&
        strcmp(key, "coverglass-serial-number") == 0)
        return g_cfg.coverglass_serial;
    if (g_cfg.has_als_serial &&
        strcmp(key, "ambient-light-sensor-serial-num") == 0)
        return g_cfg.als_serial;
    /* raw-panel-serial-number 是 ASCII 字符串，可能很长 */
    if (g_cfg.has_panel_serial &&
        strcmp(key, "raw-panel-serial-number") == 0)
        return g_cfg.panel_serial;
    return NULL;
}

/* 根据 key + entry class 返回部件序列号（CFString 形态） */
static const char *spoof_component_string_for(const char *key, io_registry_entry_t entry)
{
    if (!entry) return NULL;
    /* SSD: AppleANS3CGv2Controller → "Serial Number" */
    if (g_cfg.has_ssd_serial &&
        strcmp(key, "Serial Number") == 0 &&
        entry_has_class(entry, "AppleANS3CGv2Controller"))
        return g_cfg.ssd_serial;
    /* SSD 也可能以 NVMe 类出现 */
    if (g_cfg.has_ssd_serial &&
        strcmp(key, "Serial Number") == 0 &&
        entry_has_class(entry, "AppleANS"))
        return g_cfg.ssd_serial;
    /* 电池: AppleSmartBattery → "Serial" */
    if (g_cfg.has_battery_serial &&
        strcmp(key, "Serial") == 0 &&
        entry_has_class(entry, "AppleSmartBattery"))
        return g_cfg.battery_serial;
    /* 键盘/触控板: AppleDeviceManagementHIDEventService → "SerialNumber" */
    if (g_cfg.has_kbd_serial &&
        strcmp(key, "SerialNumber") == 0 &&
        entry_has_class(entry, "AppleDeviceManagementHIDEventService"))
        return g_cfg.kbd_serial;
    /* Touch ID: AppleSandDollar → "SerialNumber" */
    if (g_cfg.has_touchid_serial &&
        strcmp(key, "SerialNumber") == 0 &&
        entry_has_class(entry, "AppleSandDollar"))
        return g_cfg.touchid_serial;
    /* 通用：key 为 "SerialNumber" 且类名匹配时使用对应值 */
    if (g_cfg.has_ssd_serial &&
        strcmp(key, "SerialNumber") == 0 &&
        entry_has_class(entry, "AppleANS"))
        return g_cfg.ssd_serial;
    return NULL;
}

/* 需要改写时返回 +1 的新值；无需改写时原样返回 val（不改变引用计数）。
 * 调用方负责在 nv != val 时 release 掉自己持有的旧值。 */
static CFTypeRef rewrite_value(io_registry_entry_t entry, CFStringRef key, CFTypeRef val,
                               CFAllocatorRef alloc, const char *method)
{
    if (!val || !key) return val;

    char kbuf[128] = {0};
    if (!CFStringGetCString(key, kbuf, sizeof kbuf, kCFStringEncodingUTF8))
        return val;

    /* ---- ECID (unique-chip-id) 是 8 字节二进制 CFData ---- */
    if (g_cfg.has_ecid && strcmp(kbuf, "unique-chip-id") == 0 &&
        CFGetTypeID(val) == CFDataGetTypeID() &&
        CFDataGetLength((CFDataRef)val) >= 8) {
        CFIndex len = CFDataGetLength((CFDataRef)val);
        UInt8 *buf = calloc(1, (size_t)len);
        if (!buf) return val;
        const UInt8 *orig = CFDataGetBytePtr((CFDataRef)val);
        memcpy(buf, g_cfg.ecid_bin, 8);
        if (len > 8) memcpy(buf + 8, orig + 8, (size_t)(len - 8));
        CFDataRef n = CFDataCreate(alloc_or_default(alloc), buf, len);
        free(buf);
        if (!n) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] unique-chip-id -> %s\n", g_cfg.ecid_hex);
        record_call(method, kbuf, g_cfg.ecid_hex);
        return n;
    }

    /* ---- unique-device-id（chosen 节点，16 字节：前 8 字节=ECID，后 8 字节=chip-id等） ---- */
    if (g_cfg.has_ecid && strcmp(kbuf, "unique-device-id") == 0 &&
        CFGetTypeID(val) == CFDataGetTypeID() &&
        CFDataGetLength((CFDataRef)val) == 16) {
        UInt8 *buf = calloc(1, 16);
        if (!buf) return val;
        const UInt8 *orig = CFDataGetBytePtr((CFDataRef)val);
        memcpy(buf, orig, 16);
        /* 前 8 字节是 ECID（小端），用伪造值覆盖 */
        memcpy(buf, g_cfg.ecid_bin, 8);
        CFDataRef n = CFDataCreate(alloc_or_default(alloc), buf, 16);
        free(buf);
        if (!n) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] unique-device-id -> ECID %s\n", g_cfg.ecid_hex);
        record_call(method, kbuf, g_cfg.ecid_hex);
        return n;
    }

    /* ---- mac-address-wifi0 (chosen 节点，Wi-Fi 出厂 MAC) ---- */
    if (g_cfg.has_wifi_mac && strcmp(kbuf, "mac-address-wifi0") == 0 &&
        CFGetTypeID(val) == CFDataGetTypeID() &&
        CFDataGetLength((CFDataRef)val) >= 6) {
        CFIndex len = CFDataGetLength((CFDataRef)val);
        UInt8 *buf = calloc(1, (size_t)len);
        if (!buf) return val;
        const UInt8 *orig = CFDataGetBytePtr((CFDataRef)val);
        memcpy(buf, orig, (size_t)len);
        memcpy(buf, g_cfg.wifi_mac, 6);
        CFDataRef n = CFDataCreate(alloc_or_default(alloc), buf, len);
        free(buf);
        if (!n) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] mac-address-wifi0 -> Wi-Fi MAC\n");
        record_mac_call(method, kbuf, g_cfg.wifi_mac);
        return n;
    }

    /* ---- mac-address-bluetooth0 (chosen 节点，蓝牙 MAC) ---- */
    if (g_cfg.has_bt_mac && strcmp(kbuf, "mac-address-bluetooth0") == 0 &&
        CFGetTypeID(val) == CFDataGetTypeID() &&
        CFDataGetLength((CFDataRef)val) >= 6) {
        CFIndex len = CFDataGetLength((CFDataRef)val);
        UInt8 *buf = calloc(1, (size_t)len);
        if (!buf) return val;
        const UInt8 *orig = CFDataGetBytePtr((CFDataRef)val);
        memcpy(buf, orig, (size_t)len);
        memcpy(buf, g_cfg.bt_mac, 6);
        CFDataRef n = CFDataCreate(alloc_or_default(alloc), buf, len);
        free(buf);
        if (!n) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] mac-address-bluetooth0 -> BT MAC\n");
        record_mac_call(method, kbuf, g_cfg.bt_mac);
        return n;
    }

    /* ---- 蓝牙 local-mac-address（蓝牙控制器节点的出厂 MAC）---- */
    if (g_cfg.has_bt_mac && strcmp(kbuf, "local-mac-address") == 0 &&
        entry_is_bluetooth(entry) &&
        CFGetTypeID(val) == CFDataGetTypeID()) {
        int offset = mac_data_offset(val);
        if (offset < 0) return val;
        const UInt8 *bytes = CFDataGetBytePtr((CFDataRef)val);
        if (protected_mac(bytes + offset)) return val;
        CFIndex length = CFDataGetLength((CFDataRef)val);
        UInt8 buffer[8];
        memcpy(buffer, bytes, (size_t)length);
        memcpy(buffer + offset, g_cfg.bt_mac, 6);
        CFDataRef replacement = CFDataCreate(alloc_or_default(alloc), buffer, length);
        if (!replacement) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] bluetooth local-mac-address -> BT MAC\n");
        record_mac_call(method, kbuf, g_cfg.bt_mac);
        return replacement;
    }

    /* ---- bluetoothInternalControllerInfo（chosen 节点，16 字节：MAC 在偏移 8）---- */
    if (g_cfg.has_bt_mac && strcmp(kbuf, "bluetoothInternalControllerInfo") == 0 &&
        CFGetTypeID(val) == CFDataGetTypeID() &&
        CFDataGetLength((CFDataRef)val) >= 14) {
        CFIndex len = CFDataGetLength((CFDataRef)val);
        UInt8 *buf = calloc(1, (size_t)len);
        if (!buf) return val;
        const UInt8 *orig = CFDataGetBytePtr((CFDataRef)val);
        memcpy(buf, orig, (size_t)len);
        /* 本机布局：前 8 字节为 0，第 8–13 字节为蓝牙 MAC，末尾 2 字节为 0 */
        memcpy(buf + 8, g_cfg.bt_mac, 6);
        CFDataRef n = CFDataCreate(alloc_or_default(alloc), buf, len);
        free(buf);
        if (!n) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] bluetoothInternalControllerInfo -> BT MAC\n");
        record_mac_call(method, kbuf, g_cfg.bt_mac);
        return n;
    }

    /* ---- Touch ID (AppleSandDollar → "SerialNumber"，是 16 字节二进制 CFData) ---- */
    if (g_cfg.has_touchid_serial &&
        strcmp(kbuf, "SerialNumber") == 0 &&
        entry_has_class(entry, "AppleSandDollar") &&
        CFGetTypeID(val) == CFDataGetTypeID() &&
        g_cfg.touchid_bin_len > 0) {
        CFIndex len = CFDataGetLength((CFDataRef)val);
        UInt8 *buf = calloc(1, (size_t)len);
        if (!buf) return val;
        const UInt8 *orig = CFDataGetBytePtr((CFDataRef)val);
        memcpy(buf, orig, (size_t)len);
        /* 用解析后的二进制值覆盖（最多写入 min(len, touchid_bin_len) 字节） */
        int copy = (int)len < g_cfg.touchid_bin_len ? (int)len : g_cfg.touchid_bin_len;
        memcpy(buf, g_cfg.touchid_bin, (size_t)copy);
        CFDataRef n = CFDataCreate(alloc_or_default(alloc), buf, len);
        free(buf);
        if (!n) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] AppleSandDollar SerialNumber -> Touch ID (binary)\n");
        record_call(method, kbuf, g_cfg.touchid_serial);
        return n;
    }

    /* CFString 形态的字段（UUID、序列号字符串版、磁盘UUID、部件序列号） */
    const char *s = spoof_string_for_key(kbuf);
    if (!s) s = spoof_component_string_for(kbuf, entry);
    if (s && CFGetTypeID(val) == CFStringGetTypeID()) {
        CFStringRef n = CFStringCreateWithCString(alloc_or_default(alloc), s,
                                                  kCFStringEncodingUTF8);
        if (!n) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] %s -> %s\n", kbuf, s);
        record_call(method, kbuf, s);
        return n;
    }

    /* CFData 形态的 ASCII 字段（serial-number / mlb-serial-number / model / 部件序列号） */
    const char *ds = spoof_data_ascii_for_key(kbuf);
    if (!ds) ds = spoof_component_data_for(kbuf, entry);
    if (ds && CFGetTypeID(val) == CFDataGetTypeID()) {
        CFTypeRef n = rewrite_data_as_ascii((CFDataRef)val, ds, alloc);
        if (n != (CFTypeRef)val) {
            if (g_cfg.verbose) fprintf(stderr, "[spoof] %s(data) -> %s\n", kbuf, ds);
            record_call(method, kbuf, ds);
            return n;
        }
        return val;
    }

    /* Only existing, recognized IOKit MAC properties are rewritten.
     * Bluetooth local-mac-address is handled above; this path is for Wi-Fi and wired. */
    if (strcmp(kbuf, "IOMACAddress") == 0 || strcmp(kbuf, "kIOMACAddress") == 0 ||
        strcmp(kbuf, "local-mac-address") == 0) {
        /* 如果有显式 Wi-Fi MAC 且非蓝牙节点，优先使用 */
        if (g_cfg.has_wifi_mac && strcmp(kbuf, "local-mac-address") == 0 &&
            !entry_is_bluetooth(entry)) {
            int offset = mac_data_offset(val);
            if (offset < 0) return val;
            const UInt8 *bytes = CFDataGetBytePtr((CFDataRef)val);
            if (protected_mac(bytes + offset)) return val;
            CFIndex length = CFDataGetLength((CFDataRef)val);
            UInt8 buffer[8];
            memcpy(buffer, bytes, (size_t)length);
            memcpy(buffer + offset, g_cfg.wifi_mac, 6);
            CFDataRef replacement = CFDataCreate(alloc_or_default(alloc), buffer, length);
            if (!replacement) return val;
            if (g_cfg.verbose) fprintf(stderr, "[spoof] Wi-Fi local-mac-address -> Wi-Fi MAC (explicit)\n");
            record_mac_call(method, kbuf, g_cfg.wifi_mac);
            return replacement;
        }
        int offset = mac_data_offset(val);
        /* local-mac-address may be an eight-byte EUI-64; do not reinterpret it. */
        if (offset < 0 || (strcmp(kbuf, "local-mac-address") == 0 && offset != 0)) return val;
        const UInt8 *bytes = CFDataGetBytePtr((CFDataRef)val);
        if (protected_mac(bytes + offset)) return val;
        unsigned char mac[6];
        if (!mac_for_entry(entry, key, val, mac)) return val;
        CFIndex length = CFDataGetLength((CFDataRef)val);
        UInt8 buffer[8];
        memcpy(buffer, bytes, (size_t)length);
        memcpy(buffer + offset, mac, 6);
        CFDataRef replacement = CFDataCreate(alloc_or_default(alloc), buffer, length);
        if (!replacement) return val;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] %s -> IOKit MAC\n", kbuf);
        record_mac_call(method, kbuf, mac);
        return replacement;
    }

    return val;
}

static void rewrite_dict(io_registry_entry_t entry, CFMutableDictionaryRef dict,
                         CFAllocatorRef alloc, const char *method)
{
    if (!dict) return;

    CFIndex n = CFDictionaryGetCount(dict);
    if (n <= 0) return;

    const void **keys = malloc(sizeof(void *) * (size_t)n);
    const void **vals = malloc(sizeof(void *) * (size_t)n);
    if (!keys || !vals) {
        free(keys);
        free(vals);
        return;
    }

    CFDictionaryGetKeysAndValues(dict, keys, vals);
    for (CFIndex i = 0; i < n; i++) {
        if (CFGetTypeID(keys[i]) != CFStringGetTypeID()) continue;
        CFTypeRef nv = rewrite_value(entry, (CFStringRef)keys[i], (CFTypeRef)vals[i], alloc, method);
        if (nv != vals[i]) {
            CFDictionarySetValue(dict, keys[i], nv);
            CFRelease(nv);
        }
    }

    free(keys);
    free(vals);
}

CFTypeRef my_IORegistryEntryCreateCFProperty(io_registry_entry_t entry,
                                            CFStringRef key,
                                            CFAllocatorRef allocator,
                                            IOOptionBits options)
{
    spoof_init();
    CFTypeRef v = IORegistryEntryCreateCFProperty(entry, key, allocator, options);
    CFTypeRef nv = rewrite_value(entry, key, v, allocator, "IORegistryEntryCreateCFProperty");
    if (nv != v) CFRelease(v);
    return nv;
}

CFTypeRef my_IORegistryEntrySearchCFProperty(io_registry_entry_t entry,
                                             const io_name_t plane,
                                             CFStringRef key,
                                             CFAllocatorRef allocator,
                                             IOOptionBits options)
{
    spoof_init();
    CFTypeRef v = IORegistryEntrySearchCFProperty(entry, plane, key, allocator, options);
    CFTypeRef nv = rewrite_value(entry, key, v, allocator, "IORegistryEntrySearchCFProperty");
    if (nv != v) CFRelease(v);
    return nv;
}

kern_return_t my_IORegistryEntryCreateCFProperties(io_registry_entry_t entry,
                                                   CFMutableDictionaryRef *properties,
                                                   CFAllocatorRef allocator,
                                                   IOOptionBits options)
{
    spoof_init();
    kern_return_t kr = IORegistryEntryCreateCFProperties(entry, properties,
                                                         allocator, options);
    if (kr == KERN_SUCCESS && properties && *properties)
        rewrite_dict(entry, *properties, allocator, "IORegistryEntryCreateCFProperties");
    return kr;
}

/* Optional output view for ifconfig only. This never changes kernel/network
 * configuration, and ordinary processes retain their privacy placeholders. */
static int ifconfig_view_enabled(void)
{
    const char *program = getprogname();
    return g_cfg.ifconfig_mac && program && strcmp(program, "ifconfig") == 0;
}

static void patch_ifconfig_sdl(struct sockaddr_dl *sdl, size_t available)
{
    const size_t header = offsetof(struct sockaddr_dl, sdl_data);
    if (!sdl || available < header || sdl->sdl_len > available ||
        sdl->sdl_family != AF_LINK || sdl->sdl_alen != 6 ||
        !sdl->sdl_nlen || sdl->sdl_nlen > IFNAMSIZ ||
        header + sdl->sdl_nlen + 6 > sdl->sdl_len) return;
    char name[IFNAMSIZ + 1] = {0};
    memcpy(name, sdl->sdl_data, sdl->sdl_nlen);
    unsigned char mac[6];
    if (!mac_for_if(name, mac)) return;
    unsigned char *original = (unsigned char *)LLADDR(sdl);
    static const unsigned char masked[6] = {2,0,0,0,0,0};
    /* This explicit opt-in may replace the privacy sentinel, but not missing
     * or broadcast addresses. Other callers never enter this function. */
    if (protected_mac(original) && memcmp(original, masked, 6) != 0) return;
    memcpy(original, mac, 6);
}

static void patch_ifconfig_iflist(void *buffer, size_t length)
{
    unsigned char *cursor = buffer;
    size_t remaining = length;
    while (remaining >= sizeof(struct if_msghdr)) {
        struct if_msghdr *message = (struct if_msghdr *)cursor;
        size_t size = message->ifm_msglen;
        if (size < sizeof(struct if_msghdr) || size > remaining) break;
        size_t header = message->ifm_type == RTM_IFINFO ? sizeof(struct if_msghdr) :
                        message->ifm_type == RTM_IFINFO2 ? sizeof(struct if_msghdr2) : 0;
        if (header && size >= header && message->ifm_addrs == RTA_IFP)
            patch_ifconfig_sdl((struct sockaddr_dl *)(cursor + header), size - header);
        cursor += size;
        remaining -= size;
    }
}

int my_getifaddrs(struct ifaddrs **addresses)
{
    spoof_init();
    int result = getifaddrs(addresses);
    if (result == 0 && addresses && ifconfig_view_enabled()) {
        for (struct ifaddrs *item = *addresses; item; item = item->ifa_next) {
            if (item->ifa_addr && item->ifa_addr->sa_family == AF_LINK)
                patch_ifconfig_sdl((struct sockaddr_dl *)item->ifa_addr, item->ifa_addr->sa_len);
        }
    }
    return result;
}

int my_gethostuuid(uuid_t id, const struct timespec *wait)
{
    spoof_init();
    int r = gethostuuid(id, wait);
    if (r == 0 && id && g_cfg.has_uuid) {
        uuid_t u;
        if (uuid_parse(g_cfg.uuid, u) == 0) {
            memcpy(id, u, sizeof(uuid_t));
            if (g_cfg.verbose)
                fprintf(stderr, "[spoof] gethostuuid -> %s\n", g_cfg.uuid);
            record_call("gethostuuid", "IOPlatformUUID", g_cfg.uuid);
        }
    }
    return r;
}

/* ------------------------------------------------- hostname 改写 */

int my_gethostname(char *name, int namelen)
{
    spoof_init();
    int r = gethostname(name, namelen);
    if (r == 0 && name && g_cfg.has_hostname) {
        snprintf(name, (size_t)namelen, "%s", g_cfg.hostname);
        if (g_cfg.verbose)
            fprintf(stderr, "[spoof] gethostname -> %s\n", g_cfg.hostname);
        record_call("gethostname", "kern.hostname", g_cfg.hostname);
    }
    return r;
}

/* ----------------------------------------- sysctl 字符串字段改写
 * 覆盖：
 *   CTL_HW / HW_MODEL    -> SPOOF_MODEL
 *   CTL_HW / HW_MACHINE  -> SPOOF_MODEL（同一个模型字符串）
 *   CTL_KERN / KERN_HOSTNAME -> SPOOF_HOSTNAME
 */
static void patch_sysctl_string(int *name, u_int namelen,
                                void *oldp, size_t *oldlenp, size_t bufcap)
{
    if (!oldp || !oldlenp || namelen < 2) return;

    const char *repl = NULL;
    if (name[0] == CTL_HW && (name[1] == HW_MODEL || name[1] == HW_MACHINE) &&
        g_cfg.has_model)
        repl = g_cfg.model;
    else if (name[0] == CTL_KERN && name[1] == KERN_HOSTNAME && g_cfg.has_hostname)
        repl = g_cfg.hostname;

    if (!repl) return;
    /* bufcap 是调用方在调用前放进 *oldlenp 的 buffer 容量 */
    size_t rlen = strlen(repl) + 1;
    size_t copy = rlen < bufcap ? rlen : bufcap;
    memcpy(oldp, repl, copy);
    *oldlenp = copy;
    if (g_cfg.verbose)
        fprintf(stderr, "[spoof] sysctl[%d,%d] -> %s\n", name[0], name[1], repl);
    record_call("sysctl", name[0] == CTL_KERN ? "kern.hostname" :
                (name[1] == HW_MODEL ? "hw.model" : "hw.machine"), repl);
}

int my_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp,
              void *newp, size_t newlen)
{
    spoof_init();
    /* 在调用真实函数前保存 buffer 容量 */
    size_t bufcap = (oldlenp && oldp) ? *oldlenp : 0;
    int r = sysctl(name, namelen, oldp, oldlenp, newp, newlen);
    if (r != 0 || !name) return r;

    if (ifconfig_view_enabled() && oldp && oldlenp && namelen >= 5 &&
        name[0] == CTL_NET && name[1] == PF_ROUTE &&
        (name[4] == NET_RT_IFLIST || name[4] == NET_RT_IFLIST2))
        patch_ifconfig_iflist(oldp, *oldlenp < bufcap ? *oldlenp : bufcap);
    /* 字符串字段（hw.model / kern.hostname） */
    if (oldp && oldlenp)
        patch_sysctl_string(name, namelen, oldp, oldlenp, bufcap);

    return r;
}

/* sysctlbyname 是独立符号，要单独 hook */
int my_sysctlbyname(const char *sname, void *oldp, size_t *oldlenp,
                    void *newp, size_t newlen)
{
    spoof_init();
    size_t bufcap = (oldlenp && oldp) ? *oldlenp : 0;
    int r = sysctlbyname(sname, oldp, oldlenp, newp, newlen);
    if (r != 0 || !sname || !oldp || !oldlenp) return r;

    const char *repl = NULL;
    if (g_cfg.has_model &&
        (strcmp(sname, "hw.model") == 0 || strcmp(sname, "hw.machine") == 0))
        repl = g_cfg.model;
    else if (g_cfg.has_hostname && strcmp(sname, "kern.hostname") == 0)
        repl = g_cfg.hostname;

    if (repl) {
        size_t rlen = strlen(repl) + 1;
        size_t copy = rlen < bufcap ? rlen : bufcap;
        memcpy(oldp, repl, copy);
        *oldlenp = copy;
        if (g_cfg.verbose)
            fprintf(stderr, "[spoof] sysctlbyname(%s) -> %s\n", sname, repl);
        record_call("sysctlbyname", sname, repl);
    }
    return r;
}

/* ----------------------------------------------- getattrlist 改写
 * ATTR_VOL_UUID 返回的结构体：
 *   struct { uint32_t length; uuid_t uuid; }（4 字节对齐）
 * 只在请求了 ATTR_VOL_UUID 且我们有 disk_uuid 时才改写。
 */
int my_getattrlist(const char *path, struct attrlist *attrList,
                   void *attrBuf, size_t attrBufSize, unsigned int options)
{
    spoof_init();
    int r = getattrlist(path, attrList, attrBuf, attrBufSize, options);
    if (r != 0 || !g_cfg.has_disk_uuid) return r;
    if (!attrList || !(attrList->volattr & ATTR_VOL_UUID)) return r;
    if (!attrBuf || attrBufSize < sizeof(uint32_t) + sizeof(uuid_t)) return r;

    uuid_t u;
    if (uuid_parse(g_cfg.disk_uuid, u) != 0) return r;

    /* 结构体布局：4 字节 length，紧跟 uuid_t（16 字节） */
    uint8_t *p = (uint8_t *)attrBuf + sizeof(uint32_t);
    memcpy(p, u, sizeof(uuid_t));
    if (g_cfg.verbose)
        fprintf(stderr, "[spoof] getattrlist(%s) UUID -> %s\n", path, g_cfg.disk_uuid);
    record_call("getattrlist", "ATTR_VOL_UUID", g_cfg.disk_uuid);
    return r;
}

/* ----------------------------------------------- SIP 状态改写
 * csr_get_active_config / csr_check 来自 libsystem_kernel，用户态进程读取
 * SIP 状态时走这两个符号。SPOOF_SIP=Enabled 时上报「已启用」，Disabled
 * 时上报「已禁用」。这只改动被注入进程看到的值，不改变内核真实状态。
 */
int my_csr_get_active_config(uint32_t *config)
{
    spoof_init();
    if (config && g_cfg.spoof_sip == 1) { *config = 0; return 0; }          /* 全部保护生效 */
    if (config && g_cfg.spoof_sip == 2) { *config = 0x6f; return 0; }        /* 常规保护放开 */
    return csr_get_active_config(config);
}

int my_csr_check(uint32_t mask)
{
    spoof_init();
    if (g_cfg.spoof_sip == 1) return EPERM;  /* 报告受保护（SIP 已启用） */
    if (g_cfg.spoof_sip == 2) return 0;      /* 报告已放开（SIP 已禁用） */
    return csr_check(mask);
}

/* ----------------------------------------------- MDM / DEP 状态遮蔽
 * 拦截 ConfigurationProfiles 导出的 C 谓词。SPOOF_MDM_EMPTY=1 时统一
 * 报告「未注册 MDM / 未 DEP / 非监督 / 非管理 / 无 bootstrap token」。
 * 只影响被注入进程读取到的值，不卸载或改动任何真实 MDM 配置。
 * 注意：interpose 只重绑定「其它 image」对这些符号的引用，本文件内的
 * 直接调用拿到的是真实实现，与 csr_get_active_config 同理。
 */
static int my_CP_IsEnrolledWithMDMv1(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_IsEnrolledWithMDMv1 ? CP_IsEnrolledWithMDMv1() : 0); }

static int my_CP_IsEnrolledWithRemoteManagement(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_IsEnrolledWithRemoteManagement ? CP_IsEnrolledWithRemoteManagement() : 0); }

static int my_CP_DeviceIsSupervised(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_DeviceIsSupervised ? CP_DeviceIsSupervised() : 0); }

static int my_CP_DeviceIsEnrolledViaDEP(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_DeviceIsEnrolledViaDEP ? CP_DeviceIsEnrolledViaDEP() : 0); }

static int my_CP_DeviceIsUserEnrolled(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_DeviceIsUserEnrolled ? CP_DeviceIsUserEnrolled() : 0); }

static int my_CP_IsAwaitingConfiguration(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_IsAwaitingConfiguration ? CP_IsAwaitingConfiguration() : 0); }

static int my_CP_IsAccountManaged(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_IsAccountManaged ? CP_IsAccountManaged() : 0); }

static int my_CP_HasBootstrapTokenBeenReceivedByMDM(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_HasBootstrapTokenBeenReceivedByMDM ? CP_HasBootstrapTokenBeenReceivedByMDM() : 0); }

static int my_CP_SupportsBootstrapToken(void)
{ spoof_init(); return g_cfg.spoof_mdm_empty ? 0 : (CP_SupportsBootstrapToken ? CP_SupportsBootstrapToken() : 0); }

static int my_CPHasActivationRecord(int *out)
{
    spoof_init();
    if (out) *out = 0;
    if (g_cfg.spoof_mdm_empty) return 0;
    return CPHasActivationRecord ? CPHasActivationRecord(out) : 0;
}

/* ----------------------------------------------- Apple80211 Country Code
 * system_profiler SPAirPortDataType 的 Country Code 走 Apple80211Get，
 * 而不是 IOKit 的 IO80211CountryCode 属性。反汇编 SPAirPortReporter 确认：
 * key=0x33 返回 Country Code（输出缓冲区是调用方预分配的 NSMutableString）。
 * 这里在真实值写入后，把字符串内容替换成 SPOOF_WIFI_COUNTRY_CODE。
 */
static int my_Apple80211Get(void *ref, uint32_t key, uint32_t flags, void *out, uint32_t outSize)
{
    spoof_init();
    int r = Apple80211Get ? Apple80211Get(ref, key, flags, out, outSize) : -1;

    if (r == 0 && key == 0x33 && g_cfg.has_wifi_country_code && out) {
        CFTypeRef s = (CFTypeRef)out;
        if (CFGetTypeID(s) == CFStringGetTypeID()) {
            CFStringRef nv = CFStringCreateWithCString(NULL, g_cfg.wifi_country_code, kCFStringEncodingUTF8);
            if (nv) {
                CFRange range = CFRangeMake(0, CFStringGetLength(s));
                /* s 是可变字符串时原地替换；不可变时 CFStringReplace 会失败，忽略即可 */
                CFStringReplace((CFMutableStringRef)s, range, nv);
                CFRelease(nv);
                if (g_cfg.verbose)
                    fprintf(stderr, "[spoof] Apple80211Get(0x33) CountryCode -> %s\n", g_cfg.wifi_country_code);
            }
        }
    }
    return r;
}

/* ------------------------------------------------- Apple80211 支持信道注入
 * system_profiler SPAirPortDataType 的 "Supported Channels" 不是走 CoreWLAN
 * (CWInterface) 而是直接调 Apple80211CopyValue(key=0x1b)。该调用返回一个
 * NSMutableArray（与 CFMutableArray 桥接），每个元素是字典：
 *     { "SUP_CHANNEL" = <int>; "SUP_CHANNEL_FLAGS" = <int>; }
 * 波段判定位：0x10=5GHz、0x2000=6GHz，否则 2GHz。实测 ch52(DFS) flags=274
 * (0x112)；6GHz 20MHz 用 0x2002。这里按 SPOOF_WIFI_5GHZ_EXT / SPOOF_WIFI_6GHZ
 * 往数组尾追加缺失信道，覆盖 system_profiler 与各类 Apple80211 读取者。
 */
static void append_sup_channel(CFMutableArrayRef arr, int channel, int flags)
{
    if (!arr) return;
    CFNumberRef ch = CFNumberCreate(NULL, kCFNumberIntType, &channel);
    CFNumberRef fl = CFNumberCreate(NULL, kCFNumberIntType, &flags);
    if (ch && fl) {
        const void *keys[2] = { CFSTR("SUP_CHANNEL"), CFSTR("SUP_CHANNEL_FLAGS") };
        const void *vals[2] = { ch, fl };
        CFDictionaryRef dict = CFDictionaryCreate(NULL, keys, vals, 2,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        if (dict) {
            CFArrayAppendValue(arr, dict);
            CFRelease(dict);
        }
    }
    if (ch) CFRelease(ch);
    if (fl) CFRelease(fl);
}

static void spoof_inject_wifi_channels(CFTypeRef *out, int six_ghz, int five_ghz_ext)
{
    CFTypeRef orig = *out;
    if (!orig || CFGetTypeID(orig) != CFArrayGetTypeID() ||
        (!six_ghz && !five_ghz_ext)) return;
    CFMutableArrayRef arr = CFArrayCreateMutableCopy(NULL, 0, orig);
    if (!arr) return;

    if (five_ghz_ext) {
        /* UNII-2C / UNII-3 DFS 信道 100–144（20MHz，ch52 同款 flags）*/
        static const int ch[] = {100,104,108,112,116,120,124,128,132,136,140,144};
        for (size_t i = 0; i < sizeof(ch)/sizeof(ch[0]); i++)
            append_sup_channel(arr, ch[i], 0x112);
    }
    if (six_ghz) {
        /* 6GHz 低频段 5925–6425 MHz（UNII-5），PSC 信道 1/5/…/93 */
        for (int c = 1; c <= 93; c += 4)
            append_sup_channel(arr, c, 0x2002);
    }

    CFRelease(orig);
    *out = arr; /* 所有权转交调用方，reporter 会 CFRelease */
}

/* Apple80211CopyValue 拦截：key=0x33 仍是 Country Code 的兜底透传；
 * key=0x1b 是 Supported Channels，这里追加伪造信道。 */
static int my_Apple80211CopyValue(void *ref, uint32_t key, uint32_t flags, void *out)
{
    spoof_init();
    int r = Apple80211CopyValue ? Apple80211CopyValue(ref, key, flags, out) : -1;
    if (r == 0 && key == 0x1b && out) {
        spoof_inject_wifi_channels((CFTypeRef *)out, g_cfg.has_six_ghz, g_cfg.has_5ghz_ext);
        if (g_cfg.verbose)
            fprintf(stderr, "[spoof] Apple80211CopyValue(0x1b) Supported Channels -> 5GHz-ext=%d 6GHz=%d\n",
                    g_cfg.has_5ghz_ext, g_cfg.has_six_ghz);
    }
    return r;
}

/* ----------------------------------------------- 文件操作屏蔽：MDM 配置目录
 * 拦截 open / stat / lstat / access，对 /var/db/ConfigurationProfiles/
 * 及其子路径返回 ENOENT，让被注入进程以为不存在 MDM 配置文件。
 * /var/db/ConfigurationProfiles/Settings/com.apple.mdm.enrollmentnotification.plist
 * 等路径将被完全透明地隐藏。
 */

static const char kMDMDir[] = "/var/db/ConfigurationProfiles";
static const size_t kMDMDirLen = sizeof(kMDMDir) - 1;  /* without NUL */

/* Only rewrite reads of the two well-known system timezone entry points.
 * Writes, all other zoneinfo files and actual /etc/localtime remain untouched.
 * Use the installed system zoneinfo database, not a bundled/frozen TZif copy. */
static int timezone_is_localtime(int dirfd, const char *path)
{
    if (!path) return 0;
    if (strcmp(path, "/etc/localtime") == 0 || strcmp(path, "/private/etc/localtime") == 0) return 1;
    if (strcmp(path, "localtime") != 0 || dirfd == AT_FDCWD) return 0;
    char directory[256];
    if (fcntl(dirfd, F_GETPATH, directory) != 0) return 0;
    return strcmp(directory, "/etc") == 0 || strcmp(directory, "/private/etc") == 0;
}

static const char *timezone_target(void)
{
    static _Thread_local char replacement[256];
    if (!g_cfg.has_timezone || !g_cfg.timezone[0] || g_cfg.timezone[0] == '/') return NULL;
    /* Single-segment IANA names such as UTC/CET are valid too. Reject path
     * traversal by component, not by requiring the name to contain '/'. */
    const char *component = g_cfg.timezone;
    do {
        size_t length = strcspn(component, "/");
        if ((length == 1 && component[0] == '.') ||
            (length == 2 && component[0] == '.' && component[1] == '.')) return NULL;
        component += length;
        if (*component == '/') component++;
    } while (*component);
    int n = snprintf(replacement, sizeof replacement, "/var/db/timezone/zoneinfo/%s", g_cfg.timezone);
    if (n <= 0 || (size_t)n >= sizeof replacement || access(replacement, R_OK) != 0) return NULL;
    return replacement;
}

static int spoof_timezone_read(int dirfd, const char **path)
{
    if (!path || !timezone_is_localtime(dirfd, *path) || !g_cfg.has_timezone) return 0;
    const char *target = timezone_target();
    if (!target) { errno = ENOENT; return -1; }
    *path = target;
    return 1;
}

static int timezone_write_flags(int flags)
{
    return flags & (O_WRONLY | O_RDWR | O_CREAT | O_TRUNC | O_APPEND);
}

/* Keep link metadata, including O_NOFOLLOW behavior; only its target changes. */
static int spoof_localtime_lstat(int dirfd, const char *path, spoof_stat_t *buf, int result)
{
    if (result == 0 && timezone_is_localtime(dirfd, path) && g_cfg.has_timezone) {
        const char *target = timezone_target();
        if (target) buf->st_size = (off_t)strlen(target);
    }
    return result;
}

static ssize_t spoof_timezone_readlink(int dirfd, const char *path, char *buffer, size_t size)
{
    if (!timezone_is_localtime(dirfd, path) || !g_cfg.has_timezone) return -2;
    const char *target = timezone_target();
    if (!target) { errno = ENOENT; return -1; }
    size_t length = strlen(target);
    size_t count = length < size ? length : size;
    if (count) memcpy(buffer, target, count);
    return (ssize_t)count; /* POSIX truncation; no terminator required. */
}

static ssize_t my_readlink(const char *path, char *buffer, size_t size)
{
    spoof_init();
    if (size > 0 && buffer) {
        ssize_t replaced = spoof_timezone_readlink(AT_FDCWD, path, buffer, size);
        if (replaced != -2) return replaced;
    }
    return readlink(path, buffer, size);
}

static ssize_t my_readlinkat(int dirfd, const char *path, char *buffer, size_t size)
{
    spoof_init();
    if (size > 0 && buffer) {
        ssize_t replaced = spoof_timezone_readlink(dirfd, path, buffer, size);
        if (replaced != -2) return replaced;
    }
    return readlinkat(dirfd, path, buffer, size);
}

static char *my_realpath(const char *path, char *resolved)
{
    spoof_init();
    const char *replacement = path;
    int result = spoof_timezone_read(AT_FDCWD, &replacement);
    if (result == 0) return realpath(path, resolved);
    if (result < 0) return NULL;
    return realpath(replacement, resolved);
}

static char *my_realpath_legacy(const char *path, char *resolved)
{
    spoof_init();
    const char *replacement = path;
    int result = spoof_timezone_read(AT_FDCWD, &replacement);
    if (result == 0) return realpath_legacy(path, resolved);
    if (result < 0) return NULL;
    return realpath_legacy(replacement, resolved);
}

/* A removed TZ has the usual POSIX meaning for normal callers. Only tzset()
 * restores this process's configured zone, so Python/Node cannot fall back to
 * the real /etc/localtime merely by deleting their copy of the environment. */
static void my_tzset(void)
{
    spoof_init();
    if (g_cfg.has_timezone) setenv("TZ", g_cfg.timezone, 1);
    tzset();
}

static int isMDMPath(const char *path)
{
    /* Matches /var/db/ConfigurationProfiles itself, or any path under it.
     * "/var/db/ConfigurationProfiles"        -> match
     * "/var/db/ConfigurationProfiles/"       -> match
     * "/var/db/ConfigurationProfiles/Store/..." -> match
     */
    if (!path) return 0;
    size_t n = strlen(path);
    if (n < kMDMDirLen) return 0;
    return (memcmp(path, kMDMDir, kMDMDirLen) == 0) &&
           (n == kMDMDirLen || path[kMDMDirLen] == '/');
}

static int my_open(const char *path, int flags, ...)
{
    spoof_init();
    const char *replacement = path;
    int redirected = 0;
    if (timezone_is_localtime(AT_FDCWD, path) && g_cfg.has_timezone) {
        if (flags & O_NOFOLLOW) {
            if (flags & O_CREAT) {
                va_list ap; va_start(ap, flags);
                mode_t mode = (mode_t)va_arg(ap, int);
                va_end(ap);
                return open(path, flags, mode);
            }
            return open(path, flags); /* ELOOP, not a regular file. */
        }
        if (timezone_write_flags(flags)) { errno = EROFS; return -1; }
        redirected = spoof_timezone_read(AT_FDCWD, &replacement);
        if (redirected < 0) return -1;
    }
    if (g_cfg.spoof_mdm_empty && isMDMPath(path)) {
        errno = ENOENT;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] open(%s) blocked (MDM)\n", path);
        return -1;
    }
    /* variadic mode_t when O_CREAT is set */
    if (flags & O_CREAT) {
        va_list ap; va_start(ap, flags);
        mode_t mode = (mode_t)va_arg(ap, int);
        va_end(ap);
        return open(replacement, flags, mode);
    }
    return open(replacement, flags);
}

static int my_stat(const char *path, spoof_stat_t *buf)
{
    spoof_init();
    const char *replacement = path;
    if (spoof_timezone_read(AT_FDCWD, &replacement) < 0) return -1;
    if (g_cfg.spoof_mdm_empty && isMDMPath(path)) {
        errno = ENOENT;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] stat(%s) blocked (MDM)\n", path);
        return -1;
    }
    return stat(replacement, buf);
}

static int my_lstat(const char *path, spoof_stat_t *buf)
{
    spoof_init();
    if (g_cfg.spoof_mdm_empty && isMDMPath(path)) {
        errno = ENOENT;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] lstat(%s) blocked (MDM)\n", path);
        return -1;
    }
    return spoof_localtime_lstat(AT_FDCWD, path, buf, lstat(path, buf));
}

static int my_access(const char *path, int mode)
{
    spoof_init();
    const char *replacement = path;
    if ((mode & W_OK) == 0 && spoof_timezone_read(AT_FDCWD, &replacement) < 0) return -1;
    if (g_cfg.spoof_mdm_empty && isMDMPath(path)) {
        errno = ENOENT;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] access(%s) blocked (MDM)\n", path);
        return -1;
    }
    return access(replacement, mode);
}

static int my_fstatat(int dirfd, const char *path, spoof_stat_t *buf, int flags)
{
    spoof_init();
    const char *replacement = path;
    if ((flags & AT_SYMLINK_NOFOLLOW) != 0)
        return spoof_localtime_lstat(dirfd, path, buf, fstatat(dirfd, path, buf, flags));
    if (spoof_timezone_read(dirfd, &replacement) < 0) return -1;
    return fstatat(dirfd, replacement, buf, flags);
}

static int my_faccessat(int dirfd, const char *path, int mode, int flags)
{
    spoof_init();
    const char *replacement = path;
    if ((flags & AT_EACCESS) == 0 && (mode & W_OK) == 0 && spoof_timezone_read(dirfd, &replacement) < 0) return -1;
    return faccessat(dirfd, replacement, mode, flags);
}

static FILE *my_fopen(const char *path, const char *mode)
{
    spoof_init();
    const char *replacement = path;
    if (timezone_is_localtime(AT_FDCWD, path) && g_cfg.has_timezone &&
        (!mode || mode[0] != 'r' || strchr(mode, '+'))) { errno = EROFS; return NULL; }
    if (mode && mode[0] == 'r' && !strchr(mode, '+') && spoof_timezone_read(AT_FDCWD, &replacement) < 0) return NULL;
    return fopen(replacement, mode);
}

static FILE *my_fopen_legacy(const char *path, const char *mode)
{
    spoof_init();
    const char *replacement = path;
    if (timezone_is_localtime(AT_FDCWD, path) && g_cfg.has_timezone &&
        (!mode || mode[0] != 'r' || strchr(mode, '+'))) { errno = EROFS; return NULL; }
    if (mode && mode[0] == 'r' && !strchr(mode, '+') && spoof_timezone_read(AT_FDCWD, &replacement) < 0) return NULL;
    return fopen_legacy(replacement, mode);
}

/* fopen / fread 内部走 open$NOCANCEL，必须拦截这两个 nocancel 变体，
 * 否则 open/stat/lstat/access 被挡住也无济于事。 */
static int my_open_nocancel(const char *path, int flags, ...)
{
    spoof_init();
    const char *replacement = path;
    if (timezone_is_localtime(AT_FDCWD, path) && g_cfg.has_timezone) {
        if (flags & O_NOFOLLOW) {
            if (flags & O_CREAT) {
                va_list ap; va_start(ap, flags);
                mode_t mode = (mode_t)va_arg(ap, int);
                va_end(ap);
                return open_nocancel(path, flags, mode);
            }
            return open_nocancel(path, flags);
        }
        if (timezone_write_flags(flags)) { errno = EROFS; return -1; }
        if (spoof_timezone_read(AT_FDCWD, &replacement) < 0) return -1;
    }
    if (g_cfg.spoof_mdm_empty && isMDMPath(path)) {
        errno = ENOENT;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] open$NOCANCEL(%s) blocked (MDM)\n", path);
        return -1;
    }
    if (flags & O_CREAT) {
        va_list ap; va_start(ap, flags);
        mode_t mode = (mode_t)va_arg(ap, int);
        va_end(ap);
        return open_nocancel(replacement, flags, mode);
    }
    return open_nocancel(replacement, flags);
}

static int my_openat(int dirfd, const char *path, int flags, ...)
{
    spoof_init();
    const char *replacement = path;
    if (timezone_is_localtime(dirfd, path) && g_cfg.has_timezone) {
        if (flags & O_NOFOLLOW) {
            if (flags & O_CREAT) {
                va_list ap; va_start(ap, flags);
                mode_t mode = (mode_t)va_arg(ap, int);
                va_end(ap);
                return openat(dirfd, path, flags, mode);
            }
            return openat(dirfd, path, flags);
        }
        if (timezone_write_flags(flags)) { errno = EROFS; return -1; }
        if (spoof_timezone_read(dirfd, &replacement) < 0) return -1;
    }
    if (g_cfg.spoof_mdm_empty && isMDMPath(path)) {
        errno = ENOENT;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] openat(%s) blocked (MDM)\n", path);
        return -1;
    }
    if (flags & O_CREAT) {
        va_list ap; va_start(ap, flags);
        mode_t mode = (mode_t)va_arg(ap, int);
        va_end(ap);
        return openat(dirfd, replacement, flags, mode);
    }
    return openat(dirfd, replacement, flags);
}

static int my_openat_nocancel(int dirfd, const char *path, int flags, ...)
{
    spoof_init();
    const char *replacement = path;
    if (timezone_is_localtime(dirfd, path) && g_cfg.has_timezone) {
        if (flags & O_NOFOLLOW) {
            if (flags & O_CREAT) {
                va_list ap; va_start(ap, flags);
                mode_t mode = (mode_t)va_arg(ap, int);
                va_end(ap);
                return openat_nocancel(dirfd, path, flags, mode);
            }
            return openat_nocancel(dirfd, path, flags);
        }
        if (timezone_write_flags(flags)) { errno = EROFS; return -1; }
        if (spoof_timezone_read(dirfd, &replacement) < 0) return -1;
    }
    if (g_cfg.spoof_mdm_empty && isMDMPath(path)) {
        errno = ENOENT;
        if (g_cfg.verbose) fprintf(stderr, "[spoof] openat$NOCANCEL(%s) blocked (MDM)\n", path);
        return -1;
    }
    if (flags & O_CREAT) {
        va_list ap; va_start(ap, flags);
        mode_t mode = (mode_t)va_arg(ap, int);
        va_end(ap);
        return openat_nocancel(dirfd, replacement, flags, mode);
    }
    return openat_nocancel(dirfd, replacement, flags);
}

DYLD_INTERPOSE(my_IORegistryEntryCreateCFProperty,  IORegistryEntryCreateCFProperty)
DYLD_INTERPOSE(my_IORegistryEntrySearchCFProperty,  IORegistryEntrySearchCFProperty)
DYLD_INTERPOSE(my_IORegistryEntryCreateCFProperties,IORegistryEntryCreateCFProperties)
DYLD_INTERPOSE(my_getifaddrs,    getifaddrs)
DYLD_INTERPOSE(my_sysctl,        sysctl)
DYLD_INTERPOSE(my_sysctlbyname,  sysctlbyname)
DYLD_INTERPOSE(my_gethostuuid,   gethostuuid)
DYLD_INTERPOSE(my_gethostname,   gethostname)
DYLD_INTERPOSE(my_getattrlist,   getattrlist)
DYLD_INTERPOSE(my_csr_get_active_config, csr_get_active_config)
DYLD_INTERPOSE(my_csr_check,             csr_check)
DYLD_INTERPOSE(my_CP_IsEnrolledWithMDMv1,         CP_IsEnrolledWithMDMv1)
DYLD_INTERPOSE(my_CP_IsEnrolledWithRemoteManagement, CP_IsEnrolledWithRemoteManagement)
DYLD_INTERPOSE(my_CP_DeviceIsSupervised,          CP_DeviceIsSupervised)
DYLD_INTERPOSE(my_CP_DeviceIsEnrolledViaDEP,      CP_DeviceIsEnrolledViaDEP)
DYLD_INTERPOSE(my_CP_DeviceIsUserEnrolled,        CP_DeviceIsUserEnrolled)
DYLD_INTERPOSE(my_CP_IsAwaitingConfiguration,     CP_IsAwaitingConfiguration)
DYLD_INTERPOSE(my_CP_IsAccountManaged,            CP_IsAccountManaged)
DYLD_INTERPOSE(my_CP_HasBootstrapTokenBeenReceivedByMDM, CP_HasBootstrapTokenBeenReceivedByMDM)
DYLD_INTERPOSE(my_CP_SupportsBootstrapToken,      CP_SupportsBootstrapToken)
DYLD_INTERPOSE(my_CPHasActivationRecord,          CPHasActivationRecord)
DYLD_INTERPOSE(my_Apple80211Get,                  Apple80211Get)
DYLD_INTERPOSE(my_Apple80211CopyValue,            Apple80211CopyValue)
DYLD_INTERPOSE(my_CFPreferencesCopyAppValue,      CFPreferencesCopyAppValue)
DYLD_INTERPOSE(my_CFPreferencesCopyValue,         CFPreferencesCopyValue)
DYLD_INTERPOSE(my__CFPreferencesCopyValueWithContainer, _CFPreferencesCopyValueWithContainer)
DYLD_INTERPOSE(my_CFPreferencesCopyKeyList,       CFPreferencesCopyKeyList)
DYLD_INTERPOSE(my_CFPreferencesCopyMultiple,      CFPreferencesCopyMultiple)
DYLD_INTERPOSE(my__CFPreferencesCopyMultipleWithContainer, _CFPreferencesCopyMultipleWithContainer)
DYLD_INTERPOSE(my_CFPreferencesSetAppValue,       CFPreferencesSetAppValue)
DYLD_INTERPOSE(my_CFTimeZoneCopySystem,           CFTimeZoneCopySystem)
DYLD_INTERPOSE(my_CFTimeZoneCopyDefault,          CFTimeZoneCopyDefault)
DYLD_INTERPOSE(my_CFLocaleCopyPreferredLanguages, CFLocaleCopyPreferredLanguages)
DYLD_INTERPOSE(my_CFBundleCopyLocalizationsForPreferences, CFBundleCopyLocalizationsForPreferences)
DYLD_INTERPOSE(my_open,               open)
DYLD_INTERPOSE(my_stat,               stat)
DYLD_INTERPOSE(my_lstat,             lstat)
DYLD_INTERPOSE(my_access,           access)
DYLD_INTERPOSE(my_open_nocancel,     open_nocancel)
DYLD_INTERPOSE(my_openat,            openat)
DYLD_INTERPOSE(my_openat_nocancel,   openat_nocancel)
DYLD_INTERPOSE(my_fopen,             fopen)
DYLD_INTERPOSE(my_fopen_legacy,      fopen_legacy)
DYLD_INTERPOSE(my_readlink,          readlink)
DYLD_INTERPOSE(my_readlinkat,        readlinkat)
DYLD_INTERPOSE(my_realpath,          realpath)
DYLD_INTERPOSE(my_realpath_legacy,   realpath_legacy)
DYLD_INTERPOSE(my_fstatat,           fstatat)
DYLD_INTERPOSE(my_faccessat,         faccessat)
DYLD_INTERPOSE(my_tzset,             tzset)
