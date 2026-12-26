// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import "Batch.h"

NSString *HomeFolder(NSString *installer) {
    NSString *own = [installer stringByDeletingLastPathComponent];
    for (NSString *d = own; [d length] > 1; d = [d stringByDeletingLastPathComponent]) {
        NSString *name = [[d lastPathComponent] lowercaseString];
        if ([name isEqualToString:@"dlc"] || [name isEqualToString:@"dlcs"]) return [d stringByDeletingLastPathComponent];
    }
    return own;
}

static unsigned long long TotalSize(NSString *installer) { // with its -1.bin, -2.bin… parts
    NSFileManager *fm = [NSFileManager defaultManager];
    unsigned long long total = [[fm attributesOfItemAtPath:installer error:NULL] fileSize];
    for (int i = 1; ; i++) {
        NSString *part = [[installer stringByDeletingPathExtension] stringByAppendingFormat:@"-%d.bin", i];
        NSDictionary *a = [fm attributesOfItemAtPath:part error:NULL];
        if (!a) return total;
        total += [a fileSize];
    }
}

static NSInteger Order(id a, id b, void *sizes) {
    NSComparisonResult r = [HomeFolder(a) localizedCaseInsensitiveCompare:HomeFolder(b)];
    if (r == NSOrderedSame) r = [[(NSDictionary *)sizes objectForKey:b] compare:[(NSDictionary *)sizes objectForKey:a]];
    return r != NSOrderedSame ? r : [a localizedCaseInsensitiveCompare:b];
}

NSArray *InstallersInPaths(NSArray *paths) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableDictionary *sizes = [NSMutableDictionary dictionary];
    for (NSString *path in paths) {
        BOOL dir = NO;
        if (![fm fileExistsAtPath:path isDirectory:&dir]) continue;
        NSString *ext = [[path pathExtension] lowercaseString];
        if (!dir) {
            if ([ext isEqualToString:@"pkg"] || [ext isEqualToString:@"exe"])
                [sizes setObject:[NSNumber numberWithUnsignedLongLong:TotalSize(path)] forKey:path];
            continue;
        }
        NSDirectoryEnumerator *e = [fm enumeratorAtURL:[NSURL fileURLWithPath:path] includingPropertiesForKeys:nil
            options:NSDirectoryEnumerationSkipsPackageDescendants | NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil];
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSUInteger seen = 0;
        NSURL *url;
        while ((url = [e nextObject])) {
            if (++seen % 500 == 0) { [pool drain]; pool = [[NSAutoreleasePool alloc] init]; }
            NSString *p = [url path], *name = [[p lastPathComponent] lowercaseString];
            // An installed game holds other .exe files, so only GOG's naming counts here.
            BOOL match = [name hasSuffix:@".pkg"] || ([name hasPrefix:@"setup_"] && [name hasSuffix:@".exe"]);
            if (match && [fm fileExistsAtPath:p isDirectory:&dir] && !dir)
                [sizes setObject:[NSNumber numberWithUnsignedLongLong:TotalSize(p)] forKey:p];
        }
        [pool drain];
    }
    return [[sizes allKeys] sortedArrayUsingFunction:Order context:sizes];
}
