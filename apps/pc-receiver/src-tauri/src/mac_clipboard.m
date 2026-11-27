#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>

// Data remains in process memory and is never included in a log or error.
void *pk_clipboard_snapshot(void) {
    @try {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        NSMutableArray *items = [NSMutableArray array];
        for (NSPasteboardItem *item in [board pasteboardItems] ?: @[]) {
            NSMutableDictionary *formats = [NSMutableDictionary dictionary];
            for (NSPasteboardType type in [item types]) {
                NSData *bytes = [item dataForType:type];
                if (!bytes) return NULL;
                formats[type] = bytes;
            }
            [items addObject:formats];
        }
        if ([items count] == 0 && [[board types] count] != 0) return NULL;
        return (__bridge_retained void *)@{ @"items": items, @"stamp": @([board changeCount]) };
    } @catch (NSException *exception) { return NULL; }
}

// 0 success, 1 failed. A failed partial write attempts conditional recovery.
int pk_clipboard_write(void *snapshot, const char *utf8, long *stamp) {
    if (!snapshot || !utf8 || !stamp) return 1;
    @try {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        NSString *text = [NSString stringWithUTF8String:utf8];
        if (!text) return 1;
        NSDictionary *saved = (__bridge NSDictionary *)snapshot;
        if ([board changeCount] != [saved[@"stamp"] longValue]) return 1;
        [board clearContents];
        if (![board setString:text forType:NSPasteboardTypeString]) {
            long ownStamp = [board changeCount];
            // Restore only our own unchanged clipboard state.
            if ([board changeCount] == ownStamp) {
                [board clearContents];
                NSMutableArray *objects = [NSMutableArray array];
                for (NSDictionary *formats in saved[@"items"]) {
                    NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
                    for (NSPasteboardType type in formats) [item setData:formats[type] forType:type];
                    [objects addObject:item];
                }
                if ([objects count]) [board writeObjects:objects];
            }
            return 1;
        }
        *stamp = [board changeCount];
        return 0;
    } @catch (NSException *exception) { return 1; }
}

// 0 restored, 1 error, 2 another app changed the clipboard.
int pk_clipboard_restore(void *snapshot, long stamp) {
    if (!snapshot) return 1;
    @try {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if ([board changeCount] != stamp) return 2;
        NSDictionary *saved = (__bridge NSDictionary *)snapshot;
        NSMutableArray *objects = [NSMutableArray array];
        for (NSDictionary *formats in saved[@"items"]) {
            NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
            for (NSPasteboardType type in formats) {
                if (![item setData:formats[type] forType:type]) return 1;
            }
            [objects addObject:item];
        }
        if ([board changeCount] != stamp) return 2;
        [board clearContents];
        if ([objects count] && ![board writeObjects:objects]) return 1;
        return 0;
    } @catch (NSException *exception) { return 1; }
}

void pk_clipboard_release(void *snapshot) {
    if (snapshot) { id owned = CFBridgingRelease(snapshot); (void)owned; }
}
