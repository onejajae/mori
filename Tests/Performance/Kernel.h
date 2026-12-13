#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Read-only test fixture. The last two slots are fan RPM and maximum RPM.
typedef struct {
    uint32_t key;
    uint32_t size;   // 4 = SMC float, 0 = key reported absent by the probe
    float replay;
} BenchKey;
typedef struct {
    double mean, rpm, maximum;
    uint32_t valid, errors;
} BenchResult;

// A null connection runs the same reduction on a recorded frame.
void bench_c(uint32_t, const BenchKey *, uint32_t, BenchResult *);
void bench_cpp(uint32_t, const BenchKey *, uint32_t, BenchResult *);
void bench_rust(uint32_t, const BenchKey *, uint32_t, BenchResult *);

// Raw Mach ticks, including UInt32 wraparound. Benchmarks only use nonempty groups.
typedef struct {
    uint32_t group, oldBusy, oldIdle, busy, idle;
} BenchTicks;
typedef struct {
    double total, efficiency, superCore;
} BenchUsage;
BenchUsage usage_c(const BenchTicks *, uint32_t);
BenchUsage usage_cpp(const BenchTicks *, uint32_t);
BenchUsage usage_rust(const BenchTicks *, uint32_t);
#ifdef __cplusplus
}
#endif
