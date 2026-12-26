// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
// Stands in for innoextract in tests. A fake "installer" is a text file: title, game id, root game id,
// folder with the files, and optionally "missing", "slow" or "escape" (tries to break out of the sandbox).
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <spawn.h>

int main(int argc, const char *argv[]) { @autoreleasepool {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    if ([args containsObject:@"--version"]) return 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *exe = [args lastObject];
    NSArray *f = [[NSString stringWithContentsOfFile:exe encoding:NSUTF8StringEncoding error:NULL] componentsSeparatedByString:@"\n"];
    NSString *extra = f[4], *out = [args containsObject:@"-d"] ? args[[args indexOfObject:@"-d"] + 1] : nil;
    if ([args containsObject:@"-i"]) {
        printf("Inspecting \"%s\" - setup data version 5.6.2 (unicode)\nGOG.com game ID is %s\n", [f[0] UTF8String], [f[1] UTF8String]);
    } else if ([args containsObject:@"-l"]) {
        for (NSString *p in [fm enumeratorAtPath:f[3]]) {
            NSData *d = [NSData dataWithContentsOfFile:[f[3] stringByAppendingPathComponent:p]];
            if (!d) continue; // a folder
            unsigned char md[16];
            CC_MD5([d bytes], (CC_LONG)[d length], md);
            printf(" - \"%s\" (1 KiB) MD5 ", [p UTF8String]);
            for (int i = 0; i < 16; i++) printf("%02x", md[i]);
            printf("\n");
        }
        if ([extra isEqual:@"missing"]) printf(" - \"gone.dat\" (1 KiB)\n");
    } else if ([args containsObject:@"-I"]) {
        [fm createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *json = [NSString stringWithFormat:@"{\"gameId\": \"%@\", \"rootGameId\": \"%@\"}", f[1], f[2]];
        [json writeToFile:[out stringByAppendingPathComponent:args[[args indexOfObject:@"-I"] + 1]] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    } else {
        [fm copyItemAtPath:f[3] toPath:out error:NULL];
        if ([extra isEqual:@"slow"]) sleep(5);
        if ([extra isEqual:@"escape"]) {
            [@"bad" writeToFile:[[exe stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"escaped"] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
            char *echo[] = { "/bin/echo", NULL };
            pid_t pid;
            if (posix_spawn(&pid, echo[0], NULL, NULL, echo, NULL) == 0) [@"" writeToFile:[out stringByAppendingPathComponent:@"spawned"] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        }
    }
    return 0;
} }
