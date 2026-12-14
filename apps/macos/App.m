#import "InterfaceFont.h"
#import "AppInfo.h"
#import <QuartzCore/QuartzCore.h>
#import "XSTWindow.h"
#import "Wallpaper.h"
#import <malloc/malloc.h>
#import "Shortcuts.h"
#import "Language.h"
#import "Workspace.h"
#import "SettingsProcess.h"
#import "Updates.h"

// Composite only the background layers against the desktop.
@interface WindowTint : NSView
@property(nonatomic, strong) Config *config;
@property(nonatomic, strong) Wallpaper *wallpaper;
- (void)updateBackground;
@end
@implementation WindowTint {
    CALayer *_ground, *_photo;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer { [self updateBackground]; }
- (void)updateBackground {
    if (!_ground) {
        _ground = [CALayer layer];
        _ground.zPosition = -1;
        _ground.frame = self.layer.bounds;
        _ground.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
        _ground.masksToBounds = YES;
        _ground.allowsGroupOpacity = YES;
        _photo = [CALayer layer];
        _photo.frame = _ground.bounds;
        _photo.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
        _photo.contentsGravity = kCAGravityResizeAspectFill;
        [_ground addSublayer:_photo];
        [self.layer insertSublayer:_ground atIndex:0];
    }
    // Apply opacity to the composed background only. Text and controls above it stay opaque.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    NSDictionary *v = self.config.values;
    _ground.backgroundColor = XColor(self.config.colors[@"background"]).CGColor;
    _ground.opacity = [v[@"opacity"] floatValue];
    _photo.contents = (__bridge id)[self.wallpaper.image CGImageForProposedRect:NULL context:nil hints:nil];
    _photo.opacity = [(v[@"backgroundImageOpacity"] ?: @.22) floatValue];
    [CATransaction commit];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}
@end
@interface TerminalWindow : XSTWindow
@property(nonatomic, strong) Workspace *workspace;
@property(nonatomic, strong) WindowTint *tint;
@property(nonatomic, strong) NSTitlebarAccessoryViewController *releaseAccessory;
- (void)selectFromWindowMenu:(id)sender;
@end
@implementation TerminalWindow
- (void)selectFromWindowMenu:(id)sender {
    [self deminiaturize:nil];
    [self makeKeyAndOrderFront:nil];
}
- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown && event.keyCode == 53 && [_workspace cancelTabDrag]) return;
    [super sendEvent:event];
    if (!self.keyWindow) return;
    // The underlying terminal also receives tracking events over the search bar.
    // Resolve the topmost control after AppKit has dispatched those events.
    if (event.type == NSEventTypeMouseMoved || event.type == NSEventTypeCursorUpdate ||
        event.type == NSEventTypeMouseEntered || event.type == NSEventTypeLeftMouseUp ||
        event.type == NSEventTypeFlagsChanged) {
        NSPoint point = event.type == NSEventTypeFlagsChanged ? self.mouseLocationOutsideOfEventStream : event.locationInWindow;
        NSCursor *cursor = [_workspace searchCursorAtWindowPoint:point];
        if (cursor) {
            [cursor set];
            return;
        }
    }
    if (event.type != NSEventTypeFlagsChanged) return;
    NSView *content = self.contentView;
    NSView *hit = [content hitTest:[content.superview convertPoint:self.mouseLocationOutsideOfEventStream fromView:nil]];
    if ([hit isKindOfClass:Terminal.class]) [(Terminal *)hit updateDirectoryCursor:event.modifierFlags];
}
@end
#import "App.h"
@interface App () <NSMenuDelegate>
@end
@implementation App {
    NSMutableArray<TerminalWindow *> *_windows;
    Config *_config;

    Wallpaper *_wallpaper;
    SettingsProcess *_settings;
    Updates *_updates;
    NSStatusItem *_extra;
    NSString *_appliedIcon;
    __weak NSMenu *_windowMenu, *_installedMenu;
    __weak Workspace *_menuWorkspace;
    NSString *_menuLanguage;
    NSDictionary *_menuShortcuts;
}
- (instancetype)initWithConfig:(Config *)config {
    if ((self = [super init]))
        _config = config;
    return self;
}
static NSMenu *AddMenu(NSMenu *bar, NSString *title) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    XStyleMenu(menu);
    [bar addItemWithTitle:title action:NULL keyEquivalent:@""].submenu = menu;
    return menu;
}
- (void)menus {
    Workspace *workspace = _windows.lastObject.workspace;
    NSDictionary *shortcuts = _config.values[@"shortcuts"] ?: @{};
    NSString *language = _config.values[@"language"];
    if (_installedMenu && NSApp.mainMenu == _installedMenu && _menuWorkspace == workspace &&
        [_menuLanguage isEqual:language] && [_menuShortcuts isEqual:shortcuts]) return;
    NSMenu *bar = [NSMenu new];
    XStyleMenu(bar);
    NSMenuItem *app = [bar addItemWithTitle:@"xst" action:NULL keyEquivalent:@""];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"xst"];
    XStyleMenu(menu);
    app.submenu = menu;
    for (NSArray *item in @[
             @[ XText(@"关于 xst", @"About xst"), @"about:", @"" ],
             @[ XText(@"设置", @"Settings"), @"settings:", @"," ],
             @[ XText(@"检查更新", @"Check for Updates"), @"updates:", @"" ],
             @[ XText(@"退出 xst", @"Quit xst"), @"terminate:", @"q" ]
         ]) {
        NSMenuItem *mi = [menu addItemWithTitle:item[0]
                                         action:NSSelectorFromString(item[1])
                                  keyEquivalent:item[2]];
        mi.target = [item[1] isEqual:@"terminate:"] ? NSApp : self;
    }
    NSMenu *file = AddMenu(bar, XText(@"文件", @"File"));
    NSMenu *edit = AddMenu(bar, XText(@"编辑", @"Edit"));
    NSMenu *view = AddMenu(bar, XText(@"视图", @"View"));
    NSMenu *window = AddMenu(bar, XText(@"窗口", @"Window"));
    NSMenu *help = AddMenu(bar, XText(@"帮助", @"Help"));

    [file addItemWithTitle:XText(@"新建窗口", @"New Window") action:@selector(newWindow:) keyEquivalent:@"n"]
        .target = self;
    [file addItemWithTitle:XText(@"新建标签页", @"New Tab") action:@selector(dockTab:) keyEquivalent:@"t"]
        .target = self;
    [file addItemWithTitle:XText(@"远程主机…", @"Remote Hosts…") action:@selector(remoteHosts:) keyEquivalent:@""].target = self;
    [file addItemWithTitle:XText(@"SFTP 文件…", @"SFTP Files…") action:@selector(openRemoteFiles:) keyEquivalent:@""].target = workspace;
    [file addItemWithTitle:XText(@"保存当前布局", @"Save Current Layout")
                    action:@selector(saveLayout:) keyEquivalent:@""].target = workspace;
    [file addItemWithTitle:XText(@"恢复已存布局", @"Restore Saved Layout")
                    action:@selector(restoreLayout:) keyEquivalent:@""].target = workspace;
    [file addItem:NSMenuItem.separatorItem];
    NSDictionary *destinations = @{
        @"findOutput:" : edit, @"findNext:" : edit, @"findPrevious:" : edit,
        @"increaseFont:" : view,
        @"decreaseFont:" : view,
        @"closePane:" : file,
        @"closeTab:" : file,
        @"renameTab:" : edit,
        @"splitRight:" : view,
        @"splitDown:" : view,
        @"previousPane:" : view,
        @"nextPane:" : view,
        @"previousTab:" : window,
        @"nextTab:" : window
    };
    for (NSArray *cmd in XSessionCommands()) {
        NSMenu *dest = destinations[cmd[1]];
        if (!dest)
            continue; // New Tab above also works when all windows are closed.
        NSMenuItem *item = [dest addItemWithTitle:cmd[0]
                                           action:NSSelectorFromString(cmd[1])
                                    keyEquivalent:cmd[2]];
        item.target = workspace;
        item.keyEquivalentModifierMask = [cmd[3] unsignedIntegerValue];
    }
    [edit insertItemWithTitle:XText(@"拷贝", @"Copy") action:@selector(copy:) keyEquivalent:@"c" atIndex:0];
    [edit insertItemWithTitle:XText(@"粘贴", @"Paste") action:@selector(paste:) keyEquivalent:@"v" atIndex:1];
    [edit insertItem:NSMenuItem.separatorItem atIndex:2];
    [edit addItemWithTitle:XText(@"打开配置文件…", @"Open Config File…")
                    action:@selector(openFile:)
             keyEquivalent:@""]
        .target = self;
    [file addItemWithTitle:XText(@"关闭窗口", @"Close Window")
                    action:@selector(closeKeyWindow:)
             keyEquivalent:@""]
        .target = self;
    NSMenu *jumps = AddMenu(window, XText(@"跳转到标签页", @"Go to Tab"));
    for (NSArray *cmd in XTabJumpCommands()) {
        NSMenuItem *item = [jumps addItemWithTitle:cmd[0] action:@selector(jumpToTab:) keyEquivalent:cmd[2]];
        item.tag = [cmd[2] integerValue];
        item.target = workspace;
    }
    [window addItem:NSMenuItem.separatorItem];
    [window addItemWithTitle:XText(@"最小化", @"Minimize")
                      action:@selector(performMiniaturize:)
               keyEquivalent:@"m"];
    [window addItemWithTitle:XText(@"缩放", @"Zoom") action:@selector(performZoom:) keyEquivalent:@""];
    _windowMenu = window;
    window.delegate = self;
    [help addItemWithTitle:XText(@"快捷键说明…", @"Keyboard Shortcuts…")
                    action:@selector(shortcuts:)
             keyEquivalent:@""]
        .target = self;
    for (NSMenu *owned in @[ menu, file, edit, view, help ]) {
        for (NSMenuItem *item in owned.itemArray)
            item.identifier = @"xst.command";
        owned.delegate = self;
    }
    NSApp.helpMenu = help;
    XApplyShortcuts(bar, _config.values[@"shortcuts"]);
    NSMenuItem *increase = [view itemWithTitle:XText(@"放大字号", @"Increase Font Size")];
    if ([increase.keyEquivalent isEqual:@"+"] && increase.keyEquivalentModifierMask == NSEventModifierFlagCommand) {
        BOOL taken = NO;
        for (NSArray *cmd in XShortcutCommands()) {
            NSDictionary *b = XBinding(cmd, _config.values[@"shortcuts"]);
            if ([b[@"key"] isEqual:@"="] && [b[@"modifiers"] unsignedIntegerValue] == NSEventModifierFlagCommand)
                taken = YES;
        }
        if (!taken) {
            NSMenuItem *alias = [view addItemWithTitle:increase.title action:increase.action keyEquivalent:@"="];
            alias.target = workspace;
            alias.identifier = @"xst.command";
            alias.hidden = YES;
            alias.allowsKeyEquivalentWhenHidden = YES;
        }
    }
    NSApp.mainMenu = bar;
    _installedMenu = bar;
    _menuWorkspace = workspace;
    _menuLanguage = language;
    _menuShortcuts = shortcuts;
}
- (void)closeKeyWindow:(id)sender {
    [NSApp.keyWindow performClose:sender];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(closeKeyWindow:))
        return (NSApp.keyWindow.styleMask & NSWindowStyleMaskClosable) && !NSApp.keyWindow.attachedSheet;
    return YES;
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu != _windowMenu) {
        // The system may append services in its own language after installation.
        for (NSMenuItem *item in menu.itemArray)
            if (![item.identifier isEqual:@"xst.command"])
                [menu removeItem:item];
        return;
    }
    // AppKit's stock Window menu uses the system language. Populate window
    // titles here so live language changes keep xst's commands consistent.
    while (menu.itemArray.lastObject.action == @selector(selectFromWindowMenu:) || menu.itemArray.lastObject.tag == 101)
        [menu removeItemAtIndex:menu.numberOfItems - 1];
    if (!_windows.count)
        return;
    NSMenuItem *separator = NSMenuItem.separatorItem;
    separator.tag = 101;
    [menu addItem:separator];
    for (TerminalWindow *win in _windows) {
        NSMenuItem *item = [menu addItemWithTitle:win.title
                                           action:@selector(selectFromWindowMenu:)
                                    keyEquivalent:@""];
        // The menu can outlive a closed window. NSMenuItem's target is weak.
        item.target = win;
        item.state = win.isMainWindow ? NSControlStateValueOn : NSControlStateValueOff;
    }
}
- (void)updateStatusItem {
    if (![_config.values[@"menuBarExtra"] boolValue]) {
        if (_extra) {
            [NSStatusBar.systemStatusBar removeStatusItem:_extra];
            _extra = nil;
        }
        return;
    }
    if (!_extra) {
        _extra = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
        _extra.button.toolTip = @"xst";
        [_extra.button setAccessibilityLabel:@"xst"];
    }
    _extra.button.image = XMenuIcon(_config.values[@"appIcon"]);
    NSMenu *menu = [self applicationDockMenu:NSApp];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:XText(@"设置", @"Settings") action:@selector(settings:) keyEquivalent:@""]
        .target = self;
    [menu addItemWithTitle:XText(@"退出 xst", @"Quit xst") action:@selector(terminate:) keyEquivalent:@""]
        .target = NSApp;
    [menu insertItemWithTitle:XText(@"关于 xst", @"About xst")
                       action:@selector(about:)
                keyEquivalent:@""
                      atIndex:menu.numberOfItems - 1]
        .target = self;
    _extra.menu = menu;
}
- (void)apply {
    NSString *style = _config.values[@"appIcon"];
    if (![_appliedIcon isEqual:style]) {
        // AppKit rasterizes the replacement at the requested point size.
        NSImage *icon = XAppIcon(style, 128);
        if (icon) {
            NSApp.applicationIconImage = icon;
            _appliedIcon = [style copy];
        }
    }
    NSString *name = _config.values[@"appearance"];
    NSApp.appearance = [name isEqual:@"system"]
                           ? nil
                           : [NSAppearance appearanceNamed:[name isEqual:@"dark"] ? NSAppearanceNameDarkAqua
                                                                                  : NSAppearanceNameAqua];
    __weak App *weak = self;
    [_wallpaper loadPath:_config.values[@"backgroundImagePath"]
              pixelLimit:2048
                 changed:^{
                     App *app = weak;
                     if (app)
                         for (TerminalWindow *win in app->_windows)
                             [win.tint updateBackground];
                 }];
    XSetLanguage(_config.values[@"language"]);
    for (TerminalWindow *win in _windows) {
        [win.tint updateBackground];
        [win.workspace applyConfig];
    }
    [self refreshReleaseButtons];
    if (_windows.count) [self menus];
    [self updateStatusItem];
}
- (void)displaySettings:(NSNotification *)n {
    [self apply];
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    _wallpaper = [Wallpaper new];
    if (!_config)
        _config = [Config new];
    _windows = [NSMutableArray array];
    XSetLanguage(_config.values[@"language"]);
    __weak App *weak = self;
    _config.changed = ^{
        [weak apply];
    };
    [NSWorkspace.sharedWorkspace.notificationCenter
        addObserver:self
           selector:@selector(displaySettings:)
               name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
             object:nil];
    [self apply];
    [self newWindow:nil];
    _updates = [Updates new];
    _updates.availabilityChanged = ^{ [weak refreshReleaseButtons]; };
    [_updates startMonitoring];
    if (_config.errorMessage)
        [self settings:nil];
}
- (void)newWindow:(id)sender {
    TerminalWindow *win = [[TerminalWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 840, 510)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable |
                            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    win.title = @"xst";
    win.delegate = self;
    win.releasedWhenClosed = NO;
    win.contentMinSize = NSMakeSize(270, 150);
    win.opaque = NO;
    win.backgroundColor = NSColor.clearColor;
    win.titlebarAppearsTransparent = YES;
    win.titleVisibility = NSWindowTitleHidden;
    win.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    WindowTint *tint = [[WindowTint alloc] initWithFrame:win.contentView.bounds];
    tint.config = _config;
    tint.wallpaper = _wallpaper;
    tint.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    tint.wantsLayer = YES;
    win.contentView = tint;
    NSString *shell = _config.values[@"shell"];
    if (!shell.length)
        shell = XDefaultShell();
    else if (![XShells() containsObject:shell]) {
        NSAlert *a = [NSAlert new];
        a.messageText = XText(@"已选 shell 不可用", @"Selected shell unavailable");
        a.informativeText =
            XText(@"本次会话使用账户默认 shell。", @"This session will use your default login shell.");
        [a beginSheetModalForWindow:win completionHandler:nil];
        shell = XDefaultShell();
    }
    Workspace *workspace = [[Workspace alloc] initWithConfig:_config shell:shell];
    workspace.translatesAutoresizingMaskIntoConstraints = NO;
    [tint addSubview:workspace];
    NSLayoutGuide *content = win.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [workspace.topAnchor constraintEqualToAnchor:content.topAnchor],
        [workspace.bottomAnchor constraintEqualToAnchor:tint.bottomAnchor],
        [workspace.leadingAnchor constraintEqualToAnchor:tint.leadingAnchor],
        [workspace.trailingAnchor constraintEqualToAnchor:tint.trailingAnchor]
    ]];
    __weak NSWindow *mainWindow = win;
    workspace.empty = ^{
        [mainWindow performClose:nil];
    };
    win.workspace = workspace;
    win.tint = tint;
    win.tabbingMode = NSWindowTabbingModeDisallowed;
    [_windows addObject:win];
    [win center];
    if (_windows.count > 1) {
        NSRect last = _windows[_windows.count - 2].frame;
        [win cascadeTopLeftFromPoint:NSMakePoint(NSMinX(last) + 20, NSMaxY(last) - 20)];
    }
    // Start the PTY at its actual size while AppKit finishes activating the window.
    [win.contentView layoutSubtreeIfNeeded];
    [workspace newTab:nil];
    [tint updateBackground];
    [self refreshReleaseButtons];
    [self menus];
    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)dockTab:(id)sender {
    TerminalWindow *win = _windows.lastObject;
    if (!win) {
        [self newWindow:sender];
        return;
    }
    [win deminiaturize:nil];
    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [win.workspace newTab:nil];
}
- (NSMenu *)applicationDockMenu:(NSApplication *)app {
    NSMenu *menu = [NSMenu new];
    XStyleMenu(menu);
    [menu addItemWithTitle:XText(@"新建窗口", @"New Window") action:@selector(newWindow:) keyEquivalent:@""]
        .target = self;
    [menu addItemWithTitle:XText(@"新建标签页", @"New Tab") action:@selector(dockTab:) keyEquivalent:@""]
        .target = self;
    return menu;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (!_windows.count)
        [self newWindow:nil];
    else if (!visible) {
        [_windows.lastObject deminiaturize:nil];
        [_windows.lastObject makeKeyAndOrderFront:nil];
    }
    return YES;
}
- (void)windowDidBecomeKey:(NSNotification *)note {
    TerminalWindow *win = note.object;
    if ([_windows containsObject:win]) {
        [_windows removeObject:win];
        [_windows addObject:win];
        [self menus];
    }
}
- (NSURL *)settingsExecutable {
    return [NSBundle.mainBundle.bundleURL
        URLByAppendingPathComponent:@"Contents/Helpers/xst-settings.app/Contents/MacOS/xst-settings"];
}
- (void)openSettingsPage:(SettingsPage)page {
    if (!_settings)
        _settings = [[SettingsProcess alloc] initWithConfig:_config executable:self.settingsExecutable];
    __weak App *weak = self;
    _settings.connectRemoteHost = ^(NSString *identifier) {
        App *app = weak;
        if (!app) return;
        // The settings helper may have just saved a profile, ahead of the file watcher.
        [app->_config reload];
        NSDictionary *selected = nil;
        for (NSDictionary *host in app->_config.values[@"remoteHosts"]) {
            if ([host[@"id"] isEqual:identifier]) { selected = host; break; }
        }
        TerminalWindow *window = [app activateTerminalWindow];
        if (!window) { [app newWindow:nil]; window = app->_windows.lastObject; }
        [window makeKeyAndOrderFront:nil];
        if (selected) [window.workspace openRemoteHost:selected];
        else {
            NSAlert *alert = [NSAlert new];
            alert.messageText = XText(@"此远程主机配置已不可用。", @"This remote host configuration is no longer available.");
            [alert beginSheetModalForWindow:window completionHandler:nil];
        }
    };
    _settings.checkUpdates = ^(XSettingsUpdateReply reply) {
        App *app = weak;
        if (app) [app->_updates checkWithReply:reply];
    };
    _settings.viewUpdate = ^(NSString *tag, XSettingsUpdateReply reply) {
        App *app = weak;
        TerminalWindow *window = app ? app->_windows.lastObject : nil;
        if (!window || (!window.visible && !window.miniaturized && !NSApp.hidden)) {
            reply(XText(@"请先打开终端窗口，再查看更新。", @"Open a terminal window to view the update."), tag);
            return;
        }
        if (NSApp.modalWindow || window.attachedSheet) {
            reply(XText(@"请先关闭终端窗口中的对话框，再查看更新。", @"Close the terminal dialog before viewing the update."), tag);
            return;
        }
        if (![app->_updates showReleaseForTag:tag]) {
            reply(XText(@"更新状态已改变，请重新检查。", @"The update status changed. Check again."), nil);
            return;
        }
        [app activateTerminalWindow];
        [window makeKeyAndOrderFront:nil];
    };
    _settings.action = ^(SEL action) {
        if (action == @selector(terminate:))
            [NSApp sendAction:action to:NSApp from:nil];
        else
            [NSApp sendAction:action to:weak from:nil];
    };
    _settings.launchFailed = ^(NSError *error) {
        NSWindow *host = [weak activateTerminalWindow];
        if (host) [[NSAlert alertWithError:error] beginSheetModalForWindow:host completionHandler:nil];
    };
    [_settings showPage:page];
}
- (void)settings:(id)sender {
    [self openSettingsPage:SettingsPageCurrent];
}
- (void)remoteHosts:(id)sender {
    [self openSettingsPage:SettingsPageRemoteHosts];
}
- (void)about:(id)sender {
    NSWindow *host = [self activateTerminalWindow];
    if (!host) return;
    NSAlert *alert = [NSAlert new];
    alert.icon = XAppIcon(_config.values[@"appIcon"], 64);
    alert.messageText = XText(@"关于 xst", @"About xst");
    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    NSString *version = build.length ? [NSString stringWithFormat:@"%@ (%@)", XAppVersion(), build] : XAppVersion();
    alert.informativeText = [NSString stringWithFormat:XText(@"版本 %@", @"Version %@"), version];
    [alert addButtonWithTitle:XText(@"好", @"OK")];
    [alert addButtonWithTitle:@"GitHub"];
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse choice) {
        if (choice == NSAlertSecondButtonReturn) XOpenProjectRepository();
    }];
}
- (void)shortcuts:(id)sender {
    [self openSettingsPage:SettingsPageShortcuts];
}
- (void)openFile:(id)sender {
    [_config openFile];
}
static NSImage *DownloadRing(CGFloat fraction) {
    NSImage *image = [NSImage imageWithSize:NSMakeSize(16, 16) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        NSBezierPath *track = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(rect, 1.5, 1.5)];
        track.lineWidth = 2.5;
        [[NSColor.blackColor colorWithAlphaComponent:0.25] setStroke];
        [track stroke];
        if (fraction <= 0) return YES;
        [NSColor.blackColor setStroke];
        if (fraction >= 1) {
            [track stroke];
            return YES;
        }
        NSBezierPath *arc = [NSBezierPath bezierPath];
        [arc appendBezierPathWithArcWithCenter:NSMakePoint(8, 8) radius:6.5
                                   startAngle:90 endAngle:90 - 360 * fraction clockwise:YES];
        arc.lineWidth = track.lineWidth;
        [arc stroke];
        return YES;
    }];
    image.template = YES;
    return image;
}
- (void)refreshReleaseButtons {
    NSString *tag = _updates.availableTag;
    NSNumber *percent = _updates.downloadPercent;
    NSImage *image = percent ? DownloadRing(percent.doubleValue / 100) :
        [NSImage imageWithSystemSymbolName:_updates.availabilitySymbol accessibilityDescription:nil];
    for (TerminalWindow *win in _windows) {
        if (!tag) {
            if (win.releaseAccessory) {
                NSUInteger index = [win.titlebarAccessoryViewControllers indexOfObject:win.releaseAccessory];
                if (index != NSNotFound) [win removeTitlebarAccessoryViewControllerAtIndex:index];
                win.releaseAccessory = nil;
            }
            continue;
        }
        if (!win.releaseAccessory) {
            NSTitlebarAccessoryViewController *accessory = [NSTitlebarAccessoryViewController new];
            NSButton *button = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.down.circle" accessibilityDescription:nil]
                                                target:_updates action:@selector(showAvailableRelease)];
            button.bordered = NO;
            button.frame = NSMakeRect(0, 0, 32, 24);
            accessory.view = button;
            accessory.layoutAttribute = NSLayoutAttributeRight;
            [win addTitlebarAccessoryViewController:accessory];
            win.releaseAccessory = accessory;
        }
        NSButton *button = (NSButton *)win.releaseAccessory.view;
        button.contentTintColor = XColor(_config.colors[@"accent"]);
        button.image = image;
        button.toolTip = _updates.availabilityText;
        [button setAccessibilityLabel:button.toolTip];
    }
}
- (TerminalWindow *)activateTerminalWindow {
    TerminalWindow *win = _windows.lastObject;
    if (NSApp.hidden) [NSApp unhide:nil];
    if (win.miniaturized) {
        [win deminiaturize:nil];
        [win makeKeyAndOrderFront:nil];
    }
    if (!NSApp.isActive) [NSApp activate];
    return win;
}
- (void)updates:(id)sender {
    if (!_updates) _updates = [Updates new];
    [self activateTerminalWindow];
    [_updates check];
}
- (void)windowWillClose:(NSNotification *)n {
    TerminalWindow *win = n.object;
    [win.workspace stop];
    [_windows removeObject:win];
    if (!_windows.count) {
        [NSApp terminate:self];
        return;
    }
    [self menus];
}
- (void)applicationWillTerminate:(NSNotification *)n {
    [_updates stopMonitoring];
    [_settings stop];
    for (TerminalWindow *win in _windows)
        [win.workspace stop];
}
@end
