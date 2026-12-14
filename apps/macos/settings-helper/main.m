#import "InterfaceFont.h"
#import "Shortcuts.h"
#import "Language.h"
#import "Settings.h"
#import "SSHPassword.h"
#import <fcntl.h>
#import <unistd.h>
@interface SettingsPanelApp : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic, strong) Config *config;
@property(nonatomic) NSUInteger page;
@end
@implementation SettingsPanelApp {
    Settings *_panel;
    dispatch_source_t _commands;
    NSMutableData *_incoming;
    NSString *_updateMessage;
    BOOL _checkingUpdate, _canViewUpdate;
}
- (void)installMenus {
    NSMenu *bar = [NSMenu new];
    XStyleMenu(bar);
    NSMenu * (^group)(NSString *) = ^NSMenu *(NSString *title) {
        NSMenu *m = [[NSMenu alloc] initWithTitle:title];
        XStyleMenu(m);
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
        XText(@"快捷键", @"Shortcuts"), XText(@"远程主机", @"Remote Hosts"), XText(@"关于", @"About")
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
    guide.tag = SettingsPageShortcuts;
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
    if (_panel.selectedPage != SettingsPageAbout) _panel.selectedPage = SettingsPageAbout;
    if (_checkingUpdate) return;
    _canViewUpdate = NO;
    _checkingUpdate = write(STDOUT_FILENO, "U", 1) == 1;
    _updateMessage = _checkingUpdate ? XText(@"正在检查更新…", @"Checking for updates…") :
        XText(@"无法联系主程序。请重新打开设置。", @"Could not contact xst. Reopen Settings.");
    [_panel showUpdateStatus:_updateMessage checking:_checkingUpdate canView:NO];
}
- (void)viewUpdate:(id)sender {
    if (_canViewUpdate) [self sendDialogCommand:'V'];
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
        _panel.connectRemoteHost = ^(NSString *identifier) {
            NSData *frame = [[@"H" stringByAppendingString:identifier] dataUsingEncoding:NSASCIIStringEncoding];
            if (frame.length != 37) return;
            NSRunningApplication *parent = [NSRunningApplication runningApplicationWithProcessIdentifier:getppid()];
            if (parent) [NSApp yieldActivationToApplication:parent];
            ssize_t sent;
            do { sent = write(STDOUT_FILENO, frame.bytes, frame.length); } while (sent < 0 && errno == EINTR);
            if (sent != (ssize_t)frame.length) NSBeep();
        };
        _panel.window.delegate = self;
        if (_updateMessage) [_panel showUpdateStatus:_updateMessage checking:_checkingUpdate canView:_canViewUpdate];
        [_panel showWindow:nil];
        [NSApp activateIgnoringOtherApps:YES];
    } else {
        [_panel refresh];
    }
    XApplyShortcuts(NSApp.mainMenu, self.config.values[@"shortcuts"]);
}
- (void)receiveCommands:(const char *)bytes length:(NSUInteger)length {
    [_incoming appendBytes:bytes length:length];
    const uint8_t *data = _incoming.bytes;
    NSUInteger i = 0;
    BOOL reveal = NO;
    while (i < _incoming.length) {
        if (data[i] == 'R') {
            // JSON escapes newlines inside strings. A frame can span several pipe reads.
            const uint8_t *start = data + i + 1;
            const uint8_t *end = memchr(start, '\n', _incoming.length - i - 1);
            if (!end) break;
            NSData *json = [NSData dataWithBytes:start length:end - start];
            id result = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
            if ([result isKindOfClass:NSArray.class] && [result count] == 2 &&
                [result[0] isKindOfClass:NSString.class] && [result[1] isKindOfClass:NSString.class]) {
                _updateMessage = result[0];
                _canViewUpdate = [result[1] length] > 0;
                _checkingUpdate = NO;
                [_panel showUpdateStatus:_updateMessage checking:NO canView:_canViewUpdate];
            }
            i = (NSUInteger)(end - data) + 1;
        } else {
            uint8_t command = data[i++];
            if (command >= '0' && command < '0' + SettingsPageCount) {
                _panel.selectedPage = command - '0';
                reveal = YES;
            } else if (command == 'S') reveal = YES;
        }
    }
    if (i) [_incoming replaceBytesInRange:NSMakeRange(0, i) withBytes:NULL length:0];
    if (reveal) {
        if (_panel.window.miniaturized) [_panel.window deminiaturize:nil];
        [_panel showWindow:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    __weak SettingsPanelApp *weak = self;
    self.config.changed = ^{
        [weak apply];
    };
    [self apply];
    _incoming = [NSMutableData data];
    _commands = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_commands, ^{
        char buf[4096];
        ssize_t n = read(STDIN_FILENO, buf, sizeof buf);
        if (n < 0 && errno == EINTR)
            return;
        if (n <= 0) {
            [NSApp terminate:nil];
            return;
        }
        [weak receiveCommands:buf length:(NSUInteger)n];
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
        if (argc == 2 && getenv("XST_SSH_ACCOUNT")) return XSSHAskPass(@(argv[1]));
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
            app.page = MIN(initialPage, SettingsPageCount - 1);
            NSApp.delegate = app;
        }
        [NSApp run];
        (void)app;
        return 0;
    }
}
