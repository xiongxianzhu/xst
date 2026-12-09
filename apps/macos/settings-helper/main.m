#import "Shortcuts.h"
#import "Language.h"
#import "Settings.h"
#import <fcntl.h>
#import <unistd.h>
@interface SettingsPanelApp : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic, strong) Config *config;
@property(nonatomic) NSUInteger page;
@end
@implementation SettingsPanelApp {
    Settings *_panel;
    dispatch_source_t _commands;
}
- (void)installMenus {
    NSMenu *bar = [NSMenu new];
    NSMenu * (^group)(NSString *) = ^NSMenu *(NSString *title) {
        NSMenu *m = [[NSMenu alloc] initWithTitle:title];
        [bar addItemWithTitle:title action:NULL keyEquivalent:@""].submenu = m;
        return m;
    };
    NSMenu *app = group(@"xst"), *file = group(XText(@"文件", @"File")),
           *edit = group(XText(@"编辑", @"Edit")), *view = group(XText(@"视图", @"View")),
           *window = group(XText(@"窗口", @"Window")), *help = group(XText(@"帮助", @"Help"));
    [app addItemWithTitle:XText(@"关于 xst", @"About xst") action:@selector(about:) keyEquivalent:@""]
        .target = self;
    [app addItemWithTitle:XText(@"检查更新", @"Check for Updates")
                   action:@selector(updates:)
            keyEquivalent:@""]
        .target = self;
    [app addItemWithTitle:XText(@"退出 xst", @"Quit xst") action:@selector(terminate:) keyEquivalent:@"q"]
        .target = self;
    [file addItemWithTitle:XText(@"新建窗口", @"New Window") action:@selector(newWindow:) keyEquivalent:@"n"]
        .target = self;
    [file addItemWithTitle:XText(@"新建标签页", @"New Tab") action:@selector(dockTab:) keyEquivalent:@"t"]
        .target = self;
    [edit addItemWithTitle:XText(@"拷贝", @"Copy") action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:XText(@"粘贴", @"Paste") action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:XText(@"全选", @"Select All") action:@selector(selectAll:) keyEquivalent:@"a"];
    [edit addItemWithTitle:XText(@"打开配置文件…", @"Open Config File…")
                    action:@selector(openFile)
             keyEquivalent:@""]
        .target = self.config;
    NSArray *pages = @[
        XText(@"外观", @"Appearance"), XText(@"配色", @"Colors"), XText(@"终端", @"Terminal"),
        XText(@"快捷键", @"Shortcuts"), XText(@"关于", @"About")
    ];
    for (NSUInteger i = 0; i < pages.count; i++) {
        NSMenuItem *item = [view addItemWithTitle:pages[i] action:@selector(selectPage:) keyEquivalent:@""];
        item.target = self;
        item.tag = i;
    }
    [window addItemWithTitle:XText(@"最小化", @"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:XText(@"缩放", @"Zoom") action:@selector(performZoom:) keyEquivalent:@""];
    [window addItemWithTitle:XText(@"关闭设置", @"Close Settings")
                      action:@selector(performClose:)
               keyEquivalent:@"w"];
    NSMenuItem *guide = [help addItemWithTitle:XText(@"快捷键说明…", @"Keyboard Shortcuts…")
                                        action:@selector(selectPage:)
                                 keyEquivalent:@""];
    guide.tag = 3;
    guide.target = self;
    NSApp.mainMenu = bar;
}
- (void)selectPage:(NSMenuItem *)item {
    _panel.selectedPage = item.tag;
}
- (void)newWindow:(id)sender {
    write(STDOUT_FILENO, "N", 1);
}
- (void)dockTab:(id)sender {
    write(STDOUT_FILENO, "T", 1);
}
- (void)terminate:(id)sender {
    write(STDOUT_FILENO, "Q", 1);
}
- (void)sendDialogCommand:(char)command {
    NSRunningApplication *terminal = [NSRunningApplication runningApplicationWithProcessIdentifier:getppid()];
    if (terminal) [NSApp yieldActivationToApplication:terminal];
    write(STDOUT_FILENO, &command, 1);
}
- (void)updates:(id)sender {
    [self sendDialogCommand:'U'];
}
- (void)about:(id)sender {
    [self sendDialogCommand:'A'];
}
- (void)apply {
    NSString *mode = self.config.values[@"appearance"];
    NSApp.appearance = [mode isEqual:@"system"]
                           ? nil
                           : [NSAppearance appearanceNamed:[mode isEqual:@"dark"] ? NSAppearanceNameDarkAqua
                                                                                  : NSAppearanceNameAqua];
    if (XSetLanguage(self.config.values[@"language"]) && _panel) {
        self.page = _panel.selectedPage;
        _panel.window.delegate = nil;
        [_panel close];
        _panel = nil;
    }
    if (!_panel) {
        [self installMenus];
        _panel = [[Settings alloc] initWithConfig:self.config page:self.page];
        _panel.window.delegate = self;
        [_panel showWindow:nil];
        [NSApp activateIgnoringOtherApps:YES];
    } else {
        [_panel refresh];
    }
    XApplyShortcuts(NSApp.mainMenu, self.config.values[@"shortcuts"]);
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    __weak SettingsPanelApp *weak = self;
    self.config.changed = ^{
        [weak apply];
    };
    [self apply];
    _commands = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_commands, ^{
        char buf[64];
        ssize_t n = read(STDIN_FILENO, buf, sizeof buf);
        if (n < 0 && errno == EINTR)
            return;
        if (n <= 0) {
            [NSApp terminate:nil];
            return;
        }
        SettingsPanelApp *s = weak;
        if (!s)
            return;
        for (ssize_t i = 0; i < n; i++)
            if (buf[i] >= '0' && buf[i] <= '0' + SettingsPageAbout)
                s->_panel.selectedPage = buf[i] - '0';
        if (s->_panel.window.miniaturized)
            [s->_panel.window deminiaturize:nil];
        [s->_panel showWindow:nil];
        [NSApp activateIgnoringOtherApps:YES];
    });
    dispatch_resume(_commands);
}
- (void)windowWillClose:(NSNotification *)note {
    [NSApp terminate:nil];
}
- (void)applicationWillTerminate:(NSNotification *)note {
    uint8_t page = (uint8_t)_panel.selectedPage;
    write(STDOUT_FILENO, &page, 1);
    if (_commands)
        dispatch_source_cancel(_commands);
}
@end
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 4 || strcmp(argv[1], "--settings-panel") != 0)
            return 2;
        __attribute__((objc_precise_lifetime)) SettingsPanelApp *app;
        @autoreleasepool {
            NSString *directory = @(argv[2]);
            NSUInteger initialPage = [@(argv[3]) integerValue];
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1);
            app = [SettingsPanelApp new];
            app.config = [[Config alloc] initWithDirectory:[NSURL fileURLWithPath:directory isDirectory:YES]];
            app.page = MIN(initialPage, SettingsPageAbout);
            NSApp.delegate = app;
        }
        [NSApp run];
        (void)app;
        return 0;
    }
}
