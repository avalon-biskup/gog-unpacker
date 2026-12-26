// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
// Windows installers. GOG builds them with Inno Setup; the bundled innoextract unpacks them
// without Wine, checking every file against the checksum stored in the installer.
#import "UnpackerPrivate.h"
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <sys/xattr.h>
#include <unistd.h>

static NSString *Between(NSString *s, NSString *open, NSString *close) {
    NSRange a = [s rangeOfString:open];
    if (a.location == NSNotFound) return nil;
    NSUInteger from = NSMaxRange(a);
    NSRange b = [s rangeOfString:close options:0 range:NSMakeRange(from, [s length] - from)];
    return b.location == NSNotFound ? nil : [s substringWithRange:NSMakeRange(from, b.location - from)];
}

NSString *DigitsAfter(NSString *s, NSString *marker) {
    NSRange r = [s rangeOfString:marker];
    if (r.location == NSNotFound) return nil;
    NSScanner *scan = [NSScanner scannerWithString:[s substringFromIndex:NSMaxRange(r)]];
    NSString *digits = nil;
    [scan setCharactersToBeSkipped:[NSCharacterSet characterSetWithCharactersInString:@" \t\r\n:\""]];
    [scan scanCharactersFromSet:[NSCharacterSet decimalDigitCharacterSet] intoString:&digits];
    return digits;
}

static NSString *MD5OfFile(NSString *path) {
    int fd = open([path fileSystemRepresentation], O_RDONLY);
    if (fd < 0) return nil;
    CC_MD5_CTX c; CC_MD5_Init(&c);
    static const size_t size = 1 << 20;
    void *buf = malloc(size);
    ssize_t n;
    while ((n = read(fd, buf, size)) > 0) CC_MD5_Update(&c, buf, (CC_LONG)n);
    free(buf); close(fd);
    uint8_t d[CC_MD5_DIGEST_LENGTH]; CC_MD5_Final(d, &c);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", d[i]];
    return hex;
}

// The installer's language closest to the Mac's own. nil if there's no choice to make.
static NSString *BestLanguage(NSArray *offered) {
    if ([offered count] < 2) return nil;
    NSLocale *english = [[[NSLocale alloc] initWithLocaleIdentifier:@"en"] autorelease];
    NSArray *wanted = [[NSLocale preferredLanguages] arrayByAddingObject:@"en-US"];
    for (NSString *tag in wanted) {
        NSString *want = [[tag stringByReplacingOccurrencesOfString:@"_" withString:@"-"] lowercaseString];
        NSString *code = [[want componentsSeparatedByString:@"-"] objectAtIndex:0];
        NSString *name = [[english displayNameForKey:NSLocaleLanguageCode value:code] lowercaseString];
        BOOL brazil = [want isEqualToString:@"pt-br"];
        for (int pass = 0; pass < 2; pass++) for (NSString *o in offered) {
            NSString *have = [[o stringByReplacingOccurrencesOfString:@"_" withString:@"-"] lowercaseString];
            if (pass == 0 ? ([want isEqualToString:have] || [want hasPrefix:[have stringByAppendingString:@"-"]] ||
                             (brazil && [have hasPrefix:@"brazil"]))
                          : ([have isEqualToString:code] || [have hasPrefix:[code stringByAppendingString:@"-"]] ||
                             ([name length] && [have hasPrefix:name])))
                return o;
        }
    }
    return [offered objectAtIndex:0];
}

NSTask *InnoextractTask(NSArray *arguments, NSString *folder) {
    NSTask *t = [[[NSTask alloc] init] autorelease];
    NSString *tool = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"innoextract/bin/innoextract"];
    NSString *sandbox = @"/usr/bin/sandbox-exec";
    arguments = [[NSArray arrayWithObjects:@"-c", @"0", nil] arrayByAddingObjectsFromArray:arguments];
    // The installer isn't verified as GOG's, so a flaw in innoextract mustn't be able to do damage: it can
    // only write to this folder, has no network, and can't start or talk to other programs.
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:sandbox]) {
        NSString *rules = @"(version 1)(allow default)(deny network*)(deny file-write*)(deny process-fork)(deny process-exec*)"
                          @"(deny mach-lookup)(deny appleevent-send)(allow process-exec (literal (param \"TOOL\")))"
                          @"(allow file-write* (literal \"/dev/null\") (subpath (param \"DIR\")))";
        NSString *dir = [@"DIR=" stringByAppendingString:folder ? folder : @"/var/empty"];
        char real[PATH_MAX]; // the sandbox compares resolved paths
        if (realpath([tool fileSystemRepresentation], real)) tool = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:real length:strlen(real)];
        arguments = [[NSArray arrayWithObjects:@"-D", dir, @"-D", [@"TOOL=" stringByAppendingString:tool], @"-p", rules, tool, nil] arrayByAddingObjectsFromArray:arguments];
        tool = sandbox;
    }
    [t setLaunchPath:tool];
    [t setArguments:arguments];
    NSMutableDictionary *env = [[[[NSProcessInfo processInfo] environment] mutableCopy] autorelease];
    [env setObject:@"en_US.UTF-8" forKey:@"LC_ALL"];
    [t setEnvironment:env];
    [t setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    return t;
}

@implementation Unpacker (Exe)

- (NSTask *)innoextract:(NSArray *)arguments {
    NSTask *t = InnoextractTask(arguments, _temp);
    [t setStandardError:_log];
    return t;
}

- (NSString *)output:(NSArray *)arguments status:(int *)rc {
    NSTask *t = [self innoextract:arguments];
    NSPipe *out = [NSPipe pipe];
    [t setStandardOutput:out];
    *rc = -1;
    if (![self launch:t]) return @"";
    NSData *data = [[out fileHandleForReading] readDataToEndOfFile];
    *rc = [self finish:t];
    NSString *s = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!s) s = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    return s;
}

// The installed game with this GOG id, among the folders of the destination.
- (NSString *)installedGame:(NSString *)gameID {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *file = [NSString stringWithFormat:@"goggame-%@.info", gameID];
    for (NSString *name in [fm contentsOfDirectoryAtPath:_destination error:NULL]) {
        if ([name hasPrefix:@"."] || [name rangeOfString:@" (previous)"].location != NSNotFound) continue;
        NSString *folder = [_destination stringByAppendingPathComponent:name];
        if (Exists([folder stringByAppendingPathComponent:file])) return folder;
    }
    return nil;
}

- (BOOL)unpackTo:(NSString *)folder language:(NSArray *)language warnings:(NSString **)warnings {
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"-m", @"-s", @"-p", @"1", @"-T", @"local", @"-d", folder, nil];
    [args addObjectsFromArray:language];
    [args addObject:_package];
    NSTask *t = [self innoextract:args];
    NSPipe *out = [NSPipe pipe];
    [t setStandardOutput:out];
    [t setStandardError:out]; // progress and warnings arrive together
    if (![self launch:t]) FAIL(@"The Windows installer couldn’t be unpacked.");
    NSMutableString *messages = [NSMutableString string];
    NSMutableData *line = [NSMutableData data];
    int percent = -1;
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSData *chunk = [[out fileHandleForReading] availableData];
        const char *p = [chunk bytes];
        NSUInteger n = [chunk length];
        for (NSUInteger i = 0; i < n; i++) {
            if (p[i] != '\r' && p[i] != '\n') { [line appendBytes:p + i length:1]; continue; }
            NSString *s = [[[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding] autorelease];
            if (!s) s = [[[NSString alloc] initWithData:line encoding:NSISOLatin1StringEncoding] autorelease];
            [line setLength:0];
            s = [s stringByReplacingOccurrencesOfString:@"\033[K" withString:@""];
            NSRange bar = [s rangeOfString:@"%"];
            if ([s hasPrefix:@"["] && bar.location != NSNotFound) {
                NSString *before = [s substringToIndex:bar.location];
                NSRange close = [before rangeOfString:@"]" options:NSBackwardsSearch];
                int now = close.location == NSNotFound ? percent : [[before substringFromIndex:NSMaxRange(close)] intValue];
                if (now != percent) {
                    percent = now;
                    [self status:[NSString stringWithFormat:@"Unpacking… %d%%", percent] progress:percent / 100.0];
                }
            } else if ([[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] length]) {
                [messages appendFormat:@"%@\n", s];
            }
        }
        [pool drain];
        if (n == 0) break;
    }
    int rc = [self finish:t];
    if ([messages length]) [self log:messages];
    if ([self cancelled]) return NO;
    if (rc != 0) {
        NSString *lower = [messages lowercaseString];
        if ([lower rangeOfString:@"could not open output"].location != NSNotFound || [lower rangeOfString:@"no space"].location != NSNotFound ||
            [lower rangeOfString:@"write error"].location != NSNotFound)
            FAIL(@"The game files couldn’t be written. Is the disk full?");
        if ([lower rangeOfString:@".bin"].location != NSNotFound && [lower rangeOfString:@"could not open"].location != NSNotFound)
            FAIL(@"One of its .bin files is missing. Put all of them next to the .exe.");
        FAIL(@"The installer is damaged or incomplete. Download it again.");
    }
    *warnings = messages;
    return YES;
}

// Nothing may be missing; and innoextract only warns when it can't re-check a file it assembled
// from pieces, so compare those with the installer's checksum here.
- (BOOL)verify:(NSString *)folder listing:(NSArray *)listing warnings:(NSString *)warnings {
    int missing = 0;
    BOOL ok = YES;
    for (NSString *line in listing) {
        if ([self cancelled]) return NO;
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSRange md5 = [line rangeOfString:@" MD5 " options:NSBackwardsSearch];
        NSArray *parts = [line componentsSeparatedByString:@"\""]; // names are the odd parts
        for (NSUInteger i = 1; i < [parts count]; i += 2) {
            NSString *name = [parts objectAtIndex:i], *path = [folder stringByAppendingPathComponent:name];
            if (!Exists(path)) { missing++; [self log:[@"Missing: " stringByAppendingString:name]]; continue; }
            if ([warnings rangeOfString:[NSString stringWithFormat:@"Could not read back \"%@\"", path]].location == NSNotFound) continue;
            NSString *want = md5.location == NSNotFound || [line length] < NSMaxRange(md5) + 32
                ? nil : [line substringWithRange:NSMakeRange(NSMaxRange(md5), 32)];
            if (want && [want isEqualToString:MD5OfFile(path)]) continue;
            ok = NO;
            [self fail:[NSString stringWithFormat:@"“%@” couldn’t be unpacked correctly. Only GOG’s own installer can unpack this game.",
                        [name lastPathComponent]]];
        }
        [pool drain];
    }
    if (missing) [self fail:[NSString stringWithFormat:@"%d files are missing after unpacking. See the log for details.", missing]];
    return ok && !missing && ![self cancelled];
}

// A downloaded installer's files stay marked as downloaded, so Gatekeeper still checks any Mac program among them.
- (void)copyQuarantineTo:(NSString *)folder {
    char value[1024];
    ssize_t n = getxattr([_package fileSystemRepresentation], "com.apple.quarantine", value, sizeof value, 0, 0);
    if (n <= 0) return;
    char *paths[2] = { (char *)[folder fileSystemRepresentation], NULL };
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT, NULL);
    FTSENT *e;
    while (fts && (e = fts_read(fts)))
        if (e->fts_info != FTS_DP) setxattr(e->fts_accpath, "com.apple.quarantine", value, (size_t)n, 0, XATTR_NOFOLLOW);
    if (fts) fts_close(fts);
}

- (BOOL)runExe {
    NSFileManager *fm = [NSFileManager defaultManager];
    int rc;
    [self status:@"Checking the installer…" progress:-1];
    if ([[[_package lastPathComponent] lowercaseString] hasPrefix:@"patch_"])
        FAIL(@"This is a patch, not a full installer. Patches only run in Windows or CrossOver.");
    NSFileHandle *part = [NSFileHandle fileHandleForReadingAtPath:[[_package stringByDeletingPathExtension] stringByAppendingString:@"-1.bin"]];
    if ([[part readDataOfLength:4] isEqualToData:[NSData dataWithBytes:"Rar!" length:4]])
        FAIL(@"This older GOG installer keeps its files in RAR archives, which GOG UNPACKER can’t read.");
    [self output:[NSArray arrayWithObject:@"--version"] status:&rc];
    if ([self cancelled]) return NO;
    if (rc != 0) FAIL(@"Windows installers can’t be unpacked on this version of macOS.");

    NSString *info = [self output:[NSArray arrayWithObjects:@"-i", @"--list-languages", @"--gog-game-id", _package, nil] status:&rc];
    if ([self cancelled]) return NO;
    [self log:info];
    NSString *title = Between(info, @"Inspecting \"", @"\" - setup data");
    if (!title) FAIL(@"This isn’t a GOG installer, or it’s a version GOG UNPACKER can’t read.");
    NSString *gameID = DigitsAfter(info, @"GOG.com game ID is");
    NSMutableArray *languages = [NSMutableArray array];
    for (NSString *line in [info componentsSeparatedByString:@"\n"])
        if ([line hasPrefix:@" - "])
            [languages addObject:[[[line substringFromIndex:3] componentsSeparatedByString:@":"] objectAtIndex:0]];
    NSString *best = BestLanguage(languages);
    NSArray *language = best ? [NSArray arrayWithObject:[@"--language=" stringByAppendingString:best]] : [NSArray array];
    [self log:[NSString stringWithFormat:@"Language: %@", best ? best : @"(all)"]];

    if (![self makeTemp]) return NO;

    // GOG's own metadata says whether this is a DLC, and of which game.
    NSString *base = nil;
    if (gameID) {
        NSString *probe = [_temp stringByAppendingPathComponent:@"probe"], *file = [NSString stringWithFormat:@"goggame-%@.info", gameID];
        NSArray *args = [NSArray arrayWithObjects:@"-m", @"-s", @"-I", file, @"-d", probe, nil];
        [self output:[[args arrayByAddingObjectsFromArray:language] arrayByAddingObject:_package] status:&rc];
        NSString *json = [NSString stringWithContentsOfFile:[probe stringByAppendingPathComponent:file] encoding:NSUTF8StringEncoding error:NULL];
        if (!json) json = [NSString stringWithContentsOfFile:[[probe stringByAppendingPathComponent:@"app"] stringByAppendingPathComponent:file]
                                                    encoding:NSUTF8StringEncoding error:NULL];
        NSString *root = json ? DigitsAfter(json, @"\"rootGameId\"") : nil;
        if ([self cancelled]) return NO;
        if (root && ![root isEqualToString:gameID]) {
            base = [self installedGame:root];
            if (!base && _mayDefer) { _deferred = YES; return NO; }
            if (!base) FAIL(@"This is a DLC, and its game isn’t in the destination folder. Unpack the game first.");
        }
    }

    NSArray *listArgs = [NSArray arrayWithObjects:@"-l", @"-m", @"--list-sizes", @"--list-checksums", nil];
    NSString *list = [self output:[[listArgs arrayByAddingObjectsFromArray:language] arrayByAddingObject:_package] status:&rc];
    if ([self cancelled]) return NO;
    if (rc != 0) FAIL(@"The installer’s file list couldn’t be read. Download it again.");
    NSMutableArray *listing = [NSMutableArray array];
    double bytes = 0;
    for (NSString *line in [list componentsSeparatedByString:@"\n"]) {
        if (![line hasPrefix:@" - \""]) continue;
        [listing addObject:line];
        NSString *tail = [[line componentsSeparatedByString:@"\""] lastObject]; // sizes follow the last name
        NSRange paren = [tail rangeOfString:@"("];
        if (paren.location == NSNotFound) continue;
        NSScanner *scan = [NSScanner scannerWithString:[tail substringFromIndex:NSMaxRange(paren)]];
        double size = 0; NSString *unit = @"";
        [scan scanDouble:&size];
        [scan scanCharactersFromSet:[NSCharacterSet letterCharacterSet] intoString:&unit];
        if ([unit hasPrefix:@"K"]) size *= 1024;
        else if ([unit hasPrefix:@"M"]) size *= 1048576;
        else if ([unit hasPrefix:@"G"]) size *= 1073741824;
        bytes += size;
    }
    if (![listing count]) FAIL(@"This installer doesn’t contain a game.");
    if (![self hasRoomFor:(unsigned long long)bytes]) return NO;

    NSString *files = [_temp stringByAppendingPathComponent:@"game"], *warnings = nil;
    if (![self unpackTo:files language:language warnings:&warnings]) return NO;
    [self status:@"Checking the files…" progress:-1];
    if (![self verify:files listing:listing warnings:warnings]) return NO;

    // Put everything where GOG's installer would.
    NSString *app = [files stringByAppendingPathComponent:@"app"];
    if (IsRealDirectory(app)) {
        NSString *aside = [_temp stringByAppendingPathComponent:@"app"];
        if (rename([app fileSystemRepresentation], [aside fileSystemRepresentation]) != 0 || !MergeMove(aside, files, KeepExisting, nil))
            FAIL(@"The game files couldn’t be arranged.");
    }
    [fm removeItemAtPath:[files stringByAppendingPathComponent:@"commonappdata"] error:NULL]; // GOG's Windows uninstaller
    NSString *support = [files stringByAppendingPathComponent:@"__support/app"];
    if (IsRealDirectory(support) && !MergeMove(support, files, KeepExisting, nil)) FAIL(@"The game files couldn’t be arranged.");

    [self copyQuarantineTo:files];

    NSMutableCharacterSet *bad = [[[NSCharacterSet controlCharacterSet] mutableCopy] autorelease];
    [bad addCharactersInString:@"<>:\"/\\|?*"];
    NSString *name = [[title componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@""];
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ."]];
    if (![name length]) name = [[_package lastPathComponent] stringByDeletingPathExtension];
    NSString *target = base ? base : [_destination stringByAppendingPathComponent:name], *previous = nil;
    BOOL merge = base != nil;
    if ([self cancelled]) return NO;
    if (!base && Exists(target)) {
        ConflictChoice choice = [_delegate unpacker:self choiceForExistingItem:target canMerge:YES];
        if (choice == ConflictCancel) [self cancel];
        if ([self cancelled]) return NO;
        merge = choice == ConflictMerge;
        if (!merge && ![self moveAside:target to:&previous]) return NO;
    }
    // Galaxy's cache for the store page: a DLC brings its own under the same name, the game's is the right one.
    if (base && Exists([base stringByAppendingPathComponent:@"webcache.zip"]))
        [fm removeItemAtPath:[files stringByAppendingPathComponent:@"webcache.zip"] error:NULL];
    if (merge) {
        // Nothing vouches for an .exe's origin, so what it replaces in the game goes to the Trash.
        NSString *replaced = [NSString stringWithFormat:@"%@ (files replaced by %@)", [target lastPathComponent], name];
        if ([replaced lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 240) replaced = @"Replaced game files";
        NSString *path = [_destination stringByAppendingPathComponent:replaced];
        for (int i = 2; Exists(path); i++) path = [_destination stringByAppendingPathComponent:[replaced stringByAppendingFormat:@" %d", i]];
        BOOL ok;
        @try { ok = MergeMove(files, target, ReplaceExisting, path); }
        @catch (NSException *e) { [self log:[e reason]]; ok = NO; }
        if (!ok) {
            if (Exists(path)) MergeMove(path, target, ReplaceExisting, nil);
            FAIL(Exists(path) ? @"The files couldn’t all be added. The game’s original files are in “%@”."
                              : @"The files couldn’t all be added to the game, so its own files were put back.", [path lastPathComponent]);
        }
        if (Exists(path)) [self discardPrevious:path];
        [self addNote:[NSString stringWithFormat:@"Added to “%@”.", [target lastPathComponent]]];
    } else if (rename([files fileSystemRepresentation], [target fileSystemRepresentation]) != 0) {
        [self fail:@"The game couldn’t be moved into place."];
        if (previous) [self restore:previous to:target];
        return NO;
    }
    if (previous) [self discardPrevious:previous];
    _resultPath = [target copy];
    return YES;
}
@end
