// Modified for Mori: retain only the input type, without app, device or history records.
// This file is part of Scroll Reverser <https://pilotmoon.com/scrollreverser/>
// Licensed under Apache License v2.0 <http://www.apache.org/licenses/LICENSE-2.0>

#import "ScrollSource.h"
#import <IOKit/IOKitLib.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <IOKit/hidsystem/IOHIDServiceClient.h>

static CFStringRef const accelerationKey = CFSTR("HIDScrollAccelerationType");

static BOOL trackpadDriver(io_service_t service) {
    const char *driver = "AppleMultitouchTrackpadHIDEventDriver";
    if (IOObjectConformsTo(service, driver)) return YES;
    io_registry_entry_t parent = 0;
    if (IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) != KERN_SUCCESS) return NO;
    BOOL match = IOObjectConformsTo(parent, driver);
    IOObjectRelease(parent);
    return match;
}

static NSNumber *classify(IOHIDEventSenderID sender) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender));
    if (service) {
        id acceleration = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, accelerationKey, kCFAllocatorDefault, 0));
        BOOL trackpad = [acceleration isEqual:@"HIDTrackpadScrollAcceleration"] || trackpadDriver(service);
        IOObjectRelease(service);
        return @(trackpad);
    }

    // Universal Control mirrors devices in the HID event system outside IORegistry.
    static IOHIDEventSystemClientRef client;
    if (!client) client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault);
    if (!client) return nil;
    NSArray *services = CFBridgingRelease(IOHIDEventSystemClientCopyServices(client));
    for (id obj in services) {
        IOHIDServiceClientRef remote = (__bridge IOHIDServiceClientRef)obj;
        if (![(__bridge NSNumber *)IOHIDServiceClientGetRegistryID(remote) isEqual:@(sender)]) continue;
        id acceleration = CFBridgingRelease(IOHIDServiceClientCopyProperty(remote, accelerationKey));
        return @([acceleration isEqual:@"HIDTrackpadScrollAcceleration"]);
    }
    return nil;
}

@implementation ScrollSourceIdentifier {
    NSCache<NSNumber *, NSNumber *> *_trackpad;
    NSCache<NSNumber *, NSNumber *> *_retry;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _trackpad = [NSCache new];
        _retry = [NSCache new];
        _trackpad.countLimit = _retry.countLimit = 64;
    }
    return self;
}

- (BOOL)isTrackpadEvent:(IOHIDEventRef)event {
    return event && [self isTrackpadSender:IOHIDEventGetSenderID(event)];
}

- (BOOL)isTrackpadSender:(IOHIDEventSenderID)senderID {
    if (!senderID) return NO;
    NSNumber *key = @(senderID);
    NSNumber *result = [_trackpad objectForKey:key];
    if (result) return result.boolValue;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now < [_retry objectForKey:key].doubleValue) return NO;
    result = classify(senderID);
    if (result) {
        [_trackpad setObject:result forKey:key];
        [_retry removeObjectForKey:key];
    } else {
        // The first event can precede registration of a new virtual service.
        [_retry setObject:@(now + 0.25) forKey:key];
    }
    return result.boolValue;
}
@end
