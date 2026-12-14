#import "InterfaceFont.h"
#import "CapsuleField.h"
#import <malloc/malloc.h>
#import "Shortcuts.h"
#import "Language.h"
#import "Workspace.h"
#import "Motion.h"
#import "SFTPBrowser.h"
#import "../common/pane_drop.h"

static const CGFloat TabHeight = 32, TabGap = 4, TabMargin = 8, TabBarHeight = 40;
static const CGFloat TabPillHeight = 30;
static const NSTimeInterval TabFade = .12;
static NSFont *TabHintFont(void) {
    return [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
}
static BOOL TabSolidFill(void) {
    NSWorkspace *settings = NSWorkspace.sharedWorkspace;
    return settings.accessibilityDisplayShouldReduceTransparency || settings.accessibilityDisplayShouldIncreaseContrast;
}
static const CGFloat SearchHeight = 36, SearchInset = 4;
static const NSTimeInterval MinimumCommandDuration = 10;

// Tab controls and search actions share a circular fill without changing hit areas.
@interface CircularIconButton : NSButton
@property(nonatomic) BOOL closeIcon, hover;
@end
@implementation CircularIconButton
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsZero; }
- (void)mouseEntered:(NSEvent *)event { self.hover = YES; }
- (void)mouseExited:(NSEvent *)event { self.hover = NO; }
- (NSFocusRingType)focusRingType { return NSFocusRingTypeNone; }
- (void)setHover:(BOOL)hover {
    if (_hover == hover) return;
    _hover = hover;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    if (self.enabled && self.window.keyWindow && (_hover || self.highlighted || self.window.firstResponder == self)) {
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

// A cached fill per tab, with one shared backdrop under the selected slot.
@interface TabFill : NSView
@property(nonatomic, strong) NSColor *tint;
@end
@implementation TabFill
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirty {
    NSRect bounds = self.bounds;
    CGFloat radius = NSHeight(bounds) / 2;
    NSBezierPath *capsule = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:radius yRadius:radius];
    [_tint setFill];
    [capsule fill];
}
@end

@interface TabButton : NSButton
@property(nonatomic, copy) void (^rename)(void);
- (void)cancelTracking;
@property(nonatomic, copy) void (^closeTab)(void);
@property(nonatomic, strong) CircularIconButton *closeButton;
@property(nonatomic, strong) NSTextField *titleView;
@property(nonatomic) BOOL current, editing, hover, unseenCompletion, showsHint;
@property(nonatomic) NSRect slot;
@property(nonatomic, readonly) NSRect hoverBounds;
@property(nonatomic, copy) NSString *hint;
@property(nonatomic, strong) NSColor *ink, *accent;
@property(nonatomic, strong) TabFill *fill;
- (void)updateMaterial;
@property(nonatomic, copy) void (^reorder)(NSEvent *);
@end
@implementation TabButton {
    NSPoint _press;
    BOOL _tracking, _dragging;
}
- (void)updateMaterial {
    BOOL hover = _hover && NSApp.active;
    CGFloat strength = hover && !_current ? .44 : 0;
    if (TabSolidFill()) {
        _fill.alphaValue = _current || hover ? 1 : 0;
        return;
    }
    if (!XMotionEnabled() || !self.window) {
        _fill.alphaValue = strength;
        return;
    }
    if (_fill.alphaValue == strength) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = TabFade;
        context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [[self.fill animator] setAlphaValue:strength];
    } completionHandler:nil];
}
- (void)setHover:(BOOL)hover {
    if (_hover == hover) return;
    _hover = hover;
    [self updateMaterial];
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
    return NSInsetRect(self.bounds, 0, (TabHeight - TabPillHeight) / 2);
}
- (void)drawRect:(NSRect)dirty {
    if (self.window.firstResponder == self || self.editing) {
        NSRect bounds = self.hoverBounds;
        CGFloat radius = NSHeight(bounds) / 2;
        [[self.accent colorWithAlphaComponent:.22] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:radius yRadius:radius] fill];
    }
    if (self.editing)
        return;
    if (self.unseenCompletion) {
        [self.ink setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(12, floor(NSMidY(self.bounds) - 3), 6, 6)] fill];
    }
    if (self.showsHint && self.closeButton.hidden) {
        NSDictionary *small = @{
            NSFontAttributeName : TabHintFont(),
            NSForegroundColorAttributeName : [self.ink colorWithAlphaComponent:.78]
        };
        NSSize size = [self.hint sizeWithAttributes:small];
        [self.hint drawAtPoint:NSMakePoint(NSWidth(self.bounds) - 12 - size.width,
                                               round((NSHeight(self.bounds) - size.height) / 2))
                    withAttributes:small];
    }

}
- (void)cancelTracking {
    _tracking = _dragging = NO;
    [self updateCloseButton];
}
- (BOOL)mouseDownCanMoveWindow {
    return NO;
}
- (void)mouseDown:(NSEvent *)event {
    _press = event.locationInWindow;
    _tracking = event.clickCount == 1;
    _dragging = NO;
    [self sendAction:self.action to:self.target];
    if (event.clickCount == 2)
        self.rename();
}
- (void)mouseDragged:(NSEvent *)event {
    if (!_tracking)
        return;
    NSPoint point = event.locationInWindow;
    if (!_dragging && !paneDragThresholdReached(point.x - _press.x, point.y - _press.y, 1))
        return;
    _dragging = YES;
    [self updateCloseButton];
    [self autoscroll:event];
    self.reorder(event);
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    _tracking = NO;
    self.needsDisplay = YES;
    if (_dragging) {
        _dragging = NO;
        self.reorder(event);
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

// Split in workspace coordinates (origin at the lower left). Reserve the divider
// before rounding to backing pixels, just as NSSplitView does on release.
static NSRect PaneSlot(NSRect area, BOOL vertical, BOOL first, CGFloat ratio, CGFloat divider, CGFloat scale) {
    CGFloat span = MAX(0, (vertical ? NSWidth(area) : NSHeight(area)) - divider);
    CGFloat length = round(span * ratio * scale) / scale;
    NSRect slot, rest;
    NSDivideRect(area, &slot, &rest, first ? length : span - length,
                 vertical ? (first ? NSMinXEdge : NSMaxXEdge) : (first ? NSMaxYEdge : NSMinYEdge));
    return slot;
}

@interface PaneSplit : NSSplitView
@end
@implementation PaneSplit
- (void)setFrameSize:(NSSize)size {
    NSSize previous = self.bounds.size;
    CGFloat oldSpan = (self.vertical ? previous.width : previous.height) - self.dividerThickness;
    CGFloat span = (self.vertical ? size.width : size.height) - self.dividerThickness;
    BOOL preserve = self.subviews.count == 2 && oldSpan > 0 && span > 0 && oldSpan != span;
    NSRect first = self.subviews.firstObject.frame;
    CGFloat ratio = preserve ? (self.vertical ? NSWidth(first) : NSHeight(first)) / oldSpan : .5;
    [super setFrameSize:size];
    if (preserve) {
        [self layoutSubtreeIfNeeded];
        [self setPosition:span * (ratio > 0 && ratio < 1 ? ratio : .5) ofDividerAtIndex:0];
    }
}
@end

// Project the target after its sibling is removed, without resizing the live PTYs.
static NSRect ExpandedTarget(NSView *node, Terminal *target, NSRect area) {
    while (node != target && [node isKindOfClass:NSSplitView.class] && node.subviews.count == 2) {
        NSSplitView *split = (NSSplitView *)node;
        NSView *a = split.subviews.firstObject;
        BOOL first = a == target || [target isDescendantOf:a];
        CGFloat span = (split.vertical ? NSWidth(split.bounds) : NSHeight(split.bounds)) - split.dividerThickness;
        CGFloat ratio = span > 0 ? (split.vertical ? NSWidth(a.frame) : NSHeight(a.frame)) / span : .5;
        area = PaneSlot(area, split.vertical, first, ratio, split.dividerThickness, split.window.backingScaleFactor ?: 1);
        node = split.subviews[first ? 0 : 1];
    }
    return area;
}

// Both overlays ignore the pointer so targeting always uses the live split tree.
@interface DragOverlay : NSView
@end
@implementation DragOverlay
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

// Match Windows paneProgress: 1 - (1 - t)^3.
static CAMediaTimingFunction *PaneEase(void) {
    return [CAMediaTimingFunction functionWithControlPoints:1.0/3 :1 :2.0/3 :1];
}

@interface DropPreview : DragOverlay
- (void)showSlot:(NSRect)slot target:(NSView *)target;
@end
@implementation DropPreview {
    __weak NSView *_target;
}
- (void)showSlot:(NSRect)slot target:(NSView *)target {
    BOOL samePane = _target == target;
    if (samePane && NSEqualRects(slot, self.frame)) return;
    _target = target;
    CALayer *layer = self.layer;
    CALayer *visible = layer.presentationLayer ?: layer;
    CGRect bounds = visible.bounds;
    CGPoint position = visible.position;
    float opacity = samePane ? visible.opacity : .07;
    [layer removeAnimationForKey:@"xst.drop"];
    self.frame = slot;
    layer.opacity = .18;
    if (!XMotionEnabled()) return;

    // Start at the visible position on interruption. A different target fades
    // in locally instead of sweeping across unrelated panes.
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(opacity);
    fade.toValue = @(.18);
    NSMutableArray *animations = [NSMutableArray arrayWithObject:fade];
    if (samePane) {
        CABasicAnimation *resize = [CABasicAnimation animationWithKeyPath:@"bounds"];
        resize.fromValue = [NSValue valueWithRect:bounds];
        resize.toValue = [NSValue valueWithRect:layer.bounds];
        CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"position"];
        move.fromValue = [NSValue valueWithPoint:position];
        move.toValue = [NSValue valueWithPoint:layer.position];
        [animations addObjectsFromArray:@[resize, move]];
    }
    CAAnimationGroup *transition = [CAAnimationGroup animation];
    transition.duration = PanePreviewMs / 1000.0;
    for (CAAnimation *animation in animations) animation.duration = transition.duration;
    transition.animations = animations;
    transition.timingFunction = PaneEase();
    [layer addAnimation:transition forKey:@"xst.drop"];
}
@end

static NSString *PaneDragName(Terminal *pane) {
    NSString *name = pane.paneTitle.length ? pane.paneTitle : pane.session.remoteHost[@"name"] ?: pane.remoteTitle;
    if (!name.length) {
        NSString *path = pane.session.workingDirectory ?: pane.session.initialDirectory;
        NSString *directory = [path isEqual:NSHomeDirectory()] ? @"~" : path.lastPathComponent;
        NSString *shell = pane.session.shell.lastPathComponent ?: @"xst";
        name = directory.length ? [NSString stringWithFormat:@"%@  %@", shell, directory] : shell;
    }
    return name;
}

@interface DragBadge : DragOverlay
- (instancetype)initWithName:(NSString *)name config:(Config *)config limit:(CGFloat)limit;
- (void)follow:(NSPoint)point;
@end
@implementation DragBadge
- (instancetype)initWithName:(NSString *)name config:(Config *)config limit:(CGFloat)limit {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    NSDictionary *colors = config.colors;
    NSColor *ink = XColor(colors[@"foreground"]);
    NSTextField *label = [NSTextField labelWithString:name];
    label.font = XInterfaceFont(13, NSFontWeightMedium);
    label.textColor = ink;
    label.usesSingleLineMode = YES;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    [label sizeToFit];
    CGFloat width = MIN(MIN(220, limit - 8), NSWidth(label.frame) + 48);
    self.frame = NSMakeRect(0, 0, width, 30);
    self.wantsLayer = YES;
    self.layer.cornerRadius = 15;
    XSTSelectionGlass *glass = [XSTSelectionGlass new];
    glass.frame = self.bounds;
    [glass applyInk:ink accent:XColor(colors[@"accent"]) dark:[config.themeName isEqual:@"dark"]];
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *material = (NSGlassEffectView *)glass.material;
        material.style = NSGlassEffectViewStyleRegular;
    }
#endif
    [self addSubview:glass];
    if (glass.hidden)
        self.layer.backgroundColor = [XColor(colors[@"background"]) blendedColorWithFraction:.14 ofColor:ink].CGColor;
    self.layer.shadowColor = NSColor.blackColor.CGColor;
    self.layer.shadowOpacity = .22;
    self.layer.shadowRadius = 6;
    self.layer.shadowOffset = CGSizeMake(0, -2);
    NSImageView *icon = [NSImageView imageViewWithImage:
        [NSImage imageWithSystemSymbolName:@"terminal.fill" accessibilityDescription:nil]];
    icon.frame = NSMakeRect(10, 6, 18, 18);
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.contentTintColor = ink;
    [self addSubview:icon];
    CGFloat height = NSHeight(label.frame);
    label.frame = NSMakeRect(34, round((30 - height) / 2), MAX(0, width - 46), height);
    [self addSubview:label];
    [self setAccessibilityElement:NO];
    return self;
}
- (void)follow:(NSPoint)point {
    NSRect bounds = self.superview.bounds;
    CGFloat width = NSWidth(self.frame), height = NSHeight(self.frame);
    CGFloat x = point.x + 12;
    if (x + width + 4 > NSWidth(bounds)) x = point.x - width - 12;
    CGFloat y = point.y - height - 10;
    if (y < 4) y = point.y + 10;
    [self setFrameOrigin:NSMakePoint(MAX(4, MIN(round(x), NSWidth(bounds) - width - 4)),
                                     MAX(4, MIN(round(y), NSHeight(bounds) - height - 4)))];
}
@end

// Animate only the presentation of the final layout. Never resize the PTY per frame.
static void AnimatePlacement(NSView *pane, NSRect previous, NSView *body) {
    NSRect final = [pane convertRect:pane.bounds toView:body];
    if (NSEqualRects(previous, final)) return;
    NSView *parent = pane.superview;
    NSRect from = [parent convertRectToLayer:[parent convertRect:previous fromView:body]];
    NSRect to = [parent convertRectToLayer:pane.frame];
    CALayer *layer = pane.layer;
    CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"position"];
    move.additive = YES;
    move.fromValue = [NSValue valueWithPoint:NSMakePoint(NSMidX(from) - NSMidX(to), NSMidY(from) - NSMidY(to))];
    move.toValue = [NSValue valueWithPoint:NSZeroPoint];
    move.duration = .20;
    move.timingFunction = PaneEase();
    [layer addAnimation:move forKey:@"xst.place"];
}

// Keep editor sizing out of NSSplitView's constraints. A long name must never
// push the divider or collapse the adjacent terminal.
@interface PaneTitleWell : NSBox
@end
@implementation PaneTitleWell
- (void)resizeWithOldSuperviewSize:(NSSize)oldSize {
    self.frame = NSInsetRect(((Terminal *)self.superview).paneTitleRect, 0, 2);
}
@end

@interface Workspace () <NSSearchFieldDelegate>
- (void)dragPane:(Terminal *)pane event:(NSEvent *)event;
@end
@implementation Workspace {
    SessionTab *_editingTab;
    NSTextField *_titleField;
    NSTextField *_paneTitleField;
    NSBox *_paneTitleWell;
    __weak Terminal *_editingPane;
    Config *_config;
    NSString *_shell, *_query;
    NSBox *_searchBar;
    XSTSearchWell *_searchWell;
    NSSearchField *_searchField;
    NSTextField *_matchCount;
    NSButton *_previousMatch, *_nextMatch;
    __weak Terminal *_searchedPane;
    BOOL _searchScheduled;
    NSMutableArray<SessionTab *> *_tabs;
    SessionTab *_current;
    NSView *_body, *_buttons;
    NSScrollView *_strip;
    XSTSelectionGlass *_selectedGlass;
    SessionTab *_dragTab;
    DropPreview *_panePreview, *_tabPreview;
    DragBadge *_paneBadge, *_tabBadge;
    CircularIconButton *_add, *_remoteFiles;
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
    _selectedGlass = [XSTSelectionGlass new];
    [_buttons addSubview:_selectedGlass];
    NSClipView *clip = _strip.contentView;
    clip.postsBoundsChangedNotifications = YES;
    [self addSubview:_strip];
    _add = [CircularIconButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus"
                                                    accessibilityDescription:nil]
                                   target:self
                                   action:@selector(newTab:)];
    _add.bordered = NO;
    [self addSubview:_add];
    _remoteFiles = [CircularIconButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil]
                                           target:self action:@selector(openRemoteFiles:)];
    _remoteFiles.bordered = NO;
    _remoteFiles.hidden = YES;
    [self addSubview:_remoteFiles];
    NSTrackingAreaOptions tracking = NSTrackingActiveInKeyWindow | NSTrackingMouseMoved |
        NSTrackingMouseEnteredAndExited | NSTrackingEnabledDuringMouseDrag;
    [clip addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:tracking | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [_add addTrackingArea:[[NSTrackingArea alloc]
        initWithRect:NSMakeRect(0, 0, TabHeight, TabHeight)
             options:tracking owner:self userInfo:nil]];
    [_remoteFiles addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:tracking | NSTrackingInVisibleRect owner:self userInfo:nil]];
    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    [notifications addObserver:self selector:@selector(tabHoverChanged:)
        name:NSViewBoundsDidChangeNotification object:clip];
}
- (void)layout {
    [super layout];
    CGFloat bar = !_strip || _strip.hidden ? 0 : TabBarHeight;
    _body.frame = NSMakeRect(0, 0, self.bounds.size.width, MAX(0, self.bounds.size.height - bar));
    _remoteFiles.hidden = !bar || !_current.active.session.remoteHost;
    _remoteFiles.enabled = _current.active.session.controlPath.length > 0;
    CGFloat fileWidth = _remoteFiles.hidden ? 0 : TabHeight + TabMargin;
    _strip.frame = NSMakeRect(0, NSMaxY(_body.frame), MAX(0, NSWidth(self.bounds) - TabHeight - TabGap - TabMargin - fileWidth), bar);
    _remoteFiles.frame = NSMakeRect(NSMaxX(_strip.frame) + TabGap, NSMaxY(_body.frame) + TabGap, TabHeight, TabHeight);
    _add.frame = NSOffsetRect(_remoteFiles.frame, fileWidth, 0);
    [self layoutTabFrames];
    _current.root.frame = _body.bounds;
    [self layoutSearchBar];
}
- (void)layoutSearchBar {
    if (!_searchBar) return;
    CGFloat width = MIN(330, MAX(0, NSWidth(self.bounds) - 8));
    CGFloat gap = [_current.root isKindOfClass:NSSplitView.class] ? 14 : SearchInset;
    for (Terminal *pane in Leaves(_current.root))
        if (pane.paneTitle.length && NSMaxY([pane convertRect:pane.bounds toView:_body]) >= NSMaxY(_body.bounds)-1)
            gap = 30;
    _searchBar.frame = NSMakeRect(NSMaxX(self.bounds) - width - SearchInset,
                                  NSMaxY(_body.frame) - gap - SearchHeight, width, SearchHeight);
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
    NSDictionary *colors = _config.colors;
    NSColor *background = XColor(colors[@"background"]), *ink = XColor(colors[@"foreground"]), *accent = XColor(colors[@"accent"]);
    BOOL dark = [_config.themeName isEqual:@"dark"];
    BOOL solid = TabSolidFill();
    NSColor *base = [background blendedColorWithFraction:dark ? .13 : .10 ofColor:ink];
    NSColor *tint = [base blendedColorWithFraction:.065 ofColor:accent];
    [_selectedGlass applyInk:ink accent:accent dark:dark];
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
            b.closeButton = [CircularIconButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark"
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
            b.wantsLayer = YES;
            b.rename = ^{
                [workspace renameTab:nil];
            };
            b.reorder = ^(NSEvent *event) {
                [workspace reorderTab:owner atEvent:event];
            };
            b.fill = [TabFill new];
            b.fill.wantsLayer = YES;
            b.fill.alphaValue = 0;
            [b.fill setAccessibilityElement:NO];
            [_buttons addSubview:b.fill positioned:NSWindowAbove relativeTo:_selectedGlass];
            [_buttons addSubview:b];
        }
        b.title = tab.name;
        NSString *closeTitle =
            [NSString stringWithFormat:XText(@"关闭标签页“%@”", @"Close tab “%@”"), tab.name];
        b.closeButton.toolTip = closeTitle;
        [b.closeButton setAccessibilityLabel:closeTitle];
        b.closeButton.contentTintColor = ink;
        b.bordered = NO;
        b.current = (tab == _current);
        b.focusRingType = NSFocusRingTypeNone;
        b.ink = ink;
        b.accent = accent;
        b.fill.tint = solid ? [tint blendedColorWithFraction:b.current ? .12 : 0 ofColor:ink] :
            [ink colorWithAlphaComponent:.16];
        b.fill.needsDisplay = YES;
        [b updateMaterial];
        b.font = XInterfaceFont(13, b.current ? NSFontWeightSemibold : NSFontWeightRegular);
        b.titleView.font = b.font;
        b.titleView.textColor = b.current ? ink : [ink colorWithAlphaComponent:.86];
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
}
- (void)syncTabHover {
    // Both buttons and the tab background use the same pointer position.
    NSWindow *window = self.window;
    NSPoint mouse = NSZeroPoint;
    TabButton *hovered = nil;
    BOOL overAdd = NO, overFiles = NO;
    if (!_dragTab && _strip && !_strip.hidden && NSApp.active && window.keyWindow && window.visible && !window.attachedSheet) {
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
    // Never fade the current glass out when changing tabs.
    CGFloat opacity = hovered && hovered == _current.button ? 1 : .90;
    if (_selectedGlass.alphaValue != opacity) {
        if (XMotionEnabled() && !_selectedGlass.hidden) {
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
                context.duration = TabFade;
                [[self->_selectedGlass animator] setAlphaValue:opacity];
            } completionHandler:nil];
        } else {
            _selectedGlass.alphaValue = opacity;
        }
    }
    for (SessionTab *tab in _tabs) {
        TabButton *button = tab.button;
        button.hover = (button == hovered);
        CircularIconButton *close = button.closeButton;
        close.hover = button.hover && !close.hidden && PointerInVisibleRect(close, mouse);
    }
}
- (void)tabHoverChanged:(NSNotification *)note { [self syncTabHover]; }
- (void)tabWindowChanged:(NSNotification *)note {
    if (note.object != NSApp && note.object != self.window) return;
    if ([note.name isEqual:NSWindowDidResignKeyNotification] || [note.name isEqual:NSApplicationDidResignActiveNotification])
        [self cancelTabDrag];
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
    CGFloat x = TabMargin;
    CGFloat space = NSWidth(_strip.bounds) - 2 * TabMargin + TabGap;
    CGFloat visible = MIN(_tabs.count, MAX(1, floor(space / (104 + TabGap))));
    // Round slot edges rather than each width so the last tab reaches the margin.
    CGFloat pitch = MAX(104 + TabGap, space / visible);
    CGFloat scale = self.window.backingScaleFactor ?: 1;
    NSUInteger index = 0;
    for (SessionTab *t in _tabs) {
        CGFloat next = TabMargin + round(++index * pitch * scale) / scale;
        CGFloat width = next - x - TabGap;
        t.button.slot = NSMakeRect(x, TabGap, width, TabHeight);
        t.button.closeButton.frame = NSMakeRect(width - 32, 2, 28, 28);
        t.button.frame = t.button.slot;
        t.button.fill.frame = NSInsetRect(t.button.slot, 0, (TabHeight - TabPillHeight) / 2);
        NSTextField *title = t.button.titleView;
        CGFloat hintWidth = ceil([t.button.hint sizeWithAttributes:@{NSFontAttributeName : TabHintFont()}].width);
        t.button.showsHint = hintWidth > 0 && hintWidth + 20 <= (width - 40) / 2;
        CGFloat inset = t.button.showsHint ? MAX(32, hintWidth + 20) : 32;
        CGFloat height = ceil(title.intrinsicContentSize.height);
        title.frame = NSMakeRect(inset, floor((NSHeight(t.button.bounds) - height) / 2),
                                 MAX(0, width - 2 * inset), height);
        x = next;
    }
    _buttons.frame = NSMakeRect(0, 0, x - TabGap + TabMargin, TabBarHeight);
    // Keep a single backdrop at the selected slot, including while reordering.
    BOOL moved = !NSEqualRects(_selectedGlass.frame, _current.button.fill.frame);
    if (moved) _selectedGlass.frame = _current.button.fill.frame;
    if (moved && !_dragTab && _current.button) [_buttons scrollRectToVisible:NSInsetRect(_current.button.slot, -TabMargin, 0)];
    [self syncTabHover];
}
- (void)jumpToTab:(NSMenuItem *)sender {
    NSInteger index = sender.tag == 9 ? (NSInteger)_tabs.count - 1 : sender.tag - 1;
    if (index >= 0 && index < (NSInteger)_tabs.count)
        [self showTab:_tabs[index]];
}
- (BOOL)cancelTabDrag {
    if (!_dragTab) return NO;
    [_dragTab.button cancelTracking];
    _dragTab = nil;
    [_tabBadge removeFromSuperview];
    _tabBadge = nil;
    [_tabPreview removeFromSuperview];
    _tabPreview = nil;
    [self syncTabHover];
    return YES;
}
- (void)reorderTab:(SessionTab *)tab atEvent:(NSEvent *)event {
    NSUInteger from = [_tabs indexOfObjectIdenticalTo:tab];
    if (from == NSNotFound || tab != _current || _tabs.count < 2) return;
    BOOL drop = event.type == NSEventTypeLeftMouseUp;
    if (drop && _dragTab != tab) return;
    if (!_dragTab) {
        _dragTab = tab;
        _tabBadge = [[DragBadge alloc] initWithName:tab.name config:_config limit:NSWidth(self.bounds)];
        [self addSubview:_tabBadge positioned:NSWindowAbove relativeTo:nil];
        XRevealContent(_tabBadge, PaneLiftMs / 1000.0);
        [self syncTabHover];
    }
    NSPoint point = event.locationInWindow;
    NSUInteger to = from;
    if (PointerInVisibleRect(_strip.contentView, point)) {
        CGFloat x = [_buttons convertPoint:point fromView:nil].x;
        for (NSUInteger i = 0; i < _tabs.count; i++) {
            if (x < NSMaxX(_tabs[i].button.slot) + TabGap / 2 || i == _tabs.count - 1) {
                to = i;
                break;
            }
        }
    }
    if (!drop) {
        [_tabBadge follow:[self convertPoint:point fromView:nil]];
        if (to == from) {
            [_tabPreview removeFromSuperview];
            _tabPreview = nil;
            return;
        }
        NSRect slot = _tabs[to].button.fill.frame;
        if (!_tabPreview) {
            _tabPreview = [[DropPreview alloc] initWithFrame:slot];
            [_tabPreview setAccessibilityElement:NO];
            _tabPreview.wantsLayer = YES;
            _tabPreview.layer.cornerRadius = TabPillHeight / 2;
            _tabPreview.layer.backgroundColor = tab.button.accent.CGColor;
            [_buttons addSubview:_tabPreview positioned:NSWindowAbove relativeTo:_selectedGlass];
        }
        [_tabPreview showSlot:slot target:_buttons];
        return;
    }

    [self cancelTabDrag];
    if (from == to) return;
    NSRange range = NSMakeRange(MIN(from, to), MAX(from, to) - MIN(from, to) + 1);
    NSArray<SessionTab *> *moving = [_tabs subarrayWithRange:range];
    NSMutableArray<NSValue *> *slots = [NSMutableArray arrayWithCapacity:range.length];
    for (SessionTab *item in moving) [slots addObject:[NSValue valueWithRect:item.button.frame]];
    NSRect glass = _selectedGlass.frame;
    [_tabs removeObjectAtIndex:from];
    [_tabs insertObject:tab atIndex:to];
    [self refreshTabs];
    if (!XMotionEnabled()) return;
    for (NSUInteger i = 0; i < moving.count; i++) {
        TabButton *button = moving[i].button;
        AnimatePlacement(button, slots[i].rectValue, _buttons);
        AnimatePlacement(button.fill, NSInsetRect(slots[i].rectValue, 0, (TabHeight - TabPillHeight) / 2), _buttons);
    }
    AnimatePlacement(_selectedGlass, glass, _buttons);
}
- (void)showTab:(SessionTab *)tab {
    [self cancelTabDrag];
    [self finishPaneTitle:YES];
    if (_editingTab)
        [self finishRename:YES];
    Terminal *target = tab.active;
    NSView *outgoing = _current != tab ? _current.root : nil;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_current != tab) {
        _current = tab;
        tab.root.frame = _body.bounds;
        [_body addSubview:tab.root];
    }
    // Transfer keyboard ownership before AppKit removes the old responder or hides the tab strip.
    self.window.initialFirstResponder = target;
    [self.window makeFirstResponder:target];
    if (self.viewingCurrentTab) tab.unseenCompletion = NO;
    [self refreshTabs];
    if (self.window.firstResponder != target)
        [self.window makeFirstResponder:target];
    // Commit the incoming grid and the selection together, without an empty frame.
    if (outgoing) {
        [tab.root layoutSubtreeIfNeeded];
        for (Terminal *pane in Leaves(tab.root)) [pane prepareVisibleFrame];
        [outgoing removeFromSuperview];
    }
    [CATransaction commit];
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
    pane.paneDrag = ^(NSEvent *event) {
        [workspace dragPane:view event:event];
    };
    pane.renamePane = ^{ [workspace editPaneTitle:view]; };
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
    NSMenuItem *rename = [menu addItemWithTitle:XText(@"设置分屏标题…", @"Set Pane Title…")
                                        action:@selector(renameContextPane:) keyEquivalent:@""];
    rename.target = self;
    rename.representedObject = pane;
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
    XStyleMenu(hosts);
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
- (void)renameContextPane:(NSMenuItem *)item {
    [self editPaneTitle:item.representedObject];
}
- (void)applyPaneTitleColors {
    if (!_paneTitleWell) return;
    NSDictionary *colors = _config.colors;
    NSColor *ink = XColor(colors[@"foreground"]);
    NSColor *base = [XColor(colors[@"background"]) blendedColorWithFraction:.12 ofColor:ink];
    _paneTitleWell.fillColor = [base blendedColorWithFraction:.075 ofColor:XColor(colors[@"accent"])];
    _paneTitleField.textColor = ink;
}
- (void)editPaneTitle:(Terminal *)pane {
    if (![self containsCurrentPane:pane]) return;
    [self finishPaneTitle:YES];
    if (_searchBar) [self closeSearch:nil];
    [self.window makeFirstResponder:pane];
    _editingPane = pane;
    _paneTitleWell = [[PaneTitleWell alloc] initWithFrame:NSInsetRect(pane.paneTitleRect, 0, 2)];
    _paneTitleWell.boxType = NSBoxCustom;
    _paneTitleWell.titlePosition = NSNoTitle;
    _paneTitleWell.borderWidth = 0;
    _paneTitleWell.cornerRadius = 12;
    _paneTitleWell.contentViewMargins = NSZeroSize;
    _paneTitleField = [NSTextField textFieldWithString:pane.paneTitle ?: @""];
    _paneTitleField.bordered = NO;
    _paneTitleField.bezeled = NO;
    _paneTitleField.drawsBackground = NO;
    _paneTitleField.focusRingType = NSFocusRingTypeNone;
    _paneTitleField.usesSingleLineMode = YES;
    _paneTitleField.font = XInterfaceFont(12, NSFontWeightMedium);
    [self applyPaneTitleColors];
    _paneTitleField.placeholderString = XText(@"分屏标题", @"Pane title");
    [_paneTitleField setAccessibilityLabel:_paneTitleField.placeholderString];
    _paneTitleField.delegate = self;
    _paneTitleField.alignment = NSTextAlignmentCenter;
    [pane addSubview:_paneTitleWell positioned:NSWindowAbove relativeTo:nil];
    NSView *content = _paneTitleWell.contentView;
    [content addSubview:_paneTitleField];
    CGFloat height = ceil(_paneTitleField.intrinsicContentSize.height);
    _paneTitleField.frame = NSMakeRect(10, floor((NSHeight(content.bounds) - height) / 2),
                                       MAX(1, NSWidth(content.bounds) - 20), height);
    _paneTitleField.autoresizingMask = NSViewWidthSizable;
    [pane layoutSubtreeIfNeeded];
    [self.window makeFirstResponder:_paneTitleField];
    // selectText: ends the active editing session and removes this inline field.
    NSText *editor = _paneTitleField.currentEditor;
    [editor setSelectedRange:NSMakeRange(0, editor.string.length)];
}
- (void)finishPaneTitle:(BOOL)save {
    if (!_paneTitleField) return;
    Terminal *pane = _editingPane;
    NSTextField *field = _paneTitleField;
    NSString *text = [(field.currentEditor.string ?: field.stringValue)
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _paneTitleField = nil;
    _editingPane = nil;
    field.delegate = nil;
    [field abortEditing];
    [_paneTitleWell removeFromSuperview];
    _paneTitleWell = nil;
    if (save) pane.paneTitle = text;
    [self layoutSearchBar];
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
    if (_editingPane == old) [self finishPaneTitle:YES];
    replacement.paneTitle = old.paneTitle;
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
- (void)insertPane:(Terminal *)pane beside:(Terminal *)original vertical:(BOOL)vertical before:(BOOL)before {
    CGFloat span = vertical ? NSWidth(original.bounds) : NSHeight(original.bounds);
    NSSplitView *split = (NSSplitView *)original.superview;
    if (split == _current.root && split.subviews.count == 1) {
        split.vertical = vertical;
    } else {
        split = [PaneSplit new];
        split.vertical = vertical;
        split.dividerStyle = NSSplitViewDividerStyleThin;
        [self.window makeFirstResponder:nil];
        [self replace:original with:split inTab:_current];
        [split addSubview:original];
    }
    [split addSubview:pane positioned:before ? NSWindowBelow : NSWindowAbove relativeTo:original];
    [split adjustSubviews];
    [split layoutSubtreeIfNeeded];
    [split setPosition:(span - split.dividerThickness) / 2 ofDividerAtIndex:0];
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
    [self insertPane:pane beside:original vertical:vertical before:before];
    _current.active = pane;
    self.window.initialFirstResponder = pane;
    [self.window makeFirstResponder:pane];
    [self start:pane];
}
- (void)clearPaneDrag {
    [_panePreview removeFromSuperview];
    _panePreview = nil;
    [_paneBadge removeFromSuperview];
    _paneBadge = nil;
}
- (void)dragPane:(Terminal *)pane event:(NSEvent *)event {
    if (!event || !pane || pane != _current.active || self.window.firstResponder != pane) {
        [self clearPaneDrag];
        return;
    }
    NSPoint p = [_body convertPoint:event.locationInWindow fromView:nil];
    BOOL drop = event.type == NSEventTypeLeftMouseUp;
    if (!drop) {
        if (!_paneBadge) {
            _paneBadge = [[DragBadge alloc] initWithName:PaneDragName(pane) config:_config limit:NSWidth(_body.bounds)];
            [_body addSubview:_paneBadge positioned:NSWindowAbove relativeTo:nil];
            XRevealContent(_paneBadge, PaneLiftMs / 1000.0);
        }
        [_paneBadge follow:p];
    }
    Terminal *target = nil;
    if (!(_searchBar && PointerInVisibleRect(_searchBar, event.locationInWindow))) {
        for (Terminal *candidate in Leaves(_current.root)) {
            if (candidate != pane && PointerInVisibleRect(candidate, event.locationInWindow)) {
                target = candidate;
                break;
            }
        }
    }
    if (drop) {
        [self clearPaneDrag];
    } else if (!target) {
        [_panePreview removeFromSuperview];
        _panePreview = nil;
    }
    if (!target) return;
    NSRect rect = [target convertRect:target.bounds toView:_body];
    NSSplitView *parent = (NSSplitView *)pane.superview;
    if (![parent isKindOfClass:NSSplitView.class] || parent.subviews.count != 2) return;
    NSView *sibling = parent.subviews[parent.subviews[0] == pane ? 1 : 0];
    NSRect area = rect;
    if (target == sibling || [target isDescendantOf:sibling])
        area = ExpandedTarget(sibling, target, [parent convertRect:parent.bounds toView:_body]);
    CGFloat x = (p.x - NSMinX(rect)) / NSWidth(rect);
    CGFloat y = (NSMaxY(rect) - p.y) / NSHeight(rect);
    PaneDrop zone = paneDropZone(x * NSWidth(area), y * NSHeight(area), NSWidth(area), NSHeight(area));
    BOOL vertical = zone == PaneLeft || zone == PaneRight;
    BOOL before = zone == PaneLeft || zone == PaneTop;
    if (!drop) {
        // Highlight the hovered pane itself. Its final size can change after pruning.
        NSRect slot = zone == PaneSwap ? rect : PaneSlot(rect, vertical, before, .5, 0,
                                                         self.window.backingScaleFactor ?: 1);
        slot = NSInsetRect(slot, MIN(4, NSWidth(slot) / 8), MIN(4, NSHeight(slot) / 8));
        if (!_panePreview) {
            _panePreview = [[DropPreview alloc] initWithFrame:slot];
            [_panePreview setAccessibilityElement:NO];
            _panePreview.wantsLayer = YES;
            _panePreview.layer.cornerRadius = 8;
            _panePreview.layer.backgroundColor = XColor(_config.colors[@"accent"]).CGColor;
            [_body addSubview:_panePreview positioned:NSWindowBelow relativeTo:_paneBadge];
        }
        [_panePreview showSlot:slot target:target];
        return;
    }
    NSArray<Terminal *> *panes = XMotionEnabled() ? Leaves(_current.root) : nil;
    NSMutableArray<NSValue *> *origins = [NSMutableArray arrayWithCapacity:panes.count];
    for (Terminal *view in panes) {
        [view.layer removeAnimationForKey:@"xst.place"];
        [origins addObject:[NSValue valueWithRect:[view convertRect:view.bounds toView:_body]]];
    }
    if (zone != PaneSwap && target.superview == parent) {
        // Reorient siblings in place so both live terminal surfaces stay attached.
        parent.vertical = vertical;
        if ((parent.subviews.firstObject == pane) != before)
            parent.subviews = before ? @[pane, target] : @[target, pane];
        [parent adjustSubviews];
        [parent layoutSubtreeIfNeeded];
        CGFloat span = vertical ? NSWidth(parent.bounds) : NSHeight(parent.bounds);
        [parent setPosition:(span - parent.dividerThickness) / 2 ofDividerAtIndex:0];
    } else if (zone == PaneSwap) {
        [self.window makeFirstResponder:nil];
        // Keep the slots in place even when both views belong to the same split.
        NSView *slot = [NSView new];
        [self replace:pane with:slot inTab:_current];
        [self replace:target with:pane inTab:_current];
        [self replace:slot with:target inTab:_current];
    } else {
        [self.window makeFirstResponder:nil];
        [pane removeFromSuperview];
        [sibling removeFromSuperview];
        [self replace:parent with:sibling inTab:_current];
        [self insertPane:pane beside:target vertical:vertical before:before];
    }
    [self layoutSubtreeIfNeeded];
    [self layoutSearchBar];
    self.window.initialFirstResponder = pane;
    [self.window makeFirstResponder:pane];
    for (NSUInteger i = 0; i < panes.count; i++) {
        [panes[i] prepareVisibleFrame];
        AnimatePlacement(panes[i], origins[i].rectValue, _body);
    }
}
- (NSCursor *)searchCursorAtWindowPoint:(NSPoint)point {
    if (!_searchBar || !PointerInVisibleRect(_searchBar, point)) return nil;
    NSPoint local = [_searchField convertPoint:point fromView:nil];
    if (NSPointInRect(local, _searchField.searchTextBounds) &&
        !NSPointInRect(local, _searchField.cancelButtonBounds))
        return NSCursor.IBeamCursor;
    return NSCursor.arrowCursor;
}
- (NSButton *)searchButton:(NSString *)symbol label:(NSString *)label action:(SEL)action {
    CircularIconButton *button = [CircularIconButton buttonWithImage:
        [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label] target:self action:action];
    [button addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited
        owner:button userInfo:nil]];
    button.bordered = NO;
    button.bezelStyle = NSBezelStyleAccessoryBarAction;
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    [button.widthAnchor constraintEqualToConstant:28].active = YES;
    [button.heightAnchor constraintEqualToConstant:28].active = YES;
    return button;
}
- (void)findOutput:(id)sender {
    if (!_searchBar) {
        _searchBar = [NSBox new];
        _searchBar.boxType = NSBoxCustom;
        _searchBar.titlePosition = NSNoTitle;
        _searchBar.borderWidth = 0;
        _searchBar.cornerRadius = SearchHeight / 2;
        _searchBar.fillColor = NSColor.windowBackgroundColor;
        _searchBar.contentViewMargins = NSMakeSize(0, 0);
        _searchWell = [[XSTSearchWell alloc] initWithFrame:NSMakeRect(0, 0, 180, SearchHeight - 2 * SearchInset)];
        _searchField = _searchWell.field;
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
        NSStackView *stack = [NSStackView stackViewWithViews:@[_searchWell, _matchCount, _previousMatch, _nextMatch, close]];
        stack.spacing = 4;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_searchField setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [_searchField setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [_searchBar.contentView addSubview:stack];
        [self addSubview:_searchBar positioned:NSWindowAbove relativeTo:nil];
        [self layoutSearchBar];
        [NSLayoutConstraint activateConstraints:@[
            [_searchWell.heightAnchor constraintEqualToConstant:SearchHeight - 2 * SearchInset],
            [stack.leadingAnchor constraintEqualToAnchor:_searchBar.contentView.leadingAnchor constant:SearchInset],
            [stack.trailingAnchor constraintEqualToAnchor:_searchBar.contentView.trailingAnchor constant:-SearchInset],
            [stack.centerYAnchor constraintEqualToAnchor:_searchBar.contentView.centerYAnchor]
        ]];
        XRevealContent(_searchBar, .12);
    }
    [self bindSearchPane];
    [self.window makeFirstResponder:_searchField];
    [_searchField selectText:nil];
    [[self searchCursorAtWindowPoint:self.window.mouseLocationOutsideOfEventStream] set];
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
    _searchWell = nil;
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
        if (((Terminal *)node).paneTitle.length) leaf[@"title"] = ((Terminal *)node).paneTitle;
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
        if (node[@"title"] && ![node[@"title"] isKindOfClass:NSString.class]) return nil;
        pane.paneTitle = node[@"title"];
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
    NSSplitView *split = [[PaneSplit alloc] initWithFrame:frame];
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
    if (note.object == _paneTitleField) [self finishPaneTitle:YES];
    if (note.object == _titleField)
        [self finishRename:YES];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)action {
    if (control == _paneTitleField && !editor.hasMarkedText &&
        (action == @selector(insertNewline:) || action == @selector(cancelOperation:))) {
        Terminal *pane = _editingPane;
        [self finishPaneTitle:action == @selector(insertNewline:)];
        if ([self containsCurrentPane:pane]) [self.window makeFirstResponder:pane];
        return YES;
    }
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
// Coalesce session teardown bursts. Give AppKit time
// to release detached views before asking malloc to return free pages.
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
    if (_editingPane == pane) [self finishPaneTitle:NO];
    pane.renamePane = nil;
    [self clearPaneDrag];
    pane.paneDrag = nil;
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
    [self cancelTabDrag];
    [tab.button.fill removeFromSuperview];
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
        // Keep the surviving terminal views and their rendering layers attached as the split expands.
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
    [self applyPaneTitleColors];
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
    [self cancelTabDrag];
    [self finishRename:NO];
    for (SessionTab *tab in _tabs)
        for (Terminal *pane in Leaves(tab.root))
            [self stopPane:pane];
    [_tabs removeAllObjects];
    _current = nil;
}
- (NSMenu *)sessionMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:XText(@"会话", @"Session")];
    XStyleMenu(menu);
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
