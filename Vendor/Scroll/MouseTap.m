// Modified for Mori: pass trackpads through, invert both axes for everything else.
// This file is part of Scroll Reverser <https://pilotmoon.com/scrollreverser/>
// Licensed under Apache License v2.0 <http://www.apache.org/licenses/LICENSE-2.0>

#import "MouseTap.h"
#import "CoreFoundation/CoreFoundation.h"
#import "ScrollSource.h"

static NSString *const kKeyActive=@"active";

// The tap's state, for the callback. Private to this file.
@interface MouseTap () {
@public
    ScrollSourceIdentifier *_sourceIdentifier;
}
@property CFMachPortRef activeTapPort;
@property CFRunLoopSourceRef activeTapSource;
@end


static CGEventRef _callback(CGEventTapProxy proxy,
                           CGEventType type,
                           CGEventRef eventRef,
                           void *userInfo)
{
    @autoreleasepool
    {
        MouseTap *const tap=(__bridge MouseTap *)userInfo;
        // Tap-disabled notifications are control messages, not NSEvents. Converting
        // them first throws an exception and prevents the tap from recovering.
        if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
            [tap enableTap];
            return eventRef;
        }
        if (!eventRef || type != kCGEventScrollWheel) {
            return eventRef;
        }
        IOHIDEventRef const ioHidEventRef=CGEventCopyIOHIDEvent(eventRef);
        if ([tap->_sourceIdentifier isTrackpadEvent:ioHidEventRef]) {
            if (ioHidEventRef) CFRelease(ioHidEventRef);
            return eventRef;
        }

        // is continuous (magic mouse and magic trackpad scrolling is continuous)
        const BOOL continuous=!!CGEventGetIntegerValueField(eventRef, kCGScrollWheelEventIsContinuous);

        // get the scrolling deltas
        const int64_t axis1=CGEventGetIntegerValueField(eventRef, kCGScrollWheelEventDeltaAxis1);
        const int64_t axis2=CGEventGetIntegerValueField(eventRef, kCGScrollWheelEventDeltaAxis2);
        const int64_t point_axis1=CGEventGetIntegerValueField(eventRef, kCGScrollWheelEventPointDeltaAxis1);
        const int64_t point_axis2=CGEventGetIntegerValueField(eventRef, kCGScrollWheelEventPointDeltaAxis2);
        const double fixedpt_axis1=CGEventGetDoubleValueField(eventRef, kCGScrollWheelEventFixedPtDeltaAxis1);
        const double fixedpt_axis2=CGEventGetDoubleValueField(eventRef, kCGScrollWheelEventFixedPtDeltaAxis2);
        IOHIDFloat iohid_axis1=0;
        IOHIDFloat iohid_axis2=0;
        if (ioHidEventRef) {
            iohid_axis1=IOHIDEventGetFloatValue(ioHidEventRef, kIOHIDEventFieldScrollY);
            iohid_axis2=IOHIDEventGetFloatValue(ioHidEventRef, kIOHIDEventFieldScrollX);
        }

        // Invert the delivered delta, independent of macOS Natural Scrolling.
        const NSInteger stepsize = continuous ? 0 : MIN(30, MAX(0, tap.wheelStep));
        /* Even a step size of 1 is applied, as in 1.x: setting the line delta makes macOS recompute the point
         deltas from it, so each step scrolls one whole line rather than macOS's accelerated amount.
         (shift+scroll with a wheel mouse arrives here already converted to horizontal) */
        const BOOL vDiscreteAdjust=stepsize>0&&llabs(axis1)==1;
        const BOOL hDiscreteAdjust=stepsize>0&&llabs(axis2)==1;
        const NSInteger vmul = vDiscreteAdjust ? -stepsize : -1;
        const NSInteger hmul = hDiscreteAdjust ? -stepsize : -1;

        /* Do the actual reversing. It's worth noting we have to set the point values second, or we lose smooth scrolling.
         This is because setting DeltaAxis causes macos to internally modify PointDeltaAxis (8x multiplier on DeltaAxis
         value) and FixedPtDeltaAxis (1x multiplier). */
        CGEventSetIntegerValueField(eventRef, kCGScrollWheelEventDeltaAxis1, axis1*vmul);
        if (!vDiscreteAdjust) { // vertical - only set these if not doing discrete adjust
            CGEventSetDoubleValueField(eventRef, kCGScrollWheelEventFixedPtDeltaAxis1, fixedpt_axis1*vmul);
            CGEventSetIntegerValueField(eventRef, kCGScrollWheelEventPointDeltaAxis1, point_axis1*vmul);
            if (ioHidEventRef) {
                IOHIDEventSetFloatValue(ioHidEventRef, kIOHIDEventFieldScrollY, iohid_axis1*vmul);
            }
        }
        CGEventSetIntegerValueField(eventRef, kCGScrollWheelEventDeltaAxis2, axis2*hmul);
        if (!hDiscreteAdjust) { // horizontal - only set these if not doing discrete adjust
            CGEventSetDoubleValueField(eventRef, kCGScrollWheelEventFixedPtDeltaAxis2, fixedpt_axis2*hmul);
            CGEventSetIntegerValueField(eventRef, kCGScrollWheelEventPointDeltaAxis2, point_axis2*hmul);
            if (ioHidEventRef) {
                IOHIDEventSetFloatValue(ioHidEventRef, kIOHIDEventFieldScrollX, iohid_axis2*hmul);
            }
        }

        if (ioHidEventRef) {
            CFRelease(ioHidEventRef);
        }
    }

    return eventRef;
}

@implementation MouseTap

- (instancetype)init
{
    self=[super init];
    if (self) {
        _sourceIdentifier=[[ScrollSourceIdentifier alloc] init];
        _wheelStep=3;
    }
    return self;
}

- (void)setActive:(BOOL)state
{
    if (state) {
        [self start];
    }
    else {
        [self stop];
    }
}

- (BOOL)isActive
{
    return self.activeTapSource&&self.activeTapPort;
}

- (void)start
{
    if([self isActive])
        return;

    [self willChangeValueForKey:kKeyActive];
    [self createTap];
    [self didChangeValueForKey:kKeyActive];
}

- (void)stop
{
    [self willChangeValueForKey:kKeyActive];
    [self destroyTap];
    [self didChangeValueForKey:kKeyActive];
}

- (void)createTap
{
    // active tap, for modifying scroll events
    // this one requires user privacy permissions
    self.activeTapPort=(CFMachPortRef)CGEventTapCreate(kCGSessionEventTap,
                                           kCGTailAppendEventTap,
                                           kCGEventTapOptionDefault,
                                           NSEventMaskScrollWheel,
                                           _callback,
                                           (__bridge void *)(self));

    // now create the source and add to run loop
    if (self.activeTapPort) {
        self.activeTapSource = (CFRunLoopSourceRef)CFMachPortCreateRunLoopSource(kCFAllocatorDefault, self.activeTapPort, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), self.activeTapSource, kCFRunLoopCommonModes);
    }
    else {
        [self destroyTap];
    }

}

- (void)destroyTap
{
    if (self.activeTapSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), self.activeTapSource, kCFRunLoopCommonModes);
        CFRelease(self.activeTapSource);
        self.activeTapSource=nil;
    }

    if (self.activeTapPort) {
        CFMachPortInvalidate(self.activeTapPort);
        CFRelease(self.activeTapPort);
        self.activeTapPort=nil;
    }

}

// called to re-enable the tap if it has become disabled for some reason
- (void)enableTap
{
    if (self.activeTapPort&&!CGEventTapIsEnabled(self.activeTapPort)) {
        CGEventTapEnable(self.activeTapPort, YES);
    }
}


@end
