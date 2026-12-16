/*
 * probe.c —— 指纹读取探针
 *
 * 把 macOS 上读取硬件标识的常见路径都走一遍。
 * 输出格式固定为 key=value，便于 shell 断言。
 */
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <stddef.h>
#include <stdlib.h>

#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <sys/attr.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <uuid/uuid.h>

#include <IOKit/IOKitLib.h>
#include <IOKit/storage/IOMedia.h>
#include <CoreFoundation/CoreFoundation.h>

/* ---- helpers ---- */

static void print_data_ascii(CFTypeRef v, const char *label)
{
    if (!v) { printf("%s=<null>\n", label); return; }
    char buf[512] = {0};
    if (CFGetTypeID(v) == CFStringGetTypeID()) {
        CFStringGetCString((CFStringRef)v, buf, sizeof buf, kCFStringEncodingUTF8);
    } else if (CFGetTypeID(v) == CFDataGetTypeID()) {
        const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
        CFIndex len = CFDataGetLength((CFDataRef)v);
        int j = 0;
        for (CFIndex i = 0; i < len && j < (int)sizeof(buf)-1; i++)
            if (d[i] >= 0x20 && d[i] < 0x7f) buf[j++] = (char)d[i];
    }
    printf("%s=%s\n", label, buf);
}

static void print_data_hex(CFTypeRef v, const char *label)
{
    if (!v || CFGetTypeID(v) != CFDataGetTypeID()) { printf("%s=<null>\n", label); return; }
    const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
    CFIndex len = CFDataGetLength((CFDataRef)v);
    printf("%s=", label);
    for (CFIndex i = 0; i < len && i < 64; i++) printf("%02x", d[i]);
    printf("\n");
}

static void print_mac_cfdata(CFTypeRef v, const char *label)
{
    if (!v || CFGetTypeID(v) != CFDataGetTypeID() || CFDataGetLength((CFDataRef)v) < 6) {
        printf("%s=<null>\n", label); return;
    }
    const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
    printf("%s=%02x:%02x:%02x:%02x:%02x:%02x\n",
           label, d[0], d[1], d[2], d[3], d[4], d[5]);
}

static void print_str_prop(io_registry_entry_t entry, CFStringRef key, const char *label)
{
    CFTypeRef v = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    print_data_ascii(v, label);
    if (v) CFRelease(v);
}

static void print_data_prop(io_registry_entry_t entry, CFStringRef key, const char *label)
{
    CFTypeRef v = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!v) { printf("%s=<null>\n", label); return; }
    char buf[512] = {0};
    if (CFGetTypeID(v) == CFStringGetTypeID()) {
        CFStringGetCString((CFStringRef)v, buf, sizeof buf, kCFStringEncodingUTF8);
    } else if (CFGetTypeID(v) == CFDataGetTypeID()) {
        const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
        CFIndex len = CFDataGetLength((CFDataRef)v);
        int j = 0;
        for (CFIndex i = 0; i < len && j < (int)sizeof(buf)-1; i++)
            if (d[i] >= 0x20 && d[i] < 0x7f) buf[j++] = (char)d[i];
    }
    printf("%s=%s\n", label, buf);
    if (v) CFRelease(v);
}

/* ---- 1. Platform Expert (IOPlatformExpertDevice) ---- */

static void print_platform_expert(void)
{
    io_registry_entry_t svc = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"));
    if (!svc) return;

    print_str_prop(svc, CFSTR("IOPlatformUUID"),          "iokit_uuid");
    print_str_prop(svc, CFSTR("IOPlatformSerialNumber"),   "iokit_serial");
    print_data_prop(svc, CFSTR("serial-number"),           "iokit_serial_raw");
    print_data_prop(svc, CFSTR("mlb-serial-number"),       "iokit_mlb");
    print_data_prop(svc, CFSTR("model"),                   "iokit_model");
    print_data_prop(svc, CFSTR("region-info"),             "region_info");
    print_data_prop(svc, CFSTR("country-of-origin"),       "country_of_origin");
    print_data_prop(svc, CFSTR("model-number"),            "model_number");
    print_data_prop(svc, CFSTR("regulatory-model-number"), "regulatory_model");

    /* coverglass/als/panel: on IOService plane, need recursive search from root */
    io_registry_entry_t root = IORegistryGetRootEntry(kIOMainPortDefault);
    if (root) {
    {
        CFStringRef k = CFSTR("coverglass-serial-number");
        CFTypeRef v = IORegistryEntrySearchCFProperty(root, kIOServicePlane, k,
            kCFAllocatorDefault, kIORegistryIterateRecursively);
        print_data_ascii(v, "coverglass_serial");
        if (v) CFRelease(v);
    }
    {
        CFStringRef k = CFSTR("ambient-light-sensor-serial-num");
        CFTypeRef v = IORegistryEntrySearchCFProperty(root, kIOServicePlane, k,
            kCFAllocatorDefault, kIORegistryIterateRecursively);
        print_data_ascii(v, "als_serial");
        if (v) CFRelease(v);
    }
    {
        CFStringRef k = CFSTR("raw-panel-serial-number");
        CFTypeRef v = IORegistryEntrySearchCFProperty(root, kIOServicePlane, k,
            kCFAllocatorDefault, kIORegistryIterateRecursively);
        if (v && CFGetTypeID(v) == CFDataGetTypeID()) {
            const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
            CFIndex len = CFDataGetLength((CFDataRef)v);
            char buf[512];
            int j = 0;
            for (CFIndex i = 0; i < len && j < (int)sizeof(buf)-1; i++)
                if (d[i] >= 0x20 && d[i] < 0x7f) buf[j++] = (char)d[i];
            buf[j] = 0;
            printf("panel_serial=%.80s\n", buf);
        } else {
            printf("panel_serial=<null>\n");
        }
        if (v) CFRelease(v);
    }
        IOObjectRelease(root);
    }

    IOObjectRelease(svc);
}

/* ---- 2. props dict ---- */

static void print_props_dict(void)
{
    io_registry_entry_t svc = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"));
    if (!svc) return;

    CFMutableDictionaryRef props = NULL;
    if (IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
        CFTypeRef v = CFDictionaryGetValue(props, CFSTR("IOPlatformUUID"));
        print_data_ascii(v, "props_uuid");
        CFRelease(props);
    }
    IOObjectRelease(svc);
}

/* ---- 3. chosen node ---- */

static void print_chosen(void)
{
    io_registry_entry_t chosen = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen");
    if (!chosen) { printf("ecid=<no-chosen>\n"); return; }

    /* ECID */
    CFTypeRef v = IORegistryEntryCreateCFProperty(chosen, CFSTR("unique-chip-id"), kCFAllocatorDefault, 0);
    if (v && CFGetTypeID(v) == CFDataGetTypeID()) {
        const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
        unsigned long long ecid = 0;
        for (int i = 0; i < 8; i++) ecid |= ((unsigned long long)d[i]) << (i * 8);
        printf("ecid=0x%016llX\n", ecid);
    } else {
        printf("ecid=<null>\n");
    }
    if (v) CFRelease(v);

    /* Wi-Fi & BT MAC */
    {
        CFTypeRef _wv = IORegistryEntryCreateCFProperty(chosen, CFSTR("mac-address-wifi0"), kCFAllocatorDefault, 0);
        print_mac_cfdata(_wv, "wifi0_mac");
        if (_wv) CFRelease(_wv);
    }
    {
        CFTypeRef _bv = IORegistryEntryCreateCFProperty(chosen, CFSTR("mac-address-bluetooth0"), kCFAllocatorDefault, 0);
        print_mac_cfdata(_bv, "bt0_mac");
        if (_bv) CFRelease(_bv);
    }

    IOObjectRelease(chosen);
}

/* ---- 4. iPhone USB (NOT a Mac identifier!) ---- */

static void print_usb_apple(void)
{
    /* Explicitly note: USB serial of connected iPhone, NOT this Mac's ECID */
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
    io_iterator_t it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) != KERN_SUCCESS) return;
    io_service_t svc;
    int found = 0;
    while ((svc = IOIteratorNext(it))) {
        CFTypeRef v = IORegistryEntryCreateCFProperty(svc, CFSTR("USB Serial Number"), kCFAllocatorDefault, 0);
        if (v && CFGetTypeID(v) == CFStringGetTypeID()) {
            char buf[256] = {0};
            CFStringGetCString((CFStringRef)v, buf, sizeof buf, kCFStringEncodingUTF8);
            printf("usb_serial[%d]=%s\n", found++, buf);
        }
        if (v) CFRelease(v);
        IOObjectRelease(svc);
    }
    if (!found) printf("usb_serial=<none>\n");
    IOObjectRelease(it);
}

/* ---- 5. Wi-Fi & Bluetooth factory MAC (wlan/bluetooth via IOService matching) ---- */

static void print_wlan_bt_nodes(void)
{
    CFMutableDictionaryRef match = IOServiceMatching("AppleARMIODevice");
    io_iterator_t it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) != KERN_SUCCESS) return;

    io_service_t svc;
    while ((svc = IOIteratorNext(it))) {
        io_name_t nm; nm[0] = 0;
        IORegistryEntryGetName(svc, nm);
        char nl[128];
        snprintf(nl, sizeof nl, "%s", nm);
        for (int i = 0; nl[i]; i++) nl[i] = tolower(nl[i]);

        if (strcmp(nl, "wlan") == 0) {
            CFTypeRef v = IORegistryEntryCreateCFProperty(svc, CFSTR("local-mac-address"), kCFAllocatorDefault, 0);
            if (v && CFGetTypeID(v) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)v) >= 6) {
                const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
                printf("wifi_local_mac=%02x:%02x:%02x:%02x:%02x:%02x\n",
                       d[0], d[1], d[2], d[3], d[4], d[5]);
            } else {
                CFTypeRef v2 = IORegistryEntrySearchCFProperty(svc, kIOServicePlane,
                    CFSTR("local-mac-address"), kCFAllocatorDefault,
                    kIORegistryIterateRecursively | kIORegistryIterateParents);
                if (v2 && CFGetTypeID(v2) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)v2) >= 6) {
                    const UInt8 *d = CFDataGetBytePtr((CFDataRef)v2);
                    printf("wifi_local_mac=%02x:%02x:%02x:%02x:%02x:%02x\n",
                           d[0], d[1], d[2], d[3], d[4], d[5]);
                } else {
                    printf("wifi_local_mac=<null>\n");
                }
                if (v2) CFRelease(v2);
            }
            if (v) CFRelease(v);
        } else if (strcmp(nl, "bluetooth") == 0) {
            CFTypeRef v = IORegistryEntryCreateCFProperty(svc, CFSTR("local-mac-address"), kCFAllocatorDefault, 0);
            if (v && CFGetTypeID(v) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)v) >= 6) {
                const UInt8 *d = CFDataGetBytePtr((CFDataRef)v);
                printf("bt_local_mac=%02x:%02x:%02x:%02x:%02x:%02x\n",
                       d[0], d[1], d[2], d[3], d[4], d[5]);
            } else {
                CFTypeRef v2 = IORegistryEntrySearchCFProperty(svc, kIOServicePlane,
                    CFSTR("local-mac-address"), kCFAllocatorDefault,
                    kIORegistryIterateRecursively | kIORegistryIterateParents);
                if (v2 && CFGetTypeID(v2) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)v2) >= 6) {
                    const UInt8 *d = CFDataGetBytePtr((CFDataRef)v2);
                    printf("bt_local_mac=%02x:%02x:%02x:%02x:%02x:%02x\n",
                           d[0], d[1], d[2], d[3], d[4], d[5]);
                } else {
                    printf("bt_local_mac=<null>\n");
                }
                if (v2) CFRelease(v2);
            }
            if (v) CFRelease(v);
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
}

/* ---- 6. 部件序列号 ---- */

static void print_component_serials(void)
{
    /* SSD */
    io_registry_entry_t ssd = IOServiceGetMatchingService(kIOMainPortDefault,
        IOServiceMatching("AppleANS3CGv2Controller"));
    if (ssd) {
        print_str_prop(ssd, CFSTR("Serial Number"), "ssd_serial");
        IOObjectRelease(ssd);
    } else {
        printf("ssd_serial=<no-entry>\n");
    }

    /* Battery */
    io_registry_entry_t bat = IOServiceGetMatchingService(kIOMainPortDefault,
        IOServiceMatching("AppleSmartBattery"));
    if (bat) {
        print_str_prop(bat, CFSTR("Serial"), "battery_serial");
        IOObjectRelease(bat);
    } else {
        printf("battery_serial=<no-entry>\n");
    }

    /* Touch ID */
    io_registry_entry_t tid = IOServiceGetMatchingService(kIOMainPortDefault,
        IOServiceMatching("AppleSandDollar"));
    if (tid) {
        CFTypeRef v = IORegistryEntryCreateCFProperty(tid, CFSTR("SerialNumber"), kCFAllocatorDefault, 0);
        print_data_hex(v, "touchid_serial");
        if (v) CFRelease(v);
        IOObjectRelease(tid);
    } else {
        printf("touchid_serial=<no-entry>\n");
    }

    /* Keyboard/Trackpad */
    CFMutableDictionaryRef kbd_match = IOServiceMatching("AppleDeviceManagementHIDEventService");
    io_iterator_t kbd_it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, kbd_match, &kbd_it) == KERN_SUCCESS) {
        io_service_t ksvc;
        int found = 0;
        while ((ksvc = IOIteratorNext(kbd_it))) {
            print_str_prop(ksvc, CFSTR("SerialNumber"), found == 0 ? "kbd_serial" : "kbd_serial2");
            found++;
            IOObjectRelease(ksvc);
        }
        if (!found) printf("kbd_serial=<none>\n");
        IOObjectRelease(kbd_it);
    }
}

/* ---- 7. gethostuuid ---- */

static void print_gethostuuid(void)
{
    uuid_t u;
    memset(u, 0, sizeof u);
    struct timespec ts = { 30, 0 };
    int r = gethostuuid(u, &ts);
    if (r != 0) {
        printf("gethostuuid=<error:%d>\n", r);
        return;
    }
    char out[64] = {0};
    uuid_unparse_upper(u, out);
    printf("gethostuuid=%s\n", out);
}

/* ---- 8. hostname ---- */

static void print_hostname_field(void)
{
    char buf[256] = {0};
    if (gethostname(buf, sizeof buf) != 0)
        printf("hostname=<error>\n");
    else
        printf("hostname=%s\n", buf);
}

/* ---- 9. sysctl ---- */

static void print_sysctl_str(const char *name, const char *label)
{
    char buf[256] = {0};
    size_t len = sizeof buf;
    if (sysctlbyname(name, buf, &len, NULL, 0) != 0)
        printf("%s=<error>\n", label);
    else
        printf("%s=%s\n", label, buf);
}

/* ---- 10. IOMedia UUID / getattrlist ---- */

static void print_disk_uuids(void)
{
    CFMutableDictionaryRef match = IOServiceMatching("IOMedia");
    if (!match) return;
    CFDictionarySetValue(match, CFSTR(kIOMediaWholeKey), kCFBooleanTrue);
    io_iterator_t it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) != KERN_SUCCESS) return;
    io_service_t svc;
    int n = 0;
    while ((svc = IOIteratorNext(it)) != IO_OBJECT_NULL) {
        CFTypeRef v = IORegistryEntryCreateCFProperty(svc, CFSTR("UUID"), kCFAllocatorDefault, 0);
        if (v && CFGetTypeID(v) == CFStringGetTypeID()) {
            char buf[128] = {0};
            CFStringGetCString((CFStringRef)v, buf, sizeof buf, kCFStringEncodingUTF8);
            printf("iomedia_uuid[%d]=%s\n", n++, buf);
        }
        if (v) CFRelease(v);
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
}

static void print_vol_uuid(const char *mp)
{
    struct attrlist al = {0};
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.volattr = ATTR_VOL_INFO | ATTR_VOL_UUID;
    struct { uint32_t len; uuid_t uuid; } __attribute__((aligned(4))) buf;
    if (getattrlist(mp, &al, &buf, sizeof buf, 0) != 0) {
        printf("vol_uuid(%s)=<error>\n", mp);
        return;
    }
    char out[64] = {0};
    uuid_unparse_upper(buf.uuid, out);
    printf("vol_uuid(%s)=%s\n", mp, out);
}

/* ---- 11. MAC via getifaddrs / sysctl / IOKit ---- */

static void print_mac_value(const char *source, const char *name, const char *key, CFTypeRef value)
{
    if (!value || CFGetTypeID(value) != CFDataGetTypeID()) return;
    CFIndex length = CFDataGetLength((CFDataRef)value);
    const UInt8 *bytes = CFDataGetBytePtr((CFDataRef)value);
    if (length == 8 && strcmp(key, "local-mac-address") != 0 && bytes[0] == 6 && bytes[7] == 0) bytes++;
    else if (length != 6) return;
    printf("%s:%s:%s=%02x:%02x:%02x:%02x:%02x:%02x\n", source, name, key,
           bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]);
}

static void print_mac_iokit(void)
{
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
            IOServiceMatching("IONetworkInterface"), &iterator) != KERN_SUCCESS) return;
    io_registry_entry_t interface;
    const char *keys[] = {"IOMACAddress", "kIOMACAddress", "local-mac-address"};
    while ((interface = IOIteratorNext(iterator))) {
        char name[IFNAMSIZ + 1] = {0};
        CFTypeRef bsd = IORegistryEntryCreateCFProperty(interface, CFSTR("BSD Name"), NULL, 0);
        if (bsd && CFGetTypeID(bsd) == CFStringGetTypeID())
            CFStringGetCString((CFStringRef)bsd, name, sizeof name, kCFStringEncodingUTF8);
        if (bsd) CFRelease(bsd);
        if (!name[0]) { IOObjectRelease(interface); continue; }
        for (size_t i = 0; i < sizeof keys / sizeof keys[0]; ++i) {
            CFStringRef key = CFStringCreateWithCString(NULL, keys[i], kCFStringEncodingUTF8);
            io_registry_entry_t owner = interface;
            IOObjectRetain(owner);
            CFTypeRef value = NULL;
            for (int depth = 0; depth < 32; ++depth) {
                value = IORegistryEntryCreateCFProperty(owner, key, NULL, 0);
                if (value) break;
                io_registry_entry_t parent = IO_OBJECT_NULL;
                if (IORegistryEntryGetParentEntry(owner, kIOServicePlane, &parent) != KERN_SUCCESS) break;
                IOObjectRelease(owner);
                owner = parent;
            }
            print_mac_value("iokitmac_create", name, keys[i], value);
            if (value) {
                CFMutableDictionaryRef properties = NULL;
                IORegistryEntryCreateCFProperties(owner, &properties, NULL, 0);
                if (properties) {
                    print_mac_value("iokitmac_props", name, keys[i], CFDictionaryGetValue(properties, key));
                    CFRelease(properties);
                }
                CFRelease(value);
            }
            IOObjectRelease(owner);
            value = IORegistryEntrySearchCFProperty(interface, kIOServicePlane, key, NULL,
                kIORegistryIterateRecursively | kIORegistryIterateParents);
            print_mac_value("iokitmac_search", name, keys[i], value);
            if (value) CFRelease(value);
            CFRelease(key);
        }
        IOObjectRelease(interface);
    }
    IOObjectRelease(iterator);
}

static void print_mac_getifaddrs(void)
{
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) { printf("getifaddrs=<error>\n"); return; }
    char seen[64][IFNAMSIZ + 1];
    int nseen = 0;
    for (struct ifaddrs *ifa = list; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK) continue;
        struct sockaddr_dl *sdl = (struct sockaddr_dl *)ifa->ifa_addr;
        if (sdl->sdl_alen != 6) continue;
        int dup = 0;
        for (int i = 0; i < nseen; i++)
            if (strcmp(seen[i], ifa->ifa_name) == 0) dup = 1;
        if (dup) continue;
        snprintf(seen[nseen++], sizeof seen[0], "%s", ifa->ifa_name);
        unsigned char *m = (unsigned char *)LLADDR(sdl);
        printf("getifaddrs:%s=%02x:%02x:%02x:%02x:%02x:%02x\n",
               ifa->ifa_name, m[0], m[1], m[2], m[3], m[4], m[5]);
    }
    freeifaddrs(list);
}

static void print_mac_sysctl(int mib_type)
{
    int mib[6] = { CTL_NET, PF_ROUTE, 0, 0, mib_type, 0 };
    size_t len = 0;
    if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0 || len == 0) { printf("sysctl%d=<error>\n", mib_type); return; }
    unsigned char *buf = malloc(len);
    if (!buf) return;
    if (sysctl(mib, 6, buf, &len, NULL, 0) != 0) { printf("sysctl%d=<error>\n", mib_type); free(buf); return; }
    unsigned char *p = buf, *end = buf + len;
    char seen[64][IFNAMSIZ + 1];
    int nseen = 0;
    while (p + sizeof(struct if_msghdr) <= end) {
        struct if_msghdr *ifm = (struct if_msghdr *)p;
        if (ifm->ifm_msglen == 0 || p + ifm->ifm_msglen > end) break;
        if (ifm->ifm_type == RTM_IFINFO || ifm->ifm_type == RTM_IFINFO2) {
            struct sockaddr_dl *sdl = (ifm->ifm_type == RTM_IFINFO2)
                ? (struct sockaddr_dl *)((struct if_msghdr2 *)p + 1)
                : (struct sockaddr_dl *)((struct if_msghdr *)p + 1);
            if ((unsigned char *)(sdl + 1) <= p + ifm->ifm_msglen &&
                sdl->sdl_family == AF_LINK && sdl->sdl_alen == 6 &&
                sdl->sdl_nlen > 0 && sdl->sdl_nlen <= IFNAMSIZ) {
                char name[IFNAMSIZ + 1] = {0};
                memcpy(name, sdl->sdl_data, sdl->sdl_nlen);
                int dup = 0;
                for (int i = 0; i < nseen; i++)
                    if (strcmp(seen[i], name) == 0) dup = 1;
                if (!dup) {
                    snprintf(seen[nseen++], sizeof seen[0], "%s", name);
                    unsigned char *m = (unsigned char *)LLADDR(sdl);
                    printf("sysctl%d:%s=%02x:%02x:%02x:%02x:%02x:%02x\n",
                           mib_type, name, m[0], m[1], m[2], m[3], m[4], m[5]);
                }
            }
        }
        p += ifm->ifm_msglen;
    }
    free(buf);
}

/* ---- main ---- */

int main(void)
{
    /* Platform expert identifiers */
    print_platform_expert();
    print_props_dict();

    /* ECID, Wi-Fi/BT factory MAC from chosen */
    print_chosen();

    /* Wi-Fi/BT local-mac-address from wlan/bluetooth nodes */
    print_wlan_bt_nodes();

    /* USB (not Mac identity) */
    print_usb_apple();

    /* Component serials */
    print_component_serials();

    /* System / network */
    print_gethostuuid();
    print_hostname_field();
    print_sysctl_str("hw.model",    "sysctl_hw_model");
    print_sysctl_str("hw.machine",  "sysctl_hw_machine");
    print_sysctl_str("kern.hostname","sysctl_hostname");
    print_disk_uuids();
    print_vol_uuid("/");

    /* MAC addresses */
    print_mac_iokit();
    print_mac_getifaddrs();
    print_mac_sysctl(NET_RT_IFLIST);
    print_mac_sysctl(NET_RT_IFLIST2);
    return 0;
}