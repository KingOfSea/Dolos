#include <CoreFoundation/CoreFoundation.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

extern int open_nocancel(const char *path, int flags, ...) __asm("_open$NOCANCEL");
extern int openat_nocancel(int dirfd, const char *path, int flags, ...) __asm("_openat$NOCANCEL");
extern char *realpath_legacy(const char *path, char *resolved) __asm("_realpath");
extern FILE *fopen_legacy(const char *path, const char *mode) __asm("_fopen");
extern CFDictionaryRef _CFPreferencesCopyMultipleWithContainer(CFArrayRef keys,
    CFStringRef app, CFStringRef user, CFStringRef host, CFStringRef container)
    __asm("__CFPreferencesCopyMultipleWithContainer");
extern CFPropertyListRef _CFPreferencesCopyValueWithContainer(CFStringRef key,
    CFStringRef app, CFStringRef user, CFStringRef host, CFStringRef container)
    __asm("__CFPreferencesCopyValueWithContainer");

static int checks, failures;
static void check(int condition, const char *name) {
    printf("%s=%s\n", condition ? "PASS" : "FAIL", name);
    checks++;
    if (!condition) failures++;
}
static int same_file(const char *a, const char *b) {
    FILE *left = fopen(a, "rb"), *right = fopen(b, "rb");
    if (!left || !right) {
        if (left) fclose(left);
        if (right) fclose(right);
        return 0;
    }
    unsigned char x[4096], y[4096];
    size_t nx, ny;
    int same = 1;
    do {
        nx = fread(x, 1, sizeof x, left);
        ny = fread(y, 1, sizeof y, right);
        if (nx != ny || memcmp(x, y, nx) != 0) { same = 0; break; }
    } while (nx);
    if (ferror(left) || ferror(right)) same = 0;
    fclose(left); fclose(right);
    return same;
}
static void dictionary(const char *label, CFDictionaryRef dictionary) {
    CFTypeRef value = dictionary ? CFDictionaryGetValue(dictionary, CFSTR("AppleLocale")) : NULL;
    CFTypeRef languages = dictionary ? CFDictionaryGetValue(dictionary, CFSTR("AppleLanguages")) : NULL;
    char out[512] = {0};
    if (value && CFGetTypeID(value) == CFStringGetTypeID())
        CFStringGetCString(value, out, sizeof out, kCFStringEncodingUTF8);
    check(strcmp(out, "ja_JP") == 0, label);
    check(languages && CFGetTypeID(languages) == CFArrayGetTypeID() &&
        CFArrayGetCount(languages) == 1 &&
        CFEqual(CFArrayGetValueAtIndex(languages, 0), CFSTR("ja-JP")), "container_preference_languages");
    if (dictionary) CFRelease(dictionary);
}
int main(void) {
    const char *zone = getenv("SPOOF_TIMEZONE");
    if (!zone || (strcmp(zone, "UTC") != 0 && strcmp(zone, "Asia/Tokyo") != 0)) {
        fprintf(stderr, "This fixture requires UTC or Asia/Tokyo.\n");
        return 2;
    }
    long expectedOffset = strcmp(zone, "UTC") == 0 ? 0 : 9 * 3600;
    char target[PATH_MAX], resolved[PATH_MAX], buffer[PATH_MAX];
    snprintf(target, sizeof target, "/var/db/timezone/zoneinfo/%s", zone);
    check(same_file("/etc/localtime", target), "open_localtime_is_configured_tzif");
    check(same_file("/private/etc/localtime", target), "open_private_localtime_is_configured_tzif");
    ssize_t length = readlink("/etc/localtime", buffer, sizeof buffer - 1);
    if (length >= 0) buffer[length] = 0;
    check(length >= 0 && strcmp(buffer, target) == 0, "readlink_matches_target");
    check(realpath("/etc/localtime", resolved) && strstr(resolved, zone), "realpath_matches_target");
    check(realpath_legacy("/etc/localtime", resolved) && strstr(resolved, zone), "legacy_realpath_matches_target");
    char *allocated = realpath("/etc/localtime", NULL);
    check(allocated && strstr(allocated, zone), "allocated_realpath_matches_target");
    free(allocated);
    struct stat linkInfo, fileInfo = {0}, targetInfo;
    check(lstat("/etc/localtime", &linkInfo) == 0 && S_ISLNK(linkInfo.st_mode) &&
        (size_t)linkInfo.st_size == strlen(target), "lstat_preserves_link_and_target_length");
    check(stat("/etc/localtime", &fileInfo) == 0 && S_ISREG(fileInfo.st_mode), "stat_is_regular_tzif");
    check(stat(target, &targetInfo) == 0 && fileInfo.st_dev == targetInfo.st_dev &&
        fileInfo.st_ino == targetInfo.st_ino, "localtime_matches_target_device_and_inode");
    struct stat atInfo;
    check(fstatat(AT_FDCWD, "/etc/localtime", &atInfo, 0) == 0 &&
        fileInfo.st_ino == atInfo.st_ino, "fstatat_matches_stat");
    check(fstatat(AT_FDCWD, "/etc/localtime", &atInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISLNK(atInfo.st_mode), "fstatat_nofollow_preserves_link");
    int directory = open("/etc", O_RDONLY | O_DIRECTORY);
    memset(buffer, 0, sizeof buffer);
    check(directory >= 0 && length > 0 && readlinkat(directory, "localtime", buffer, sizeof buffer - 1) == length &&
        strcmp(buffer, target) == 0,
        "readlinkat_etc_matches_target");
    check(directory >= 0 && fstatat(directory, "localtime", &atInfo, 0) == 0 &&
        fileInfo.st_ino == atInfo.st_ino, "openat_etc_metadata_matches");
    int fd = directory >= 0 ? openat(directory, "localtime", O_RDONLY) : -1;
    check(fd >= 0 && fstat(fd, &atInfo) == 0 && fileInfo.st_ino == atInfo.st_ino,
        "openat_etc_reads_configured_tzif");
    if (fd >= 0) close(fd);
    if (directory >= 0) close(directory);
    for (size_t size = 0; size <= 2; size++) {
        memset(buffer, 0x7f, sizeof buffer);
        check(readlink("/etc/localtime", buffer, size) == (ssize_t)size,
            "readlink_small_buffer_is_truncated_without_nul");
    }
    memset(buffer, 0x7f, sizeof buffer);
    check(readlink("/etc/localtime", buffer, 4) == 4 && buffer[4] == 0x7f,
        "readlink_does_not_write_past_buffer");
    errno = 0;
    check(open("/etc/localtime", O_RDONLY | O_NOFOLLOW) < 0 && errno == ELOOP,
        "open_nofollow_preserves_symlink_error");
    errno = 0;
    check(open("/etc/localtime", O_WRONLY) < 0 && errno == EROFS,
        "write_open_is_denied_without_touching_system_file");
    errno = 0;
    check(fopen("/etc/localtime", "r+") == NULL && errno == EROFS,
        "write_fopen_is_denied_without_touching_system_file");
    fd = open_nocancel("/etc/localtime", O_RDONLY);
    check(fd >= 0 && fstat(fd, &atInfo) == 0 && fileInfo.st_ino == atInfo.st_ino,
        "nocancel_open_matches_target");
    if (fd >= 0) close(fd);
    fd = openat_nocancel(AT_FDCWD, "/etc/localtime", O_RDONLY);
    check(fd >= 0 && fstat(fd, &atInfo) == 0 && fileInfo.st_ino == atInfo.st_ino,
        "nocancel_openat_matches_target");
    if (fd >= 0) close(fd);
    FILE *stream = fopen_legacy("/etc/localtime", "rb");
    char header[4] = {0};
    check(stream && fread(header, 1, 4, stream) == 4 && memcmp(header, "TZif", 4) == 0,
        "legacy_fopen_matches_target");
    if (stream) fclose(stream);
    char savedZone[128];
    snprintf(savedZone, sizeof savedZone, "%s", zone);
    const char *oldTZ = getenv("TZ");
    check(oldTZ && strcmp(oldTZ, zone) == 0, "timezone_initial_environment");
    unsetenv("TZ");
    check(getenv("TZ") == NULL, "timezone_unset_preserves_posix_semantics");
    tzset();
    time_t now = time(NULL);
    struct tm parts;
    if (!localtime_r(&now, &parts)) return 2;
    printf("timezone_after_unset=env:%s offset:%ld name:%s\n", getenv("TZ") ?: "NULL",
        parts.tm_gmtoff, parts.tm_zone);
    /* tzset() may materialize the configured TZ from the virtual localtime.
     * Both NULL and the restored configured value preserve POSIX semantics;
     * the observable local time must never fall back to the system timezone. */
    check((!getenv("TZ") || strcmp(getenv("TZ"), savedZone) == 0) && parts.tm_gmtoff == expectedOffset,
        "unset_tz_then_tzset_uses_virtual_localtime");
    dictionary("preference_dictionary_locale", CFPreferencesCopyMultiple(NULL,
        kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    dictionary("container_dictionary", _CFPreferencesCopyMultipleWithContainer(NULL,
        kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, NULL));
    CFTypeRef locale = _CFPreferencesCopyValueWithContainer(CFSTR("AppleLocale"),
        kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, NULL);
    char localeName[64] = {0};
    if (locale) { CFStringGetCString(locale, localeName, sizeof localeName, kCFStringEncodingUTF8); CFRelease(locale); }
    check(strcmp(localeName, "ja_JP") == 0, "container_preference_locale");
    CFArrayRef keys = CFPreferencesCopyKeyList(kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    check(keys && CFArrayContainsValue(keys, CFRangeMake(0, CFArrayGetCount(keys)), CFSTR("AppleLanguages")),
        "preference_keylist_includes_languages");
    if (keys) CFRelease(keys);
    printf("COMPLETE=%d\n", checks);
    return failures || fflush(stdout) != 0 ? 1 : 0;
}
