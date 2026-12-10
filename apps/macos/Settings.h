#import "Config.h"
typedef NS_ENUM(NSInteger, SettingsPage) {
    SettingsPageCurrent = -1,
    SettingsPageAppearance,
    SettingsPageColors,
    SettingsPageTerminal,
    SettingsPageShortcuts,
    SettingsPageRemoteHosts,
    SettingsPageAbout,
    SettingsPageCount
};
@interface Settings : NSWindowController
- (instancetype)initWithConfig:(Config *)config;
- (instancetype)initWithConfig:(Config *)config page:(SettingsPage)page;
@property(nonatomic) NSUInteger selectedPage;
@property(nonatomic, copy) void (^connectRemoteHost)(NSString *identifier);
- (void)showShortcuts;
- (void)showUpdateStatus:(NSString *)message checking:(BOOL)checking canView:(BOOL)canView;
- (void)refresh;
@end
