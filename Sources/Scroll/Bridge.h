#pragma once
#import <ApplicationServices/ApplicationServices.h>
#import <Foundation/Foundation.h>

// The macOS SDK exports these HID entry points without public Swift bindings.
// Keep this arm64 ABI boundary optional so the rest of Mori can still launch
// if a future system removes one of the functions.
CFTypeRef _Nullable CGEventCopyIOHIDEvent(CGEventRef _Nonnull) CF_RETURNS_RETAINED __attribute__((weak_import));
uint64_t IOHIDEventGetSenderID(CFTypeRef _Nonnull) __attribute__((weak_import));
double IOHIDEventGetFloatValue(CFTypeRef _Nonnull, uint32_t) __attribute__((weak_import));
void IOHIDEventSetFloatValue(CFTypeRef _Nonnull, uint32_t, double) __attribute__((weak_import));

static inline bool MoriHasScrollHID(void) {
    return CGEventCopyIOHIDEvent && IOHIDEventGetSenderID && IOHIDEventGetFloatValue && IOHIDEventSetFloatValue;
}

// The SDK exposes this accessibility option as a mutable C global. Keep the
// option and its CF dictionary together on the Objective-C side of the bridge.
static inline void MoriRequestAccessibilityAccess(void) {
    NSDictionary *options = @{ (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES };
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}
