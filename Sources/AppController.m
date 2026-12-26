// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import "AppController.h"
#import "Batch.h"
#import "GameIcon.h"
#import "Look.h"

static NSString *const kFolderKey = @"DestinationFolder"; // absent: same folder as the installer
enum { kRowHeight = 68, kMargin = 20, kTextX = 74 };

#pragma mark Small views

@interface FlippedView : NSView
@end
@implementation FlippedView
- (BOOL)isFlipped { return YES; }
@end

// A game's icon; until it's known, a tile with the first letter.
@interface IconView : NSView { NSImage *_image; NSString *_letter; }
@property (retain) NSImage *image;
@property (copy) NSString *letter;
@end
@implementation IconView
@synthesize letter = _letter;
- (NSImage *)image { return _image; }
- (void)setImage:(NSImage *)i { [i retain]; [_image release]; _image = i; [self setNeedsDisplay:YES]; }
- (void)dealloc { [_image release]; [_letter release]; [super dealloc]; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    if (_image) {
        [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
        [_image drawInRect:b fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
        return;
    }
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 2, 2) xRadius:11 yRadius:11];
    [White(0.14) set]; [p fill];
    [White(0.3) set]; [p stroke];
    NSDictionary *a = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:20], NSFontAttributeName, White(0.8), NSForegroundColorAttributeName, nil];
    NSSize z = [_letter sizeWithAttributes:a];
    [_letter drawAtPoint:NSMakePoint((b.size.width - z.width) / 2, (b.size.height - z.height) / 2) withAttributes:a];
}
@end

#pragma mark Drop area

@interface DropPanel : NSView { BOOL _hot; }
@property (assign) BOOL hot;
@end
@implementation DropPanel
- (BOOL)hot { return _hot; }
- (void)setHot:(BOOL)hot { _hot = hot; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 8, 8) xRadius:15 yRadius:15];
    CGFloat dash[2] = { 6, 5 };
    if (_hot) { [[Neon() colorWithAlphaComponent:0.25] set]; [p fill]; }
    [p setLineDash:dash count:2 phase:0];
    [p setLineWidth:_hot ? 2.5 : 1.2];
    [(_hot ? Neon() : White(0.4)) set];
    [p stroke];
}
@end

// Installers can be dropped anywhere on the window.
@interface RootView : Backdrop { AppController *_owner; DropPanel *_panel; }
@property (assign) AppController *owner;
@property (assign) DropPanel *panel;
@end
@implementation RootView
@synthesize owner = _owner, panel = _panel;
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame]))
        [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    return self;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)s { [_panel setHot:YES]; return NSDragOperationCopy; }
- (void)draggingExited:(id<NSDraggingInfo>)s { [_panel setHot:NO]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)s {
    [_panel setHot:NO];
    NSArray *files = [[s draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    // Let the drag finish first, so Finder isn't blocked while folders are searched.
    [_owner performSelector:@selector(addPaths:) withObject:files afterDelay:0];
    return YES;
}
@end

#pragma mark One installer in the list

typedef enum { JobWaiting, JobRunning, JobDone, JobFailed, JobStopped } JobState;

@interface JobRow : NSView {
    NSString *_file, *_folder, *_resultPath, *_logPath;
    Unpacker *_unpacker;
    JobState _state;
    BOOL _waited, _queued;
    NSTextField *_title, *_status;
    GlassBar *_bar;
    GlassButton *_button;
    IconView *_icon;
    GameIcon *_search;
    NSString *_gameID, *_rootID;
}
@property (readonly) IconView *icon;
@property (retain) GameIcon *search;             // looking for the game's icon
@property (copy) NSString *gameID, *rootID;
@property (readonly) NSString *file;
@property (copy) NSString *folder;               // where to; set when it's queued
@property (copy) NSString *resultPath, *logPath;
@property (retain) Unpacker *unpacker;
@property (readonly) JobState state;
@property (assign) BOOL queued; // the user clicked Extract; until then it only sits in the list
@property (assign) BOOL waited; // a DLC that was put off until its game is there
- (id)initWithFile:(NSString *)file width:(CGFloat)width target:(id)target;
- (void)setState:(JobState)state text:(NSString *)text;
- (void)setText:(NSString *)text progress:(double)fraction;
@end

@implementation JobRow
@synthesize icon = _icon, search = _search, gameID = _gameID, rootID = _rootID;
@synthesize file = _file, folder = _folder, resultPath = _resultPath, logPath = _logPath, unpacker = _unpacker, state = _state, waited = _waited, queued = _queued;

- (id)initWithFile:(NSString *)file width:(CGFloat)w target:(id)target {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, w, kRowHeight)])) {
        _file = [file copy];
        [self setAutoresizingMask:NSViewWidthSizable];
        _icon = [[[IconView alloc] initWithFrame:NSMakeRect(16, 10, 48, 48)] autorelease];
        NSString *name = [file lastPathComponent];
        if ([[name lowercaseString] hasPrefix:@"setup_"] && [name length] > 6) name = [name substringFromIndex:6];
        [_icon setLetter:[[name substringToIndex:1] uppercaseString]];
        [self addSubview:_icon];
        _title = Label(NSMakeRect(kTextX - 2, 38, w - kTextX - 144, 18), 13, YES);
        [_title setStringValue:[file lastPathComponent]];
        [_title setToolTip:file];
        _status = Label(NSMakeRect(kTextX - 2, 9, w - kTextX - 144, 15), 11, NO);
        [[_status cell] setLineBreakMode:NSLineBreakByTruncatingTail];
        _bar = [[[GlassBar alloc] initWithFrame:NSMakeRect(kTextX, 28, w - kTextX - 148, 6)] autorelease];
        _button = [GlassButton buttonWithFrame:NSMakeRect(w - 130, 20, 114, 28) title:@"" target:target action:@selector(rowAction:)];
        [_title setAutoresizingMask:NSViewWidthSizable];
        [_status setAutoresizingMask:NSViewWidthSizable];
        [_bar setAutoresizingMask:NSViewWidthSizable];
        [_button setAutoresizingMask:NSViewMinXMargin];
        [self addSubview:_title]; [self addSubview:_status]; [self addSubview:_bar]; [self addSubview:_button];
        [self setState:JobWaiting text:@"Ready"];
    }
    return self;
}
- (void)dealloc {
    [_file release]; [_folder release]; [_resultPath release]; [_logPath release]; [_unpacker release];
    [_search cancel]; [_search release]; [_gameID release]; [_rootID release];
    [super dealloc];
}
- (void)setState:(JobState)state text:(NSString *)text {
    _state = state;
    BOOL running = state == JobRunning;
    [_bar setValue:running ? -1 : 0];
    [_bar setHidden:!running];
    [_status setStringValue:text];
    [_status setToolTip:text];
    [_status setTextColor:state == JobFailed ? [NSColor colorWithCalibratedRed:1 green:0.68 blue:0.74 alpha:1] : White(0.78)];
    NSRect s = [_status frame]; s.origin.y = running ? 9 : 19; [_status setFrame:s];
    [_button setTitle:state == JobWaiting ? @"Remove" : running ? @"Stop" : state == JobDone ? @"Show in Finder"
                     : state == JobFailed ? @"Show Log" : @"Try Again"];
    [_button setEnabled:YES];
}
- (void)setText:(NSString *)text progress:(double)f {
    [_status setStringValue:text];
    [_bar setValue:f];
}
- (void)drawRect:(NSRect)dirty {
    [White(0.13) set];
    NSRectFillUsingOperation(NSMakeRect(kTextX, 0, [self bounds].size.width - kTextX - 16, 1), NSCompositeSourceOver);
}
@end

#pragma mark Controller

@implementation AppController

- (void)dealloc { [_window release]; [_rows release]; [_icons release]; [_iconQueue release]; [super dealloc]; }

- (NSMenuItem *)item:(NSString *)title action:(SEL)action key:(NSString *)key target:(id)target in:(NSMenu *)menu {
    NSMenuItem *i = [menu addItemWithTitle:title action:action keyEquivalent:key];
    [i setTarget:target];
    return i;
}

- (NSMenu *)submenu:(NSString *)title of:(NSMenu *)bar {
    NSMenu *m = [[[NSMenu alloc] initWithTitle:title] autorelease];
    [[bar addItemWithTitle:title action:NULL keyEquivalent:@""] setSubmenu:m];
    return m;
}

- (void)showAbout:(id)sender {
    NSString *address = @"github.com/avalon-biskup/gog-unpacker";
    NSMutableParagraphStyle *centered = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [centered setAlignment:NSCenterTextAlignment];
    NSDictionary *look = [NSDictionary dictionaryWithObjectsAndKeys:[NSURL URLWithString:[@"https://" stringByAppendingString:address]], NSLinkAttributeName,
                          [NSFont systemFontOfSize:11], NSFontAttributeName, centered, NSParagraphStyleAttributeName, nil];
    NSAttributedString *link = [[[NSAttributedString alloc] initWithString:address attributes:look] autorelease];
    [NSApp orderFrontStandardAboutPanelWithOptions:[NSDictionary dictionaryWithObjectsAndKeys:link, @"Credits", @"", @"Version", nil]];
}

- (void)buildMenu {
    NSMenu *bar = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenu *app = [self submenu:@"GOG UNPACKER" of:bar];
    [self item:@"About GOG UNPACKER" action:@selector(showAbout:) key:@"" target:self in:app];
    [app addItem:[NSMenuItem separatorItem]];
    [self item:@"Hide GOG UNPACKER" action:@selector(hide:) key:@"h" target:nil in:app];
    [[self item:@"Hide Others" action:@selector(hideOtherApplications:) key:@"h" target:nil in:app]
        setKeyEquivalentModifierMask:NSCommandKeyMask | NSAlternateKeyMask];
    [app addItem:[NSMenuItem separatorItem]];
    [self item:@"Quit GOG UNPACKER" action:@selector(terminate:) key:@"q" target:nil in:app];
    NSMenu *file = [self submenu:@"File" of:bar];
    [self item:@"Add Installers…" action:@selector(chooseFiles:) key:@"o" target:self in:file];
    [self item:@"Extract" action:@selector(extract:) key:@"e" target:self in:file];
    [self item:@"Close Window" action:@selector(performClose:) key:@"w" target:nil in:file];
    NSMenu *window = [self submenu:@"Window" of:bar];
    [self item:@"Minimize" action:@selector(performMiniaturize:) key:@"m" target:nil in:window];
    [NSApp setMainMenu:bar];
    [NSApp setWindowsMenu:window];
}

- (void)buildWindow {
    NSRect r = NSMakeRect(0, 0, 620, 580);
    // With 10.10's transparent title bar the background runs to the top of the window.
    BOOL tall = [NSWindow instancesRespondToSelector:@selector(setTitlebarAppearsTransparent:)];
    _window = [[NSWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask | (tall ? 1 << 15 : 0)
        backing:NSBackingStoreBuffered defer:NO];
    [_window setReleasedWhenClosed:NO];
    [_window setTitle:@"GOG UNPACKER"];
    [_window setContentMinSize:NSMakeSize(540, 420)];
    [_window setDelegate:self];
    if (tall) [_window setValue:[NSNumber numberWithBool:YES] forKey:@"titlebarAppearsTransparent"];
    UseDarkControls(_window);
    RootView *v = [[[RootView alloc] initWithFrame:r] autorelease];
    [v setOwner:self];
    [_window setContentView:v];
    CGFloat w = r.size.width - 2 * kMargin, top = r.size.height - (tall ? 40 : 16);

    _drop = [[[DropPanel alloc] initWithFrame:NSMakeRect(0, 0, w, 124)] autorelease];
    [v setPanel:_drop];
    NSImageView *icon = [[[NSImageView alloc] initWithFrame:NSMakeRect(22, 22, 80, 80)] autorelease];
    [icon setImageScaling:NSImageScaleProportionallyUpOrDown];
    [icon setImage:[NSApp applicationIconImage]];
    [icon unregisterDraggedTypes];
    [_drop addSubview:icon];
    NSTextField *big = Label(NSMakeRect(116, 68, w - 262, 24), 18, YES);
    [big setStringValue:@"Drop GOG installers here"];
    NSTextField *small = Label(NSMakeRect(116, 30, w - 262, 34), 12, NO);
    [[small cell] setLineBreakMode:NSLineBreakByWordWrapping];
    [small setStringValue:@"Mac .pkg and Windows .exe files, or whole folders. Several at once is fine."];
    [small setTextColor:White(0.8)];
    [big setAutoresizingMask:NSViewWidthSizable]; [small setAutoresizingMask:NSViewWidthSizable];
    GlassButton *add = [GlassButton buttonWithFrame:NSMakeRect(w - 134, 46, 112, 32) title:@"Add Files…" target:self action:@selector(chooseFiles:)];
    [add setAutoresizingMask:NSViewMinXMargin];
    [_drop addSubview:big]; [_drop addSubview:small]; [_drop addSubview:add];
    NSView *pane = GlassPane(NSMakeRect(kMargin, top - 124, w, 124), 22, _drop);
    [pane setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [v addSubview:pane];

    NSTextField *to = Label(NSMakeRect(kMargin + 4, top - 167, 80, 17), 13, YES);
    [to setStringValue:@"Unpack to"];
    [to setAutoresizingMask:NSViewMinYMargin];
    [v addSubview:to];
    _where = [[[GlassPopUp alloc] initWithFrame:NSMakeRect(kMargin + 84, top - 174, w - 84, 32) pullsDown:NO] autorelease];
    [_where setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [_where setTarget:self]; [_where setAction:@selector(whereChanged:)];
    [v addSubview:_where];
    [self fillWhere];

    CGFloat h = top - 188 - 60;
    NSView *inside = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)] autorelease];
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 8, w, h - 16)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    if ([scroll respondsToSelector:@selector(setScrollerKnobStyle:)]) [scroll setValue:[NSNumber numberWithInt:2] forKey:@"scrollerKnobStyle"]; // light
    [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    _list = [[[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, [scroll contentSize].width, 10)] autorelease];
    [_list setAutoresizingMask:NSViewWidthSizable];
    [scroll setDocumentView:_list];
    [inside addSubview:scroll];
    _empty = Label(NSMakeRect(20, h / 2 - 10, w - 40, 20), 13, NO);
    [_empty setAlignment:NSCenterTextAlignment];
    [_empty setTextColor:White(0.65)];
    [_empty setStringValue:@"Your games will show up here"];
    [_empty setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin];
    [inside addSubview:_empty];
    pane = GlassPane(NSMakeRect(kMargin, 60, w, h), 22, inside);
    [pane setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [v addSubview:pane];

    _summary = Label(NSMakeRect(kMargin + 4, 24, w - 336, 16), 12, NO);
    [_summary setTextColor:White(0.85)];
    [_summary setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [v addSubview:_summary];
    CGFloat right = r.size.width - kMargin;
    _stop = [GlassButton buttonWithFrame:NSMakeRect(right - 206, 17, 90, 30) title:@"Stop All" target:self action:@selector(stopAll:)];
    _clear = [GlassButton buttonWithFrame:NSMakeRect(right - 326, 17, 112, 30) title:@"Clear Finished" target:self action:@selector(clearFinished:)];
    _extract = [GlassButton buttonWithFrame:NSMakeRect(right - 108, 16, 108, 32) title:@"Extract" target:self action:@selector(extract:)];
    [_extract setProminent:YES];
    [_extract setKeyEquivalent:@"\r"];
    [_extract setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [v addSubview:_extract];
    [_stop setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [_clear setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [v addSubview:_stop]; [v addSubview:_clear];
    [_window center];
    [_window setFrameAutosaveName:@"Main"];
}

#pragma mark Destination

- (void)fillWhere {
    [_where removeAllItems];
    NSMenu *m = [_where menu];
    [m addItemWithTitle:@"Same folder as the installer" action:NULL keyEquivalent:@""];
    NSString *folder = [[NSUserDefaults standardUserDefaults] stringForKey:kFolderKey];
    NSMutableArray *folders = [NSMutableArray arrayWithObject:@"/Applications"];
    if (folder && ![folder isEqualToString:@"/Applications"]) [folders addObject:folder];
    for (NSString *f in folders) {
        NSMenuItem *i = [m addItemWithTitle:[f isEqualToString:@"/Applications"] ? @"Applications" : [f stringByAbbreviatingWithTildeInPath]
                                     action:NULL keyEquivalent:@""];
        [i setRepresentedObject:f];
        NSImage *image = [[[[NSWorkspace sharedWorkspace] iconForFile:f] copy] autorelease];
        [image setSize:NSMakeSize(16, 16)];
        [i setImage:image];
        if ([f isEqualToString:folder]) [_where selectItem:i];
    }
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Choose Folder…" action:NULL keyEquivalent:@""] setTag:1];
    if (!folder) [_where selectItemAtIndex:0];
}

- (void)whereChanged:(id)sender {
    NSString *folder = [[_where selectedItem] representedObject];
    if ([[_where selectedItem] tag] == 1) {
        NSOpenPanel *p = [NSOpenPanel openPanel];
        [p setCanChooseDirectories:YES]; [p setCanChooseFiles:NO]; [p setCanCreateDirectories:YES];
        [p setPrompt:@"Choose"];
        if ([p runModal] != NSFileHandlingPanelOKButton) { [self fillWhere]; return; }
        folder = [[p URL] path];
    }
    if (folder) [[NSUserDefaults standardUserDefaults] setObject:folder forKey:kFolderKey];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:kFolderKey];
    [self fillWhere];
}

#pragma mark Queue

- (void)chooseFiles:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    [p setCanChooseDirectories:YES]; [p setAllowsMultipleSelection:YES];
    [p setAllowedFileTypes:[NSArray arrayWithObjects:@"pkg", @"exe", nil]];
    [p setMessage:@"Choose GOG installers, or folders that contain them."];
    [p setPrompt:@"Add"];
    if ([p runModal] != NSFileHandlingPanelOKButton) return;
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *u in [p URLs]) [paths addObject:[u path]];
    [self addPaths:paths];
}

// Searching a big folder takes a while, so not on the main thread.
- (void)addPaths:(NSArray *)paths {
    [_window makeKeyAndOrderFront:nil];
    _searching++;
    [self updateSummary];
    [NSThread detachNewThreadSelector:@selector(search:) toTarget:self withObject:paths];
}

- (void)search:(NSArray *)paths {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *files = [NSArray array];
    @try { files = InstallersInPaths(paths); }
    @catch (NSException *e) { NSLog(@"%@", e); }
    [self performSelectorOnMainThread:@selector(addFiles:) withObject:files waitUntilDone:NO];
    [pool drain];
}

- (void)addFiles:(NSArray *)files {
    _searching--;
    [self updateSummary];
    if (![files count]) {
        NSAlert *a = [[[NSAlert alloc] init] autorelease];
        [a setMessageText:@"No GOG installers found"];
        [a setInformativeText:@"GOG UNPACKER unpacks GOG’s Mac installers (.pkg) and Windows installers (setup_….exe)."];
        [a runModal];
        return;
    }
    for (NSString *file in files) {
        BOOL known = NO;
        for (JobRow *r in _rows) if ([[r file] isEqualToString:file] && ([r state] == JobWaiting || [r state] == JobRunning)) known = YES;
        if (known) continue;
        JobRow *row = [[[JobRow alloc] initWithFile:file width:[_list bounds].size.width target:self] autorelease];
        [_rows addObject:row];
        [_list addSubview:row];
        GameIcon *search = [[[GameIcon alloc] initWithFile:file target:self action:@selector(foundIcon:)] autorelease];
        [row setSearch:search];
        [_iconQueue addOperation:search];
    }
    [self layoutRows];
}

// Nothing is unpacked before this.
- (void)queue:(JobRow *)row {
    NSString *chosen = [[NSUserDefaults standardUserDefaults] stringForKey:kFolderKey];
    [row setFolder:chosen ? chosen : HomeFolder([row file])];
    [row setQueued:YES];
    [row setWaited:NO];
    [row setState:JobWaiting text:@"Waiting"];
}

- (void)extract:(id)sender {
    for (JobRow *r in _rows) if ([r state] == JobWaiting && ![r queued]) [self queue:r];
    [self startNext];
}

- (void)foundIcon:(GameIcon *)found {
    for (JobRow *row in _rows) if ([row search] == found) {
        [row setGameID:[found gameID]]; [row setRootID:[found rootID]];
        if ([found image]) [[row icon] setImage:[found image]];
        if ([found image] && [found gameID]) [_icons setObject:[found image] forKey:[found gameID]];
    }
    // A DLC without an icon of its own gets its game's.
    for (JobRow *row in _rows)
        if (![[row icon] image] && [row rootID]) [[row icon] setImage:[_icons objectForKey:[row rootID]]];
}

- (void)layoutRows {
    [_empty setHidden:[_rows count] > 0];
    NSRect f = [_list frame];
    f.size.height = MAX([_rows count] * kRowHeight, 1);
    [_list setFrame:f];
    CGFloat y = 0;
    for (JobRow *r in _rows) { [r setFrame:NSMakeRect(0, y, f.size.width, kRowHeight)]; y += kRowHeight; }
    [self updateSummary];
}

- (NSUInteger)count:(JobState)state {
    NSUInteger n = 0;
    for (JobRow *r in _rows) if ([r state] == state) n++;
    return n;
}

- (NSUInteger)queued { // still to be unpacked
    NSUInteger n = 0;
    for (JobRow *r in _rows) if ([r state] == JobWaiting && [r queued]) n++;
    return n;
}

- (void)updateSummary {
    NSUInteger total = [_rows count], done = [self count:JobDone], failed = [self count:JobFailed];
    NSUInteger waiting = [self count:JobWaiting], running = [self count:JobRunning], queued = [self queued], ready = waiting - queued;
    NSString *s = total == 0 ? @"" : ready == total ? [NSString stringWithFormat:@"%lu ready", (unsigned long)ready]
                : [NSString stringWithFormat:@"%lu of %lu done", (unsigned long)done, (unsigned long)total];
    if (failed) s = [s stringByAppendingFormat:@", %lu failed", (unsigned long)failed];
    if (_searching) s = [s length] ? [s stringByAppendingString:@" – searching…"] : @"Searching for installers…";
    [_summary setStringValue:s];
    [_stop setEnabled:queued + running > 0];
    [_clear setEnabled:total > waiting + running];
    [_extract setEnabled:ready > 0];
}

- (void)setBusy:(BOOL)busy {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability" // checked by selector, 10.9
    NSProcessInfo *info = [NSProcessInfo processInfo];
    if (busy == (_activity != nil) || ![info respondsToSelector:@selector(beginActivityWithOptions:reason:)]) return;
    if (busy) _activity = [[info beginActivityWithOptions:NSActivityUserInitiated reason:@"Unpacking games"] retain];
    else { [info endActivity:_activity]; [_activity release]; _activity = nil; }
#pragma clang diagnostic pop
}

- (void)startNext {
    if (_current || _quitting) { [self updateSummary]; return; }
    JobRow *next = nil;
    BOOL othersWaiting = NO;
    // DLCs that were put off go last, once everything else had its turn.
    for (JobRow *r in _rows) if ([r state] == JobWaiting && [r queued] && ![r waited]) { if (next) { othersWaiting = YES; break; } next = r; }
    if (!next) for (JobRow *r in _rows) if ([r state] == JobWaiting && [r queued]) { next = r; break; }
    if (!next) {
        _remembered = NO;
        [self setBusy:NO];
        [self updateSummary];
        if ([_rows count]) [NSApp requestUserAttention:NSInformationalRequest];
        return;
    }
    Unpacker *u = [[[Unpacker alloc] initWithPackage:[next file] destination:[next folder]] autorelease];
    [u setDelegate:self];
    [u setMayDefer:![next waited] && othersWaiting];
    [next setUnpacker:u];
    [next setLogPath:[u logPath]];
    [next setState:JobRunning text:@"Starting…"];
    _current = next;
    [self setBusy:YES];
    [next scrollRectToVisible:[next bounds]];
    [self updateSummary];
    [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:u];
}

- (void)work:(Unpacker *)u {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [u run];
    [self performSelectorOnMainThread:@selector(finished:) withObject:u waitUntilDone:NO
                                modes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
    [pool drain];
}

- (void)finished:(Unpacker *)u {
    JobRow *row = _current;
    _current = nil;
    if ([u deferred] && ![u cancelled]) {
        [row setWaited:YES];
        [row setState:JobWaiting text:@"DLC, waiting for its game"];
    } else if ([u resultPath]) {
        [row setResultPath:[u resultPath]];
        NSString *text = [NSString stringWithFormat:@"“%@” is ready", [[u resultPath] lastPathComponent]];
        if (![[row icon] image] && [[[[u resultPath] pathExtension] lowercaseString] isEqualToString:@"app"])
            [[row icon] setImage:[[NSWorkspace sharedWorkspace] iconForFile:[u resultPath]]];
        [row setState:JobDone text:[u note] ? [NSString stringWithFormat:@"%@. %@", text, [u note]] : text];
    } else if ([u failure]) {
        [row setState:JobFailed text:[u failure]];
    } else {
        [row setState:JobStopped text:@"Stopped"];
    }
    [row setUnpacker:nil];
    if (_quitting) { [NSApp replyToApplicationShouldTerminate:YES]; return; }
    [self startNext];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return [item action] != @selector(extract:) || [_extract isEnabled];
}

- (void)rowAction:(NSButton *)sender {
    JobRow *row = (JobRow *)[sender superview];
    switch ([row state]) {
        case JobWaiting:
            [[row search] cancel]; [row removeFromSuperview]; [_rows removeObject:row]; [self layoutRows];
            break;
        case JobRunning:
            [sender setEnabled:NO]; [row setText:@"Stopping…" progress:-1]; [[row unpacker] cancel];
            break;
        case JobDone:
            [[NSWorkspace sharedWorkspace] selectFile:[row resultPath] inFileViewerRootedAtPath:@""];
            break;
        case JobFailed:
            [[NSWorkspace sharedWorkspace] openFile:[row logPath]];
            break;
        case JobStopped:
            [self queue:row]; [self startNext];
            break;
    }
}

- (void)stopAll:(id)sender {
    for (JobRow *r in _rows) if ([r state] == JobWaiting && [r queued]) [r setState:JobStopped text:@"Stopped"];
    if (_current) { [_current setText:@"Stopping…" progress:-1]; [[_current unpacker] cancel]; }
    [self updateSummary];
}

- (void)clearFinished:(id)sender {
    for (JobRow *r in [NSArray arrayWithArray:_rows])
        if ([r state] != JobWaiting && [r state] != JobRunning) { [[r search] cancel]; [r removeFromSuperview]; [_rows removeObject:r]; }
    [self layoutRows];
}

#pragma mark Questions from the unpacker (called on its thread)

- (void)showProgress:(NSArray *)info {
    if ([_current unpacker] == [info objectAtIndex:0] && ![[_current unpacker] cancelled])
        [_current setText:[info objectAtIndex:1] progress:[[info objectAtIndex:2] doubleValue]];
}

- (void)unpacker:(Unpacker *)u status:(NSString *)status progress:(double)fraction {
    [self performSelectorOnMainThread:@selector(showProgress:)
        withObject:[NSArray arrayWithObjects:u, status, [NSNumber numberWithDouble:fraction], nil] waitUntilDone:NO
        modes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
}

- (void)askTrust:(NSMutableDictionary *)q {
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setAlertStyle:NSWarningAlertStyle];
    [a setMessageText:[NSString stringWithFormat:@"“%@” may not be from GOG", [q objectForKey:@"name"]]];
    [a setInformativeText:[[q objectForKey:@"problem"] stringByAppendingString:
        @" Unpacking runs a setup script from inside the package, so only continue if you trust where you got it."]];
    [[a addButtonWithTitle:@"Skip"] setKeyEquivalent:@"\r"];
    [a addButtonWithTitle:@"Unpack Anyway"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([a runModal] == NSAlertSecondButtonReturn) [q setObject:@"yes" forKey:@"answer"];
}

- (BOOL)unpacker:(Unpacker *)u shouldTrustPackageWithProblem:(NSString *)problem {
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:problem, @"problem", [[u package] lastPathComponent], @"name", nil];
    [self performSelectorOnMainThread:@selector(askTrust:) withObject:q waitUntilDone:YES];
    return [q objectForKey:@"answer"] != nil;
}

- (void)askConflict:(NSMutableDictionary *)q {
    BOOL canMerge = [[q objectForKey:@"canMerge"] boolValue];
    BOOL once = _remembered && _batchChoice == ConflictMerge && !canMerge; // doesn't apply here, but keep it for the rest
    ConflictChoice choice = _batchChoice;
    if (!_remembered || once) {
        NSAlert *a = [[[NSAlert alloc] init] autorelease];
        [a setMessageText:[NSString stringWithFormat:@"“%@” already exists", [q objectForKey:@"name"]]];
        [a setInformativeText:canMerge
            ? @"Replace it with a fresh copy (the old one goes to the Trash), or add the new files to it? "
              @"Add is for DLC and updates, and can’t be undone."
            : @"Replace it with a fresh copy? The old one goes to the Trash."];
        [a addButtonWithTitle:@"Replace"];
        [[a addButtonWithTitle:@"Skip"] setKeyEquivalent:@"\033"];
        if (canMerge) [a addButtonWithTitle:@"Add to It"];
        if (!once && [self queued]) {
            [a setShowsSuppressionButton:YES];
            [[a suppressionButton] setTitle:@"Do the same for the rest of the list"];
        }
        [NSApp activateIgnoringOtherApps:YES];
        NSInteger r = [a runModal];
        choice = r == NSAlertFirstButtonReturn ? ConflictReplace : r == NSAlertThirdButtonReturn ? ConflictMerge : ConflictCancel;
        if (!once) {
            _batchChoice = choice;
            _remembered = [a showsSuppressionButton] && [[a suppressionButton] state] == NSOnState;
        }
    }
    [q setObject:[NSNumber numberWithInt:choice] forKey:@"answer"];
}

- (ConflictChoice)unpacker:(Unpacker *)u choiceForExistingItem:(NSString *)path canMerge:(BOOL)canMerge {
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:[path lastPathComponent], @"name",
                              [NSNumber numberWithBool:canMerge], @"canMerge", nil];
    [self performSelectorOnMainThread:@selector(askConflict:) withObject:q waitUntilDone:YES];
    return (ConflictChoice)[[q objectForKey:@"answer"] intValue];
}

#pragma mark Application

- (void)applicationWillFinishLaunching:(NSNotification *)n {
    _rows = [[NSMutableArray alloc] init];
    _icons = [[NSMutableDictionary alloc] init];
    _iconQueue = [[NSOperationQueue alloc] init];
    [_iconQueue setMaxConcurrentOperationCount:2];
    [self buildMenu];
    [self buildWindow];
    [self updateSummary];
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)application:(NSApplication *)app openFiles:(NSArray *)files {
    [NSApp replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
    [self performSelector:@selector(addPaths:) withObject:files afterDelay:0];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }

- (void)applicationWillTerminate:(NSNotification *)n {
    [_iconQueue cancelAllOperations];
    [_iconQueue waitUntilAllOperationsAreFinished]; // so that they remove their temporary folders
}

- (BOOL)confirmStop {
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setMessageText:@"Stop unpacking and quit?"];
    [a setInformativeText:@"The game being unpacked won’t be installed."];
    [a addButtonWithTitle:@"Keep Unpacking"];
    [a addButtonWithTitle:@"Stop and Quit"];
    return [a runModal] == NSAlertSecondButtonReturn;
}
- (BOOL)windowShouldClose:(id)sender {
    if (_current) [NSApp terminate:nil];
    return !_current;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (!_current) return NSTerminateNow;
    if (![self confirmStop]) return NSTerminateCancel;
    if (!_current) return NSTerminateNow; // it finished while we were asking
    _quitting = YES;
    [[_current unpacker] cancel];
    return NSTerminateLater;
}
@end
