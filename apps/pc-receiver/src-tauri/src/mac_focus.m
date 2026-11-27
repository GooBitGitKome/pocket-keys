#import <AppKit/AppKit.h>
#include <unistd.h>

int pk_is_main_thread(void) {
    return [NSThread isMainThread] ? 1 : 0;
}

// This only excludes a missing target or our own app; it cannot prove that
// the foreground app has an editable field.
int pk_foreground_is_other_app(void) {
    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    return front && [front processIdentifier] != getpid();
}
