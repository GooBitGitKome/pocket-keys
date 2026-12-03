#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>

extern void pk_power_changed(void);
extern void pk_sleep_changed(int sleeping);
static CFRunLoopSourceRef pk_power_source = NULL;
static id pk_sleep_observer = nil;

@interface PKSleepObserver : NSObject
@end
@implementation PKSleepObserver
- (void)willSleep:(NSNotification *)notification {
    (void)notification;
    pk_sleep_changed(1);
}
- (void)didWake:(NSNotification *)notification {
    (void)notification;
    pk_sleep_changed(0);
}
@end

int pk_install_sleep_notifications(void) {
    if (pk_sleep_observer) return 1;
    pk_sleep_observer = [[PKSleepObserver alloc] init];
    NSNotificationCenter *center = [[NSWorkspace sharedWorkspace] notificationCenter];
    [center addObserver:pk_sleep_observer selector:@selector(willSleep:)
                  name:NSWorkspaceWillSleepNotification object:nil];
    [center addObserver:pk_sleep_observer selector:@selector(didWake:)
                  name:NSWorkspaceDidWakeNotification object:nil];
    return 1;
}

void pk_remove_sleep_notifications(void) {
    if (!pk_sleep_observer) return;
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:pk_sleep_observer];
    pk_sleep_observer = nil;
}

static void pk_power_source_changed(void *context) {
    (void)context;
    pk_power_changed();
}

int pk_install_power_notifications(void) {
    if (pk_power_source) return 1;
    pk_power_source = IOPSNotificationCreateRunLoopSource(pk_power_source_changed, NULL);
    if (!pk_power_source) return 0;
    CFRunLoopAddSource(CFRunLoopGetMain(), pk_power_source, kCFRunLoopDefaultMode);
    return 1;
}

void pk_remove_power_notifications(void) {
    if (!pk_power_source) return;
    CFRunLoopRemoveSource(CFRunLoopGetMain(), pk_power_source, kCFRunLoopDefaultMode);
    CFRelease(pk_power_source);
    pk_power_source = NULL;
}

// 1 external power, 0 battery or unknown. Unknown uses the conservative profile.
int pk_external_power(void) {
    if (@available(macOS 12.0, *)) {
        if ([[NSProcessInfo processInfo] isLowPowerModeEnabled]) return 0;
    }
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return 0;
    CFStringRef source = IOPSGetProvidingPowerSourceType(info);
    int external = source && CFEqual(source, CFSTR(kIOPSACPowerValue));
    CFRelease(info);
    return external;
}

// Prevents App Nap and timer coalescing while an iPhone is connected. The
// system may still sleep when idle. Balanced by pk_activity_end.
static id pk_activity = nil;

void pk_activity_begin(void) {
    @synchronized([NSProcessInfo class]) {
        if (pk_activity) return;
        pk_activity = [[NSProcessInfo processInfo]
            beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                              reason:@"Receiving input from iPhone"];
    }
}

void pk_activity_end(void) {
    @synchronized([NSProcessInfo class]) {
        if (!pk_activity) return;
        [[NSProcessInfo processInfo] endActivity:pk_activity];
        pk_activity = nil;
    }
}
