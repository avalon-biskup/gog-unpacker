// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import "Look.h"

static NSColor *RGB(int hex, CGFloat a) {
    return [NSColor colorWithCalibratedRed:(hex >> 16 & 255) / 255.0 green:(hex >> 8 & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:a];
}
NSColor *White(CGFloat alpha) { return [NSColor colorWithCalibratedWhite:1 alpha:alpha]; }
NSColor *Neon(void) { return RGB(0xE436F5, 1); }

static NSGradient *Gradient(NSColor *a, NSColor *b) {
    return [[[NSGradient alloc] initWithStartingColor:a endingColor:b] autorelease];
}
static NSBezierPath *Rounded(NSRect r, CGFloat radius) {
    radius = MIN(radius, MIN(r.size.width, r.size.height) / 2);
    return [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
}

NSTextField *Label(NSRect frame, CGFloat size, BOOL bold) {
    NSTextField *f = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [f setEditable:NO]; [f setSelectable:NO]; [f setBordered:NO]; [f setDrawsBackground:NO];
    [f setFont:bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size]];
    [f setTextColor:White(1)];
    [[f cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    return f;
}

void UseDarkControls(NSWindow *window) {
    Class c = NSClassFromString(@"NSAppearance"); // 10.9; the dark ones came with 10.10 and 10.14
    SEL named = @selector(appearanceNamed:), set = @selector(setAppearance:);
    if (![c respondsToSelector:named] || ![window respondsToSelector:set]) return;
    id dark = [c performSelector:named withObject:@"NSAppearanceNameDarkAqua"];
    if (!dark) dark = [c performSelector:named withObject:@"NSAppearanceNameVibrantDark"];
    if (dark) [window performSelector:set withObject:dark];
}

#pragma mark Glass

@interface DrawnGlass : NSView { @public CGFloat _radius, _shade; }
@end
@implementation DrawnGlass
- (id)initWithFrame:(NSRect)f radius:(CGFloat)r { if ((self = [super initWithFrame:f])) _radius = r; return self; }
- (void)drawRect:(NSRect)dirty {
    NSRect r = NSInsetRect([self bounds], 0.5, 0.5);
    [RGB(0x13053A, _shade) set]; // keeps text readable
    [Rounded(r, _radius) fill];
    [Gradient(White(0.12), White(0.05)) drawInBezierPath:Rounded(r, _radius) angle:-90];
    [White(0.28) set];
    [Rounded(r, _radius) stroke];
}
@end

NSView *GlassPane(NSRect frame, CGFloat radius, NSView *content) {
    Class glass = NSClassFromString(@"NSGlassEffectView"); // macOS 26
    [content setFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    [content setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    DrawnGlass *sheen = [[[DrawnGlass alloc] initWithFrame:frame radius:radius] autorelease];
    NSView *pane = sheen;
    sheen->_shade = 0.2;
    [pane addSubview:content];
    if ([glass instancesRespondToSelector:@selector(setContentView:)]) {
        // The real thing bends what's behind; the drawn sheen on top gives it a lit edge on these dark colours.
        sheen->_shade = 0.55; // the system's glass is brighter
        [sheen setFrame:[content frame]];
        [sheen setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        pane = [[[glass alloc] initWithFrame:frame] autorelease];
        [pane setValue:[NSNumber numberWithDouble:radius] forKey:@"cornerRadius"];
        [pane setValue:[NSNumber numberWithInt:1] forKey:@"style"]; // clear
        [pane setValue:RGB(0x6A35C8, 0.12) forKey:@"tintColor"];
        [pane performSelector:@selector(setContentView:) withObject:sheen];
    }
    return pane;
}

#pragma mark Background

// Three box blurs come close to a Gaussian one.
static void Blur(NSBitmapImageRep *rep, int radius) {
    int w = (int)[rep pixelsWide], h = (int)[rep pixelsHigh], stride = (int)[rep bytesPerRow];
    uint8_t *data = [rep bitmapData], *line = malloc((size_t)MAX(w, h) * 4);
    if (data && line) for (int pass = 0; pass < 6; pass++) {
        BOOL across = pass % 2 == 0;
        int n = across ? w : h, step = across ? 4 : stride;
        for (int row = 0; row < (across ? h : w); row++) {
            uint8_t *p = data + row * (across ? stride : 4);
            for (int i = 0; i < n; i++) memcpy(line + 4 * i, p + i * step, 4);
            for (int c = 0; c < 4; c++) {
                int sum = 0;
                for (int k = -radius; k <= radius; k++) sum += line[4 * MIN(MAX(k, 0), n - 1) + c];
                for (int i = 0; i < n; i++) {
                    p[i * step + c] = (uint8_t)((sum + radius) / (2 * radius + 1));
                    sum += line[4 * MIN(i + radius + 1, n - 1) + c] - line[4 * MAX(i - radius, 0) + c];
                }
            }
        }
    }
    free(line);
}

@implementation Backdrop
- (void)dealloc { [_picture release]; [super dealloc]; }
- (BOOL)isOpaque { return YES; }
- (BOOL)mouseDownCanMoveWindow { return YES; }

static void Glow(CGFloat x, CGFloat y, CGFloat radius, NSColor *c) {
    NSRect r = NSMakeRect(x - radius, y - radius, 2 * radius, 2 * radius);
    CGFloat a = [c alphaComponent];
    NSGradient *g = [[[NSGradient alloc] initWithColorsAndLocations:c, 0.0, [c colorWithAlphaComponent:a * 0.55], 0.35,
                      [c colorWithAlphaComponent:a * 0.12], 0.75, [c colorWithAlphaComponent:0], 1.0, nil] autorelease];
    [g drawInBezierPath:[NSBezierPath bezierPathWithOvalInRect:r] relativeCenterPosition:NSZeroPoint];
}

// Drawn small, blurred, and stretched; again only when the window's size changes.
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    NSInteger w = MAX((NSInteger)ceil(b.size.width / 4), 1), h = MAX((NSInteger)ceil(b.size.height / 4), 1);
    if ([_picture pixelsWide] != w || [_picture pixelsHigh] != h) {
        [_picture release];
        _picture = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4
            hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:_picture]];
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:0.25];
        [t concat];
        [self paint:b];
        [NSGraphicsContext restoreGraphicsState];
        Blur(_picture, 2);
    }
    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
    [_picture drawInRect:b];
}

- (void)paint:(NSRect)b {
    CGFloat w = b.size.width, h = b.size.height;
    [Gradient(RGB(0x1B1470, 1), RGB(0x6A0AA6, 1)) drawInRect:b angle:-35];
    Glow(0, h * 0.62, w * 0.55, RGB(0x1E7FC2, 0.55));
    Glow(w * 0.95, h * 0.95, w * 0.55, RGB(0xC61FE0, 0.55));
    Glow(w * 0.15, 0, w * 0.5, RGB(0x4A12C8, 0.6));
    Glow(w, h * 0.12, w * 0.45, RGB(0xE0219A, 0.35));
    // Tilted cards with lit edges and record grooves, which the glass bends.
    CGFloat cards[3][3] = { { 0.80, 0.80, 150 }, { 0.10, 0.36, 170 }, { 0.88, 0.22, 190 } };
    int edge[3] = { 0xFF6BF2, 0x63D8F5, 0xB26BFF };
    for (int i = 0; i < 3; i++) {
        CGFloat s = cards[i][2];
        NSAffineTransform *t = [NSAffineTransform transform];
        [t translateXBy:cards[i][0] * w yBy:cards[i][1] * h];
        [t rotateByDegrees:14];
        [NSGraphicsContext saveGraphicsState];
        [t concat];
        NSRect r = NSMakeRect(-s / 2, -s * 0.7, s, s * 1.4);
        NSBezierPath *card = Rounded(r, 10);
        [Gradient(RGB(edge[i], 0.26), RGB(0x1A0750, 0.38)) drawInBezierPath:card angle:-60];
        [NSGraphicsContext saveGraphicsState];
        [card addClip];
        for (CGFloat q = s * 0.22; q < s * 0.95; q += s * 0.13) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(-q, -q, 2 * q, 2 * q)];
            [ring setLineWidth:s * 0.05];
            [RGB(edge[i], 0.13) set];
            [ring stroke];
        }
        [NSGraphicsContext restoreGraphicsState];
        [RGB(edge[i], 0.55) set];
        [card setLineWidth:1.5];
        [card stroke];
        [NSGraphicsContext restoreGraphicsState];
    }
    [RGB(0x10042E, 0.42) set]; // darker, so that the text stands out
    NSRectFillUsingOperation(b, NSCompositeSourceOver);
}
@end

#pragma mark Controls

static void Capsule(NSRect r, BOOL prominent, BOOL pressed, BOOL enabled) {
    r = NSInsetRect(r, 1, 1);
    CGFloat a = enabled ? 1 : 0.4;
    NSBezierPath *p = Rounded(r, 100);
    if (prominent) [Gradient(RGB(0xE436F5, a), RGB(0x8A25F0, a)) drawInBezierPath:p angle:-90];
    else [Gradient(White(0.26 * a), White(0.12 * a)) drawInBezierPath:p angle:-90];
    if (pressed) { [White(0.22) set]; [p fill]; }
    [White((prominent ? 0.55 : 0.38) * a) set];
    [Rounded(NSInsetRect(r, 0.5, 0.5), 100) stroke];
}

static void Text(NSString *s, NSRect r, CGFloat size, NSTextAlignment align, CGFloat alpha) {
    NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [style setAlignment:align];
    [style setLineBreakMode:NSLineBreakByTruncatingMiddle];
    NSDictionary *a = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:size], NSFontAttributeName,
                       White(alpha), NSForegroundColorAttributeName, style, NSParagraphStyleAttributeName, nil];
    CGFloat h = ceil([s sizeWithAttributes:a].height);
    r.origin.y += floor((r.size.height - h) / 2); r.size.height = h;
    [s drawInRect:r withAttributes:a];
}

@interface GlassButtonCell : NSButtonCell { @public BOOL _prominent; }
@end
@implementation GlassButtonCell
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    Capsule(f, _prominent, [self isHighlighted], [self isEnabled]);
    Text([self title], NSInsetRect(f, 8, 0), 11, NSCenterTextAlignment, [self isEnabled] ? 1 : 0.45);
}
- (void)drawFocusRingMaskWithFrame:(NSRect)f inView:(NSView *)v { [Rounded(NSInsetRect(f, 1, 1), 100) fill]; }
- (NSRect)focusRingMaskBoundsForFrame:(NSRect)f inView:(NSView *)v { return f; }
@end

@implementation GlassButton
+ (Class)cellClass { return [GlassButtonCell class]; }
+ (GlassButton *)buttonWithFrame:(NSRect)frame title:(NSString *)title target:(id)target action:(SEL)action {
    GlassButton *b = [[[self alloc] initWithFrame:frame] autorelease];
    [b setButtonType:NSMomentaryPushInButton];
    [b setTitle:title]; [b setTarget:target]; [b setAction:action];
    return b;
}
- (BOOL)isOpaque { return NO; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)prominent { return ((GlassButtonCell *)[self cell])->_prominent; }
- (void)setProminent:(BOOL)p { ((GlassButtonCell *)[self cell])->_prominent = p; [self setNeedsDisplay:YES]; }
@end

@interface GlassPopUpCell : NSPopUpButtonCell
@end
@implementation GlassPopUpCell
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    Capsule(f, NO, [self isHighlighted], [self isEnabled]);
    CGFloat x = f.origin.x + 14, mid = NSMidY(f), right = NSMaxX(f) - 18;
    NSImage *image = [[self selectedItem] image];
    if (image) {
        [image drawInRect:NSMakeRect(x, mid - 8, 16, 16) fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
        x += 22;
    }
    Text([[self selectedItem] title], NSMakeRect(x, f.origin.y, right - 10 - x, f.size.height), 12, NSLeftTextAlignment, 1);
    NSBezierPath *arrows = [NSBezierPath bezierPath];
    for (int s = -1; s <= 1; s += 2) {
        [arrows moveToPoint:NSMakePoint(right - 3.5, mid + 2.5 * s)];
        [arrows lineToPoint:NSMakePoint(right, mid + 6 * s)];
        [arrows lineToPoint:NSMakePoint(right + 3.5, mid + 2.5 * s)];
    }
    [arrows setLineWidth:1.5]; [arrows setLineCapStyle:NSRoundLineCapStyle];
    [White(0.85) set];
    [arrows stroke];
}
- (void)drawFocusRingMaskWithFrame:(NSRect)f inView:(NSView *)v { [Rounded(NSInsetRect(f, 1, 1), 100) fill]; }
- (NSRect)focusRingMaskBoundsForFrame:(NSRect)f inView:(NSView *)v { return f; }
@end
@implementation GlassPopUp
+ (Class)cellClass { return [GlassPopUpCell class]; }
- (BOOL)isOpaque { return NO; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
@end

@implementation GlassBar
- (double)value { return _value; }
- (void)setValue:(double)v {
    _value = v;
    [self setNeedsDisplay:YES];
    [self updateTimer];
}
// Only ticks while there's something moving to be seen.
- (void)updateTimer {
    BOOL moving = _value < 0 && [self window] && ![self isHiddenOrHasHiddenAncestor];
    if (moving && !_timer) {
        _timer = [NSTimer timerWithTimeInterval:1 / 30.0 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    } else if (!moving && _timer) { [_timer invalidate]; _timer = nil; }
}
- (void)tick:(NSTimer *)t { _phase = fmod(_phase + 0.02, 1); [self setNeedsDisplay:YES]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self updateTimer]; }
- (void)viewDidHide { [super viewDidHide]; [self updateTimer]; }
- (void)viewDidUnhide { [super viewDidUnhide]; [self updateTimer]; }
- (void)drawRect:(NSRect)dirty {
    NSRect r = [self bounds];
    NSBezierPath *track = Rounded(r, 100);
    [White(0.18) set];
    [track fill];
    [track addClip];
    CGFloat w = r.size.width;
    NSRect fill = r;
    if (_value < 0) { fill.size.width = w * 0.3; fill.origin.x = -fill.size.width + _phase * (w + fill.size.width); }
    else fill.size.width = MAX(r.size.height, w * MIN(_value, 1));
    [Gradient(RGB(0x5BD5F7, 1), Neon()) drawInBezierPath:Rounded(fill, 100) angle:0];
}
@end
