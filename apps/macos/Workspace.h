#import "Terminal.h"

@interface Workspace : NSView
- (instancetype)initWithConfig:(Config *)config shell:(NSString *)shell;
@property(nonatomic, copy) void (^empty)(void);
- (NSMenu *)sessionMenu;
- (void)newTab:(id)sender;
- (void)applyConfig;
- (void)stop;
@end
