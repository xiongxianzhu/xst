#import "Config.h"

@interface RemoteHostsView : NSStackView
- (instancetype)initWithConfig:(Config *)config;
@property(nonatomic, readonly) NSButton *addButton;
@property(nonatomic, readonly) NSArray<NSButton *> *hostButtons;
@property(nonatomic, copy) void (^connect)(NSString *identifier);
- (BOOL)refresh;
@end
