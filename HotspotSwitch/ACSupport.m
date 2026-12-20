#import "ACSupport.h"
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDDevice.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

@implementation HSLidSensor {
    IOHIDDeviceRef _device;
}
- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    CFMutableDictionaryRef match = IOServiceMatching("IOHIDDevice");
    if (!match) return self;
    NSDictionary *props = @{@"VendorID":@0x05ac, @"ProductID":@0x8104, @"Built-In":@YES,
                            @"PrimaryUsagePage":@32, @"PrimaryUsage":@138};
    CFDictionarySetValue(match, CFSTR(kIOPropertyMatchKey), (__bridge CFDictionaryRef)props);
    io_service_t sensor = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (!sensor) return self;
    _device = IOHIDDeviceCreate(kCFAllocatorDefault, sensor);
    IOObjectRelease(sensor);
    if (_device && IOHIDDeviceOpen(_device, kIOHIDOptionsTypeNone) != kIOReturnSuccess) {
        CFRelease(_device);
        _device = NULL;
    }
    return self;
}
- (int)angle {
    if (!_device) return -1;
    uint8_t report[8] = {0};
    CFIndex size = sizeof(report);
    if (IOHIDDeviceGetReport(_device, kIOHIDReportTypeFeature, 1, report, &size) != kIOReturnSuccess ||
        size < 3 || report[0] != 1) return -1;
    int degrees = report[1] | (report[2] << 8);
    return degrees <= 180 ? degrees : -1;
}
- (void)dealloc {
    if (_device) {
        IOHIDDeviceClose(_device, kIOHIDOptionsTypeNone);
        CFRelease(_device);
    }
}
@end

@implementation HSACAssertion {
    IOPMAssertionID _request;
}
- (BOOL)renewType:(CFStringRef)type name:(CFStringRef)name {
    IOPMAssertionID next = 0;
    if (IOPMAssertionCreateWithDescription(type, name, NULL, NULL, NULL, 30,
            kIOPMAssertionTimeoutActionRelease, &next) != kIOReturnSuccess) return NO;
    [self releaseRequest];
    _request = next;
    return YES;
}
- (BOOL)renew {
    return [self renewType:kIOPMAssertionTypePreventSystemSleep
                      name:CFSTR("KEEP MOVING AND CODE ON - AC closed lid")];
}
- (BOOL)renewIdle {
    return [self renewType:kIOPMAssertionTypePreventUserIdleSystemSleep
                      name:CFSTR("KEEP MOVING AND CODE ON - active coding task")];
}
- (void)releaseRequest {
    if (_request) IOPMAssertionRelease(_request);
    _request = 0;
}
- (void)dealloc { [self releaseRequest]; }
@end

static BOOL sendRequest(uint8_t byte) {
    int fd = open("/private/var/run/local.yongza.CodexLidGuard/request",
                  O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return NO;
    struct stat st;
    BOOL ok = fstat(fd, &st) == 0 && S_ISFIFO(st.st_mode) && st.st_uid == getuid()
           && fcntl(fd, F_SETNOSIGPIPE, 1) == 0 && write(fd, &byte, 1) == 1;
    close(fd);
    return ok;
}
BOOL HSSendACRequest(uint8_t byte) {
    return (byte == 'A' || byte == 'C' || byte == 'a') && sendRequest(byte);
}
BOOL HSBeginWorkClosure(void) {
    return sendRequest('1');
}
