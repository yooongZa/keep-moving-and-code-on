#import <Foundation/Foundation.h>
#import "ACSupport.h"

NS_ASSUME_NONNULL_BEGIN
// Keep the non-public display implementation out of the Swift controller.
// The object owns only the display created by this instance.
@interface HSVirtualScreen : NSObject
@property(nonatomic, readonly) uint32_t screenID;
+ (BOOL)isSupported;
+ (nullable instancetype)makeScreen;
@end

// Holds a power request, never ownership of another app's display.
@interface HSRemoteLight : NSObject
+ (BOOL)isVirtual:(uint32_t)screenID;
- (BOOL)keepLit:(BOOL)on;
- (BOOL)wakeOnce;
- (void)endPulse;
@end
NS_ASSUME_NONNULL_END
