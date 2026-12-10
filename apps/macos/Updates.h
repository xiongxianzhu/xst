#import <Cocoa/Cocoa.h>
@interface Updates : NSObject
- (instancetype)initWithRepository:(NSString *)repo
                           version:(NSString *)version
                           session:(NSURLSession *)session;
@property(nonatomic, copy) void (^availabilityChanged)(void);
@property(nonatomic, readonly) NSString *availableTag;
@property(nonatomic, readonly) NSString *availabilityText;
@property(nonatomic, readonly) NSString *availabilitySymbol;
- (void)startMonitoring;
- (void)stopMonitoring;
- (void)showAvailableRelease;
- (BOOL)showReleaseForTag:(NSString *)tag;
- (void)checkWithReply:(void (^)(NSString *message, NSString *tag))reply;
- (void)check;
@end
NSComparisonResult XCompareRelease(NSString *tag, NSString *current, BOOL *valid);
