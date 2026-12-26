// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
// Locates the installer "Scripts" archive inside a flat .pkg (a xar file).
#import <Foundation/Foundation.h>

@interface XarScripts : NSObject <NSXMLParserDelegate> {
    NSMutableArray *_elements, *_names;
    NSMutableString *_text;
    NSMutableDictionary *_entry;
    NSDictionary *_best;
}
// Returns nil and sets *error (a user-readable string) if the package is unusable.
// Keys: offset, length (NSNumber, absolute file range), encoding, checksum, checksumStyle.
+ (NSDictionary *)locateInPackage:(NSString *)path error:(NSString **)error;
@end
