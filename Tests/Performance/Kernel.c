// Compile this same kernel in C and C++ mode to control for algorithm changes.
#include "Kernel.h"
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <string.h>

#ifdef __cplusplus
#define ENTRY bench_cpp
#else
#define ENTRY bench_c
#endif

void ENTRY(uint32_t conn, const BenchKey *keys, uint32_t n, BenchResult *out) {
    BenchResult result = {0, 0, 0, 0, 0};
    if (n < 3) { result.errors = 1; *out = result; return; }
    for (uint32_t i = 0; i < n; ++i) {
        const BenchKey k = keys[i];
        float value = k.replay;
        if (conn) {
            // Verified against the app's SMCKeyData_t at startup. Read data (5)
            // for known keys, query metadata (9) for misses just as the app does.
            uint8_t request[80] = {0}, reply[80] = {0};
            memcpy(request, &k.key, 4);
            memcpy(request + 28, &k.size, 4);
            request[42] = k.size ? 5 : 9;
            size_t len = sizeof(reply);
            if (IOConnectCallStructMethod(conn, 2, request, sizeof(request), reply, &len)
                || len != sizeof(reply) || reply[40] != (k.size ? 0 : 0x84)) {
                ++result.errors;
                continue;
            }
            memcpy(&value, reply + 48, 4);
        }
        if (!k.size) continue;
        if (i == n-2) result.rpm = value;
        else if (i == n-1) result.maximum = value;
        else if (value > 1 && value < 128) {
            result.mean += value;
            ++result.valid;
        }
    }
    if (result.valid) result.mean /= result.valid;
    *out = result;
}

#ifdef __cplusplus
#define USAGE usage_cpp
#else
#define USAGE usage_c
#endif

static double percent(uint64_t active, uint64_t ticks) {
    return ticks ? 100.0 * active / ticks : -1.0;
}

BenchUsage USAGE(const BenchTicks *rows, uint32_t count) {
    uint64_t busy[2] = {0}, ticks[2] = {0};
    for (uint32_t i = 0; i < count; ++i) {
        const BenchTicks r = rows[i];
        const unsigned group = r.group != 0;
        const uint64_t active = r.busy - r.oldBusy;
        busy[group] += active;
        ticks[group] += active + (uint32_t)(r.idle - r.oldIdle);
    }
    BenchUsage result = {percent(busy[0]+busy[1], ticks[0]+ticks[1]),
                         percent(busy[0], ticks[0]), percent(busy[1], ticks[1])};
    return result;
}
