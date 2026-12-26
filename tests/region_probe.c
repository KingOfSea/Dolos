#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <locale.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// Only report region values. Never include the full environment or preferences.
static void put_string(CFMutableDictionaryRef result, CFStringRef key, const char *value)
{
    CFStringRef text = CFStringCreateWithCString(NULL, value ?: "", kCFStringEncodingUTF8);
    if (text) {
        CFDictionarySetValue(result, key, text);
        CFRelease(text);
    }
}

int main(int argc, char **argv)
{
    CFMutableDictionaryRef result = CFDictionaryCreateMutable(NULL, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFLocaleRef locale = CFLocaleCopyCurrent();
    if (locale) {
        CFDictionarySetValue(result, CFSTR("locale"), CFLocaleGetIdentifier(locale));
        CFRelease(locale);
    }
    CFArrayRef languages = CFLocaleCopyPreferredLanguages();
    if (languages) {
        CFDictionarySetValue(result, CFSTR("languages"), languages);
        CFRelease(languages);
    }
    CFTimeZoneRef zone = CFTimeZoneCopyDefault();
    if (zone) {
        CFDictionarySetValue(result, CFSTR("timezone"), CFTimeZoneGetName(zone));
        CFRelease(zone);
    }
    CFTypeRef preference = CFPreferencesCopyAppValue(CFSTR("AppleLocale"), kCFPreferencesCurrentApplication);
    if (preference) {
        CFDictionarySetValue(result, CFSTR("preference"), preference);
        CFRelease(preference);
    }
    if (argc == 2 && strcmp(argv[1], "--check-proxy") == 0) {
        // Preserve the SystemConfiguration crash regression without logging proxy details.
        SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("dolos-region-test"), NULL, NULL);
        if (!store) return 2;
        CFTypeRef proxy = SCDynamicStoreCopyProxies(store);
        if (proxy) CFRelease(proxy);
        CFRelease(store);
    }
    put_string(result, CFSTR("tz"), getenv("TZ"));
    put_string(result, CFSTR("lang"), getenv("LANG"));
    put_string(result, CFSTR("lcAll"), getenv("LC_ALL"));
    put_string(result, CFSTR("posixLocale"), setlocale(LC_ALL, ""));
    time_t now = time(NULL);
    struct tm parts;
    if (!localtime_r(&now, &parts)) return 2;
    CFNumberRef timestamp = CFNumberCreate(NULL, kCFNumberLongType, &now);
    CFNumberRef offset = CFNumberCreate(NULL, kCFNumberLongType, &parts.tm_gmtoff);
    CFDictionarySetValue(result, CFSTR("timestamp"), timestamp);
    CFDictionarySetValue(result, CFSTR("offset"), offset);
    CFRelease(timestamp);
    CFRelease(offset);
    CFDataRef data = CFPropertyListCreateData(NULL, result, kCFPropertyListXMLFormat_v1_0, 0, NULL);
    CFRelease(result);
    if (!data) return 2;
    size_t size = (size_t)CFDataGetLength(data);
    int ok = fwrite(CFDataGetBytePtr(data), 1, size, stdout) == size && fflush(stdout) == 0;
    CFRelease(data);
    return ok ? 0 : 2;
}
