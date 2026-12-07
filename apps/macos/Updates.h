#import <Cocoa/Cocoa.h>
@interface Updates : NSObject
- (instancetype)initWithRepository:(NSString *)repo
                           version:(NSString *)version
                           session:(NSURLSession *)session;
- (void)check;
@end
NSComparisonResult XCompareRelease(NSString *tag, NSString *current, BOOL *valid);
