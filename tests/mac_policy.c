
/* Appended to an interpose-free copy of spoof.c by test_mac_policy.py. */
static CFTypeRef fixture_value;
static CFMutableDictionaryRef fixture_dictionary;
static unsigned checks;
/* Same independent en7 vector as gui/Tests.swift, with the default one-byte prefix. */
static const UInt8 expected_mac[6] = {0x02,0x5f,0x36,0x9d,0xbe,0xa4};
static void expect(int condition, const char *label) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", label); exit(1); }
    ++checks;
}
static CFTypeRef mock_create(io_registry_entry_t entry, CFStringRef key, CFAllocatorRef a, IOOptionBits options) {
    (void)entry; (void)a; (void)options;
    if (CFEqual(key, CFSTR("BSD Name"))) return entry == 1 ? CFRetain(CFSTR("en7")) : NULL;
    return fixture_value ? CFRetain(fixture_value) : NULL;
}
static CFTypeRef mock_search(io_registry_entry_t entry, const io_name_t plane, CFStringRef key, CFAllocatorRef a, IOOptionBits options) {
    (void)plane;
    return mock_create(entry, key, a, options);
}
static kern_return_t mock_properties(io_registry_entry_t entry, CFMutableDictionaryRef *properties, CFAllocatorRef a, IOOptionBits options) {
    (void)entry; (void)a; (void)options;
    *properties = CFDictionaryCreateMutableCopy(NULL, 0, fixture_dictionary);
    return KERN_SUCCESS;
}
static int mock_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    (void)name; (void)namelen; (void)newp; (void)newlen;
    if (oldp && oldlenp) memset(oldp, 0x5a, *oldlenp);
    return 0;
}
static void verify_api(CFStringRef key, const UInt8 *bytes, CFIndex length, int rewritten) {
    fixture_value = CFDataCreate(NULL, bytes, length);
    fixture_dictionary = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(fixture_dictionary, key, fixture_value);
    CFDictionarySetValue(fixture_dictionary, CFSTR("unrelated"), CFSTR("unchanged"));
    CFTypeRef direct = my_IORegistryEntryCreateCFProperty(1, key, NULL, 0);
    CFTypeRef search = my_IORegistryEntrySearchCFProperty(1, kIOServicePlane, key, NULL, kIORegistryIterateRecursively);
    CFMutableDictionaryRef dictionary = NULL;
    expect(my_IORegistryEntryCreateCFProperties(1, &dictionary, NULL, 0) == KERN_SUCCESS, "dictionary status");
    CFTypeRef values[] = {direct, search, CFDictionaryGetValue(dictionary, key)};
    for (unsigned i = 0; i < 3; ++i) {
        expect(CFGetTypeID(values[i]) == CFDataGetTypeID(), "CFData type retained");
        expect(CFDataGetLength(values[i]) == length, "CFData length retained");
        UInt8 wanted[16]; memcpy(wanted, bytes, length);
        if (rewritten) memcpy(wanted + (length == 8 ? 1 : 0), expected_mac, 6);
        expect(memcmp(CFDataGetBytePtr(values[i]), wanted, length) == 0, "value policy across create/search/properties");
    }
    expect(CFDictionaryGetCount(dictionary) == 2, "no keys fabricated");
    expect(CFEqual(CFDictionaryGetValue(dictionary, CFSTR("unrelated")), CFSTR("unchanged")), "unrelated property retained");
    CFRelease(direct); CFRelease(search); CFRelease(dictionary); CFRelease(fixture_dictionary); CFRelease(fixture_value);
    fixture_value = NULL;
}
int main(void) {
    spoof_init();
    memset(&g_cfg, 0, sizeof g_cfg);
    g_cfg.has_mac = 1;
    const UInt8 fake[6] = {2,17,34,51,68,85};
    memcpy(g_cfg.mac, fake, 6);
    const UInt8 raw[6] = {0x90,1,2,3,4,5};
    const UInt8 masked[6] = {2,0,0,0,0,0};
    const UInt8 zero[6] = {0};
    const UInt8 broadcast[6] = {255,255,255,255,255,255};
    const UInt8 prefixed[8] = {6,0x90,1,2,3,4,5,0};
    const UInt8 masked_prefixed[8] = {6,2,0,0,0,0,0,0};
    const UInt8 unknown[8] = {0x90,1,2,3,4,5,6,7};
    CFStringRef keys[] = {CFSTR("local-mac-address"), CFSTR("IOMACAddress"), CFSTR("kIOMACAddress")};
    for (unsigned i=0; i<3; ++i) {
        verify_api(keys[i], raw, 6, 1);
        verify_api(keys[i], masked, 6, 0);
        verify_api(keys[i], zero, 6, 0);
        verify_api(keys[i], broadcast, 6, 0);
        verify_api(keys[i], raw, 5, 0);
        verify_api(keys[i], unknown, 8, 0);
        verify_api(keys[i], prefixed, 8, i != 0);
        verify_api(keys[i], masked_prefixed, 8, 0);
        expect(my_IORegistryEntryCreateCFProperty(1, keys[i], NULL, 0) == NULL, "missing property remains missing");
        fixture_value = CFSTR("not MAC bytes");
        CFTypeRef value = my_IORegistryEntryCreateCFProperty(1, keys[i], NULL, 0);
        expect(CFEqual(value, fixture_value), "unknown type unchanged");
        CFRelease(value); fixture_value = NULL;
    }
    verify_api(CFSTR("unrecognized-mac-key"), raw, 6, 0);
    unsigned char selected[6];
    expect(mac_for_if("en7", selected) && memcmp(selected, expected_mac, 6) == 0, "versioned derivation matches independent SHA-256 vector");
    expect(!mac_for_if(NULL, selected), "unknown interface does not receive shared default MAC");
    setenv("SPOOF_MAC_en7", "06:aa:bb:cc:dd:ee", 1);
    expect(mac_for_if("en7", selected) && selected[0] == 6 && selected[5] == 0xee, "explicit interface overrides seed");
    unsetenv("SPOOF_MAC_en7");
    struct sockaddr_dl link = {0};
    link.sdl_len = sizeof link; link.sdl_family = AF_LINK; link.sdl_nlen = 3; link.sdl_alen = 6;
    memcpy(link.sdl_data, "en7", 3);
    memcpy(LLADDR(&link), masked, 6);
    struct sockaddr_dl unmodified = link;
    patch_ifconfig_sdl(&link, offsetof(struct sockaddr_dl, sdl_data) + 8);
    expect(memcmp(&link, &unmodified, sizeof link) == 0, "truncated sockaddr never overwritten");
    patch_ifconfig_sdl(&link, sizeof link);
    expect(memcmp(LLADDR(&link), expected_mac, 6) == 0, "opt-in ifconfig view can replace privacy placeholder");
    memcpy(LLADDR(&link), zero, 6); unmodified = link;
    patch_ifconfig_sdl(&link, sizeof link);
    expect(memcmp(&link, &unmodified, sizeof link) == 0, "unassigned address remains unchanged");
    memcpy(LLADDR(&link), broadcast, 6); unmodified = link;
    patch_ifconfig_sdl(&link, sizeof link);
    expect(memcmp(&link, &unmodified, sizeof link) == 0, "broadcast remains unchanged");
    for (int extended=0; extended<2; ++extended) {
        union { uint64_t aligned; unsigned char bytes[512]; } storage = {0};
        size_t header = extended ? sizeof(struct if_msghdr2) : sizeof(struct if_msghdr);
        struct if_msghdr *message = (struct if_msghdr *)storage.bytes;
        message->ifm_msglen = header + sizeof link;
        message->ifm_type = extended ? RTM_IFINFO2 : RTM_IFINFO;
        message->ifm_addrs = RTA_IFP;
        memcpy(LLADDR(&link), masked, 6);
        memcpy(storage.bytes+header, &link, sizeof link);
        patch_ifconfig_iflist(storage.bytes, header+sizeof link);
        expect(memcmp(LLADDR((struct sockaddr_dl *)(storage.bytes+header)), expected_mac, 6) == 0, "route message layout patched correctly");
        message->ifm_msglen = 65535;
        patch_ifconfig_iflist(storage.bytes, 1); // ASan/UBSan checks malformed boundaries.
        patch_ifconfig_iflist(storage.bytes, header+sizeof link);
    }
    g_cfg.has_mac = 0;
    verify_api(CFSTR("local-mac-address"), raw, 6, 0);
    for (int mode = 3; mode <= 6; mode += 3) {
        unsigned char buffer[256], expected[256]; memset(expected, 0x5a, sizeof expected);
        int mib[6] = {CTL_NET, PF_ROUTE, 0, 0, mode, 0};
        size_t length = sizeof buffer;
        expect(my_sysctl(mib, 6, buffer, &length, NULL, 0) == 0, "network sysctl status retained");
        expect(length == sizeof buffer && memcmp(buffer, expected, length) == 0, "whole network sysctl buffer unchanged");
    }
    printf("PASS: %u MAC policy checks; no UUID configured; placeholder/type/length preservation and all three IOKit APIs.\n", checks);
}
