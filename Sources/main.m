// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import <Cocoa/Cocoa.h>
#include <signal.h>
#import "AppController.h"
#import "Batch.h"
#import "Unpacker.h"

static void Ignore(int s) { (void)s; } // a handler, unlike SIG_IGN, isn't inherited by child processes

// gog-unpacker --unpack [--to FOLDER] [--merge | --replace] [--trust] FILE_OR_FOLDER...
@interface CommandLine : NSObject <UnpackerDelegate> {
@public
    ConflictChoice conflict;
    BOOL trust;
    NSString *last;
}
@end

@implementation CommandLine
- (void)unpacker:(Unpacker *)u status:(NSString *)status progress:(double)fraction {
    NSString *kind = [[status componentsSeparatedByString:@"…"] objectAtIndex:0];
    if (![kind isEqualToString:last]) { printf("  %s…\n", [kind UTF8String]); fflush(stdout); }
    [last release]; last = [kind copy];
}
- (BOOL)unpacker:(Unpacker *)u shouldTrustPackageWithProblem:(NSString *)problem {
    printf("  %s%s\n", [problem UTF8String], trust ? "" : " Use --trust to unpack it anyway.");
    return trust;
}
- (ConflictChoice)unpacker:(Unpacker *)u choiceForExistingItem:(NSString *)path canMerge:(BOOL)canMerge {
    if (conflict == ConflictMerge && !canMerge) {
        printf("  “%s” already exists, and this full installer can only --replace it.\n", [[path lastPathComponent] UTF8String]);
        return ConflictCancel;
    }
    if (conflict == ConflictCancel) printf("  “%s” already exists. Use --replace or --merge.\n", [[path lastPathComponent] UTF8String]);
    return conflict;
}
@end

static Unpacker *gCurrent;
static BOOL gStopped;

// Ctrl-C and friends stop cleanly: the script is ended and an old copy is put back.
static void StopOnSignal(int sig) {
    signal(sig, Ignore);
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)sig, 0, dispatch_get_global_queue(0, 0));
    dispatch_source_set_event_handler(source, ^{
        @synchronized([CommandLine class]) { gStopped = YES; [gCurrent cancel]; }
    });
    dispatch_resume(source);
}

static int RunCommandLine(NSArray *args) {
    StopOnSignal(SIGINT); StopOnSignal(SIGTERM); StopOnSignal(SIGHUP);
    CommandLine *cli = [[[CommandLine alloc] init] autorelease];
    NSString *destination = nil;
    NSMutableArray *paths = [NSMutableArray array];
    NSString *cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    for (NSUInteger i = 0; i < [args count]; i++) {
        NSString *a = [args objectAtIndex:i];
        if ([a isEqualToString:@"--merge"]) cli->conflict = ConflictMerge;
        else if ([a isEqualToString:@"--replace"]) cli->conflict = ConflictReplace;
        else if ([a isEqualToString:@"--trust"]) cli->trust = YES;
        else {
            BOOL to = [a isEqualToString:@"--to"];
            if (to && ++i == [args count]) { fprintf(stderr, "--to needs a folder\n"); return 2; }
            NSString *p = [args objectAtIndex:i];
            if (![p isAbsolutePath]) p = [cwd stringByAppendingPathComponent:p];
            p = [p stringByStandardizingPath];
            if (to) destination = p; else [paths addObject:p];
        }
    }
    NSMutableArray *queue = [NSMutableArray arrayWithArray:InstallersInPaths(paths)];
    if (![queue count]) { fprintf(stderr, "No GOG installers found.\n"); return 2; }
    int failed = 0;
    NSUInteger deferred = 0; // trailing entries that already waited once without progress
    while ([queue count] && !gStopped) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSString *file = [[[queue objectAtIndex:0] retain] autorelease];
        [queue removeObjectAtIndex:0];
        printf("%s\n", [[file lastPathComponent] UTF8String]);
        Unpacker *u = [[Unpacker alloc] initWithPackage:file destination:destination ? destination : HomeFolder(file)];
        [u setDelegate:cli];
        [u setMayDefer:[queue count] > deferred];
        [cli->last release]; cli->last = nil;
        @synchronized([CommandLine class]) { gCurrent = u; if (gStopped) [u cancel]; }
        if ([u run]) { printf("  OK: %s %s\n", [[u resultPath] UTF8String], [u note] ? [[u note] UTF8String] : ""); deferred = 0; }
        else if ([u deferred]) { printf("  Waiting for its game\n"); [queue addObject:file]; deferred++; }
        else { failed++; printf("  FAILED: %s\n", [u failure] ? [[u failure] UTF8String] : "cancelled"); }
        @synchronized([CommandLine class]) { gCurrent = nil; }
        [u release];
        [pool drain];
    }
    return failed ? 1 : 0;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    signal(SIGPIPE, Ignore);
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    if ([args count] > 1 && [[args objectAtIndex:1] isEqualToString:@"--unpack"]) {
        int rc = RunCommandLine([args subarrayWithRange:NSMakeRange(2, [args count] - 2)]);
        [pool drain];
        return rc;
    }
    [NSApplication sharedApplication];
    AppController *controller = [[AppController alloc] init];
    [NSApp setDelegate:controller];
    [NSApp run];
    [pool drain];
    return 0;
}
