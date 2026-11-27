#include <windows.h>
#include <powrprof.h>
#include <powersetting.h>

extern void pk_power_changed(void);
extern void pk_sleep_changed(int sleeping);

static HPOWERNOTIFY power_registration = NULL;
static HPOWERNOTIFY sleep_registration = NULL;
static const GUID acdc_source = {0x5D3E9A59, 0xE9D5, 0x4B00,
                                 {0xA6, 0xBD, 0xFF, 0x34, 0xFF, 0x51, 0x65, 0x48}};

static ULONG CALLBACK power_callback(PVOID context, ULONG type, PVOID setting) {
    (void)context;
    (void)type;
    (void)setting;
    pk_power_changed();
    return ERROR_SUCCESS;
}

static ULONG CALLBACK sleep_callback(PVOID context, ULONG type, PVOID setting) {
    (void)context;
    (void)setting;
    if (type == PBT_APMSUSPEND) pk_sleep_changed(1);
    if (type == PBT_APMRESUMESUSPEND || type == PBT_APMRESUMEAUTOMATIC)
        pk_sleep_changed(0);
    return ERROR_SUCCESS;
}

int pk_windows_power_install(void) {
    DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS power = {power_callback, NULL};
    DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS sleep = {sleep_callback, NULL};
    DWORD power_result = PowerSettingRegisterNotification(&acdc_source,
        DEVICE_NOTIFY_CALLBACK, &power, &power_registration);
    DWORD sleep_result = PowerRegisterSuspendResumeNotification(
        DEVICE_NOTIFY_CALLBACK, &sleep, &sleep_registration);
    return power_result == ERROR_SUCCESS && sleep_result == ERROR_SUCCESS;
}

void pk_windows_power_remove(void) {
    if (power_registration) {
        PowerSettingUnregisterNotification(power_registration);
        power_registration = NULL;
    }
    if (sleep_registration) {
        PowerUnregisterSuspendResumeNotification(sleep_registration);
        sleep_registration = NULL;
    }
}
