// Copyright (C) 2026 avalon-biskup
// SPDX-License-Identifier: GPL-3.0-or-later
#import "XarScripts.h"
#include <zlib.h>
#include <libkern/OSByteOrder.h>

static const uint64_t kMaxTOC = 16ULL << 20; // real ones are a few KB

@implementation XarScripts

- (id)init {
    if ((self = [super init])) {
        _elements = [[NSMutableArray alloc] init];
        _names = [[NSMutableArray alloc] init];
        _text = [[NSMutableString alloc] init];
    }
    return self;
}

- (void)dealloc {
    [_elements release]; [_names release]; [_text release]; [_entry release]; [_best release];
    [super dealloc];
}

- (NSString *)parent { return [_elements count] > 1 ? [_elements objectAtIndex:[_elements count] - 2] : nil; }

- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)name namespaceURI:(NSString *)ns
 qualifiedName:(NSString *)q attributes:(NSDictionary *)attrs {
    [_elements addObject:name];
    [_text setString:@""];
    if ([name isEqualToString:@"file"]) {
        [_names addObject:@""];
    } else if ([name isEqualToString:@"data"] && [[self parent] isEqualToString:@"file"]) {
        [_entry release];
        _entry = [[NSMutableDictionary alloc] init];
    } else if ([[self parent] isEqualToString:@"data"]) {
        NSString *style = [attrs objectForKey:@"style"];
        if (style && [name isEqualToString:@"encoding"]) [_entry setObject:style forKey:@"encoding"];
        if (style && [name isEqualToString:@"archived-checksum"]) [_entry setObject:style forKey:@"checksumStyle"];
    }
}

- (void)parser:(NSXMLParser *)p foundCharacters:(NSString *)s { [_text appendString:s]; }

- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)name namespaceURI:(NSString *)ns qualifiedName:(NSString *)q {
    NSString *parent = [self parent];
    NSString *value = [_text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([name isEqualToString:@"name"] && [parent isEqualToString:@"file"]) {
        [_names replaceObjectAtIndex:[_names count] - 1 withObject:value];
    } else if ([parent isEqualToString:@"data"]) {
        if ([name isEqualToString:@"offset"] || [name isEqualToString:@"length"])
            [_entry setObject:[NSNumber numberWithLongLong:[value longLongValue]] forKey:name];
        else if ([name isEqualToString:@"archived-checksum"])
            [_entry setObject:[value lowercaseString] forKey:@"checksum"];
    } else if ([name isEqualToString:@"file"]) {
        // GOG keeps the whole game in the (single) component's Scripts archive: take the largest one.
        if (_entry && [[_names lastObject] isEqualToString:@"Scripts"] &&
            [[_entry objectForKey:@"length"] longLongValue] > [[_best objectForKey:@"length"] longLongValue]) {
            [_best release];
            _best = [_entry copy];
        }
        [_entry release]; _entry = nil;
        [_names removeLastObject];
    }
    [_text setString:@""];
    [_elements removeLastObject];
}

+ (NSDictionary *)locateInPackage:(NSString *)path error:(NSString **)error {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) { *error = @"The file can’t be opened."; return nil; }
    unsigned long long fileSize = [fh seekToEndOfFile];
    [fh seekToFileOffset:0];
    NSData *head = [fh readDataOfLength:28];
    const uint8_t *h = [head bytes];
    if ([head length] < 28 || memcmp(h, "xar!", 4) != 0) {
        *error = @"This isn’t a macOS installer package.";
        return nil;
    }
    uint16_t headerSize = OSReadBigInt16(h, 4);
    uint64_t packed = OSReadBigInt64(h, 8), unpacked = OSReadBigInt64(h, 16);
    if (headerSize < 28 || packed > kMaxTOC || unpacked > kMaxTOC || unpacked == 0) {
        *error = @"The package’s table of contents is damaged.";
        return nil;
    }
    if (headerSize + packed > fileSize) {
        *error = @"The package is incomplete. Download it again.";
        return nil;
    }
    [fh seekToFileOffset:headerSize];
    NSData *toc = [fh readDataOfLength:(NSUInteger)packed];
    NSMutableData *xml = [NSMutableData dataWithLength:(NSUInteger)unpacked];
    uLongf outLen = (uLongf)unpacked;
    if (!xml || uncompress([xml mutableBytes], &outLen, [toc bytes], (uLong)[toc length]) != Z_OK) {
        *error = @"The package’s table of contents is damaged.";
        return nil;
    }
    [xml setLength:outLen];

    XarScripts *finder = [[[XarScripts alloc] init] autorelease];
    NSXMLParser *parser = [[[NSXMLParser alloc] initWithData:xml] autorelease];
    [parser setDelegate:finder];
    if (![parser parse]) { *error = @"The package’s table of contents is damaged."; return nil; }
    if (!finder->_best) { *error = @"This package doesn’t contain a GOG game."; return nil; }

    NSMutableDictionary *found = [[finder->_best mutableCopy] autorelease];
    long long offset = [[found objectForKey:@"offset"] longLongValue];
    long long length = [[found objectForKey:@"length"] longLongValue];
    unsigned long long base = headerSize + packed;
    if (offset < 0 || (unsigned long long)offset > fileSize || (unsigned long long)length > fileSize ||
        base + offset + length > fileSize) {
        *error = @"The package is incomplete. Download it again.";
        return nil;
    }
    [found setObject:[NSNumber numberWithUnsignedLongLong:base + offset] forKey:@"offset"];
    return found;
}
@end
