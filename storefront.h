#pragma once
#include <string.h>

// Apple storefront identifiers for Dolos region presets.
typedef struct {
    const char *region;
    const char *country;
    const char *identifier;
} DolosStorefront;

static inline const DolosStorefront *dolos_storefront(const char *code) {
    static const DolosStorefront stores[] = {
        {"US", "USA", "143441"}, {"CN", "CHN", "143465"},
        {"SG", "SGP", "143464"}, {"JP", "JPN", "143462"},
        {"HK", "HKG", "143463"}, {"KR", "KOR", "143466"},
        {"AU", "AUS", "143460"}, {"GB", "GBR", "143444"},
        {"DE", "DEU", "143443"}, {"FR", "FRA", "143442"},
        {"CA", "CAN", "143455"}, {"TW", "TWN", "143470"},
    };
    if (!code) return NULL;
    for (size_t i = 0; i < sizeof(stores) / sizeof(stores[0]); ++i) {
        if (!strcmp(code, stores[i].region) || !strcmp(code, stores[i].country))
            return &stores[i];
    }
    return NULL;
}
