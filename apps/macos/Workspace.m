#import <malloc/malloc.h>
#import "Shortcuts.h"
#import "Language.h"
#import "Workspace.h"
#import "SFTPBrowser.h"

static const CGFloat AddTabButtonSize = 32;
static const NSTimeInterval MinimumCommandDuration = 10;

// Both tab-strip actions share a circular hover treatment and a larger hit area.
@interface TabIconButton : NSButton
@property(nonatomic) BOOL closeIcon, hover;
@end
@implementation TabIconButton
- (void)setHover:(BOOL)hover {
    if (_hover == hover) return;
    _hover = hover;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    if (_hover && NSApp.active) {
        CGFloat size = self.closeIcon ? 20 : 28;
        NSRect circle =
            NSMakeRect(NSMidX(self.bounds) - size / 2, NSMidY(self.bounds) - size / 2, size, size);
        NSColor *ink = self.contentTintColor ?: NSColor.labelColor;
        [[ink colorWithAlphaComponent:self.highlighted ? .22 : .16] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:circle] fill];
    }
    [super drawRect:dirty];
}
@end

@interface TabButton : NSButton
@property(nonatomic, copy) void (^rename)(void);
@property(nonatomic, copy) void (^drop)(void);
@property(nonatomic, copy) void (^closeTab)(void);
@property(nonatomic, strong) TabIconButton *closeButton;
@property(nonatomic, strong) NSTextField *titleView;
@property(nonatomic) BOOL current, editing, hover, unseenCompletion;
@property(nonatomic) NSRect slot;
@property(nonatomic, readonly) NSRect hoverBounds;
@property(nonatomic, copy) NSString *hint;
@property(nonatomic, strong) NSColor *ink, *accent;
@property(nonatomic, copy) void (^reorder)(NSEvent *);
@end
@implementation TabButton {
    CGFloat _mouseDownX, _dragOffset;
    BOOL _tracking, _dragging;
}
- (void)setHover:(BOOL)hover {
    if (_hover == hover) return;
    _hover = hover;
    [self updateCloseButton];
    [self setNeedsDisplay:YES];
}
- (void)updateCloseButton {
    self.closeButton.hidden = self.editing || !_hover || _dragging || !NSApp.active;
}
- (NSView *)hitTest:(NSPoint)point {
    if (!self.closeButton.hidden &&
        NSPointInRect([self convertPoint:point fromView:self.superview], self.closeButton.frame))
        return self.closeButton;
    NSView *hit = [super hitTest:point];
    return hit == self.titleView && !self.editing ? self : hit;
}
- (void)closeFromButton:(id)sender {
    self.closeTab();
}
- (NSRect)hoverBounds {
    return NSInsetRect(self.bounds, 1, 3);
}
- (void)drawRect:(NSRect)dirty {
    NSRect r = NSInsetRect(self.bounds, 0, 1);
    if ((_hover && NSApp.active) || _dragging) {
        NSRect bounds = self.hoverBounds;
        CGFloat radius = NSHeight(bounds) / 2;
        NSBezierPath *capsule = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:radius yRadius:radius];
        [[self.ink colorWithAlphaComponent:_dragging ? .14 : .08] setFill];
        [capsule fill];
        if (_dragging) {
            [self.accent setStroke];
            [capsule stroke];
        }
    }
    if (self.current) {
        [self.accent setFill];
        NSRectFill(NSMakeRect(NSMinX(r), self.isFlipped ? NSMaxY(r) - 2 : NSMinY(r), NSWidth(r), 2));
    }
    if (self.editing)
        return;
    if (self.unseenCompletion) {
        [self.ink setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(12, floor(NSMidY(r) - 3), 6, 6)] fill];
    }
    if (self.hint.length) {
        NSDictionary *small = @{
            NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium],
            NSForegroundColorAttributeName : self.ink
        };
        NSSize size = [self.hint sizeWithAttributes:small];
        if (self.closeButton.hidden)
            [self.hint drawAtPoint:NSMakePoint(NSWidth(r) - 12 - size.width,
                                               round((NSHeight(self.bounds) - size.height) / 2))
                    withAttributes:small];
    }

}
- (CGFloat)dragOffset {
    return _dragOffset;
}
- (BOOL)mouseDownCanMoveWindow {
    return NO;
}
- (void)mouseDown:(NSEvent *)event {
    _dragOffset = [self convertPoint:event.locationInWindow fromView:nil].x;
    _mouseDownX = event.locationInWindow.x;
    _tracking = event.clickCount == 1;
    _dragging = NO;
    [self sendAction:self.action to:self.target];
    if (event.clickCount == 2)
        self.rename();
}
- (void)mouseDragged:(NSEvent *)event {
    if (!_tracking)
        return;
    if (!_dragging && fabs(event.locationInWindow.x - _mouseDownX) < 4)
        return;
    _dragging = YES;
    [self updateCloseButton];
    [self autoscroll:event];
    self.reorder(event);
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    _tracking = NO;
    if (_dragging) {
        _dragging = NO;
        self.drop();
        [self updateCloseButton];
        [self setNeedsDisplay:YES];
    }
}
@end

@interface SessionTab : NSObject
@property(nonatomic, copy) NSString *name, *directory, *directoryLabel;
@property(nonatomic) BOOL needsDirectoryCheck;
@property(nonatomic) BOOL unseenCompletion;
@property(nonatomic, strong) TabButton *button;
@property(nonatomic) BOOL renamed;
@property(nonatomic, strong) NSView *root;
@property(nonatomic, strong) Terminal *active;
@end
@implementation SessionTab
@end

// An entry remains after its predecessor exits so the in-place SSH pane still
// closes on exit. Regular SSH tabs retain their final output instead.
@interface PaneReturn : NSObject
@property(nonatomic, strong) Terminal *previous;
@end
@implementation PaneReturn
@end

static NSArray<Terminal *> *Leaves(NSView *node) {
    if ([node isKindOfClass:Terminal.class])
        return @[ (Terminal *)node ];
    NSMutableArray *panes = [NSMutableArray array];
    for (NSView *child in node.subviews)
        [panes addObjectsFromArray:Leaves(child)];
    return panes;
}

static BOOL PointerInVisibleRect(NSView *view, NSPoint mouse) {
    // A view that does not clip its drawing can have a visibleRect larger than its bounds.
    NSRect hitRect = NSIntersectionRect(view.bounds, view.visibleRect);
    return NSPointInRect([view convertPoint:mouse fromView:nil], hitRect);
}

@interface Workspace () <NSSearchFieldDelegate>
@end
@implementation Workspace {
    SessionTab *_editingTab;
    NSTextField *_titleField;
    Config *_config;
    NSString *_shell, *_query;
    NSBox *_searchBar;
    NSSearchField *_searchField;
    NSTextField *_matchCount;
    NSButton *_previousMatch, *_nextMatch;
    __weak Terminal *_searchedPane;
    BOOL _searchScheduled;
    NSMutableArray<SessionTab *> *_tabs;
    SessionTab *_current;
    NSView *_body, *_buttons;
    NSScrollView *_strip;
    NSVisualEffectView *_tabHoverGlass;
    SessionTab *_dragTab;
    NSBox *_dropMark;
    TabIconButton *_add, *_remoteFiles;
    NSMapTable<Terminal *, SFTPBrowser *> *_fileWindows;
    NSMapTable<Terminal *, PaneReturn *> *_paneReturns;
}
- (instancetype)initWithConfig:(Config *)config shell:(NSString *)shell {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 840, 480)]))
        return nil;
    _config = config;
    _shell = [shell copy];
    _tabs = [NSMutableArray array];
    _body = [[NSView alloc] initWithFrame:self.bounds];
    [self addSubview:_body];
    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification])
        [notifications addObserver:self selector:@selector(tabWindowChanged:) name:name object:NSApp];
    for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                                      NSWindowDidMoveNotification, NSWindowDidChangeOcclusionStateNotification])
        [notifications addObserver:self selector:@selector(tabWindowChanged:) name:name object:nil];
    return self;
}
- (void)createTabStrip {
    _strip = [NSScrollView new];
    _strip.drawsBackground = NO;
    _strip.borderType = NSNoBorder;
    _buttons = [NSView new];
    _strip.documentView = _buttons;
    _tabHoverGlass = [NSVisualEffectView new];
    _tabHoverGlass.material = NSVisualEffectMaterialHeaderView;
    _tabHoverGlass.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    _tabHoverGlass.alphaValue = .62;
    _tabHoverGlass.wantsLayer = YES;
    _tabHoverGlass.layer.masksToBounds = YES;
    _tabHoverGlass.hidden = YES;
    [_tabHoverGlass setAccessibilityElement:NO];
    [_buttons addSubview:_tabHoverGlass];
    NSClipView *clip = _strip.contentView;
    clip.postsBoundsChangedNotifications = YES;
    [self addSubview:_strip];
    _add = [TabIconButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus"
                                                    accessibilityDescription:nil]
                                   target:self
                                   action:@selector(newTab:)];
    _add.bordered = NO;
    [self addSubview:_add];
    _remoteFiles = [TabIconButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil]
                                           target:self action:@selector(openRemoteFiles:)];
    _remoteFiles.bordered = NO;
    _remoteFiles.hidden = YES;
    [self addSubview:_remoteFiles];
    NSTrackingAreaOptions tracking = NSTrackingActiveInKeyWindow | NSTrackingMouseMoved |
        NSTrackingMouseEnteredAndExited | NSTrackingEnabledDuringMouseDrag;
    [clip addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:tracking | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [_add addTrackingArea:[[NSTrackingArea alloc]
        initWithRect:NSMakeRect(0, 0, AddTabButtonSize, AddTabButtonSize)
             options:tracking owner:self userInfo:nil]];
    [_remoteFiles addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:tracking | NSTrackingInVisibleRect owner:self userInfo:nil]];
    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    [notifications addObserver:self selector:@selector(tabHoverChanged:)
        name:NSViewBoundsDidChangeNotification object:clip];
}
- (void)layout {
    [super layout];
    CGFloat bar = !_strip || _strip.hidden ? 0 : 38;
    _body.frame = NSMakeRect(0, 0, self.bounds.size.width, MAX(0, self.bounds.size.height - bar));
    _remoteFiles.hidden = !bar || !_current.active.session.remoteHost;
    _remoteFiles.enabled = _current.active.session.controlPath.length > 0;
    CGFloat fileWidth = _remoteFiles.hidden ? 0 : AddTabButtonSize;
    _strip.frame = NSMakeRect(0, NSMaxY(_body.frame), MAX(0, self.bounds.size.width - 42 - fileWidth), bar);
    _remoteFiles.frame = NSMakeRect(NSMaxX(_strip.frame) + 3, NSMaxY(_body.frame) + 3, AddTabButtonSize, AddTabButtonSize);
    _add.frame = NSOffsetRect(_remoteFiles.frame, fileWidth, 0);
    [self layoutTabFrames];
    _current.root.frame = _body.bounds;
    [self layoutSearchBar];
}
- (void)layoutSearchBar {
    if (!_searchBar) return;
    CGFloat width = MIN(330, MAX(0, NSWidth(self.bounds) - 8));
    _searchBar.frame = NSMakeRect(NSMaxX(self.bounds) - width - 4, NSMaxY(_body.frame) - 36, width, 32);
}
- (BOOL)viewingCurrentTab {
    NSWindow *window = self.window;
    return NSApp.active && window.keyWindow && window.onActiveSpace && window.visible &&
           !window.miniaturized && !window.attachedSheet;
}
- (void)updateCompletionIndicator:(SessionTab *)tab {
    NSString *name = tab.name ?: @"xst";
    if (tab == _current)
        self.window.title = tab.unseenCompletion ? [@"●  " stringByAppendingString:name] : name;
    TabButton *button = tab.button;
    if (!button) return;
    NSString *detail = tab.directory ?: name;
    NSString *status = XText(@"命令已结束", @"Command finished");
    button.unseenCompletion = tab.unseenCompletion;
    button.toolTip = tab.unseenCompletion ? [NSString stringWithFormat:@"%@\n%@", detail, status] : detail;
    [button setAccessibilityLabel:tab.unseenCompletion
        ? [NSString stringWithFormat:XText(@"%@，%@", @"%@, %@"), name, status] : name];
    [button setNeedsDisplay:YES];
}
- (void)commandFinishedInTab:(SessionTab *)tab duration:(NSTimeInterval)duration {
    NSString *mode = _config.values[@"commandCompletionAlert"];
    if (duration < MinimumCommandDuration || !tab || ![_tabs containsObject:tab] || [mode isEqual:@"off"] ||
        (tab == _current && self.viewingCurrentTab)) return;
    if (!tab.unseenCompletion) {
        tab.unseenCompletion = YES;
        [self updateCompletionIndicator:tab];
    }
    BOOL background = !NSApp.active;
    BOOL sound = [mode isEqual:@"sound"];
    if (!background && !sound) return;
    // Each tab keeps its mark when several commands finish together. Coalesce system feedback.
    static NSTimeInterval nextBounce, nextSound;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (background && now >= nextBounce) {
        nextBounce = now + 2;
        [NSApp requestUserAttention:NSInformationalRequest];
    }
    if (sound && now >= nextSound) {
        nextSound = now + 2;
        NSBeep();
    }
}
- (void)refreshTabs {
    if (_tabs.count < 2 && !_current.renamed && !_current.active.session.remoteHost && !_editingTab) {
        [self updateCompletionIndicator:_current];
        if (_strip && !_strip.hidden) {
            _strip.hidden = YES;
            _add.hidden = YES;
            [self syncTabHover];
            [self setNeedsLayout:YES];
        }
        [self layoutSubtreeIfNeeded];
        return;
    }
    if (!_strip) [self createTabStrip];
    _strip.hidden = NO;
    _add.hidden = NO;
    _add.contentTintColor = XColor(_config.colors[@"foreground"]);
    _remoteFiles.contentTintColor = _add.contentTintColor;
    _remoteFiles.toolTip = XText(@"打开此连接的 SFTP 文件", @"Open SFTP files for this connection");
    [_remoteFiles setAccessibilityLabel:_remoteFiles.toolTip];
    _add.toolTip = XText(@"新标签页", @"New Tab");
    [_add setAccessibilityLabel:_add.toolTip];
    NSArray *jumps = XTabJumpCommands();
    for (SessionTab *tab in _tabs) {
        TabButton *b = tab.button;
        if (!b) {
            b = [TabButton buttonWithTitle:tab.name target:self action:@selector(clickTab:)];
            tab.button = b;
            b.titleView = [NSTextField labelWithString:tab.name];
            b.titleView.alignment = NSTextAlignmentCenter;
            b.titleView.bordered = NO;
            b.titleView.bezeled = NO;
            b.titleView.drawsBackground = NO;
            b.titleView.focusRingType = NSFocusRingTypeNone;
            b.titleView.usesSingleLineMode = YES;
            b.titleView.lineBreakMode = NSLineBreakByTruncatingTail;
            [b.titleView setAccessibilityLabel:XText(@"标签标题", @"Tab title")];
            [b addSubview:b.titleView];
            b.closeButton = [TabIconButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark"
                                                                     accessibilityDescription:nil]
                                                    target:b
                                                    action:@selector(closeFromButton:)];
            b.closeButton.bordered = NO;
            b.closeButton.hidden = YES;
            b.closeButton.closeIcon = YES;
            b.closeButton.image = [b.closeButton.image
                imageWithSymbolConfiguration:[NSImageSymbolConfiguration
                                                 configurationWithPointSize:10
                                                                     weight:NSFontWeightSemibold]];
            [b addSubview:b.closeButton];
            __weak Workspace *workspace = self;
            __weak SessionTab *owner = tab;
            b.closeTab = ^{
                [workspace removeTab:owner];
            };
            b.drop = ^{
                [workspace endDrag];
            };
            b.rename = ^{
                [workspace renameTab:nil];
            };
            b.reorder = ^(NSEvent *event) {
                [workspace reorderTab:owner atEvent:event];
            };
            [_buttons addSubview:b];
        }
        b.title = tab.name;
        NSString *closeTitle =
            [NSString stringWithFormat:XText(@"关闭标签页“%@”", @"Close tab “%@”"), tab.name];
        b.closeButton.toolTip = closeTitle;
        [b.closeButton setAccessibilityLabel:closeTitle];
        b.closeButton.contentTintColor = XColor(_config.colors[@"foreground"]);
        b.bordered = NO;
        b.current = (tab == _current);
        b.ink = XColor(_config.colors[@"foreground"]);
        b.accent = XColor(_config.colors[@"accent"]);
        b.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        b.titleView.font = b.font;
        b.titleView.textColor = b.ink;
        if (!b.editing) b.titleView.stringValue = b.title;
        b.tag = [_tabs indexOfObject:tab];
        [self updateCompletionIndicator:tab];
        [b setAccessibilityValue:@(b.current)];
        NSInteger index = b.tag;
        NSArray *jump = index < 8 ? jumps[index] : (tab == _tabs.lastObject ? jumps.lastObject : nil);
        NSDictionary *binding = jump ? XBinding(jump, _config.values[@"shortcuts"]) : nil;
        b.hint = [binding[@"key"] length] ? XKeyLabel(binding) : @"";
    }
    [self layoutTabFrames];
    [self setNeedsLayout:YES];
    [self layoutSubtreeIfNeeded];
    if (_current && !_dragTab)
        [_buttons scrollRectToVisible:_current.button.frame];
}
- (void)syncTabHover {
    // Both buttons and the tab background use the same pointer position.
    NSWindow *window = self.window;
    NSPoint mouse = NSZeroPoint;
    TabButton *hovered = nil;
    BOOL overAdd = NO, overFiles = NO;
    if (_strip && !_strip.hidden && NSApp.active && window.keyWindow && window.visible && !window.attachedSheet) {
        mouse = window.mouseLocationOutsideOfEventStream;
        overAdd = PointerInVisibleRect(_add, mouse);
        overFiles = !_remoteFiles.hidden && _remoteFiles.enabled && PointerInVisibleRect(_remoteFiles, mouse);
        if (!overAdd && PointerInVisibleRect(_buttons, mouse)) {
            NSView *hit = [_buttons hitTest:[_buttons.superview convertPoint:mouse fromView:nil]];
            while (hit && hit != _buttons && ![hit isKindOfClass:TabButton.class])
                hit = hit.superview;
            if ([hit isKindOfClass:TabButton.class]) hovered = (TabButton *)hit;
        }
        if ((overAdd || overFiles || hovered) && [NSWindow windowNumberAtPoint:[window convertPointToScreen:mouse]
                                     belowWindowWithWindowNumber:0] != window.windowNumber) {
            overAdd = NO;
            overFiles = NO;
            hovered = nil;
        }
    }
    _add.hover = overAdd;
    _remoteFiles.hover = overFiles;
    _tabHoverGlass.hidden = !hovered;
    if (hovered) {
        NSRect frame = [hovered convertRect:hovered.hoverBounds toView:_buttons];
        _tabHoverGlass.frame = frame;
        _tabHoverGlass.layer.cornerRadius = NSHeight(frame) / 2;
    }
    for (SessionTab *tab in _tabs) {
        TabButton *button = tab.button;
        button.hover = (button == hovered);
        TabIconButton *close = button.closeButton;
        close.hover = button.hover && !close.hidden && PointerInVisibleRect(close, mouse);
    }
}
- (void)tabHoverChanged:(NSNotification *)note { [self syncTabHover]; }
- (void)tabWindowChanged:(NSNotification *)note {
    if (note.object != NSApp && note.object != self.window) return;
    if (_current.unseenCompletion && self.viewingCurrentTab) {
        _current.unseenCompletion = NO;
        [self updateCompletionIndicator:_current];
    }
    [self syncTabHover];
}
- (void)mouseEntered:(NSEvent *)event { [self syncTabHover]; }
- (void)mouseExited:(NSEvent *)event { [self syncTabHover]; }
- (void)mouseMoved:(NSEvent *)event { [self syncTabHover]; }
- (void)layoutTabFrames {
    if (!_strip || _strip.hidden || !_tabs.count)
        return;
    CGFloat x = 8;
    CGFloat width = MAX(112, floor((NSWidth(_strip.bounds) - 16 - 5 * (_tabs.count - 1)) / _tabs.count));
    for (SessionTab *t in _tabs) {
        t.button.slot = NSMakeRect(x, 3, width, 32);
        t.button.closeButton.frame = NSMakeRect(width - 31, 4, 24, 24);
        if (t != _dragTab)
            t.button.frame = t.button.slot;
        NSTextField *title = t.button.titleView;
        CGFloat inset = MAX(31, ceil([t.button.hint sizeWithAttributes:@{
            NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium]
        }].width) + 20);
        CGFloat height = ceil(title.intrinsicContentSize.height);
        title.frame = NSMakeRect(inset, floor((NSHeight(t.button.bounds) - height) / 2),
                                 MAX(0, width - 2 * inset), height);
        x += width + 5;
    }
    _buttons.frame = NSMakeRect(0, 0, x + 3, 38);
    [self syncTabHover];
}
- (void)jumpToTab:(NSMenuItem *)sender {
    NSInteger index = sender.tag == 9 ? (NSInteger)_tabs.count - 1 : sender.tag - 1;
    if (index >= 0 && index < (NSInteger)_tabs.count)
        [self showTab:_tabs[index]];
}
- (void)reorderTab:(SessionTab *)tab atEvent:(NSEvent *)event {
    NSUInteger from = [_tabs indexOfObject:tab];
    if (from == NSNotFound || _tabs.count < 2)
        return;
    CGFloat x = [_buttons convertPoint:event.locationInWindow fromView:nil].x;
    if (!_dragTab) {
        _dragTab = tab;
        _dropMark = [NSBox new];
        _dropMark.boxType = NSBoxCustom;
        _dropMark.titlePosition = NSNoTitle;
        _dropMark.borderWidth = 0;
        _dropMark.cornerRadius = 1;
        _dropMark.fillColor = tab.button.accent;
        [_buttons addSubview:tab.button positioned:NSWindowAbove relativeTo:nil];
        [_buttons addSubview:_dropMark positioned:NSWindowAbove relativeTo:nil];
    }
    CGFloat offset = tab.button.dragOffset;
    NSUInteger to = from;
    while (to + 1 < _tabs.count && x > NSMidX(_tabs[to + 1].button.slot))
        to++;
    while (to > 0 && x < NSMidX(_tabs[to - 1].button.slot))
        to--;
    if (from != to) {
        [_tabs removeObjectAtIndex:from];
        [_tabs insertObject:tab atIndex:to];
        [self refreshTabs];
    }
    NSRect floating = tab.button.slot;
    floating.origin.x = MAX(0, MIN(NSWidth(_buttons.bounds) - NSWidth(floating), x - offset));
    tab.button.frame = floating;
    _dropMark.frame = NSMakeRect(NSMinX(tab.button.slot) - 3, 6, 2, 26);
    [self syncTabHover];
}
- (void)endDrag {
    [_dropMark removeFromSuperview];
    _dropMark = nil;
    _dragTab = nil;
    [self refreshTabs];
}
- (void)showTab:(SessionTab *)tab {
    if (_editingTab)
        [self finishRename:YES];
    Terminal *target = tab.active;
    NSView *outgoing = _current != tab ? _current.root : nil;
    if (_current != tab) {
        _current = tab;
        tab.root.frame = _body.bounds;
        [_body addSubview:tab.root];
    }
    // Transfer keyboard ownership before AppKit removes the old responder or hides the tab strip.
    self.window.initialFirstResponder = target;
    [self.window makeFirstResponder:target];
    [outgoing removeFromSuperview];
    if (self.viewingCurrentTab) tab.unseenCompletion = NO;
    [self refreshTabs];
    if (self.window.firstResponder != target)
        [self.window makeFirstResponder:target];
}
- (void)clickTab:(NSButton *)b {
    NSUInteger index = (NSUInteger)b.tag;
    if (index < _tabs.count && _tabs[index].button == b)
        [self showTab:_tabs[index]];
}
- (void)updateDirectory:(SessionTab *)tab {
    if (!tab || tab.renamed || tab == _editingTab || ![_tabs containsObject:tab])
        return;
    NSString *path = tab.active.session.workingDirectory ?: tab.directory ?: NSHomeDirectory();
    NSString *base =
        ([path isEqual:NSHomeDirectory()] ||
         [path.stringByResolvingSymlinksInPath isEqual:NSHomeDirectory().stringByResolvingSymlinksInPath])
            ? XText(@"主目录", @"Home")
            : path.lastPathComponent;
    base = tab.active.session.remoteHost[@"name"] ?: tab.active.remoteTitle ?: base;
    if (!base.length)
        base = @"/";
    if ([tab.directory isEqual:path] && [tab.directoryLabel isEqual:base])
        return;
    tab.directoryLabel = base;
    // Keep suffixes stable when dragging. Only disambiguate names in this window.
    NSMutableSet *taken = [NSMutableSet set];
    for (SessionTab *t in _tabs)
        if (t != tab && t.name)
            [taken addObject:t.name];
    NSString *name = base;
    for (NSUInteger n = 2; [taken containsObject:name]; n++)
        name = [NSString stringWithFormat:@"%@ · %lu", base, (unsigned long)n];
    if (![tab.name isEqual:name] || ![tab.directory isEqual:path]) {
        tab.directory = path;
        tab.name = name;
        [self refreshTabs];
    }
}
- (void)scheduleDirectoryCheck:(SessionTab *)tab {
    if (!tab || tab.renamed || tab.needsDirectoryCheck)
        return;
    tab.needsDirectoryCheck = YES;
    __weak Workspace *weak = self;
    __weak SessionTab *owner = tab;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        SessionTab *entry = owner;
        entry.needsDirectoryCheck = NO;
        [weak updateDirectory:entry];
    });
}
- (Terminal *)newPaneForTab:(SessionTab *)tab {
    Session *session = [Session new];
    Terminal *pane = [[Terminal alloc] initWithConfig:_config session:session];
    pane.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    __weak Workspace *workspace = self;
    __weak SessionTab *owner = tab;
    __weak Terminal *view = pane;
    pane.addContextItems = ^(NSMenu *menu) {
        [workspace addContextItems:menu pane:view];
    };
    pane.commandFinished = ^(NSTimeInterval duration) {
        [workspace commandFinishedInTab:owner duration:duration];
    };
    pane.focused = ^{
        SessionTab *t = owner;
        if (t && view.window) {
            BOOL changedConnectionType = (t.active.session.remoteHost != nil) != (view.session.remoteHost != nil);
            t.active = view;
            if (changedConnectionType) [workspace refreshTabs];
            [workspace bindSearchPane];
            view.window.initialFirstResponder = view;
        }
        [workspace scheduleDirectoryCheck:t];
    };
    session.output = ^(NSData *bytes) {
        [view consume:bytes];
        if (owner.active == view)
            [workspace scheduleDirectoryCheck:owner];
    };
    session.ended = ^{
        [workspace sessionEnded:view tab:owner];
    };
    return pane;
}
- (NSString *)start:(Terminal *)pane {
    return [self start:pane shell:_shell];
}
- (NSString *)start:(Terminal *)pane shell:(NSString *)shell {
    NSString *error = [pane.session start:shell cols:pane.cols rows:pane.rows];
    if (pane.session.remoteHost) [self setNeedsLayout:YES];
    if (error)
        [pane consume:[[NSString stringWithFormat:XText(@"无法启动 %@：%@", @"Could not start %@: %@"),
                                                  shell, error] dataUsingEncoding:NSUTF8StringEncoding]];
    return error;
}
- (void)insertTabAfterCurrent:(SessionTab *)tab {
    NSUInteger index = _current ? [_tabs indexOfObjectIdenticalTo:_current] + 1 : 0;
    [_tabs insertObject:tab atIndex:index];
}
- (void)newTab:(id)sender {
    [self openRemoteHost:nil];
}
- (void)openRemoteHost:(NSDictionary *)profile {
    SessionTab *tab = [SessionTab new];
    Session *source = _current.active.session;
    tab.directory = source.workingDirectory ?: source.initialDirectory ?: NSHomeDirectory();
    Terminal *pane = [self newPaneForTab:tab];
    pane.session.remoteHost = profile;
    pane.session.initialDirectory = tab.directory;
    tab.root = pane;
    tab.active = pane;
    [self insertTabAfterCurrent:tab];
    [self updateDirectory:tab];
    [self showTab:tab];
    [self start:pane];
}
- (void)openRemoteFiles:(id)sender {
    Terminal *pane = _current.active;
    Session *session = pane.session;
    if (!session.remoteHost || !session.controlPath.length) return;
    if (![NSFileManager.defaultManager fileExistsAtPath:session.controlPath]) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = XText(@"请先在此标签页完成 SSH 登录。", @"Finish signing in to SSH in this tab first.");
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }
    if (!_fileWindows) _fileWindows = [NSMapTable weakToStrongObjectsMapTable];
    SFTPBrowser *browser = [_fileWindows objectForKey:pane];
    if (!browser) {
        NSDictionary *p = session.remoteHost;
        browser = [[SFTPBrowser alloc] initWithHost:XSSHDestination(p) port:[p[@"port"] unsignedIntegerValue]
                                       identityFile:[p[@"identityFile"] stringByExpandingTildeInPath] controlPath:session.controlPath];
        [_fileWindows setObject:browser forKey:pane];
    }
    [browser showWindow:nil];
    [browser.window makeKeyAndOrderFront:nil];
}
- (void)replace:(NSView *)old with:(NSView *)replacement inTab:(SessionTab *)tab {
    replacement.frame = old.frame;
    replacement.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if (old.superview)
        [old.superview replaceSubview:old with:replacement];
    if (tab.root == old)
        tab.root = replacement;
}
- (void)addContextItems:(NSMenu *)menu pane:(Terminal *)pane {
    [menu addItem:NSMenuItem.separatorItem];
    NSArray *directions = @[
        @[XText(@"向左分屏", @"Split Left"), @(NSMinXEdge)],
        @[XText(@"向右分屏", @"Split Right"), @(NSMaxXEdge)],
        @[XText(@"向上分屏", @"Split Up"), @(NSMaxYEdge)],
        @[XText(@"向下分屏", @"Split Down"), @(NSMinYEdge)]
    ];
    for (NSArray *direction in directions) {
        NSMenuItem *item = [menu addItemWithTitle:direction[0] action:@selector(splitContextPane:) keyEquivalent:@""];
        item.target = self;
        item.tag = [direction[1] integerValue];
        item.representedObject = pane;
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSString *title = XText(@"连接 SSH 主机", @"Connect to SSH Host");
    NSMenu *hosts = [[NSMenu alloc] initWithTitle:title];
    [menu addItemWithTitle:title action:nil keyEquivalent:@""].submenu = hosts;
    for (NSDictionary *profile in _config.values[@"remoteHosts"]) {
        NSMenuItem *item = [hosts addItemWithTitle:profile[@"name"] action:@selector(connectContextPane:) keyEquivalent:@""];
        item.toolTip = XSSHDestination(profile);
        item.target = self;
        item.representedObject = @[pane, profile[@"id"]];
    }
    if (!hosts.numberOfItems)
        [hosts addItemWithTitle:XText(@"暂无已保存的主机", @"No saved hosts") action:nil keyEquivalent:@""].enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *close = [menu addItemWithTitle:XText(@"关闭当前终端", @"Close This Terminal")
                                        action:@selector(closeContextPane:) keyEquivalent:@""];
    close.target = self;
    close.representedObject = pane;
}
- (BOOL)containsCurrentPane:(Terminal *)pane {
    return pane && _current.root && (pane == _current.root || [pane isDescendantOf:_current.root]);
}
- (void)splitContextPane:(NSMenuItem *)item {
    Terminal *pane = item.representedObject;
    if (![self containsCurrentPane:pane]) return;
    BOOL vertical = item.tag == NSMinXEdge || item.tag == NSMaxXEdge;
    [self splitPane:pane vertical:vertical before:item.tag == NSMinXEdge || item.tag == NSMaxYEdge];
}
- (void)closeContextPane:(NSMenuItem *)item {
    Terminal *pane = item.representedObject;
    if ([self containsCurrentPane:pane]) [self removePane:pane fromTab:_current];
}
- (void)connectContextPane:(NSMenuItem *)item {
    NSArray *target = item.representedObject;
    Terminal *original = target.firstObject;
    if (![self containsCurrentPane:original]) return;
    for (NSDictionary *profile in _config.values[@"remoteHosts"]) {
        if (![profile[@"id"] isEqual:target.lastObject]) continue;
        [self.window makeFirstResponder:original];
        Terminal *remote = [self newPaneForTab:_current];
        remote.session.remoteHost = profile;
        remote.session.initialDirectory = original.session.workingDirectory ?: original.session.initialDirectory;
        if (!_paneReturns) _paneReturns = [NSMapTable weakToStrongObjectsMapTable];
        PaneReturn *link = [PaneReturn new];
        link.previous = original;
        [_paneReturns setObject:link forKey:remote];
        [[_fileWindows objectForKey:original] close];
        [self replaceTerminal:original with:remote tab:_current];
        NSString *error = [self start:remote];
        if (error) {
            [self sessionEnded:remote tab:_current];
            NSAlert *alert = [NSAlert new];
            alert.messageText = XText(@"无法启动 SSH", @"Could not start SSH");
            alert.informativeText = error;
            [alert beginSheetModalForWindow:self.window completionHandler:nil];
        }
        return;
    }
}
- (void)replaceTerminal:(Terminal *)old with:(Terminal *)replacement tab:(SessionTab *)tab {
    BOOL active = tab.active == old;
    NSWindow *window = tab == _current && active ? self.window : nil;
    BOOL focused = window.firstResponder == old;
    if (focused) [window makeFirstResponder:nil];
    [self replace:old with:replacement inTab:tab];
    if (active) {
        tab.active = replacement;
        window.initialFirstResponder = replacement;
        if (focused) [window makeFirstResponder:replacement];
        if (tab == _current) [self bindSearchPane];
        [self updateDirectory:tab];
    }
    [self refreshTabs];
    [self layoutSubtreeIfNeeded];
}
- (void)sessionEnded:(Terminal *)pane tab:(SessionTab *)tab {
    if (!pane || !tab || ![_tabs containsObject:tab]) return;
    PaneReturn *link = [_paneReturns objectForKey:pane];
    for (PaneReturn *child in _paneReturns.objectEnumerator) {
        if (child.previous == pane) {
            child.previous = link.previous;
            [_paneReturns removeObjectForKey:pane];
            [self stopPane:pane];
            return;
        }
    }
    if (link) {
        [_paneReturns removeObjectForKey:pane];
        Terminal *previous = link.previous;
        if (previous) {
            [previous applyConfig];
            [self replaceTerminal:pane with:previous tab:tab];
            [self stopPane:pane];
        } else {
            [self removePane:pane fromTab:tab];
        }
    } else if (pane.session.remoteHost) {
        [self setNeedsLayout:YES];
        [pane consume:[XText(@"\r\n[SSH 连接已结束]\r\n", @"\r\n[SSH connection closed]\r\n") dataUsingEncoding:NSUTF8StringEncoding]];
    } else {
        [self removePane:pane fromTab:tab];
    }
}
- (void)splitPane:(Terminal *)original vertical:(BOOL)vertical before:(BOOL)before {
    CGFloat span = vertical ? original.bounds.size.width : original.bounds.size.height;
    if (span < (vertical ? 140 : 85)) {
        NSBeep();
        return;
    }
    Terminal *pane = [self newPaneForTab:_current];
    pane.session.remoteHost = original.session.remoteHost;
    pane.session.initialDirectory = original.session.workingDirectory ?: original.session.initialDirectory;
    NSSplitView *split = (NSSplitView *)original.superview;
    if (split == _current.root && split.subviews.count == 1) {
        split.vertical = vertical;
    } else {
        split = [NSSplitView new];
        split.vertical = vertical;
        split.dividerStyle = NSSplitViewDividerStyleThin;
        [self.window makeFirstResponder:nil];
        [self replace:original with:split inTab:_current];
        [split addSubview:original];
    }
    [split addSubview:pane positioned:before ? NSWindowBelow : NSWindowAbove relativeTo:original];
    [split adjustSubviews];
    [split setPosition:floor((span - split.dividerThickness) / 2) ofDividerAtIndex:0];
    _current.active = pane;
    self.window.initialFirstResponder = pane;
    [self.window makeFirstResponder:pane];
    [self start:pane];
}
- (NSButton *)searchButton:(NSString *)symbol label:(NSString *)label action:(SEL)action {
    NSButton *button = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label]
                                         target:self action:action];
    button.bordered = NO;
    button.bezelStyle = NSBezelStyleAccessoryBarAction;
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    [button.widthAnchor constraintEqualToConstant:24].active = YES;
    return button;
}
- (void)findOutput:(id)sender {
    if (!_searchBar) {
        _searchBar = [NSBox new];
        _searchBar.boxType = NSBoxCustom;
        _searchBar.titlePosition = NSNoTitle;
        _searchBar.borderWidth = 0;
        _searchBar.cornerRadius = 8;
        _searchBar.fillColor = NSColor.controlBackgroundColor;
        _searchBar.contentViewMargins = NSMakeSize(0, 0);
        _searchField = [NSSearchField new];
        _searchField.focusRingType = NSFocusRingTypeNone;
        _searchField.placeholderString = XText(@"搜索输出", @"Find in output");
        [_searchField setAccessibilityLabel:_searchField.placeholderString];
        _searchField.delegate = self;
        _searchField.stringValue = _query ?: @"";
        _matchCount = [NSTextField labelWithString:@"0/0"];
        _matchCount.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
        [_matchCount setAccessibilityLabel:XText(@"当前匹配 / 匹配总数", @"Current match / total matches")];
        _previousMatch = [self searchButton:@"chevron.up" label:XText(@"上一项", @"Previous match") action:@selector(findPrevious:)];
        _nextMatch = [self searchButton:@"chevron.down" label:XText(@"下一项", @"Next match") action:@selector(findNext:)];
        NSButton *close = [self searchButton:@"xmark" label:XText(@"关闭搜索", @"Close search") action:@selector(closeSearch:)];
        NSStackView *stack = [NSStackView stackViewWithViews:@[_searchField, _matchCount, _previousMatch, _nextMatch, close]];
        stack.spacing = 3;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_searchField setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [_searchField setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [_searchBar.contentView addSubview:stack];
        [self addSubview:_searchBar positioned:NSWindowAbove relativeTo:nil];
        [self layoutSearchBar];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:_searchBar.contentView.leadingAnchor constant:5],
            [stack.trailingAnchor constraintEqualToAnchor:_searchBar.contentView.trailingAnchor constant:-5],
            [stack.centerYAnchor constraintEqualToAnchor:_searchBar.contentView.centerYAnchor]
        ]];
    }
    [self bindSearchPane];
    [self.window makeFirstResponder:_searchField];
    [_searchField selectText:nil];
}
- (void)updateMatches:(int)step {
    if (!_searchBar) return;
    uint32_t current = 0;
    uint32_t total = [_searchedPane search:_query step:step current:&current];
    _matchCount.stringValue = [NSString stringWithFormat:@"%u/%u", current, total];
    _previousMatch.enabled = _nextMatch.enabled = total > 0;
}
- (void)bindSearchPane {
    if (!_searchBar || _searchedPane == _current.active) return;
    uint32_t current = 0;
    _searchedPane.searchNeedsRefresh = nil;
    [_searchedPane search:nil step:0 current:&current];
    _searchedPane = _current.active;
    __weak Workspace *weak = self;
    _searchedPane.searchNeedsRefresh = ^{ [weak scheduleSearchRefresh]; };
    [self updateMatches:0];
}
- (void)scheduleSearchRefresh {
    if (_searchScheduled || !_query.length) return;
    _searchScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        self->_searchScheduled = NO;
        [self updateMatches:0];
    });
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object != _searchField) return;
    _query = _searchField.stringValue.copy;
    [self updateMatches:0];
}
- (void)closeSearch:(id)sender {
    uint32_t current = 0;
    _searchedPane.searchNeedsRefresh = nil;
    [_searchedPane search:nil step:0 current:&current];
    _searchedPane = nil;
    [self.window makeFirstResponder:_current.active];
    [_searchBar removeFromSuperview];
    _searchBar = nil;
    _searchField = nil;
    _matchCount = nil;
    _previousMatch = _nextMatch = nil;
}
- (void)findNext:(id)sender { [self updateMatches:1]; }
- (void)findPrevious:(id)sender { [self updateMatches:-1]; }
- (NSURL *)layoutURL {
    return [[_config.fileURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"layout.plist"];
}
- (NSDictionary *)describePane:(NSView *)node {
    if ([node isKindOfClass:Terminal.class]) {
        Session *session = ((Terminal *)node).session;
        NSMutableDictionary *leaf = [@{@"shell": session.shell ?: _shell,
                                        @"directory": session.workingDirectory ?: NSHomeDirectory()} mutableCopy];
        if (session.remoteHost) leaf[@"remoteHost"] = session.remoteHost[@"id"];
        return leaf;
    }
    NSSplitView *split = (NSSplitView *)node;
    if (split.subviews.count == 1) return [self describePane:split.subviews[0]];
    NSSize size = split.bounds.size, first = split.subviews[0].frame.size;
    CGFloat total = (split.vertical ? size.width : size.height) - split.dividerThickness;
    CGFloat ratio = total > 0 ? (split.vertical ? first.width : first.height) / total : 0.5;
    return @{@"vertical": @(split.vertical), @"ratio": @(ratio),
             @"first": [self describePane:split.subviews[0]], @"second": [self describePane:split.subviews[1]]};
}
- (void)saveLayout:(id)sender {
    NSArray *leaves = Leaves(_current.root);
    NSDictionary *layout = @{@"version": @1, @"root": [self describePane:_current.root],
                             @"name": _current.renamed ? _current.name : @"",
                             @"active": @([leaves indexOfObject:_current.active])};
    NSError *error = nil;
    if (![layout writeToURL:self.layoutURL error:&error]) [self.window presentError:error];
}
- (NSView *)paneFromLayout:(id)node tab:(SessionTab *)tab frame:(NSRect)frame
                     depth:(NSUInteger)depth starts:(NSMapTable<Terminal *, NSString *> *)starts {
    if (depth > 64 || starts.count >= 256 || ![node isKindOfClass:NSDictionary.class]) return nil;
    if (node[@"shell"]) {
        if (![node[@"shell"] isKindOfClass:NSString.class] ||
            ![node[@"directory"] isKindOfClass:NSString.class]) return nil;
        Terminal *pane = [self newPaneForTab:tab];
        if (node[@"remoteHost"]) {
            for (NSDictionary *p in _config.values[@"remoteHosts"])
                if ([p[@"id"] isEqual:node[@"remoteHost"]]) { pane.session.remoteHost = p; break; }
            if (!pane.session.remoteHost) return nil;
        }
        pane.frame = frame;
        pane.session.initialDirectory = node[@"directory"];
        NSString *shell = node[@"shell"];
        if (![shell isEqual:XDefaultShell()] && ![XShells() containsObject:shell]) shell = _shell;
        [starts setObject:shell forKey:pane];
        return pane;
    }
    if (![node[@"vertical"] isKindOfClass:NSNumber.class] || ![node[@"ratio"] isKindOfClass:NSNumber.class]) return nil;
    NSSplitView *split = [[NSSplitView alloc] initWithFrame:frame];
    split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    split.vertical = [node[@"vertical"] boolValue];
    split.dividerStyle = NSSplitViewDividerStyleThin;
    CGFloat ratio = [node[@"ratio"] doubleValue];
    if (!isfinite(ratio) || ratio < 0 || ratio > 1) return nil;
    CGFloat span = (split.vertical ? NSWidth(frame) : NSHeight(frame)) - split.dividerThickness;
    NSRect a, b;
    NSDivideRect(split.bounds, &a, &b, MAX(0, span * ratio), split.vertical ? NSMinXEdge : NSMinYEdge);
    NSView *first = [self paneFromLayout:node[@"first"] tab:tab frame:a depth:depth+1 starts:starts];
    NSView *second = [self paneFromLayout:node[@"second"] tab:tab frame:b depth:depth+1 starts:starts];
    if (!first || !second) return nil;
    [split addSubview:first];
    [split addSubview:second];
    [split adjustSubviews];
    [split setPosition:span * ratio ofDividerAtIndex:0];
    return split;
}
- (void)restoreLayout:(id)sender {
    NSError *error = nil;
    NSDictionary *layout = [NSDictionary dictionaryWithContentsOfURL:self.layoutURL error:&error];
    if (!layout) { [self.window presentError:error]; return; }
    SessionTab *tab = [SessionTab new];
    NSMapTable *starts = [NSMapTable strongToStrongObjectsMapTable];
    if ([layout[@"version"] isEqual:@1] && [layout[@"active"] isKindOfClass:NSNumber.class] &&
        [layout[@"name"] isKindOfClass:NSString.class])
        tab.root = [self paneFromLayout:layout[@"root"] tab:tab frame:_body.bounds depth:0 starts:starts];
    if (!tab.root) {
        [self.window presentError:[NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadCorruptFileError
                                                  userInfo:@{NSURLErrorKey:self.layoutURL}]];
        return;
    }
    NSArray *leaves = Leaves(tab.root);
    tab.active = leaves[MIN([layout[@"active"] unsignedIntegerValue], leaves.count-1)];
    tab.name = layout[@"name"];
    tab.renamed = tab.name.length > 0;
    [self insertTabAfterCurrent:tab];
    [self showTab:tab];
    [self layoutSubtreeIfNeeded];
    for (Terminal *pane in leaves)
        [self start:pane shell:[starts objectForKey:pane]];
    [self updateDirectory:tab];
}
- (void)adjustFontSize:(NSInteger)delta {
    NSInteger size = [_config.values[@"font"][@"size"] integerValue];
    NSInteger next = MAX(9, MIN(36, size + delta));
    if (next != size) [_config setValueAt:@[ @"font", @"size" ] value:@(next)];
}
- (void)increaseFont:(id)sender { [self adjustFontSize:1]; }
- (void)decreaseFont:(id)sender { [self adjustFontSize:-1]; }
- (void)splitRight:(id)sender {
    [self splitPane:_current.active vertical:YES before:NO];
}
- (void)splitDown:(id)sender {
    [self splitPane:_current.active vertical:NO before:NO];
}
- (void)moveTab:(NSInteger)step {
    NSInteger n = _tabs.count, i = [_tabs indexOfObject:_current];
    if (n)
        [self showTab:_tabs[(i + n + step) % n]];
}
- (void)nextTab:(id)sender {
    [self moveTab:1];
}
- (void)previousTab:(id)sender {
    [self moveTab:-1];
}
- (void)movePane:(NSInteger)step {
    NSArray *panes = Leaves(_current.root);
    NSInteger n = panes.count, i = [panes indexOfObject:_current.active];
    if (n)
        [self.window makeFirstResponder:panes[(i + n + step) % n]];
}
- (void)nextPane:(id)sender {
    [self movePane:1];
}
- (void)previousPane:(id)sender {
    [self movePane:-1];
}
- (void)renameTab:(id)sender {
    if (!_current)
        return;
    if (!_titleField) {
        _editingTab = _current;
        if (!_editingTab.button) [self refreshTabs];
        _editingTab.button.editing = YES;
        [_editingTab.button updateCloseButton];
        _titleField = _current.button.titleView;
        _titleField.editable = YES;
        _titleField.delegate = self;
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(renameWindowResigned:)
                                                   name:NSWindowDidResignKeyNotification
                                                 object:self.window];
        [self refreshTabs];
    }
    [self.window makeFirstResponder:_titleField];
    NSText *editor = _titleField.currentEditor;
    [editor setSelectedRange:NSMakeRange(0, editor.string.length)];
}
- (void)finishRename:(BOOL)save {
    if (!_titleField)
        return;
    NSTextField *field = _titleField;
    SessionTab *tab = _editingTab;
    NSString *name = [(field.currentEditor.string ?: field.stringValue)
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _editingTab = nil;
    _titleField = nil;
    field.delegate = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self
                                                  name:NSWindowDidResignKeyNotification
                                                object:field.window];
    if (save && name.length && ![name isEqual:tab.name]) {
        tab.name = name;
        tab.renamed = YES;
    }
    [field abortEditing];
    field.editable = NO;
    field.selectable = NO;
    tab.button.editing = NO;
    [tab.button updateCloseButton];
    [self refreshTabs];
}
- (void)renameWindowResigned:(NSNotification *)note {
    [self finishRename:YES];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    if (note.object == _titleField)
        [self finishRename:YES];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)action {
    if (control == _searchField && !editor.hasMarkedText) {
        if (action == @selector(cancelOperation:)) [self closeSearch:nil];
        else if (action == @selector(moveUp:)) [self findPrevious:nil];
        else if (action == @selector(moveDown:)) [self findNext:nil];
        else if (action == @selector(insertNewline:)) [self.window makeFirstResponder:_current.active];
        else return NO;
        return YES;
    }
    if (control != _titleField ||
        (action != @selector(insertNewline:) && action != @selector(cancelOperation:)))
        return NO;
    if (editor.hasMarkedText)
        return NO;
    [self finishRename:action == @selector(insertNewline:)];
    [self.window makeFirstResponder:_current.active];
    return YES;
}
// Coalesce session teardown bursts. Give AppKit and pending Metal completions
// one turn to drop their buffers before asking malloc to return free pages.
static void ReclaimClosedSessions(void) {
    static BOOL scheduled;
    if (scheduled) return;
    scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        scheduled = NO;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            malloc_zone_pressure_relief(NULL, 0);
        });
    });
}
- (void)stopPane:(Terminal *)pane {
    Terminal *previous = [_paneReturns objectForKey:pane].previous;
    [_paneReturns removeObjectForKey:pane];
    if (previous) [self stopPane:previous];
    [[_fileWindows objectForKey:pane] close];
    [_fileWindows removeObjectForKey:pane];
    pane.session.ended = nil;
    pane.session.output = nil;
    pane.focused = nil;
    pane.addContextItems = nil;
    pane.commandFinished = nil;
    [pane.session stop];
    ReclaimClosedSessions();
}
- (void)removeTab:(SessionTab *)tab {
    if (tab == _editingTab)
        [self finishRename:NO];
    NSUInteger i = [_tabs indexOfObject:tab];
    if (i == NSNotFound)
        return;
    for (Terminal *pane in Leaves(tab.root))
        [self stopPane:pane];
    if (tab == _dragTab)
        [self endDrag];
    [tab.button removeFromSuperview];
    [_tabs removeObjectAtIndex:i];
    if (!_tabs.count) {
        [tab.root removeFromSuperview];
        _current = nil;
        if (_empty)
            _empty();
        return;
    }
    if (tab == _current)
        [self showTab:_tabs[MIN(i, _tabs.count - 1)]];
    else
        [self refreshTabs];
}
- (void)removePane:(Terminal *)pane fromTab:(SessionTab *)tab {
    if (!pane || !tab || ![_tabs containsObject:tab])
        return;
    if (tab.root == pane || (pane.superview == tab.root && tab.root.subviews.count == 1)) {
        [self removeTab:tab];
        return;
    }
    NSSplitView *parent = (NSSplitView *)pane.superview;
    if (![parent isKindOfClass:NSSplitView.class] || parent.subviews.count != 2)
        return;
    NSView *sibling = parent.subviews[parent.subviews[0] == pane ? 1 : 0];
    Terminal *target = tab.active == pane ? Leaves(sibling).firstObject : tab.active;
    NSWindow *window = tab == _current ? self.window : nil;
    if (tab.root == parent) {
        // Keep the surviving terminal views and their Metal surfaces attached as the split expands.
        tab.active = target;
        window.initialFirstResponder = target;
        [window makeFirstResponder:target];
        [self stopPane:pane];
        [pane removeFromSuperview];
        [parent adjustSubviews];
        sibling.frame = parent.bounds;
        return;
    }
    NSResponder *responder = window.firstResponder;
    if ([responder isKindOfClass:NSView.class] && [(NSView *)responder isDescendantOf:parent])
        [window makeFirstResponder:nil];
    [self stopPane:pane];
    [sibling removeFromSuperview];
    [self replace:parent with:sibling inTab:tab];
    tab.active = target;
    [self layoutSubtreeIfNeeded];
    window.initialFirstResponder = target;
    [window makeFirstResponder:target];
}
- (void)closePane:(id)sender {
    [self removePane:_current.active fromTab:_current];
}
- (void)closeTab:(id)sender {
    [self removeTab:_current];
}
- (void)applyConfig {
    for (SessionTab *tab in _tabs) {
        if ([_config.values[@"commandCompletionAlert"] isEqual:@"off"])
            tab.unseenCompletion = NO;
        [self updateDirectory:tab];
    }
    for (SessionTab *tab in _tabs)
        for (Terminal *pane in Leaves(tab.root))
            [pane applyConfig];
    if (_current)
        [self refreshTabs];
}
- (void)stop {
    [self finishRename:NO];
    for (SessionTab *tab in _tabs)
        for (Terminal *pane in Leaves(tab.root))
            [self stopPane:pane];
    [_tabs removeAllObjects];
    _current = nil;
}
- (NSMenu *)sessionMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:XText(@"会话", @"Session")];
    for (NSArray *entry in XSessionCommands()) {
        NSMenuItem *mi = [menu addItemWithTitle:entry[0]
                                         action:NSSelectorFromString(entry[1])
                                  keyEquivalent:entry[2]];
        mi.keyEquivalentModifierMask = [entry[3] unsignedIntegerValue];
        mi.target = self;
    }
    return menu;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (!self.window.keyWindow || self.window.attachedSheet || !_current)
        return NO;
    if (item.action == @selector(openRemoteFiles:))
        return _current.active.session.remoteHost && _current.active.session.controlPath.length;
    if (item.action == @selector(findNext:) || item.action == @selector(findPrevious:)) return _searchBar && _nextMatch.enabled;
    if (item.action == @selector(jumpToTab:))
        return item.tag == 9 || (item.tag > 0 && item.tag <= (NSInteger)_tabs.count);
    if (item.action == @selector(previousTab:) || item.action == @selector(nextTab:))
        return _tabs.count > 1;
    if (item.action == @selector(previousPane:) || item.action == @selector(nextPane:))
        return Leaves(_current.root).count > 1;
    return YES;
}
@end
