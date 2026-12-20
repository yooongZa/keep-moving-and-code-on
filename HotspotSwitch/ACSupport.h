#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Reads only the Apple built-in lid angle feature report, on the sensor queue.
@interface HSLidSensor : NSObject
- (int)angle;
@end

@interface HSACAssertion : NSObject
- (BOOL)renew;
- (BOOL)renewIdle;
- (void)releaseRequest;
@end

// Single byte, nonblocking, to the same protected pipe used by the Codex worker.
BOOL HSSendACRequest(uint8_t byte);
// Temporary work lease just before closure. The worker rechecks actual lid
// and manual timer state under its event lock when the motion ends.
BOOL HSBeginWorkClosure(void);
NS_ASSUME_NONNULL_END
