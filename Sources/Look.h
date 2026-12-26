// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
// The purple glass look. Uses the system's Liquid Glass where there is one (macOS 26), else draws something close.
#import <Cocoa/Cocoa.h>

NSColor *White(CGFloat alpha);
NSColor *Neon(void);  // the pink of buttons, progress and highlights
NSTextField *Label(NSRect frame, CGFloat size, BOOL bold);
// A pane of glass with `content` filling it.
NSView *GlassPane(NSRect frame, CGFloat radius, NSView *content);
void UseDarkControls(NSWindow *window);

@interface Backdrop : NSView { NSBitmapImageRep *_picture; } // the window's background
@end

@interface GlassButton : NSButton
@property (assign) BOOL prominent;
+ (GlassButton *)buttonWithFrame:(NSRect)frame title:(NSString *)title target:(id)target action:(SEL)action;
@end

@interface GlassPopUp : NSPopUpButton
@end

@interface GlassBar : NSView { double _value; NSTimer *_timer; CGFloat _phase; }
@property (assign) double value; // < 0: busy, no known end
@end
