#import "Config.h"
@interface App : NSObject <NSApplicationDelegate, NSWindowDelegate>
- (instancetype)initWithConfig:(Config *)config;
@end
