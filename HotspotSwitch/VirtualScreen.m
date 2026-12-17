#import "VirtualScreen.h"
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#include <dlfcn.h>

// Runtime-only API. No changes to display preferences, resolution of hardware,
// mirroring, screen recording permission, input or authentication.
@interface NSObject (HSVirtualDisplaySelectors)
- (instancetype)initWithDescriptor:(id)descriptor;
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
- (void)setSizeInMillimeters:(CGSize)mm;
- (void)setWhitePoint:(CGPoint)point;
- (void)setRedPrimary:(CGPoint)point;
- (void)setBluePrimary:(CGPoint)point;
- (void)setGreenPrimary:(CGPoint)point;
- (void)setQueue:(id)queue;
- (BOOL)applySettings:(id)settings;
- (unsigned int)displayID;
@end

@implementation HSVirtualScreen {
    id _display;
}
+ (BOOL)isSupported {
    Class display = NSClassFromString(@"CGVirtualDisplay");
    return [display instancesRespondToSelector:@selector(initWithDescriptor:)] &&
        [display instancesRespondToSelector:@selector(applySettings:)] &&
        [display instancesRespondToSelector:@selector(displayID)] &&
        NSClassFromString(@"CGVirtualDisplayDescriptor") && NSClassFromString(@"CGVirtualDisplaySettings") &&
        [NSClassFromString(@"CGVirtualDisplayMode") instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:)];
}
+ (instancetype)makeScreen {
    if (![self isSupported]) return nil;
    @try {
        id desc = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        id settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        id mode = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:1600 height:1000 refreshRate:60];
        if (!desc || !settings || !mode) return nil;
        [desc setQueue:dispatch_get_main_queue()];
        // DiskOUT recognizes this specific vendor/product/serial tuple.
        [desc setValuesForKeysWithDictionary:@{@"name":@"KEEP MOVING AND CODE ON Remote", @"vendorID":@4711,
            @"productID":@2202, @"serialNum":@271022, @"maxPixelsWide":@1600, @"maxPixelsHigh":@1000}];
        if ([desc respondsToSelector:NSSelectorFromString(@"setSerialNumber:")])
            [desc setValue:@271022 forKey:@"serialNumber"];
        [desc setSizeInMillimeters:CGSizeMake(338,211)];
        [desc setWhitePoint:CGPointMake(.3127,.3290)];
        [desc setRedPrimary:CGPointMake(.64,.33)];
        [desc setGreenPrimary:CGPointMake(.30,.60)];
        [desc setBluePrimary:CGPointMake(.15,.06)];
        [settings setValuesForKeysWithDictionary:@{@"modes":@[mode], @"hiDPI":@0}];
        id display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:desc];
        if (!display || ![display applySettings:settings] || ![display displayID]) return nil;
        HSVirtualScreen *screen = [self new];
        screen->_display = display;
        screen->_screenID = [display displayID];
        return screen;
    } @catch (NSException *exception) {
        // Some macOS releases change these selectors or properties.
        return nil;
    }
}
@end

@implementation HSRemoteLight {
    IOPMAssertionID _light;
    IOPMAssertionID _pulse;
}
+ (BOOL)isVirtual:(uint32_t)screenID {
    typedef CFDictionaryRef (*Metadata)(CGDirectDisplayID);
    Metadata info = dlsym(RTLD_DEFAULT, "CoreDisplay_DisplayCreateInfoDictionary");
    if (!info || CGDisplayIsBuiltin(screenID)) return NO;
    NSDictionary *props = CFBridgingRelease(info(screenID));
    return [props[@"kCGDisplayIsVirtualDevice"] isEqual:@YES]
        && ![props[@"kCGDisplayIsAirPlay"] isEqual:@YES];
}
- (BOOL)keepLit:(BOOL)on {
    if (!on && _light) {
        IOPMAssertionRelease(_light);
        _light = 0;
    }
    if (!on || _light) return YES;
    return IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionLevelOn,
        CFSTR("KEEP MOVING AND CODE ON Remote - locked display"), &_light) == kIOReturnSuccess;
}
- (BOOL)wakeOnce {
    if (_pulse) return YES;
    return IOPMAssertionDeclareUserActivity(CFSTR("KEEP MOVING AND CODE ON Remote - display ready"),
        kIOPMUserActiveLocal, &_pulse) == kIOReturnSuccess;
}
- (void)endPulse {
    if (_pulse) IOPMAssertionRelease(_pulse);
    _pulse = 0;
}
- (void)dealloc {
    [self endPulse];
    [self keepLit:NO];
}
@end
