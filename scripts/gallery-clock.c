// Render gallery only (scripts/render-gallery.sh). Loaded with DYLD_INSERT_LIBRARIES into an unsandboxed, ad-hoc
// signed copy of Eave so renders are deterministic: wall-clock reads are shifted by EAVE_GALLERY_CLOCK_OFFSET
// seconds, and NSFullUserName returns a synthetic name. Monotonic clocks are untouched. Never shipped.
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/time.h>
#include <time.h>

#define INTERPOSE(replacement, original) \
    __attribute__((used)) static const struct { const void *replacement; const void *original; } \
    interpose_##original __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(uintptr_t)&replacement, (const void *)(uintptr_t)&original };

extern CFStringRef NSFullUserName(void);

static int64_t offset_seconds;

__attribute__((constructor)) static void load_offset(void) {
    const char *value = getenv("EAVE_GALLERY_CLOCK_OFFSET");
    offset_seconds = value ? strtoll(value, NULL, 10) : 0;
}

static int gallery_clock_gettime(clockid_t clock, struct timespec *time) {
    int result = clock_gettime(clock, time);
    if (result == 0 && clock == CLOCK_REALTIME && time) time->tv_sec += offset_seconds;
    return result;
}

static uint64_t gallery_clock_gettime_nsec_np(clockid_t clock) {
    uint64_t value = clock_gettime_nsec_np(clock);
    return clock == CLOCK_REALTIME && value ? value + (uint64_t)(offset_seconds * 1000000000LL) : value;
}

static int gallery_gettimeofday(struct timeval *restrict time, void *restrict zone) {
    int result = gettimeofday(time, zone);
    if (result == 0 && time) time->tv_sec += offset_seconds;
    return result;
}

static time_t gallery_time(time_t *out) {
    time_t value = time(NULL) + offset_seconds;
    if (out) *out = value;
    return value;
}

static CFStringRef gallery_NSFullUserName(void) { return CFSTR("Alex Rivera"); }

INTERPOSE(gallery_clock_gettime, clock_gettime)
INTERPOSE(gallery_clock_gettime_nsec_np, clock_gettime_nsec_np)
INTERPOSE(gallery_gettimeofday, gettimeofday)
INTERPOSE(gallery_time, time)
INTERPOSE(gallery_NSFullUserName, NSFullUserName)
