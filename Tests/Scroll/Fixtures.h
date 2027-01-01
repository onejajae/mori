#include "Bridge.h"

// In-memory scroll reports only. No virtual device or session-wide input.
CFTypeRef _Nullable IOHIDEventCreateScrollEvent(CFAllocatorRef _Nullable, uint64_t,
                                                double, double, double, uint32_t) CF_RETURNS_RETAINED;
void IOHIDEventSetSenderID(CFTypeRef _Nonnull, uint64_t);
