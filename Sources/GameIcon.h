// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
// Reads a game's icon out of its installer, without unpacking it or going online.
#import <Cocoa/Cocoa.h>

@interface GameIcon : NSOperation {
    NSString *_file, *_gameID, *_rootID;
    NSImage *_image;
    id _target;
    SEL _action;
    NSTask *_task;
    NSString *_temp;
}
@property (readonly) NSString *file, *gameID, *rootID; // rootID: the game a DLC belongs to (.exe only)
@property (readonly) NSImage *image;                   // nil if none was found
// Calls action on the main thread with this object when done.
- (id)initWithFile:(NSString *)file target:(id)target action:(SEL)action;
@end
