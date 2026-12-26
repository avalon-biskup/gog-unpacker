// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import "GameIcon.h"
#import "UnpackerPrivate.h"
#import "XarScripts.h"
#include <fcntl.h>
#include <sys/resource.h>
#include <zlib.h>

enum { kMaxIcon = 16 << 20 };

#pragma mark Images

enum { kPixels = 128 }; // enough for the list on a Retina screen; the originals take 4 MB each

// The largest version, so that it's never a blown-up small one, reduced to what's shown.
static NSImage *Largest(NSData *data) {
    if (![data length] || [data length] > kMaxIcon) return nil;
    NSImage *all = [[[NSImage alloc] initWithData:data] autorelease];
    NSImageRep *best = nil;
    for (NSImageRep *r in [all representations]) if (!best || [r pixelsWide] > [best pixelsWide]) best = r;
    if ([best pixelsWide] < 16) return nil;
    NSInteger side = MIN((NSInteger)kPixels, MAX([best pixelsWide], [best pixelsHigh]));
    NSBitmapImageRep *small = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side bitsPerSample:8
        samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:32] autorelease];
    if (!small) return nil;
    CGFloat scale = (CGFloat)side / MAX([best pixelsWide], [best pixelsHigh]);
    NSSize z = NSMakeSize([best pixelsWide] * scale, [best pixelsHigh] * scale);
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:small]];
    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
    [best drawInRect:NSMakeRect((side - z.width) / 2, (side - z.height) / 2, z.width, z.height)];
    [NSGraphicsContext restoreGraphicsState];
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(side, side)] autorelease];
    [image addRepresentation:small];
    return image;
}

typedef struct { const uint8_t *p; size_t n; } Bytes;

static uint32_t Get(Bytes b, size_t at, size_t width) { // little endian; 0 outside the file
    uint32_t v = 0;
    if (at > b.n || b.n - at < width) return 0;
    for (size_t i = 0; i < width; i++) v |= (uint32_t)b.p[at + i] << (8 * i);
    return v;
}

// An entry of a resource directory: the one with this id, or the first.
static uint32_t Entry(Bytes b, size_t base, uint32_t dir, int64_t wanted) {
    size_t at = base + (dir & 0x7fffffff);
    uint32_t count = Get(b, at + 12, 2) + Get(b, at + 14, 2);
    for (uint32_t i = 0; i < count; i++) {
        size_t e = at + 16 + 8 * (size_t)i;
        if (wanted < 0 || Get(b, e, 4) == wanted) return Get(b, e + 4, 4);
    }
    return 0;
}

static NSData *Resource(NSData *file, Bytes b, size_t base, uint32_t address, uint32_t type, int64_t name) {
    uint32_t o = Entry(b, base, 0, type);
    if (o) o = Entry(b, base, o, name);
    if (o) o = Entry(b, base, o, -1); // any language
    if (!o || o & 0x80000000) return nil;
    uint32_t where = Get(b, base + o, 4), size = Get(b, base + o + 4, 4);
    if (where < address || size > kMaxIcon) return nil;
    size_t at = base + (where - address);
    if (at > b.n || b.n - at < size) return nil;
    return [file subdataWithRange:NSMakeRange(at, size)];
}

// The main icon of a Windows program, repackaged as an .ico file.
static NSData *IconOfProgram(NSString *path) {
    NSData *file = [NSData dataWithContentsOfFile:path options:NSDataReadingMapped error:NULL];
    Bytes b = { [file bytes], [file length] };
    size_t pe = Get(b, 60, 4);
    if (Get(b, 0, 2) != 0x5a4d || Get(b, pe, 4) != 0x4550) return nil;
    size_t section = pe + 24 + Get(b, pe + 20, 2), base = 0;
    uint32_t address = 0;
    for (uint32_t i = Get(b, pe + 6, 2); i > 0; i--, section += 40)
        if (section < b.n && b.n - section > 40 && memcmp(b.p + section, ".rsrc", 6) == 0) {
            address = Get(b, section + 12, 4); base = Get(b, section + 20, 4);
        }
    if (!base) return nil;
    NSData *group = Resource(file, b, base, address, 14, -1);
    Bytes g = { [group bytes], [group length] };
    uint32_t count = MIN(Get(g, 4, 2), 64u);
    NSMutableArray *entries = [NSMutableArray array], *images = [NSMutableArray array];
    for (int deep = 1; deep >= 0 && ![images count]; deep--) // full colour if possible
        for (uint32_t i = 0; i < count; i++) {
            size_t e = 6 + 14 * (size_t)i;
            if (e + 14 > g.n || (deep && Get(g, e + 6, 2) < 32)) continue;
            NSData *image = Resource(file, b, base, address, 3, Get(g, e + 12, 2));
            if (!image) continue;
            [entries addObject:[group subdataWithRange:NSMakeRange(e, 8)]];
            [images addObject:image];
        }
    if (![images count]) return nil;
    uint16_t head[3] = { 0, OSSwapHostToLittleInt16(1), OSSwapHostToLittleInt16((uint16_t)[images count]) };
    NSMutableData *ico = [NSMutableData dataWithBytes:head length:sizeof head];
    uint32_t offset = 6 + 16 * (uint32_t)[images count];
    for (NSUInteger i = 0; i < [images count]; i++) {
        uint32_t size = (uint32_t)[[images objectAtIndex:i] length];
        uint32_t tail[2] = { OSSwapHostToLittleInt32(size), OSSwapHostToLittleInt32(offset) };
        [ico appendData:[entries objectAtIndex:i]];
        [ico appendBytes:tail length:sizeof tail];
        offset += size;
    }
    for (NSData *image in images) [ico appendData:image];
    return ico;
}

#pragma mark Reading a package's archive

typedef struct {
    int fd;
    unsigned long long left;
    BOOL packed, failed;
    z_stream z;
    uint8_t *in, *out;
    size_t at, have;
} Stream;
enum { kBuffer = 256 * 1024 };

static BOOL Fill(Stream *s) {
    s->at = s->have = 0;
    while (!s->have && !s->failed) {
        ssize_t n = 0;
        if (!s->packed || s->z.avail_in == 0) {
            n = s->left ? read(s->fd, s->in, (size_t)MIN((unsigned long long)kBuffer, s->left)) : 0;
            if (n <= 0) { s->failed = YES; break; }
            s->left -= (unsigned long long)n;
        }
        if (!s->packed) { uint8_t *t = s->in; s->in = s->out; s->out = t; s->have = (size_t)n; break; }
        if (n) { s->z.next_in = s->in; s->z.avail_in = (uInt)n; }
        s->z.next_out = s->out; s->z.avail_out = kBuffer;
        int r = inflate(&s->z, Z_NO_FLUSH);
        s->have = kBuffer - s->z.avail_out;
        if (r != Z_OK && !(r == Z_STREAM_END && s->have)) { if (r != Z_BUF_ERROR) s->failed = YES; }
    }
    return s->have > 0;
}

static BOOL Take(Stream *s, void *to, unsigned long long n, NSOperation *op) { // to: NULL to skip
    while (n) {
        if (s->at == s->have && ([op isCancelled] || !Fill(s))) return NO;
        size_t part = (size_t)MIN(n, (unsigned long long)(s->have - s->at));
        if (to) { memcpy(to, s->out + s->at, part); to = (uint8_t *)to + part; }
        s->at += part; n -= part;
    }
    return YES;
}

static unsigned long long Number(const char *field, int width, int radix) {
    char t[16] = { 0 };
    memcpy(t, field, (size_t)width);
    return strtoull(t, NULL, radix);
}

@implementation GameIcon
@synthesize file = _file, gameID = _gameID, rootID = _rootID, image = _image;

- (id)initWithFile:(NSString *)file target:(id)target action:(SEL)action {
    if ((self = [super init])) { _file = [file copy]; _target = [target retain]; _action = action; }
    return self;
}
- (void)dealloc {
    [_file release]; [_gameID release]; [_rootID release]; [_image release]; [_target release]; [_task release]; [_temp release];
    [super dealloc];
}

- (void)cancel {
    [super cancel];
    @synchronized(self) { if ([_task isRunning]) [_task terminate]; }
}

// Goes through the package's archive (cpio) until it has seen Info.plist and the icon it names.
- (void)searchArchive:(Stream *)s {
    NSMutableDictionary *icons = [NSMutableDictionary dictionary];
    NSString *wanted = nil, *first = nil;
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        BOOL more = NO;
        char h[104], name[4096];
        unsigned long long size, nameSize;
        size_t headPad = 0, dataPad = 0;
        do {
            if (!Take(s, h, 6, self)) break;
            if (memcmp(h, "070707", 6) == 0) {
                if (!Take(s, h, 70, self)) break;
                nameSize = Number(h + 53, 6, 8); size = Number(h + 59, 11, 8);
            } else if (memcmp(h, "07070", 5) == 0) {
                if (!Take(s, h, 104, self)) break;
                size = Number(h + 48, 8, 16); nameSize = Number(h + 88, 8, 16);
                headPad = (size_t)(-(110 + nameSize) & 3); dataPad = (size_t)(-size & 3);
            } else break;
            if (nameSize < 1 || nameSize > sizeof name || !Take(s, name, nameSize, self) || !Take(s, NULL, headPad, self)) break;
            name[nameSize - 1] = 0;
            if (strcmp(name, "TRAILER!!!") == 0) break;
            NSString *path = [[NSString stringWithUTF8String:name] stringByStandardizingPath];
            NSArray *parts = [path pathComponents];
            NSUInteger n = [parts count];
            // payload/Contents/… or payload/Game.app/Contents/…, but not apps within the app
            BOOL plist = NO, icon = NO;
            if (n >= 3 && n <= 5 && size <= kMaxIcon) {
                plist = [path hasSuffix:@"Contents/Info.plist"] && n <= 4;
                icon = [[[path pathExtension] lowercaseString] isEqualToString:@"icns"] && [icons count] < 8 &&
                       [[parts objectAtIndex:n - 2] isEqualToString:@"Resources"] && [[parts objectAtIndex:n - 3] isEqualToString:@"Contents"];
            }
            if (!plist && !icon) { more = Take(s, NULL, size + dataPad, self); break; }
            NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)size];
            if (!Take(s, [data mutableBytes], size, self) || !Take(s, NULL, dataPad, self)) break;
            if (icon) {
                NSString *key = [[[path lastPathComponent] stringByDeletingPathExtension] lowercaseString];
                [icons setObject:data forKey:key];
                if (!first) first = [key copy];
            } else if (!wanted) {
                NSDictionary *d = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
                NSString *v = [d isKindOfClass:[NSDictionary class]] ? [d objectForKey:@"CFBundleIconFile"] : nil;
                if ([v isKindOfClass:[NSString class]]) {
                    if ([[[v pathExtension] lowercaseString] isEqualToString:@"icns"]) v = [v stringByDeletingPathExtension];
                    wanted = [[v lowercaseString] copy];
                }
            }
            more = !(wanted && [icons objectForKey:wanted]);
        } while (0);
        [pool drain];
        if (!more) break;
    }
    if ([self isCancelled]) icons = nil;
    NSData *data = wanted ? [icons objectForKey:wanted] : nil;
    if (!data && first) data = [icons objectForKey:first];
    _image = [Largest(data) retain];
    [wanted release]; [first release];
}

- (void)readPackage {
    NSString *error = nil;
    NSDictionary *entry = [XarScripts locateInPackage:_file error:&error];
    if (!entry) return;
    Stream s;
    memset(&s, 0, sizeof s);
    s.fd = open([_file fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
    if (s.fd < 0) return;
    off_t start = [[entry objectForKey:@"offset"] longLongValue];
    s.left = [[entry objectForKey:@"length"] unsignedLongLongValue];
    uint8_t magic[2] = { 0, 0 };
    pread(s.fd, magic, 2, start);
    lseek(s.fd, start, SEEK_SET);
    s.packed = (magic[0] == 0x1f && magic[1] == 0x8b) || magic[0] == 0x78;
    s.in = malloc(kBuffer); s.out = malloc(kBuffer);
    if (s.in && s.out && (!s.packed || inflateInit2(&s.z, 47) == Z_OK)) {
        [self searchArchive:&s];
        if (s.packed) inflateEnd(&s.z);
    }
    free(s.in); free(s.out); close(s.fd);
}

- (NSString *)innoextract:(NSArray *)arguments {
    NSTask *t = InnoextractTask(arguments, _temp);
    // This runs before the user has agreed to anything, so an installer mustn't be able to fill the disk with its "icon".
    NSArray *limited = [NSArray arrayWithObjects:@"-c", @"ulimit -f 1048576; exec \"$0\" \"$@\"", [t launchPath], nil]; // 512 MB
    [t setArguments:[limited arrayByAddingObjectsFromArray:[t arguments]]];
    [t setLaunchPath:@"/bin/sh"];
    NSPipe *out = [NSPipe pipe];
    [t setStandardOutput:out];
    [t setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    @synchronized(self) {
        if ([self isCancelled]) return @"";
        [_task release]; _task = [t retain];
        @try { [t launch]; } @catch (NSException *e) { return @""; }
        setpriority(PRIO_PROCESS, (id_t)[t processIdentifier], 10); // the unpacking itself comes first
    }
    NSData *data = [[out fileHandleForReading] readDataToEndOfFile];
    [t waitUntilExit];
    NSString *s = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    return s ? s : @"";
}

- (NSString *)unpacked:(NSString *)path { // some installers put everything in "app"
    NSString *a = [_temp stringByAppendingPathComponent:path];
    NSString *b = [[_temp stringByAppendingPathComponent:@"app"] stringByAppendingPathComponent:path];
    return Exists(a) ? a : Exists(b) ? b : nil;
}

// The program GOG's metadata says starts the game.
static NSString *MainProgram(NSData *json) {
    Class parser = NSClassFromString(@"NSJSONSerialization"); // 10.7
    if (!json || !parser) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    NSDictionary *info = [parser JSONObjectWithData:json options:0 error:NULL];
#pragma clang diagnostic pop
    NSArray *tasks = [info isKindOfClass:[NSDictionary class]] ? [info objectForKey:@"playTasks"] : nil;
    NSString *found = nil;
    if ([tasks isKindOfClass:[NSArray class]]) for (NSDictionary *task in tasks) {
        if (![task isKindOfClass:[NSDictionary class]]) continue;
        NSString *path = [task objectForKey:@"path"];
        if (![path isKindOfClass:[NSString class]] || ![[[path pathExtension] lowercaseString] isEqualToString:@"exe"]) continue;
        id primary = [task objectForKey:@"isPrimary"];
        BOOL isPrimary = [primary isKindOfClass:[NSNumber class]] && [primary boolValue];
        if (!found || isPrimary) found = path;
        if (isPrimary) break;
    }
    return [found stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
}

- (void)readExe {
    char dir[PATH_MAX], real[PATH_MAX];
    if (![[NSTemporaryDirectory() stringByAppendingPathComponent:@"gog-icon-XXXXXX"] getFileSystemRepresentation:dir maxLength:sizeof dir] ||
        !mkdtemp(dir) || !realpath(dir, real)) return;
    _temp = [[[NSFileManager defaultManager] stringWithFileSystemRepresentation:real length:strlen(real)] copy];
    @try {
        NSString *gameID = DigitsAfter([self innoextract:[NSArray arrayWithObjects:@"-i", @"--gog-game-id", _file, nil]], @"GOG.com game ID is");
        if (!gameID) return;
        _gameID = [gameID copy];
        NSString *base = [@"goggame-" stringByAppendingString:gameID];
        NSString *info = [base stringByAppendingString:@".info"], *ico = [base stringByAppendingString:@".ico"];
        [self innoextract:[NSArray arrayWithObjects:@"-m", @"-s", @"-I", info, @"-I", ico, @"-d", _temp, _file, nil]];
        NSString *path = [self unpacked:info];
        NSData *json = path ? [NSData dataWithContentsOfFile:path] : nil;
        NSString *text = json ? [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease] : nil;
        NSString *root = text ? DigitsAfter(text, @"\"rootGameId\"") : nil;
        if (root && ![root isEqualToString:gameID]) _rootID = [root copy];
        if ((path = [self unpacked:ico])) _image = [Largest([NSData dataWithContentsOfFile:path]) retain];
        NSString *program = _image || _rootID ? nil : MainProgram(json);
        if (!program || [[program pathComponents] containsObject:@".."] || [self isCancelled]) return;
        [self innoextract:[NSArray arrayWithObjects:@"-m", @"-s", @"-I", program, @"-d", _temp, _file, nil]];
        if ((path = [self unpacked:program])) _image = [Largest(IconOfProgram(path)) retain];
    } @finally {
        [[NSFileManager defaultManager] removeItemAtPath:_temp error:NULL];
    }
}

- (void)main {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    @try {
        if ([[[_file pathExtension] lowercaseString] isEqualToString:@"exe"]) [self readExe]; else [self readPackage];
    } @catch (NSException *e) { NSLog(@"%@", e); }
    if (![self isCancelled])
        [_target performSelectorOnMainThread:_action withObject:self waitUntilDone:NO modes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
    [pool drain];
}
@end
