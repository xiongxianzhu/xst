#import <Cocoa/Cocoa.h>
#import "Settings.h"

typedef void (^XSettingsUpdateReply)(NSString *message, NSString *tag);

// The parent owns the control pipe. EOF also closes the panel if the parent exits.
@interface SettingsProcess : NSObject
- (instancetype)initWithConfig:(Config *)config executable:(NSURL *)executable;
- (void)showPage:(SettingsPage)page;
- (void)stop;
@property(nonatomic, copy) void (^action)(SEL);
@property(nonatomic, copy) void (^connectRemoteHost)(NSString *identifier);
@property(nonatomic, copy) void (^checkUpdates)(XSettingsUpdateReply reply);
@property(nonatomic, copy) void (^viewUpdate)(NSString *tag, XSettingsUpdateReply reply);
@property(nonatomic, copy) void (^launchFailed)(NSError *);
@property(nonatomic, readonly) pid_t pid;
@end
