// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import "Unpacker.h"

#define FAIL(...) do { [self fail:[NSString stringWithFormat:__VA_ARGS__]]; return NO; } while (0)

BOOL Exists(NSString *path);          // true for dangling symlinks too
BOOL IsRealDirectory(NSString *path); // false for symlinks
// rename(2), or a copy if the two are on different volumes. Replaces an existing file.
BOOL MoveItem(NSString *src, NSString *dst);
// Moves src into dst, merging directories; follows dst's own links to directories.
// KeepExisting drops the incoming item instead. Existing items that get replaced are moved into
// the folder `backup`; without one, files are replaced and a file/directory clash fails.
typedef enum { ReplaceExisting, KeepExisting } MergeMode;
BOOL MergeMove(NSString *src, NSString *dst, MergeMode mode, NSString *backup);

// Runs innoextract without network access, able to write only to `folder` (a resolved path; nil: nowhere).
NSTask *InnoextractTask(NSArray *arguments, NSString *folder);
// The number that follows `label`, as text.
NSString *DigitsAfter(NSString *text, NSString *label);

@interface Unpacker (Private)
- (void)log:(NSString *)line;
- (void)fail:(NSString *)message;
- (void)status:(NSString *)s progress:(double)f;
- (BOOL)launch:(NSTask *)task;
- (int)finish:(NSTask *)task;
- (BOOL)makeTemp;
- (BOOL)hasRoomFor:(unsigned long long)bytes;
- (BOOL)moveAside:(NSString *)target to:(NSString **)previous;
- (BOOL)restore:(NSString *)previous to:(NSString *)target;
- (void)discardPrevious:(NSString *)previous;
- (void)addNote:(NSString *)text;
@end

@interface Unpacker (Exe)
- (BOOL)runExe;
@end
