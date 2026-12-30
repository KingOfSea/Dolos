#pragma once
#include "storefront.h"

#include <ctype.h>
#include <libproc.h>
#include <stdio.h>
#include <string.h>

// AppleLocale takes precedence over the first BCP 47 language. POSIX uses
// language[_REGION], without the script, variants or Unicode extensions.
static inline int dolos_posix_locale(const char *locale, const char *languages,
                                    char *out, size_t capacity)
{
    const char *id = (locale && *locale) ? locale : languages;
    if (!id || !*id) return 0;
    size_t n = strcspn(id, "-_,.");
    if (n < 2 || n > 3) return 0;
    char base[8] = {0};
    for (size_t i = 0; i < n; i++) {
        unsigned char c = id[i];
        if (!isalpha(c)) return 0;
        base[i] = (char)tolower(c);
    }
    const char *p = id + n;
    if (*p == '-' || *p == '_') {
        p++;
        size_t len = strcspn(p, "-_,.");
        if (len == 4 && (p[len] == '-' || p[len] == '_')) {
            p += len + 1;
            len = strcspn(p, "-_,.");
        }
        if ((len == 2 && strspn(p, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz") == 2) ||
            (len == 3 && strspn(p, "0123456789") == 3)) {
            base[n++] = '_';
            for (size_t i = 0; i < len; i++) base[n++] = (char)toupper((unsigned char)p[i]);
        }
    }
    int written = snprintf(out, capacity, "%s.UTF-8", base);
    return written > 0 && (size_t)written < capacity;
}
