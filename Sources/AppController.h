// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import <Cocoa/Cocoa.h>
#import "Unpacker.h"

@class JobRow, DropPanel, GlassButton;

@interface AppController : NSObject <NSApplicationDelegate, NSWindowDelegate, UnpackerDelegate> {
    NSWindow *_window;
    DropPanel *_drop;
    NSTextField *_empty;
    NSMutableDictionary *_icons; // by GOG game id
    NSOperationQueue *_iconQueue;
    NSPopUpButton *_where;
    NSView *_list;
    NSTextField *_summary;
    GlassButton *_clear, *_stop, *_extract;
    NSMutableArray *_rows;
    JobRow *_current;
    id _activity; // keeps macOS from napping or sleeping during a batch
    NSUInteger _searching;
    BOOL _quitting, _remembered;
    ConflictChoice _batchChoice;
}
- (void)addPaths:(NSArray *)paths;
- (void)chooseFiles:(id)sender;
- (void)extract:(id)sender;
@end
