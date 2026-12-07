#import "XSTWindow.h"
#import "Wallpaper.h"
#import <malloc/malloc.h>
#import "Shortcuts.h"
#import "Language.h"
#import "Workspace.h"
#import "SettingsProcess.h"
#import "Updates.h"

// The titlebar and terminal share this single tint over the window material.
@interface WindowTint : NSView
@property(nonatomic, strong) Config *config;
@property(nonatomic, strong) Wallpaper *wallpaper;
@end
@implementation WindowTint
- (void)drawRect:(NSRect)rect {
    NSDictionary *v = self.config.values;
    if (!v)
        return;
    CGFloat opacity = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency
                          ? 1
                          : [v[@"opacity"] doubleValue];
    [[XColor(self.config.colors[@"background"]) colorWithAlphaComponent:opacity] setFill];
    NSRectFillUsingOperation(rect, NSCompositingOperationCopy);
    [self.wallpaper drawInRect:self.bounds
                      fraction:[(v[@"backgroundImageOpacity"] ?: @0.22) doubleValue]
                     operation:NSCompositingOperationSourceAtop];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}
@end
@interface TerminalWindow : XSTWindow
@property(nonatomic, strong) Workspace *workspace;
@property(nonatomic, strong) WindowTint *tint;
@end
@implementation TerminalWindow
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
    __weak NSMenu *_windowMenu;
}
- (instancetype)initWithConfig:(Config *)config {
    if ((self = [super init]))
        _config = config;
    return self;
}
static NSMenu *AddMenu(NSMenu *bar, NSString *title) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [bar addItemWithTitle:title action:NULL keyEquivalent:@""].submenu = menu;
    return menu;
}
- (void)menus {
    NSMenu *bar = [NSMenu new];
    NSMenuItem *app = [bar addItemWithTitle:@"xst" action:NULL keyEquivalent:@""];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"xst"];
    app.submenu = menu;
    for (NSArray *item in @[
             @[ XText(@"关于 xst", @"About xst"), @"about:", @"" ],
             @[ XText(@"设置…", @"Settings…"), @"settings:", @"," ],
             @[ XText(@"检查更新…", @"Check for Updates…"), @"updates:", @"" ],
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
    [file addItem:NSMenuItem.separatorItem];
    Workspace *workspace = _windows.lastObject.workspace;
    NSDictionary *destinations = @{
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
    while (menu.itemArray.lastObject.representedObject || menu.itemArray.lastObject.tag == 101)
        [menu removeItemAtIndex:menu.numberOfItems - 1];
    if (!_windows.count)
        return;
    NSMenuItem *separator = NSMenuItem.separatorItem;
    separator.tag = 101;
    [menu addItem:separator];
    for (TerminalWindow *win in _windows) {
        NSMenuItem *item = [menu addItemWithTitle:win.title
                                           action:@selector(selectWindow:)
                                    keyEquivalent:@""];
        item.representedObject = win;
        item.target = self;
        item.state = win.isMainWindow ? NSControlStateValueOn : NSControlStateValueOff;
    }
}
- (void)selectWindow:(NSMenuItem *)item {
    NSWindow *win = item.representedObject;
    [win deminiaturize:nil];
    [win makeKeyAndOrderFront:nil];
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
        NSImage *image = [NSBundle.mainBundle imageForResource:@"MenuPromptTemplate"];
        if (!image)
            return;
        image.size = NSMakeSize(18, 18);
        image.template = YES;
        _extra = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
        _extra.button.image = image;
        _extra.button.toolTip = @"xst";
        [_extra.button setAccessibilityLabel:@"xst"];
    }
    NSMenu *menu = [self applicationDockMenu:NSApp];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:XText(@"设置…", @"Settings…") action:@selector(settings:) keyEquivalent:@""]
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
                             [win.tint setNeedsDisplay:YES];
                 }];
    BOOL reduced = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
    BOOL languageChanged = XSetLanguage(_config.values[@"language"]);
    for (TerminalWindow *win in _windows) {
        ((NSVisualEffectView *)win.contentView).state =
            reduced ? NSVisualEffectStateInactive : NSVisualEffectStateFollowsWindowActiveState;
        [win.tint setNeedsDisplay:YES];
        [win.workspace applyConfig];
    }
    if (languageChanged)
        [self menus];
    [self updateStatusItem];
    XApplyShortcuts(NSApp.mainMenu, _config.values[@"shortcuts"]);
}
- (void)displaySettings:(NSNotification *)n {
    [self apply];
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    // Use the artwork shipped in this running bundle, including when another
    // copy with the same bundle identifier is registered from a disk image.
    NSString *iconFile = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleIconFile"];
    NSURL *url = iconFile ? [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:iconFile] : nil;
    NSImage *art = url ? [[NSImage alloc] initWithContentsOfURL:url] : nil;
    if (art) {
        NSApp.applicationIconImage = [NSImage imageWithSize:NSMakeSize(512, 512)
                                                    flipped:NO
                                             drawingHandler:^BOOL(NSRect canvas) {
                                                 NSRect tile = NSInsetRect(canvas, 48, 48);
                                                 [[NSBezierPath bezierPathWithRoundedRect:tile
                                                                                  xRadius:90
                                                                                  yRadius:90] addClip];
                                                 [art drawInRect:tile];
                                                 return YES;
                                             }];
    }
    _wallpaper = [Wallpaper new];
    _updates = [Updates new];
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
    NSVisualEffectView *material = [[NSVisualEffectView alloc] initWithFrame:win.contentView.bounds];
    material.material = NSVisualEffectMaterialUnderWindowBackground;
    material.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    win.contentView = material;
    WindowTint *tint = [[WindowTint alloc] initWithFrame:material.bounds];
    tint.config = _config;
    tint.wallpaper = _wallpaper;
    tint.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    tint.wantsLayer = YES;
    [material addSubview:tint];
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
    [self menus];
    [win center];
    if (_windows.count > 1) {
        NSRect last = _windows[_windows.count - 2].frame;
        [win cascadeTopLeftFromPoint:NSMakePoint(NSMinX(last) + 20, NSMaxY(last) - 20)];
    }
    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [workspace newTab:nil];
    [self apply];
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
    _settings.action = ^(SEL action) {
        if (action == @selector(terminate:))
            [NSApp sendAction:action to:NSApp from:nil];
        else
            [NSApp sendAction:action to:weak from:nil];
    };
    [_settings showPage:page];
}
- (void)settings:(id)sender {
    [self openSettingsPage:SettingsPageCurrent];
}
- (void)about:(id)sender {
    NSString *url = @"https://github.com/xiongxianzhu/xst";
    NSAttributedString *credits =
        [[NSAttributedString alloc] initWithString:url
                                        attributes:@{NSLinkAttributeName : [NSURL URLWithString:url]}];
    [NSApp activateIgnoringOtherApps:YES];
    [NSApp orderFrontStandardAboutPanelWithOptions:@{
        NSAboutPanelOptionApplicationName : @"xst",
        NSAboutPanelOptionCredits : credits
    }];
}
- (void)shortcuts:(id)sender {
    [self openSettingsPage:SettingsPageShortcuts];
}
- (void)openFile:(id)sender {
    [_config openFile];
}
- (void)updates:(id)sender {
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
    [_settings stop];
    for (TerminalWindow *win in _windows)
        [win.workspace stop];
}
@end
