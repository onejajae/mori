// Exercise the actual callback using local CGEvents. No events are posted to the desktop.
#import "MouseTap.m"
#import <IOKit/IOKitLib.h>
static int checks, failures;
static void verify(BOOL passed, NSString *name) {
    if (!passed) { NSLog(@"FAIL %@", name); failures++; return; }
    checks++;
}

@interface TestSource : ScrollSourceIdentifier
@property BOOL trackpad;
@end
@implementation TestSource
- (BOOL)isTrackpadEvent:(IOHIDEventRef)event { return self.trackpad; }
@end

// Compare the real sender lookup with the HID drivers present on this Mac.
static void testServices(ScrollSourceIdentifier *source) {
    io_iterator_t iterator;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDEventService"), &iterator) != KERN_SUCCESS) return;
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        id acceleration = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, CFSTR("HIDScrollAccelerationType"), kCFAllocatorDefault,0));
        uint64_t sender = 0;
        if (IORegistryEntryGetRegistryEntryID(service, &sender) == KERN_SUCCESS) {
            if ([acceleration isEqual:@"HIDTrackpadScrollAcceleration"]) {
                verify([source isTrackpadSender:sender], @"trackpad driver");
                verify([source isTrackpadSender:sender], @"cached trackpad");
                puts("Matched trackpad service");
            } else if ([acceleration isEqual:@"HIDMouseScrollAcceleration"]) {
                verify(![source isTrackpadSender:sender], @"mouse driver");
                puts("Matched mouse service");
            }
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
}

int main(void) {
    @autoreleasepool {
        MouseTap *tap = [MouseTap new];
        testServices(tap->_sourceIdentifier);
        void *context = (__bridge void *)tap;
        CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 2, 1, -1);
        _callback(NULL,kCGEventScrollWheel,wheel,context);
        verify(CGEventGetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis1)==-3,@"unidentified wheel reversed");
        verify(CGEventGetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis2)==3,@"horizontal reversed");

        TestSource *source = [TestSource new];
        tap->_sourceIdentifier = source;
        for (int isPad=0;isPad<=1;isPad++) {
            source.trackpad = isPad;
            for (int step=0;step<=5;step+=5) {
                tap.wheelStep=step;
                CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis1,-1);
                CGEventSetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis2,1);
                _callback(NULL,kCGEventScrollWheel,wheel,context);
                int multiplier = isPad ? 1 : -MAX(step,1);
                verify(CGEventGetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis1)==-multiplier,@"vertical wheel rule");
                verify(CGEventGetIntegerValueField(wheel,kCGScrollWheelEventDeltaAxis2)==multiplier,@"horizontal wheel rule");
            }
            CGEventRef smooth = CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,2,23,-11);
            CGEventSetIntegerValueField(smooth,kCGScrollWheelEventIsContinuous,1);
            CGEventSetIntegerValueField(smooth,kCGScrollWheelEventPointDeltaAxis1,23);
            CGEventSetIntegerValueField(smooth,kCGScrollWheelEventPointDeltaAxis2,-11);
            CGEventSetDoubleValueField(smooth,kCGScrollWheelEventFixedPtDeltaAxis1,2.25);
            _callback(NULL,kCGEventScrollWheel,smooth,context);
            verify(CGEventGetIntegerValueField(smooth,kCGScrollWheelEventPointDeltaAxis1)==(isPad?23:-23),@"smooth vertical rule");
            verify(CGEventGetIntegerValueField(smooth,kCGScrollWheelEventPointDeltaAxis2)==(isPad?-11:11),@"smooth horizontal rule");
            verify(CGEventGetDoubleValueField(smooth,kCGScrollWheelEventFixedPtDeltaAxis1)==(isPad?2.25:-2.25),@"fractional wheel rule");
            CFRelease(smooth);
        }
        CFRelease(wheel);
        printf("scroll — %d passed, %d failed\n", checks, failures);
    }
    return failures ? 1 : 0;
}
