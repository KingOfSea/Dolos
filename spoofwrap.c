/*
 * spoofwrap.c —— 指定进程的启动器
 *
 * 用法：
 *   spoofwrap [选项] -- /path/to/program [args...]
 *   spoofwrap -u <UUID> -m <MAC> -- /Applications/Foo.app/Contents/MacOS/Foo
 *
 * 选项：
 *   -u <UUID>        伪造 IOPlatformUUID
 *   -s <SERIAL>      伪造 IOPlatformSerialNumber
 *   -b <MLB>         伪造 mlb-serial-number（主板序列号）
 *   -o <MODEL>       伪造 hw.model / IOKit model（如 Mac15,7）
 *   -n <HOSTNAME>    伪造 gethostname / kern.hostname
 *   -d <DISK_UUID>   伪造磁盘/卷 UUID
 *   -m <MAC>         每网卡 MAC 派生种子
 *   -i <if=mac>      IOKit 单网卡覆盖，可重复
 *   --ecid <ECID>    伪造 ECID（16 位十六进制）
 *   --wifi-mac <MAC> 伪造 Wi-Fi 出厂 MAC（覆盖 mac-address-wifi0 及 Wi-Fi local-mac-address）
 *   --bt-mac <MAC>   伪造蓝牙控制器公共 MAC（覆盖 mac-address-bluetooth0 及蓝牙 local-mac-address）
 *   --ssd <SERIAL>   伪造 SSD 序列号（AppleANS3CGv2Controller）
 *   --battery <SERIAL> 伪造电池序列号（AppleSmartBattery）
 *   --coverglass <SERIAL> 伪造屏幕盖板序列号
 *   --panel <SERIAL> 伪造屏幕面板序列号
 *   --als <SERIAL>   伪造环境光传感器序列号
 *   --kbd <SERIAL>   伪造键盘/触控板序列号
 *   --touchid <SERIAL> 伪造 Touch ID 传感器序列号
 *   -v               libspoof 调试输出
 *   --ifconfig-mac   仅在 ifconfig 进程中替换显示的 MAC
 *   -h               帮助
 *
 * 原理：把 libspoof.dylib 追加进 DYLD_INSERT_LIBRARIES 后 execvp。
 * 只能作用于"新启动"的进程；已在运行的进程请用 frida/lldb 注入（见 README）。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include "region_locale.h"

#ifndef SPOOF_LIB_DEFAULT
#define SPOOF_LIB_DEFAULT "libspoof.dylib"
#endif

static char *g_ifover[32];
static int g_nifover;

static void die(const char *msg)
{
    fprintf(stderr, "spoofwrap: %s\n", msg);
    exit(2);
}

static void usage(void)
{
    fprintf(stderr,
        "用法: spoofwrap [选项] -- <program> [args...]\n"
        "\n"
        "  硬件身份（整机/主板）:\n"
        "  -u UUID       伪造 IOPlatformUUID / gethostuuid\n"
        "  -s SERIAL     伪造 IOPlatformSerialNumber\n"
        "  -b MLB        伪造 mlb-serial-number（主板序列号）\n"
        "  --ecid ECID   伪造 ECID（16 位十六进制，如 000819E60188001C）\n"
        "\n"
        "  网络接口:\n"
        "  -m MAC        各网卡稳定派生 MAC 的种子\n"
        "  -i IF=MAC     IOKit 单网卡覆盖，如 -i en0=02:11:22:33:44:55\n"
        "  --wifi-mac MAC  伪造 Wi-Fi 出厂 MAC（mac-address-wifi0 & wlan local-mac-address）\n"
        "  --bt-mac MAC    伪造蓝牙控制器公共 MAC（mac-address-bluetooth0 & bt local-mac-address）\n"
        "  --ifconfig-mac  仅在 ifconfig 进程中替换显示的 MAC\n"
        "\n"
        "  系统/存储:\n"
        "  -o MODEL      伪造 hw.model / IOKit model（如 Mac15,7）\n"
        "  -n HOSTNAME   伪造 gethostname / kern.hostname\n"
        "  -d DISK_UUID  伪造磁盘/卷 UUID（覆盖所有 IOMedia UUID 和 getattrlist）\n"
        "\n"
        "  部件序列号:\n"
        "  --ssd SERIAL        伪造 SSD 序列号\n"
        "  --battery SERIAL    伪造电池序列号\n"
        "  --coverglass SERIAL 伪造屏幕盖板序列号\n"
        "  --panel SERIAL      伪造屏幕面板序列号\n"
        "  --als SERIAL        伪造环境光传感器序列号\n"
        "  --kbd SERIAL        伪造键盘/触控板序列号\n"
        "  --touchid SERIAL    伪造 Touch ID 传感器序列号\n"
        "\n"
        "  区域标识:\n"
        "  --region-info CODE      伪造销售地区代码（如 CH/A）\n"
        "  --country-of-origin CODE 伪造产地代码（如 CHN）\n"
        "  --storefront-country CODE 伪造 App Store 国家码（如 CHN、USA）\n"
        "  --model-number NUM      伪造销售型号（如 MRW13）\n"
        "  --regulatory-model NUM  伪造监管型号（如 A2991）\n"
        "  --product-description \"...\" 伪造产品描述\n"
        "  --timezone ID           进程级 IANA 时区（如 America/New_York）\n"
        "  --locale ID             AppleLocale 和 LANG / LC_ALL（如 en_US）\n"
        "  --languages LIST        首选语言，未指定 --locale 时以首项设置 POSIX 地区\n"
        "\n"
        "  Wi-Fi 无线监管与信道:\n"
        "  --wifi-country CODE    伪造 IO80211CountryCode（如 CN、US）\n"
        "  --wifi-locale LOC     伪造 IO80211Locale\n"
        "  --wifi-phymodes MODES 伪造 Supported PHY Modes（如 a/b/g/n/ac/ax/be）\n"
        "  --wifi-6ghz           在支持信道中注入 6GHz 信道\n"
        "  --wifi-5ghz-ext       注入 5GHz 100–144 信道\n"
        "\n"
        "  安全与管理:\n"
        "  --sip STATE           伪造 SIP 状态（Enabled / Disabled）\n"
        "  --mdm-empty           使 MDM 注册/服务器返回为空\n"
        "\n"
        "  其他:\n"
        "  -v            libspoof 调试输出\n"
        "  -h            帮助\n"
        "  -p PID        提示：无法通过环境变量注入已运行进程\n");
}

/* 定位 libspoof.dylib：优先 SPOOF_LIB，其次与本程序同目录，最后编译期默认值 */
static const char *locate_lib(void)
{
    static char path[4096];
    const char *env = getenv("SPOOF_LIB");
    if (env && *env) return env;

    char exe[4096];
    uint32_t size = sizeof exe;
    if (_NSGetExecutablePath(exe, &size) == 0) {
        char resolved[4096];
        if (realpath(exe, resolved)) {
            char *dir = dirname(resolved);
            snprintf(path, sizeof path, "%s/libspoof.dylib", dir);
            if (access(path, R_OK) == 0) return path;
        }
    }
    return SPOOF_LIB_DEFAULT;
}

/* 在 DYLD_INSERT_LIBRARIES 前面追加，保留用户已有的注入项 */
static void prepend_dyld(const char *lib)
{
    const char *old = getenv("DYLD_INSERT_LIBRARIES");
    char buf[8192];
    if (old && *old)
        snprintf(buf, sizeof buf, "%s:%s", lib, old);
    else
        snprintf(buf, sizeof buf, "%s", lib);
    if (setenv("DYLD_INSERT_LIBRARIES", buf, 1) != 0)
        die("setenv(DYLD_INSERT_LIBRARIES) 失败");
}

int main(int argc, char **argv)
{
    const char *uuid = NULL, *serial = NULL, *mac = NULL;
    const char *mlb = NULL, *model = NULL, *hostname = NULL, *disk_uuid = NULL;
    /* 新增选项 */
    const char *ecid = NULL, *wifi_mac = NULL, *bt_mac = NULL;
    const char *ssd_serial = NULL, *battery_serial = NULL;
    const char *coverglass_serial = NULL, *panel_serial = NULL;
    const char *als_serial = NULL, *kbd_serial = NULL, *touchid_serial = NULL;
    /* 区域选项 */
    const char *region_info = NULL, *country_of_origin = NULL, *storefront_country = NULL;
    const char *model_number = NULL, *regulatory_model = NULL;
    const char *product_description = NULL;
    const char *timezone = NULL, *locale = NULL, *languages = NULL;
    /* Wi-Fi 无线监管与信道 */
    const char *wifi_country = NULL, *wifi_locale = NULL, *wifi_phymodes = NULL;
    int wifi_6ghz = 0, wifi_5ghz_ext = 0;
    /* 安全与管理 */
    const char *sip = NULL;
    int mdm_empty = 0;
    int verbose = 0, ifconfig_mac = 0;
    int i = 1;

    for (; i < argc; i++) {
        const char *a = argv[i];
        if (strcmp(a, "--") == 0) { i++; break; }
        if (a[0] != '-' || strcmp(a, "-") == 0) break;

        if (strcmp(a, "-h") == 0 || strcmp(a, "--help") == 0) {
            usage();
            return 0;
        } else if (strcmp(a, "-v") == 0) {
            verbose = 1;
        } else if (strcmp(a, "--ifconfig-mac") == 0) {
            ifconfig_mac = 1;
        } else if (strcmp(a, "-u") == 0) {
            if (++i >= argc) die("-u 缺少参数");
            uuid = argv[i];
        } else if (strcmp(a, "-s") == 0) {
            if (++i >= argc) die("-s 缺少参数");
            serial = argv[i];
        } else if (strcmp(a, "-b") == 0) {
            if (++i >= argc) die("-b 缺少参数");
            mlb = argv[i];
        } else if (strcmp(a, "-o") == 0) {
            if (++i >= argc) die("-o 缺少参数");
            model = argv[i];
        } else if (strcmp(a, "-n") == 0) {
            if (++i >= argc) die("-n 缺少参数");
            hostname = argv[i];
        } else if (strcmp(a, "-d") == 0) {
            if (++i >= argc) die("-d 缺少参数");
            disk_uuid = argv[i];
        } else if (strcmp(a, "-m") == 0) {
            if (++i >= argc) die("-m 缺少参数");
            mac = argv[i];
        } else if (strcmp(a, "-i") == 0) {
            if (++i >= argc) die("-i 缺少参数");
            if (g_nifover < (int)(sizeof g_ifover / sizeof g_ifover[0]))
                g_ifover[g_nifover++] = argv[i];
        } else if (strcmp(a, "-p") == 0) {
            die("已在运行的进程无法用 DYLD 注入。请用：frida -p <pid> -l frida/spoof.js --runtime=qjs，或 lldb attach + dlopen");
        /* 新增的长选项 */
        } else if (strcmp(a, "--ecid") == 0) {
            if (++i >= argc) die("--ecid 缺少参数");
            ecid = argv[i];
        } else if (strcmp(a, "--wifi-mac") == 0) {
            if (++i >= argc) die("--wifi-mac 缺少参数");
            wifi_mac = argv[i];
        } else if (strcmp(a, "--bt-mac") == 0) {
            if (++i >= argc) die("--bt-mac 缺少参数");
            bt_mac = argv[i];
        } else if (strcmp(a, "--ssd") == 0) {
            if (++i >= argc) die("--ssd 缺少参数");
            ssd_serial = argv[i];
        } else if (strcmp(a, "--battery") == 0) {
            if (++i >= argc) die("--battery 缺少参数");
            battery_serial = argv[i];
        } else if (strcmp(a, "--coverglass") == 0) {
            if (++i >= argc) die("--coverglass 缺少参数");
            coverglass_serial = argv[i];
        } else if (strcmp(a, "--panel") == 0) {
            if (++i >= argc) die("--panel 缺少参数");
            panel_serial = argv[i];
        } else if (strcmp(a, "--als") == 0) {
            if (++i >= argc) die("--als 缺少参数");
            als_serial = argv[i];
        } else if (strcmp(a, "--kbd") == 0) {
            if (++i >= argc) die("--kbd 缺少参数");
            kbd_serial = argv[i];
        } else if (strcmp(a, "--touchid") == 0) {
            if (++i >= argc) die("--touchid 缺少参数");
            touchid_serial = argv[i];
        /* 区域选项 */
        } else if (strcmp(a, "--region-info") == 0) {
            if (++i >= argc) die("--region-info 缺少参数");
            region_info = argv[i];
        } else if (strcmp(a, "--country-of-origin") == 0) {
            if (++i >= argc) die("--country-of-origin 缺少参数");
            country_of_origin = argv[i];
        } else if (strcmp(a, "--storefront-country") == 0) {
            if (++i >= argc) die("--storefront-country 缺少参数");
            storefront_country = argv[i];
        } else if (strcmp(a, "--model-number") == 0) {
            if (++i >= argc) die("--model-number 缺少参数");
            model_number = argv[i];
        } else if (strcmp(a, "--regulatory-model") == 0) {
            if (++i >= argc) die("--regulatory-model 缺少参数");
            regulatory_model = argv[i];
        } else if (strcmp(a, "--product-description") == 0) {
            if (++i >= argc) die("--product-description 缺少参数");
            product_description = argv[i];
        } else if (strcmp(a, "--timezone") == 0) {
            if (++i >= argc) die("--timezone 缺少参数");
            timezone = argv[i];
        } else if (strcmp(a, "--locale") == 0) {
            if (++i >= argc) die("--locale 缺少参数");
            locale = argv[i];
        } else if (strcmp(a, "--languages") == 0) {
            if (++i >= argc) die("--languages 缺少参数");
            languages = argv[i];
        /* Wi-Fi 无线监管与信道 */
        } else if (strcmp(a, "--wifi-country") == 0) {
            if (++i >= argc) die("--wifi-country 缺少参数");
            wifi_country = argv[i];
        } else if (strcmp(a, "--wifi-locale") == 0) {
            if (++i >= argc) die("--wifi-locale 缺少参数");
            wifi_locale = argv[i];
        } else if (strcmp(a, "--wifi-phymodes") == 0) {
            if (++i >= argc) die("--wifi-phymodes 缺少参数");
            wifi_phymodes = argv[i];
        } else if (strcmp(a, "--wifi-6ghz") == 0) {
            wifi_6ghz = 1;
        } else if (strcmp(a, "--wifi-5ghz-ext") == 0) {
            wifi_5ghz_ext = 1;
        /* 安全与管理 */
        } else if (strcmp(a, "--sip") == 0) {
            if (++i >= argc) die("--sip 缺少参数");
            sip = argv[i];
        } else if (strcmp(a, "--mdm-empty") == 0) {
            mdm_empty = 1;
        } else {
            fprintf(stderr, "spoofwrap: 未知选项 %s\n", a);
            usage();
            return 2;
        }
    }

    if (i >= argc) {
        usage();
        return 2;
    }

    const char *lib = locate_lib();
    if (access(lib, R_OK) != 0) {
        fprintf(stderr, "spoofwrap: 找不到 %s\n", lib);
        return 2;
    }

    prepend_dyld(lib);

    /* 原有环境变量 */
    if (uuid && setenv("SPOOF_UUID", uuid, 1) != 0) die("setenv 失败");
    if (serial && setenv("SPOOF_SERIAL", serial, 1) != 0) die("setenv 失败");
    if (mlb && setenv("SPOOF_MLB", mlb, 1) != 0) die("setenv 失败");
    if (model && setenv("SPOOF_MODEL", model, 1) != 0) die("setenv 失败");
    if (hostname && setenv("SPOOF_HOSTNAME", hostname, 1) != 0) die("setenv 失败");
    if (disk_uuid && setenv("SPOOF_DISK_UUID", disk_uuid, 1) != 0) die("setenv 失败");
    if (mac && setenv("SPOOF_MAC", mac, 1) != 0) die("setenv 失败");
    if (ifconfig_mac && setenv("SPOOF_IFCONFIG_MAC", "1", 1) != 0) die("setenv 失败");
    if (verbose && setenv("SPOOF_VERBOSE", "1", 1) != 0) die("setenv 失败");

    /* 新增环境变量 */
    if (ecid && setenv("SPOOF_ECID", ecid, 1) != 0) die("setenv 失败");
    if (wifi_mac && setenv("SPOOF_WIFI_MAC", wifi_mac, 1) != 0) die("setenv 失败");
    if (bt_mac && setenv("SPOOF_BT_MAC", bt_mac, 1) != 0) die("setenv 失败");
    if (ssd_serial && setenv("SPOOF_SSD_SERIAL", ssd_serial, 1) != 0) die("setenv 失败");
    if (battery_serial && setenv("SPOOF_BATTERY_SERIAL", battery_serial, 1) != 0) die("setenv 失败");
    if (coverglass_serial && setenv("SPOOF_COVERGLASS_SERIAL", coverglass_serial, 1) != 0) die("setenv 失败");
    if (panel_serial && setenv("SPOOF_PANEL_SERIAL", panel_serial, 1) != 0) die("setenv 失败");
    if (als_serial && setenv("SPOOF_ALS_SERIAL", als_serial, 1) != 0) die("setenv 失败");
    if (kbd_serial && setenv("SPOOF_KBD_SERIAL", kbd_serial, 1) != 0) die("setenv 失败");
    if (touchid_serial && setenv("SPOOF_TOUCHID_SERIAL", touchid_serial, 1) != 0) die("setenv 失败");
    /* 区域环境变量 */
    if (region_info && setenv("SPOOF_REGION_INFO", region_info, 1) != 0) die("setenv 失败");
    if (country_of_origin && setenv("SPOOF_COUNTRY_OF_ORIGIN", country_of_origin, 1) != 0) die("setenv 失败");
    if (storefront_country && setenv("SPOOF_STOREFRONT_COUNTRY_CODE", storefront_country, 1) != 0) die("setenv 失败");
    if (model_number && setenv("SPOOF_MODEL_NUMBER", model_number, 1) != 0) die("setenv 失败");
    if (regulatory_model && setenv("SPOOF_REGULATORY_MODEL", regulatory_model, 1) != 0) die("setenv 失败");
    if (product_description && setenv("SPOOF_PRODUCT_DESCRIPTION", product_description, 1) != 0) die("setenv 失败");
    if (timezone && *timezone) {
        if (setenv("SPOOF_TIMEZONE", timezone, 1) != 0 || setenv("TZ", timezone, 1) != 0) die("setenv 失败");
    }
    if (locale && setenv("SPOOF_LOCALE", locale, 1) != 0) die("setenv 失败");
    if (languages && setenv("SPOOF_LANGUAGES", languages, 1) != 0) die("setenv 失败");
    char posix[16];
    if (dolos_posix_locale(locale, languages, posix, sizeof posix)) {
        if (setenv("LANG", posix, 1) != 0 || setenv("LC_ALL", posix, 1) != 0) die("setenv 失败");
    }
    /* Wi-Fi 无线监管与信道 */
    if (wifi_country && setenv("SPOOF_WIFI_COUNTRY_CODE", wifi_country, 1) != 0) die("setenv 失败");
    if (wifi_locale && setenv("SPOOF_WIFI_LOCALE", wifi_locale, 1) != 0) die("setenv 失败");
    if (wifi_phymodes && setenv("SPOOF_WIFI_PHYMODES", wifi_phymodes, 1) != 0) die("setenv 失败");
    if (wifi_6ghz && setenv("SPOOF_WIFI_6GHZ", "1", 1) != 0) die("setenv 失败");
    if (wifi_5ghz_ext && setenv("SPOOF_WIFI_5GHZ_EXT", "1", 1) != 0) die("setenv 失败");
    /* 安全与管理 */
    if (sip && setenv("SPOOF_SIP", sip, 1) != 0) die("setenv 失败");
    if (mdm_empty && setenv("SPOOF_MDM_EMPTY", "1", 1) != 0) die("setenv 失败");

    for (int k = 0; k < g_nifover; k++) {
        char *pair = strdup(g_ifover[k]);
        if (!pair) die("内存不足");
        char *eq = strchr(pair, '=');
        if (!eq) {
            fprintf(stderr, "spoofwrap: -i 需要 IF=MAC 形式，收到 %s\n", g_ifover[k]);
            return 2;
        }
        *eq = 0;
        char key[128];
        snprintf(key, sizeof key, "SPOOF_MAC_%s", pair);
        setenv(key, eq + 1, 1);
        free(pair);
    }

    execvp(argv[i], &argv[i]);
    perror("spoofwrap: execvp");
    return 127;
}
