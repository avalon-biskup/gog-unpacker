// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import "UnpackerPrivate.h"
#import "XarScripts.h"
#import <AppKit/AppKit.h>
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <signal.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

enum { kChunk = 1 << 20 };

BOOL Exists(NSString *path) {
    struct stat st;
    return lstat([path fileSystemRepresentation], &st) == 0;
}

BOOL IsRealDirectory(NSString *path) {
    struct stat st;
    return lstat([path fileSystemRepresentation], &st) == 0 && S_ISDIR(st.st_mode);
}

static NSString *ShellQuote(NSString *s) {
    return [NSString stringWithFormat:@"'%@'", [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static BOOL WriteAll(int fd, const uint8_t *p, size_t n) {
    while (n) {
        ssize_t w = write(fd, p, n);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return NO;
        p += w; n -= (size_t)w;
    }
    return YES;
}

BOOL MoveItem(NSString *src, NSString *dst) {
    if (rename([src fileSystemRepresentation], [dst fileSystemRepresentation]) == 0) return YES;
    if (errno != EXDEV) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *part = [dst stringByAppendingString:@".pkg2app-part"];
    if (![fm copyItemAtPath:src toPath:part error:NULL] ||
        rename([part fileSystemRepresentation], [dst fileSystemRepresentation]) != 0) {
        [fm removeItemAtPath:part error:NULL];
        return NO;
    }
    return [fm removeItemAtPath:src error:NULL];
}

BOOL MergeMove(NSString *src, NSString *dst, MergeMode mode, NSString *backup) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (IsRealDirectory(src) && Exists(dst) && !IsRealDirectory(dst)) {
        // The user may keep a game, or its saves or mods, on another drive behind a link.
        NSString *resolved = [dst stringByResolvingSymlinksInPath];
        if (IsRealDirectory(resolved)) dst = resolved;
    }
    if (IsRealDirectory(src) && IsRealDirectory(dst)) {
        BOOL ok = YES;
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSArray *items = [fm contentsOfDirectoryAtPath:src error:NULL];
        if (!items) ok = NO;
        for (NSString *item in items) {
            NSAutoreleasePool *inner = [[NSAutoreleasePool alloc] init];
            ok = MergeMove([src stringByAppendingPathComponent:item], [dst stringByAppendingPathComponent:item], mode,
                           [backup stringByAppendingPathComponent:item]);
            [inner drain];
            if (!ok) break;
        }
        [pool drain];
        return ok && [fm removeItemAtPath:src error:NULL];
    }
    if (Exists(dst)) {
        if (mode == KeepExisting) return [fm removeItemAtPath:src error:NULL];
        if (backup) {
            if (![fm createDirectoryAtPath:[backup stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL] ||
                !MoveItem(dst, backup)) return NO;
        } else if (IsRealDirectory(src) || IsRealDirectory(dst)) {
            return NO;
        }
    }
    return MoveItem(src, dst);
}

// Lets go of anything that would keep a folder from being deleted.
static void Unlock(NSString *folder) {
    char *paths[2] = { (char *)[folder fileSystemRepresentation], NULL };
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    FTSENT *e;
    while (fts && (e = fts_read(fts))) {
        if (e->fts_info != FTS_D && e->fts_info != FTS_F && e->fts_info != FTS_DNR) continue;
        if (e->fts_statp->st_flags) lchflags(e->fts_accpath, 0);
        if (e->fts_info != FTS_F && (e->fts_statp->st_mode & 0700) != 0700) {
            chmod(e->fts_accpath, 0700);
            if (e->fts_info == FTS_DNR) fts_set(fts, e, FTS_AGAIN);
        }
    }
    if (fts) fts_close(fts);
}

static BOOL RemoveTree(NSString *path) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm removeItemAtPath:path error:NULL]) return YES;
    Unlock(path);
    return [fm removeItemAtPath:path error:NULL];
}

@implementation Unpacker
@synthesize package = _package, destination = _destination, logPath = _logPath, resultPath = _resultPath;
@synthesize deferred = _deferred, mayDefer = _mayDefer;
@synthesize failure = _failure, note = _note, delegate = _delegate;

- (id)initWithPackage:(NSString *)package destination:(NSString *)folder {
    if ((self = [super init])) {
        _package = [package copy];
        _destination = [folder copy];
        NSString *logs = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/GOG UNPACKER"];
        NSString *name = [[[package lastPathComponent] stringByDeletingPathExtension] stringByAppendingPathExtension:@"log"];
        _logPath = [[logs stringByAppendingPathComponent:name] copy];
    }
    return self;
}

- (void)dealloc {
    [_package release]; [_destination release]; [_logPath release]; [_resultPath release];
    [_failure release]; [_note release]; [_temp release]; [_type release]; [_task release]; [_log release];
    [super dealloc];
}

- (BOOL)cancelled { @synchronized(self) { return _cancelled; } }

- (void)signalTask:(int)sig {
    pid_t pid = [_task processIdentifier];
    kill(getpgid(pid) == pid ? -pid : pid, sig); // the script's own helpers as well
}

- (void)cancel {
    @synchronized(self) {
        _cancelled = YES;
        if ([_task isRunning]) {
            [self signalTask:SIGTERM];
            NSTask *stopping = _task;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{
                @synchronized(self) { if (_task == stopping && [_task isRunning]) [self signalTask:SIGKILL]; }
            });
        }
    }
}

- (void)log:(NSString *)line {
    // Not -writeData:, which throws when the disk is full.
    NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (_log) WriteAll([_log fileDescriptor], [data bytes], [data length]);
}

- (void)fail:(NSString *)message {
    if ([self cancelled] || _failure) return;
    _failure = [message copy];
    [self log:[@"ERROR: " stringByAppendingString:message]];
}

- (void)status:(NSString *)s progress:(double)f { [_delegate unpacker:self status:s progress:f]; }

#pragma mark Processes

- (BOOL)launch:(NSTask *)task {
    @synchronized(self) {
        if (_cancelled) return NO;
        @try { [task launch]; }
        @catch (NSException *e) { [self log:[e reason]]; return NO; }
        [_task release];
        _task = [task retain];
    }
    return YES;
}

- (int)finish:(NSTask *)task {
    [task waitUntilExit];
    @synchronized(self) { [_task release]; _task = nil; }
    return [task terminationStatus];
}

#pragma mark Steps

// nil when the package is genuinely signed by GOG, otherwise a description of what's wrong.
- (NSString *)signatureProblem {
    NSTask *t = [[[NSTask alloc] init] autorelease];
    NSPipe *out = [NSPipe pipe];
    [t setLaunchPath:@"/usr/sbin/pkgutil"];
    [t setArguments:[NSArray arrayWithObjects:@"--check-signature", _package, nil]];
    [t setStandardOutput:out];
    [t setStandardError:_log];
    if (![self launch:t]) return @"Its signature couldn’t be checked.";
    NSData *data = [[out fileHandleForReading] readDataToEndOfFile];
    int rc = [self finish:t];
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    [self log:text ? text : @""];

    NSString *marker = @"Developer ID Installer: ", *signer = nil;
    BOOL trusted = NO;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([trimmed hasPrefix:@"Status: "]) // wording differs between versions of macOS
            trusted = [trimmed rangeOfString:@"issued by Apple"].location != NSNotFound || [trimmed rangeOfString:@" trusted by "].location != NSNotFound;
        if ([trimmed hasPrefix:[@"1. " stringByAppendingString:marker]]) {
            signer = [trimmed substringFromIndex:3 + [marker length]];
            break;
        }
    }
    if (rc != 0 || !trusted) return @"It has no valid signature, so there’s no proof it came from GOG.";
    if (!signer) return @"It isn’t signed with an Apple-issued developer certificate.";
    if (![signer hasSuffix:@"(9WS36Q8886)"]) // GOG Sp. z o.o.
        return [NSString stringWithFormat:@"It’s signed by “%@”, which isn’t GOG’s usual signature.", signer];
    return nil;
}

// Streams the archive straight from the package into tar, verifying its checksum on the way.
- (BOOL)extract:(NSDictionary *)entry {
    unsigned long long total = [[entry objectForKey:@"length"] unsignedLongLongValue], done = 0;
    NSString *style = [entry objectForKey:@"checksumStyle"], *expected = [entry objectForKey:@"checksum"];
    BOOL deflated = [[entry objectForKey:@"encoding"] isEqualToString:@"application/x-gzip"];

    if (![self hasRoomFor:total]) return NO;
    // The signature only covers the table of contents; this checksum is what ties the files to it.
    if (![expected length] || !([style isEqualToString:@"sha1"] || [style isEqualToString:@"sha256"] || [style isEqualToString:@"sha512"]))
        FAIL(@"The package has no usable checksum, so its contents can’t be checked.");

    int fd = open([_package fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
    if (fd < 0) FAIL(@"The file can’t be opened.");
    lseek(fd, [[entry objectForKey:@"offset"] longLongValue], SEEK_SET);

    NSString *errPath = [_temp stringByAppendingPathComponent:@".tar-errors"];
    [[NSFileManager defaultManager] createFileAtPath:errPath contents:nil attributes:nil];
    NSTask *tar = [[[NSTask alloc] init] autorelease];
    NSPipe *input = [NSPipe pipe];
    [tar setLaunchPath:@"/usr/bin/tar"];
    [tar setArguments:[NSArray arrayWithObjects:@"-xf", @"-", nil]];
    [tar setCurrentDirectoryPath:_temp];
    [tar setStandardInput:input];
    [tar setStandardOutput:_log];
    [tar setStandardError:[NSFileHandle fileHandleForWritingAtPath:errPath]];
    int sink = [[input fileHandleForWriting] fileDescriptor];
    fcntl(sink, F_SETFD, FD_CLOEXEC);
    if (![self launch:tar]) { close(fd); FAIL(@"The system’s unpacking tool couldn’t be started."); }

    CC_SHA1_CTX sha1; CC_SHA256_CTX sha256; CC_SHA512_CTX sha512;
    CC_SHA1_Init(&sha1); CC_SHA256_Init(&sha256); CC_SHA512_Init(&sha512);
    int digestLength = [style isEqualToString:@"sha1"] ? CC_SHA1_DIGEST_LENGTH
                     : [style isEqualToString:@"sha256"] ? CC_SHA256_DIGEST_LENGTH
                     : [style isEqualToString:@"sha512"] ? CC_SHA512_DIGEST_LENGTH : 0;
    z_stream z; memset(&z, 0, sizeof z);
    BOOL readOK = YES, inflateOK = !deflated || inflateInit2(&z, 47) == Z_OK, sinkOK = YES;
    uint8_t *in = malloc(kChunk), *outBuf = malloc(kChunk);
    int percent = -1, zr = Z_OK;
    while (done < total && readOK && inflateOK && sinkOK && ![self cancelled]) {
        size_t want = (size_t)MIN((unsigned long long)kChunk, total - done);
        ssize_t n = read(fd, in, want);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { readOK = NO; break; }
        if (digestLength == CC_SHA1_DIGEST_LENGTH) CC_SHA1_Update(&sha1, in, (CC_LONG)n);
        else if (digestLength == CC_SHA256_DIGEST_LENGTH) CC_SHA256_Update(&sha256, in, (CC_LONG)n);
        else if (digestLength == CC_SHA512_DIGEST_LENGTH) CC_SHA512_Update(&sha512, in, (CC_LONG)n);
        if (deflated) {
            z.next_in = in; z.avail_in = (uInt)n;
            do {
                z.next_out = outBuf; z.avail_out = kChunk;
                zr = inflate(&z, Z_NO_FLUSH);
                if (zr != Z_OK && zr != Z_STREAM_END && zr != Z_BUF_ERROR) { inflateOK = NO; break; }
                sinkOK = WriteAll(sink, outBuf, kChunk - z.avail_out);
            } while (sinkOK && zr != Z_STREAM_END && z.avail_out == 0);
        } else {
            sinkOK = WriteAll(sink, in, (size_t)n);
        }
        done += (unsigned long long)n;
        if ((int)(done * 100 / total) != percent) {
            percent = (int)(done * 100 / total);
            NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
            [self status:[NSString stringWithFormat:@"Unpacking… %d%%", percent] progress:percent / 100.0];
            [pool drain];
        }
    }
    if (deflated) { if (zr != Z_STREAM_END) inflateOK = NO; inflateEnd(&z); }
    // tar stops reading at the archive's end marker, so trailing padding may be refused; hash the rest anyway.
    while (!sinkOK && done < total && ![self cancelled]) {
        ssize_t n = read(fd, in, (size_t)MIN((unsigned long long)kChunk, total - done));
        if (n <= 0) { readOK = NO; break; }
        if (digestLength == CC_SHA1_DIGEST_LENGTH) CC_SHA1_Update(&sha1, in, (CC_LONG)n);
        else if (digestLength == CC_SHA256_DIGEST_LENGTH) CC_SHA256_Update(&sha256, in, (CC_LONG)n);
        else if (digestLength == CC_SHA512_DIGEST_LENGTH) CC_SHA512_Update(&sha512, in, (CC_LONG)n);
        done += (unsigned long long)n;
    }
    free(in); free(outBuf); close(fd);
    [[input fileHandleForWriting] closeFile];
    int rc = [self finish:tar];
    NSString *errors = [NSString stringWithContentsOfFile:errPath encoding:NSUTF8StringEncoding error:NULL];
    unlink([errPath fileSystemRepresentation]);
    if ([errors length]) [self log:errors];
    if ([self cancelled]) return NO;

    if (rc != 0 && ([errors rangeOfString:@"No space left"].location != NSNotFound || [self freeSpace:_temp] < 1 << 20))
        FAIL(@"The disk is full.");
    if (!readOK) FAIL(@"The package couldn’t be read to the end.");
    {
        uint8_t digest[CC_SHA512_DIGEST_LENGTH];
        if (digestLength == CC_SHA1_DIGEST_LENGTH) CC_SHA1_Final(digest, &sha1);
        else if (digestLength == CC_SHA256_DIGEST_LENGTH) CC_SHA256_Final(digest, &sha256);
        else CC_SHA512_Final(digest, &sha512);
        NSMutableString *hex = [NSMutableString string];
        for (int i = 0; i < digestLength; i++) [hex appendFormat:@"%02x", digest[i]];
        if (![hex isEqualToString:expected]) FAIL(@"The package is damaged. Download it again.");
        [self log:@"Checksum OK"];
    }
    if (rc != 0 || !inflateOK) FAIL(@"The game files couldn’t be unpacked. See the log for details.");
    return YES;
}

// Points GOG's own install script at our folders. Returns the bundle name it will install, or nil.
- (NSString *)patchScript:(NSString *)path {
    NSStringEncoding enc = NSUTF8StringEncoding;
    NSString *script = [NSString stringWithContentsOfFile:path encoding:enc error:NULL];
    if (!script) script = [NSString stringWithContentsOfFile:path encoding:(enc = NSISOLatin1StringEncoding) error:NULL];
    if (!script) return nil;
    BOOL hasLocation = [script rangeOfString:@"gog_bundle_location="].location != NSNotFound, redirected = NO;
    // pkgpath is where the package is; scripts too old to have gog_bundle_location install there.
    NSString *folder = hasLocation ? [_package stringByDeletingLastPathComponent] : _destination;
    NSString *location = ShellQuote([_destination stringByAppendingString:@"/"]), *pkgpath = ShellQuote([folder stringByAppendingString:@"/"]);
    if (enc != NSUTF8StringEncoding) { // so that the paths still come out as UTF-8
        location = [[[NSString alloc] initWithData:[location dataUsingEncoding:NSUTF8StringEncoding] encoding:enc] autorelease];
        pkgpath = [[[NSString alloc] initWithData:[pkgpath dataUsingEncoding:NSUTF8StringEncoding] encoding:enc] autorelease];
    }
    NSCharacterSet *quotes = [NSCharacterSet characterSetWithCharactersInString:@"\"' \t\r;"];
    NSString *bundle = nil;
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *whole in [script componentsSeparatedByString:@"\n"]) {
        NSString *line = [whole stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSRange button = [line rangeOfString:@"default button 2"];
        if ([line hasPrefix:@"gog_bundle_name="]) {
            NSString *name = [[line substringFromIndex:16] stringByTrimmingCharactersInSet:quotes];
            if (bundle && ![name isEqualToString:bundle]) _namesOther = YES;
            bundle = name;
        } else if ([line hasPrefix:@"gog_installer_type="]) {
            [_type release];
            _type = [[[line substringFromIndex:19] stringByTrimmingCharactersInSet:quotes] copy];
        } else if ([line hasPrefix:@"gog_bundle_location="]) {
            line = [@"gog_bundle_location=" stringByAppendingString:location];
            redirected = YES;
        } else if ([line hasPrefix:@"pkgpath="]) {
            line = [@"pkgpath=" stringByAppendingString:pkgpath];
            if (!hasLocation) redirected = YES;
        } else if ([line hasPrefix:@"xattr"]) {
            line = @":"; // needs administrator rights, and our files aren't quarantined
        } else if (button.location != NSNotFound && [line hasSuffix:@"\"`"]) {
            // The dialog's icon lives in Apple's Installer; use a built-in one.
            line = [[line substringToIndex:NSMaxRange(button)]
                    stringByAppendingString:@" with title \\\"GOG UNPACKER\\\" with icon note\"`"];
        } else {
            line = whole;
        }
        [lines addObject:line];
    }
    // Never run a script that would still install to a place of its own choosing.
    if (!redirected || _namesOther) return nil;
    NSData *data = [[lines componentsJoinedByString:@"\n"] dataUsingEncoding:enc];
    if (![data writeToFile:path atomically:NO]) return nil;
    chmod([path fileSystemRepresentation], 0755);
    return bundle;
}

// GOG leaves loose files beside "Contents", which isn't a valid app layout. Move them inside.
- (BOOL)tidyBundle:(NSString *)bundle {
    bundle = [bundle stringByResolvingSymlinksInPath];
    if (!IsRealDirectory(bundle)) return YES;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *contents = [bundle stringByAppendingPathComponent:@"Contents"];
    NSArray *items = [fm contentsOfDirectoryAtPath:bundle error:NULL];
    if (!Exists(contents)) {
        for (NSString *item in items) if ([[item pathExtension] isEqualToString:@"app"]) return YES;
        if (![fm createDirectoryAtPath:contents withIntermediateDirectories:NO attributes:nil error:NULL]) return NO;
    }
    struct stat inside, st;
    if (lstat([contents fileSystemRepresentation], &inside) != 0) return NO;
    for (NSString *item in items) {
        NSString *path = [bundle stringByAppendingPathComponent:item];
        if (lstat([path fileSystemRepresentation], &st) == 0 && st.st_ino == inside.st_ino) continue; // however it's capitalised
        if (!MergeMove(path, [contents stringByAppendingPathComponent:item], ReplaceExisting, nil)) return NO;
    }
    return YES;
}

- (BOOL)runScript:(NSString *)path {
    NSTask *t = [[[NSTask alloc] init] autorelease];
    [t setLaunchPath:path];
    [t setArguments:[NSArray array]];
    [t setCurrentDirectoryPath:_temp];
    [t setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [t setStandardOutput:_log];
    [t setStandardError:_log];
    if (![self launch:t]) FAIL(@"GOG’s setup script couldn’t be started.");
    int rc = [self finish:t];
    if ([self cancelled]) return NO;
    if (rc != 0) FAIL(@"GOG’s setup script failed (error %d). See the log for details.", rc);
    return YES;
}

- (BOOL)makeTemp {
    // Folders left by a crash or power cut. The age check spares other Macs using a shared drive.
    for (NSString *item in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:_destination error:NULL]) {
        struct stat st;
        NSString *path = [_destination stringByAppendingPathComponent:item];
        if ([item hasPrefix:@".pkg2app-"] && lstat([path fileSystemRepresentation], &st) == 0 && S_ISDIR(st.st_mode) &&
            st.st_uid == getuid() && st.st_mtime < time(NULL) - 7 * 86400)
            RemoveTree(path);
    }
    char dir[PATH_MAX], real[PATH_MAX];
    if (![[_destination stringByAppendingPathComponent:@".pkg2app-XXXXXX"] getFileSystemRepresentation:dir maxLength:sizeof dir] ||
        !mkdtemp(dir) || !realpath(dir, real))
        FAIL(@"Can’t write to the folder “%@”. Choose another destination.", [_destination lastPathComponent]);
    _temp = [[[NSFileManager defaultManager] stringWithFileSystemRepresentation:real length:strlen(real)] copy];
    return YES;
}

- (unsigned long long)freeSpace:(NSString *)path {
    NSDictionary *fs = [[NSFileManager defaultManager] attributesOfFileSystemForPath:path error:NULL];
    NSNumber *available = [fs objectForKey:NSFileSystemFreeSize], *purgeable = nil;
    // Like Finder, count what macOS will clear when needed (10.13; a string so older systems load).
    [[NSURL fileURLWithPath:path] getResourceValue:&purgeable forKey:@"NSURLVolumeAvailableCapacityForImportantUsageKey" error:NULL];
    return available ? MAX([available unsignedLongLongValue], [purgeable unsignedLongLongValue]) : ULLONG_MAX;
}

- (BOOL)hasRoomFor:(unsigned long long)bytes {
    if ([self freeSpace:_temp] < bytes)
        FAIL(@"There isn’t enough free space: this game needs at least %.1f GB.", bytes / 1e9);
    return YES;
}

// Visible name, so the old copy can be found even if the Mac loses power halfway.
- (BOOL)moveAside:(NSString *)target to:(NSString **)previous {
    NSString *name = [target lastPathComponent], *path = nil;
    BOOL isApp = [[[name pathExtension] lowercaseString] isEqualToString:@"app"];
    NSString *base = [(isApp ? [name stringByDeletingPathExtension] : name) stringByAppendingString:@" (previous)"];
    for (int i = 1; !path || Exists(path); i++) {
        NSString *n = i == 1 ? base : [base stringByAppendingFormat:@" %d", i];
        path = [[target stringByDeletingLastPathComponent] stringByAppendingPathComponent:isApp ? [n stringByAppendingPathExtension:@"app"] : n];
    }
    if (rename([target fileSystemRepresentation], [path fileSystemRepresentation]) != 0)
        FAIL(@"The existing copy couldn’t be moved aside. Is the game running?");
    *previous = path;
    return YES;
}

- (BOOL)restore:(NSString *)previous to:(NSString *)target {
    RemoveTree(target);
    if (rename([previous fileSystemRepresentation], [target fileSystemRepresentation]) == 0) return YES;
    // Must reach the user, even after Stop.
    NSString *old = _failure;
    _failure = [[NSString alloc] initWithFormat:@"%@ Your old copy is now called “%@”.", old ? old : @"Stopped.", [previous lastPathComponent]];
    [old release];
    [self log:_failure];
    return NO;
}

- (void)addNote:(NSString *)text {
    NSString *old = _note;
    _note = old ? [[NSString alloc] initWithFormat:@"%@ %@", old, text] : [text copy];
    [old release];
}

- (void)discardPrevious:(NSString *)previous {
    BOOL trashed = NO;
    // Checked by selector: the compiler's own version check needs 10.7.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    if ([NSFileManager instancesRespondToSelector:@selector(trashItemAtURL:resultingItemURL:error:)])
        trashed = [[NSFileManager defaultManager] trashItemAtURL:[NSURL fileURLWithPath:previous] resultingItemURL:NULL error:NULL];
#pragma clang diagnostic pop
    if (!trashed)
        [self addNote:[NSString stringWithFormat:@"The old files were kept as “%@”.", [previous lastPathComponent]]];
}

// GOG's script copies a DLC with cp and reports success whatever happens, so compare the result.
- (BOOL)payload:(NSString *)payload arrivedIn:(NSString *)target size:(unsigned long long *)size {
    BOOL scripted = IsRealDirectory([_temp stringByAppendingPathComponent:@"support"]); // may edit what was installed
    char *paths[2] = { (char *)[payload fileSystemRepresentation], NULL };
    size_t skip = strlen(paths[0]);
    const char *base = [target fileSystemRepresentation];
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    FTSENT *e;
    BOOL ok = YES;
    while (fts && (e = fts_read(fts))) {
        if (e->fts_info != FTS_F && e->fts_info != FTS_SL) continue;
        if (size) { *size += (unsigned long long)e->fts_statp->st_size; continue; }
        if (e->fts_level == 1 && e->fts_name[0] == '.') continue;
        char path[PATH_MAX];
        struct stat st;
        snprintf(path, sizeof path, "%s%s", base, e->fts_path + skip);
        if (lstat(path, &st) != 0 || (e->fts_info == FTS_F && !scripted && st.st_size != e->fts_statp->st_size)) {
            [self log:[NSString stringWithFormat:@"Not installed completely: %s", e->fts_path + skip]];
            ok = NO;
        }
    }
    if (fts) fts_close(fts);
    return ok;
}

- (BOOL)install {
    NSString *script = [_temp stringByAppendingPathComponent:@"postinstall"];
    if (!Exists(script)) FAIL(@"This package doesn’t contain a GOG game.");
    NSString *name = [self patchScript:script];
    if (![name length] || [name hasPrefix:@"."] ||
        [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/$`\""]].location != NSNotFound)
        FAIL(@"This package doesn’t contain a GOG game, or uses a layout GOG UNPACKER doesn’t know.");

    BOOL isApp = [[[name pathExtension] lowercaseString] isEqualToString:@"app"];
    if (isApp && ![self tidyBundle:[_temp stringByAppendingPathComponent:@"payload"]])
        FAIL(@"The game files couldn’t be arranged.");

    NSString *target = [_destination stringByAppendingPathComponent:name], *previous = nil;
    BOOL merging = [_type isEqualToString:@"dlc"];
    if (merging && !Exists(target)) {
        if (_mayDefer) { _deferred = YES; return NO; }
        FAIL(@"This is a DLC, and “%@” isn’t in the destination folder. Unpack the game first.", name);
    }
    if ([self cancelled]) return NO;
    if (!merging && Exists(target)) {
        // GOG's script for a full game deletes the existing copy, so nothing can be added with it.
        // Old scripts that don't state their type may belong to a DLC.
        ConflictChoice choice = [_delegate unpacker:self choiceForExistingItem:target canMerge:_type == nil];
        if (choice == ConflictCancel) [self cancel];
        if ([self cancelled]) return NO;
        merging = (choice == ConflictMerge);
        if (!merging) {
            if (![self moveAside:target to:&previous]) return NO;
        }
    }

    BOOL ok;
    @try { ok = [self runScript:script into:target merging:merging isApp:isApp]; }
    @catch (NSException *e) { [self fail:[e reason]]; ok = NO; }
    if (!ok) {
        if (previous) [self restore:previous to:target];
        else if (!merging) RemoveTree(target);
        return NO;
    }
    if (previous) [self discardPrevious:previous];
    if (merging) [self addNote:[NSString stringWithFormat:@"Added to “%@”.", name]];
    LSRegisterURL((CFURLRef)[NSURL fileURLWithPath:target], true);
    _resultPath = [target copy];
    return YES;
}

- (BOOL)runScript:(NSString *)script into:(NSString *)target merging:(BOOL)merging isApp:(BOOL)isApp {
    NSString *payload = [_temp stringByAppendingPathComponent:@"payload"];
    if (merging) { // copied, not moved
        unsigned long long size = 0;
        [self payload:payload arrivedIn:target size:&size];
        if (![self hasRoomFor:size]) return NO;
    }
    [self status:@"Running GOG’s setup…" progress:-1];
    if (![self runScript:script]) return NO;
    if (!Exists(target)) FAIL(@"GOG’s setup script finished but didn’t install the game. See the log.");
    if (merging) {
        if (![self payload:payload arrivedIn:target size:NULL]) FAIL(@"Some files couldn’t be added to the game. See the log for details.");
    } else if (_type) {
        for (NSString *item in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:payload error:NULL])
            if (![item hasPrefix:@"."]) FAIL(@"GOG’s setup script couldn’t install all files. See the log.");
    }
    if (isApp) {
        if (![self tidyBundle:target]) FAIL(@"The installed files couldn’t be arranged.");
        if (!IsRealDirectory([target stringByAppendingPathComponent:@"Contents/MacOS"]))
            FAIL(@"The installed app is incomplete. If this is a DLC or patch, unpack it next to the game.");
    }
    return ![self cancelled];
}

- (BOOL)run {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[_logPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createFileAtPath:_logPath contents:nil attributes:nil];
    _log = [[NSFileHandle fileHandleForWritingAtPath:_logPath] retain];
    if (!_log) _log = [[NSFileHandle fileHandleWithNullDevice] retain];
    [self log:[NSString stringWithFormat:@"Package: %@\nDestination: %@", _package, _destination]];

    BOOL ok;
    @try { ok = [[[_package pathExtension] lowercaseString] isEqualToString:@"exe"] ? [self runExe] : [self runPackage]; }
    @catch (NSException *e) { [self fail:[NSString stringWithFormat:@"Something went wrong: %@", [e reason]]]; ok = NO; }
    if (_temp) {
        if (![self cancelled]) [self status:@"Cleaning up…" progress:-1];
        if (!RemoveTree(_temp))
            [self log:[@"Couldn’t remove the temporary folder " stringByAppendingString:_temp]];
    }
    [self log:ok ? [@"Installed " stringByAppendingString:_resultPath] : _deferred ? @"Waiting for the main game." : @"Not installed."];
    return ok;
}

- (BOOL)runPackage {
    [self status:@"Checking the package…" progress:-1];
    NSString *error = nil;
    NSDictionary *entry = [XarScripts locateInPackage:_package error:&error];
    if (!entry) FAIL(@"%@", error);
    struct stat before, after;
    if (stat([_package fileSystemRepresentation], &before) != 0) FAIL(@"The file can’t be opened.");
    NSString *problem = [self signatureProblem];
    if ([self cancelled]) return NO;
    if (problem) {
        [self log:problem];
        if (![_delegate unpacker:self shouldTrustPackageWithProblem:problem]) { [self cancel]; return NO; }
    }
    if (![self makeTemp] || ![self extract:entry]) return NO;
    // What was checked must be what was unpacked.
    if (stat([_package fileSystemRepresentation], &after) != 0 || before.st_ino != after.st_ino || before.st_dev != after.st_dev ||
        before.st_size != after.st_size || before.st_mtime != after.st_mtime || before.st_ctime != after.st_ctime)
        FAIL(@"The package changed while it was being unpacked. Try again.");
    return [self install];
}
@end
