#import <Cocoa/Cocoa.h>
#import "Settings.h"

// The parent owns the control pipe. EOF also closes the panel if the parent exits.
@interface SettingsProcess : NSObject
- (instancetype)initWithConfig:(Config *)config executable:(NSURL *)executable;
- (void)showPage:(SettingsPage)page;
- (void)stop;
@property(nonatomic, copy) void (^action)(SEL);
@property(nonatomic, copy) void (^launchFailed)(NSError *);
@property(nonatomic, readonly) pid_t pid;
@end
