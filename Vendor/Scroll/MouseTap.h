// Modified for Mori: a single wheel step for all non-trackpad input.
// This file is part of Scroll Reverser <https://pilotmoon.com/scrollreverser/>
// Licensed under Apache License v2.0 <http://www.apache.org/licenses/LICENSE-2.0>

#import <Foundation/Foundation.h>

@interface MouseTap : NSObject
@property (getter=isActive) BOOL active;
@property (nonatomic) NSInteger wheelStep; // 0 preserves system acceleration
- (void)enableTap;
@end
