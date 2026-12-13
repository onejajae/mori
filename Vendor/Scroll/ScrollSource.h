// Modified for Mori: classify trackpads only. No device profiles.
// This file is part of Scroll Reverser <https://pilotmoon.com/scrollreverser/>
// Licensed under Apache License v2.0 <http://www.apache.org/licenses/LICENSE-2.0>

#import <Foundation/Foundation.h>
#import "IOKitSPI.h"

NS_ASSUME_NONNULL_BEGIN
@interface ScrollSourceIdentifier : NSObject
- (BOOL)isTrackpadEvent:(nullable IOHIDEventRef)event;
- (BOOL)isTrackpadSender:(IOHIDEventSenderID)senderID;
@end
NS_ASSUME_NONNULL_END
