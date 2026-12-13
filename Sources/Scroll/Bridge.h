#import <Cocoa/Cocoa.h>
#import "IOKitSPI.h"
#import "CoreGraphicsSPI.h"
#import "MouseTap.h"
#import "ScrollSource.h"

// The SDK exposes this accessibility option as a mutable C global. Keep the
// option and its CF dictionary together on the Objective-C side of the bridge.
static inline void MoriRequestAccessibilityAccess(void) {
    NSDictionary *options = @{ (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES };
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}
