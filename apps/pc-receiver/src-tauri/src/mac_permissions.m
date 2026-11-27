#import <ApplicationServices/ApplicationServices.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <Foundation/Foundation.h>

int pk_bluetooth_authorization(void) {
    if (@available(macOS 10.15, *)) {
        switch ([CBManager authorization]) {
            case CBManagerAuthorizationNotDetermined: return 0;
            case CBManagerAuthorizationRestricted: return 1;
            case CBManagerAuthorizationDenied: return 2;
            case CBManagerAuthorizationAllowedAlways: return 3;
        }
    }
    return -1;
}

int pk_request_accessibility_permission(void) {
    NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options) ? 1 : 0;
}
