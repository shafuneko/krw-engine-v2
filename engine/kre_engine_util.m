#import "kre_engine_util.h"

NSString *KREHexDump(NSData *data, uint64_t baseAddress) {
    if (!data) return @"";
    NSMutableString *output = [NSMutableString string];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger offset = 0; offset < data.length; offset += 16) {
        NSUInteger count = MIN((NSUInteger)16, data.length - offset);
        [output appendFormat:@"%016llx  ", baseAddress + offset];
        for (NSUInteger i = 0; i < 16; ++i) {
            if (i < count) {
                [output appendFormat:@"%02x ", bytes[offset + i]];
            } else {
                [output appendString:@"   "];
            }
            if (i == 7) [output appendString:@" "];
        }
        [output appendString:@" |"];
        for (NSUInteger i = 0; i < count; ++i) {
            uint8_t c = bytes[offset + i];
            [output appendFormat:@"%c",
                (c >= 0x20 && c <= 0x7e) ? (char)c : '.'];
        }
        [output appendString:@"|\n"];
    }
    return output;
}

BOOL KREParseHexUInt64(NSString *text, uint64_t *value) {
    if (!text || !value) return NO;
    NSString *trimmed = [[text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if ([trimmed hasPrefix:@"0x"]) trimmed = [trimmed substringFromIndex:2];
    if (trimmed.length == 0 || trimmed.length > 16) return NO;
    uint64_t result = 0;
    for (NSUInteger i = 0; i < trimmed.length; ++i) {
        unichar c = [trimmed characterAtIndex:i];
        unsigned nibble = 0;
        if (c >= '0' && c <= '9') nibble = (unsigned)(c - '0');
        else if (c >= 'a' && c <= 'f') nibble = (unsigned)(c - 'a' + 10);
        else return NO;
        result = (result << 4) | nibble;
    }
    *value = result;
    return YES;
}

static BOOL KREHexNibble(unichar c, unsigned *nibble) {
    if (c >= '0' && c <= '9') {
        *nibble = (unsigned)(c - '0');
        return YES;
    }
    if (c >= 'a' && c <= 'f') {
        *nibble = (unsigned)(c - 'a' + 10);
        return YES;
    }
    if (c >= 'A' && c <= 'F') {
        *nibble = (unsigned)(c - 'A' + 10);
        return YES;
    }
    return NO;
}

NSData *KREParseHexBytes(NSString *text) {
    if (!text) return nil;
    NSString *stripped = [text stringByReplacingOccurrencesOfString:@"0x"
                                                         withString:@""];
    stripped = [stripped stringByReplacingOccurrencesOfString:@"0X"
                                                   withString:@""];
    NSCharacterSet *separators = [NSCharacterSet
        characterSetWithCharactersInString:@" \t\r\n,"];
    NSArray<NSString *> *tokens =
        [stripped componentsSeparatedByCharactersInSet:separators];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *token in tokens) {
        if (token.length) [parts addObject:token];
    }
    if (parts.count == 0) return nil;

    NSMutableData *data = [NSMutableData data];
    if (parts.count == 1 && parts[0].length > 2) {
        NSString *token = parts[0];
        if ((token.length % 2) != 0) return nil;
        for (NSUInteger i = 0; i < token.length; i += 2) {
            unsigned high = 0, low = 0;
            if (!KREHexNibble([token characterAtIndex:i], &high) ||
                !KREHexNibble([token characterAtIndex:i + 1], &low)) {
                return nil;
            }
            uint8_t byte = (uint8_t)((high << 4) | low);
            [data appendBytes:&byte length:1];
        }
        return data.length ? data : nil;
    }
    for (NSString *token in parts) {
        if (token.length != 2) return nil;
        unsigned high = 0, low = 0;
        if (!KREHexNibble([token characterAtIndex:0], &high) ||
            !KREHexNibble([token characterAtIndex:1], &low)) {
            return nil;
        }
        uint8_t byte = (uint8_t)((high << 4) | low);
        [data appendBytes:&byte length:1];
    }
    return data.length ? data : nil;
}
