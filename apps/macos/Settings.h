#import "Config.h"
typedef NS_ENUM(NSInteger, SettingsPage) {
    SettingsPageCurrent = -1,
    SettingsPageAppearance,
    SettingsPageColors,
    SettingsPageTerminal,
    SettingsPageShortcuts,
    SettingsPageAbout
};
@interface Settings : NSWindowController
- (instancetype)initWithConfig:(Config *)config;
- (instancetype)initWithConfig:(Config *)config page:(SettingsPage)page;
@property(nonatomic) NSUInteger selectedPage;
- (void)showShortcuts;
- (void)refresh;
@end
