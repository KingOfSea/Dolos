#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <stdio.h>
#include <time.h>

static void show(const char *label, CFTypeRef value)
{
    CFStringRef text = value ? CFCopyDescription(value) : CFSTR("<null>");
    char buffer[1024] = {0};
    if (text) {
        CFStringGetCString(text, buffer, sizeof buffer, kCFStringEncodingUTF8);
        CFRelease(text);
    }
    printf("%s=%s\n", label, buffer);
}

int main(void)
{
    CFLocaleRef locale = CFLocaleCopyCurrent();
    if (locale) {
        show("cf_locale", CFLocaleGetIdentifier(locale));
        CFRelease(locale);
    }
    CFArrayRef languages = CFLocaleCopyPreferredLanguages();
    if (languages) {
        show("cf_languages", languages);
        CFRelease(languages);
    }
    CFTimeZoneRef zone = CFTimeZoneCopyDefault();
    if (zone) {
        show("cf_timezone", CFTimeZoneGetName(zone));
        CFRelease(zone);
    }
    CFTypeRef preference = CFPreferencesCopyAppValue(CFSTR("AppleLocale"), CFSTR("kCFPreferencesCurrentApplication"));
    show("cf_pref_locale", preference);
    if (preference) CFRelease(preference);
    SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("dolos-region-test"), NULL, NULL);
    CFTypeRef proxy = store ? SCDynamicStoreCopyProxies(store) : NULL;
    show("system_proxy", proxy);
    if (proxy) CFRelease(proxy);
    if (store) CFRelease(store);

    char buffer[128];
    struct tm parts;
    time_t now = time(NULL);
    localtime_r(&now, &parts);
    strftime(buffer, sizeof buffer, "%Z %z", &parts);
    printf("posix_time=%s\n", buffer);
    return 0;
}
