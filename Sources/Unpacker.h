// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
// Unpacks one GOG installer: a macOS .pkg or a Windows setup .exe. Runs synchronously; call it from a background thread.
#import <Foundation/Foundation.h>

typedef enum { ConflictCancel, ConflictReplace, ConflictMerge } ConflictChoice;

@class Unpacker;
@protocol UnpackerDelegate <NSObject>
// All of these are called on the thread running -run.
- (void)unpacker:(Unpacker *)u status:(NSString *)status progress:(double)fraction; // < 0: indeterminate
- (BOOL)unpacker:(Unpacker *)u shouldTrustPackageWithProblem:(NSString *)problem;
- (ConflictChoice)unpacker:(Unpacker *)u choiceForExistingItem:(NSString *)path canMerge:(BOOL)canMerge;
@end

@interface Unpacker : NSObject {
    NSString *_package, *_destination, *_logPath, *_resultPath, *_failure, *_note, *_temp, *_type;
    id<UnpackerDelegate> _delegate; // not retained
    NSTask *_task;
    NSFileHandle *_log;
    BOOL _namesOther; // the script names more than one bundle
    BOOL _cancelled, _mayDefer, _deferred;
}
@property (readonly) NSString *package, *destination, *logPath, *resultPath, *failure, *note;
@property (assign) id<UnpackerDelegate> delegate;
@property (readonly) BOOL cancelled;
// A DLC whose game isn't installed yet: when mayDefer is set, -run returns NO with deferred = YES
// so that the caller can try again after the rest of the batch.
@property (assign) BOOL mayDefer;
@property (readonly) BOOL deferred;
- (id)initWithPackage:(NSString *)package destination:(NSString *)folder;
- (BOOL)run;      // NO: see failure (nil when cancelled)
- (void)cancel;   // any thread
@end
