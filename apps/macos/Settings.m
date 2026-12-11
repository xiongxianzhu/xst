#import "AppInfo.h"
#import "XSTWindow.h"
#import "Wallpaper.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CoreText/CoreText.h>
#import "Shortcuts.h"
#import "Language.h"
#import "Settings.h"
#import "RemoteHostsView.h"
#import "Session.h"

static char SettingsAppearanceContext;

static NSString *const RecommendedFamily = @"MesloLGS Nerd Font Mono";
static NSString *const MesloDownload =
    @"https://github.com/ryanoasis/nerd-fonts/releases/latest/download/Meslo.zip";

@interface HexFieldCell : NSTextFieldCell
@end
@implementation HexFieldCell {
    BOOL _positioningEditor;
}
- (NSRect)textFrame:(NSRect)rect {
    CGFloat h = MIN(NSHeight(rect), ceil(self.font.ascender - self.font.descender + 2));
    return NSMakeRect(NSMinX(rect) + 8, floor(NSMidY(rect) - h / 2), MAX(0, NSWidth(rect) - 16), h);
}
- (NSRect)drawingRectForBounds:(NSRect)bounds {
    return [super drawingRectForBounds:_positioningEditor ? bounds : [self textFrame:bounds]];
}
- (void)selectWithFrame:(NSRect)frame inView:(NSView *)view editor:(NSText *)editor delegate:(id)delegate
                  start:(NSInteger)start length:(NSInteger)length {
    _positioningEditor = YES;
    [super selectWithFrame:[self textFrame:frame] inView:view editor:editor delegate:delegate start:start length:length];
    _positioningEditor = NO;
}
- (void)editWithFrame:(NSRect)frame inView:(NSView *)view editor:(NSText *)editor delegate:(id)delegate
                event:(NSEvent *)event {
    _positioningEditor = YES;
    [super editWithFrame:[self textFrame:frame] inView:view editor:editor delegate:delegate event:event];
    _positioningEditor = NO;
}
@end
@interface HexField : NSTextField
@end
@implementation HexField
+ (Class)cellClass { return HexFieldCell.class; }
- (BOOL)becomeFirstResponder {
    BOOL accepted = [super becomeFirstResponder];
    self.needsDisplay = YES;
    return accepted;
}
- (void)textDidEndEditing:(NSNotification *)note {
    [super textDidEndEditing:note];
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5)
                                                         xRadius:4 yRadius:4];
    [NSColor.textBackgroundColor setFill];
    [shape fill];
    if (self.window.keyWindow && self.currentEditor && self.window.firstResponder == self.currentEditor) {
        [NSColor.controlAccentColor setStroke];
        shape.lineWidth = 1;
        [shape stroke];
    }
    [super drawRect:dirty];
}
@end

@interface SidebarDivider : NSView
@property(nonatomic, copy) void (^resizeSidebar)(CGFloat);
@end
@implementation SidebarDivider {
    CGFloat _grabOffset;
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:self.bounds cursor:NSCursor.resizeLeftRightCursor];
}
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)mouseDown:(NSEvent *)event {
    _grabOffset = event.locationInWindow.x - NSMidX(self.frame);
}
- (void)mouseDragged:(NSEvent *)event {
    self.resizeSidebar(event.locationInWindow.x - _grabOffset);
}
@end

@interface SettingsWindow : XSTWindow
@property(nonatomic, weak) NSTextField *hexField;
@property(nonatomic, weak) NSSearchField *settingsSearch;
@end
@implementation SettingsWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSEventModifierFlags modifiers = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (self.settingsSearch && modifiers == NSEventModifierFlagCommand &&
        [event.charactersIgnoringModifiers.lowercaseString isEqual:@"f"]) {
        [self.settingsSearch selectText:nil];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    NSTextField *field = self.hexField;
    if (event.type == NSEventTypeLeftMouseDown && field.currentEditor &&
        !NSPointInRect([field convertPoint:event.locationInWindow fromView:nil], field.visibleRect)) {
        [self makeFirstResponder:nil];
    }
    [super sendEvent:event];
}
@end

@interface PaletteChip : NSButton
@property(nonatomic, strong) NSColor *swatch;
@property(nonatomic) BOOL chosen;
@end
@implementation PaletteChip
- (void)drawRect:(NSRect)dirty {
    NSRect tile = NSInsetRect(self.bounds, 1, 1);
    [self.swatch setFill];
    [[NSBezierPath bezierPathWithRoundedRect:tile xRadius:4 yRadius:4] fill];
    if (!self.chosen) return;
    NSColor *rgb = [self.swatch colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CGFloat light = .2126 * rgb.redComponent + .7152 * rgb.greenComponent + .0722 * rgb.blueComponent;
    [(light > .52 ? NSColor.blackColor : NSColor.whiteColor) setStroke];
    NSBezierPath *tick = [NSBezierPath bezierPath];
    CGFloat x = NSMidX(tile), y = NSMidY(tile), up = self.isFlipped ? -1 : 1;
    [tick moveToPoint:NSMakePoint(x-5, y)];
    [tick lineToPoint:NSMakePoint(x-1.5, y-3.5*up)];
    [tick lineToPoint:NSMakePoint(x+5, y+4*up)];
    tick.lineWidth = 1.8;
    tick.lineCapStyle = NSLineCapStyleRound;
    tick.lineJoinStyle = NSLineJoinStyleRound;
    [tick stroke];
}
@end

@interface IconChoiceButton : NSButton
@end
@implementation IconChoiceButton {
    NSTrackingArea *_pointerArea;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder {
    self.needsDisplay = YES;
    return [super becomeFirstResponder];
}
- (BOOL)resignFirstResponder {
    self.needsDisplay = YES;
    return [super resignFirstResponder];
}
- (void)mouseEntered:(NSEvent *)event { self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { self.needsDisplay = YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (!_pointerArea) {
        _pointerArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited |
            NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
        [self addTrackingArea:_pointerArea];
    }
}
- (void)drawRect:(NSRect)dirty {
    BOOL selected = self.state == NSControlStateValueOn;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:10 yRadius:10];
    if (selected) {
        BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
        [(dark ? [NSColor colorWithSRGBRed:65/255.0 green:70/255.0 blue:78/255.0 alpha:1] : NSColor.whiteColor) setFill];
        [shape fill];
    }
    BOOL focused = self.window.keyWindow && self.window.firstResponder == self;
    if (focused || self.highlighted || (self.window.keyWindow && NSPointInRect([self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil], self.visibleRect))) {
        [[NSColor.labelColor colorWithAlphaComponent:focused ? .16 : (self.highlighted ? .11 : .055)] setFill];
        [shape fill];
    }
    CGFloat center = NSMidX(self.bounds);
    NSRect icon = NSMakeRect(center - 20, 9, 40, 40);
    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    if (self.image.isTemplate) CGContextBeginTransparencyLayer(context, NULL);
    [self.image drawInRect:icon fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    if (self.image.isTemplate) {
        [NSColor.labelColor setFill];
        NSRectFillUsingOperation(icon, NSCompositingOperationSourceIn);
        CGContextEndTransparencyLayer(context);
    }
    NSDictionary *attrs = @{NSFontAttributeName:[NSFont systemFontOfSize:13 weight:selected ? NSFontWeightSemibold : NSFontWeightRegular],
                            NSForegroundColorAttributeName:NSColor.labelColor};
    NSSize size = [self.title sizeWithAttributes:attrs];
    [self.title drawAtPoint:NSMakePoint(round(center - size.width / 2), 53) withAttributes:attrs];
}
@end

// Keep the navigation text on one grid, regardless of the SF Symbol's aspect ratio.
@interface SidebarButton : NSButton
@property(nonatomic) BOOL current;
@property(nonatomic, strong) NSImage *symbol;
@end
@implementation SidebarButton
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder {
    BOOL accepted = [super becomeFirstResponder];
    self.needsDisplay = YES;
    return accepted;
}
- (BOOL)resignFirstResponder {
    BOOL resigned = [super resignFirstResponder];
    self.needsDisplay = YES;
    return resigned;
}
- (void)drawRect:(NSRect)dirty {
    BOOL focused = self.window.firstResponder == self;
    if (self.current || focused || self.highlighted) {
        CGFloat opacity = self.highlighted ? .22 : (focused ? .16 : .10);
        [[NSColor.labelColor colorWithAlphaComponent:opacity] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:7 yRadius:7] fill];
    }
    NSColor *ink = self.current ? NSColor.labelColor : NSColor.secondaryLabelColor;
    NSImageSymbolConfiguration *style = [NSImageSymbolConfiguration configurationWithPaletteColors:@[ ink ]];
    NSImage *image = [self.symbol imageWithSymbolConfiguration:style];
    CGFloat factor = MIN(17 / MAX(1, image.size.width), 17 / MAX(1, image.size.height));
    NSSize size = NSMakeSize(image.size.width * factor, image.size.height * factor);
    [image drawInRect:NSMakeRect(22 - size.width / 2, round((NSHeight(self.bounds) - size.height) / 2),
                                 size.width, size.height)
              fromRect:NSZeroRect
             operation:NSCompositingOperationSourceOver
              fraction:1
        respectFlipped:YES
                 hints:nil];
    NSDictionary *attrs = @{NSFontAttributeName : self.font, NSForegroundColorAttributeName : ink};
    CGFloat height = [self.title sizeWithAttributes:attrs].height;
    [self.title drawAtPoint:NSMakePoint(40, round((NSHeight(self.bounds) - height) / 2))
             withAttributes:attrs];
}
@end

@interface SampleBox : NSBox
@property(nonatomic, strong) Wallpaper *photo;
@property(nonatomic) CGFloat strength;
@end
@implementation SampleBox
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:self.cornerRadius
                                     yRadius:self.cornerRadius] addClip];
    [self.photo drawInRect:self.bounds fraction:self.strength operation:NSCompositingOperationSourceOver];
    [NSGraphicsContext restoreGraphicsState];
}
@end
@interface SettingsDocument : NSView
@end
@implementation SettingsDocument
- (BOOL)isFlipped {
    return YES;
}
@end

@interface SettingsSearchItem : NSObject
@property(nonatomic, copy) NSString *title, *location, *searchable;
@property(nonatomic) NSUInteger page;
@property(nonatomic, strong) NSView *view;
@end
@implementation SettingsSearchItem
@end

@interface SettingsResultsTable : NSTableView
@end
@implementation SettingsResultsTable
- (void)keyDown:(NSEvent *)event {
    if ([event.charactersIgnoringModifiers isEqual:@"\r"] || [event.charactersIgnoringModifiers isEqual:@"\3"]) {
        [self sendAction:self.action to:self.target];
    } else if (event.keyCode == 53) {
        NSSearchField *field = ((SettingsWindow *)self.window).settingsSearch;
        field.stringValue = @"";
        [field sendAction:field.action to:field.target];
        [field selectText:nil];
    } else {
        [super keyDown:event];
    }
}
@end

@interface Settings () <NSPopoverDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate>
- (void)indexSetting:(NSString *)title view:(NSView *)view keys:(NSArray<NSString *> *)keys;
@end
@implementation Settings {
    NSPopUpButton *_fonts, *_preset;
    NSString *_presetMode;
    Config *_config;
    NSPopover *_palettePopover;
    __weak NSColorWell *_paletteWell;
    NSMutableArray<NSControl *> *_controls;
    NSStackView *_section, *_content;
    NSMutableArray<NSStackView *> *_sections;
    NSMutableArray<NSBox *> *_groupSurfaces;
    NSMutableIndexSet *_loadedPages;
    NSStackView *_navigation;
    NSView *_rail;
    SidebarDivider *_divider;
    CGFloat _preferredSidebarWidth;
    NSMutableArray<NSView *> *_pages;
    NSView *_canvas;
    NSScrollView *_scroll;
    NSSearchField *_settingsSearch;
    NSTableView *_resultsTable;
    NSScrollView *_resultsScroll;
    NSTextField *_noResults;
    NSMutableArray<SettingsSearchItem *> *_searchIndex;
    NSArray<SettingsSearchItem *> *_matches;
    NSString *_groupName;
    BOOL _fontsLoaded;
    SampleBox *_sampleBox;
    NSButton *_removePhoto;
    NSArray<IconChoiceButton *> *_iconChoices;
    NSImageView *_sidebarLogo, *_aboutLogo;
    RemoteHostsView *_remoteHosts;
    NSTextField *_updateStatus;
    NSButton *_checkUpdates, *_viewUpdate;
    NSString *_shownAppIcon;
    NSTextField *_photoName, *_photoPercent;
    NSTextField *_cursorHex;
    NSTextField *_sample, *_samplePath, *_sampleBranch;
    NSMutableDictionary<NSString *, NSButton *> *_keyButtons;
    id _keyMonitor;
    NSString *_recording;
    NSMutableDictionary<NSString *, NSTextField *> *_hexValues;
    NSMutableArray<NSButton *> *_navButtons;
    NSTextField *_status, *_opacityLabel;
}
- (void)addPage:(NSString *)name symbol:(NSString *)symbol {
    SidebarButton *button = [SidebarButton buttonWithTitle:name target:self action:@selector(choosePage:)];
    button.focusRingType = NSFocusRingTypeNone;
    button.symbol = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    button.alignment = NSTextAlignmentLeft;
    button.bordered = NO;
    button.tag = _pages.count;
    button.wantsLayer = YES;
    button.layer.cornerRadius = 6;
    [button.heightAnchor constraintEqualToConstant:36].active = YES;
    [_navigation addArrangedSubview:button];
    [button.widthAnchor constraintEqualToAnchor:_navigation.widthAnchor].active = YES;
    [_navButtons addObject:button];
    NSView *page = [NSView new];
    page.frame = _canvas.bounds;
    page.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_canvas addSubview:page];
    [_pages addObject:page];
    _section = [NSStackView new];
    [_sections addObject:_section];
    _content = _section;
    _section.orientation = NSUserInterfaceLayoutOrientationVertical;
    _section.alignment = NSLayoutAttributeLeading;
    _section.spacing = 8;
    _section.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:_section];
    [NSLayoutConstraint activateConstraints:@[
        [_section.topAnchor constraintEqualToAnchor:page.topAnchor constant:28],
        [_section.leadingAnchor constraintEqualToAnchor:page.leadingAnchor constant:32],
        [_section.trailingAnchor constraintEqualToAnchor:page.trailingAnchor constant:-32]
    ]];
    NSTextField *heading = [NSTextField labelWithString:name];
    heading.font = [NSFont systemFontOfSize:23 weight:NSFontWeightSemibold];
    [_section addArrangedSubview:heading];
    [_section setCustomSpacing:24 afterView:heading];
}
- (void)choosePage:(NSButton *)sender {
    self.selectedPage = sender.tag;
}
- (void)indexSetting:(NSString *)title view:(NSView *)view keys:(NSArray<NSString *> *)keys {
    SettingsSearchItem *item = [SettingsSearchItem new];
    item.page = [_sections indexOfObjectIdenticalTo:_section];
    item.title = title;
    item.view = view;
    item.location = [NSString stringWithFormat:@"%@ › %@", _navButtons[item.page].title, _groupName];
    item.searchable = [@[title, item.location, [keys componentsJoinedByString:@" "]] componentsJoinedByString:@" "];
    [_searchIndex addObject:item];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object == _settingsSearch) [self updateSearch:nil];
}
- (void)updateSearch:(id)sender {
    NSString *query = [_settingsSearch.stringValue stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (query.length && !_resultsScroll) [self installSearchResults];
    _scroll.hidden = query.length > 0;
    _resultsScroll.hidden = !query.length;
    _noResults.hidden = YES;
    if (!query.length) {
        _matches = nil;
        [_resultsTable reloadData];
        return;
    }
    // Lazy setting pages stay unloaded until the user actually searches.
    if (_loadedPages.count < _pages.count) {
        for (NSUInteger page = 0; page < _pages.count; page++) [self loadPage:page];
        [self refresh];
    }
    NSArray *terms = [query componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _matches = [_searchIndex filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
        ^BOOL(SettingsSearchItem *item, NSDictionary *bindings) {
            for (NSString *term in terms)
                if (term.length && ![item.searchable localizedStandardContainsString:term]) return NO;
            return YES;
        }]];
    [_resultsTable reloadData];
    _noResults.hidden = _matches.count > 0;
    if (_matches.count) {
        [_resultsTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [_resultsTable scrollRowToVisible:0];
    }
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return _matches.count;
}
- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    BOOL name = [column.identifier isEqual:@"name"];
    NSTableCellView *cell = [tableView makeViewWithIdentifier:column.identifier owner:self];
    if (!cell) {
        cell = [NSTableCellView new];
        cell.identifier = column.identifier;
        NSTextField *text = [NSTextField labelWithString:@""];
        text.lineBreakMode = NSLineBreakByTruncatingTail;
        text.font = [NSFont systemFontOfSize:name ? 13 : 12];
        text.textColor = name ? NSColor.labelColor : NSColor.secondaryLabelColor;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:text];
        cell.textField = text;
        [NSLayoutConstraint activateConstraints:@[
            [text.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
            [text.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-2],
            [text.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
        ]];
    }
    cell.textField.stringValue = name ? _matches[row].title : _matches[row].location;
    return cell;
}
static NSControl *FocusableSetting(NSView *view) {
    if ([view isKindOfClass:NSControl.class] && ((NSControl *)view).enabled && view.acceptsFirstResponder)
        return (NSControl *)view;
    for (NSView *child in view.subviews) {
        NSControl *found = FocusableSetting(child);
        if (found) return found;
    }
    return nil;
}
- (void)openSearchResult:(id)sender {
    NSInteger row = _resultsTable.selectedRow;
    if (row < 0 || (NSUInteger)row >= _matches.count) return;
    SettingsSearchItem *item = _matches[row];
    self.selectedPage = item.page;
    [self.window.contentView layoutSubtreeIfNeeded];
    NSControl *target = FocusableSetting(item.view);
    if (target) [self.window makeFirstResponder:target];
    [item.view scrollRectToVisible:NSInsetRect(item.view.bounds, 0, -12)];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (control != _settingsSearch || editor.hasMarkedText) return NO;
    if (command == @selector(cancelOperation:)) {
        _settingsSearch.stringValue = @"";
        [self updateSearch:nil];
        [self.window makeFirstResponder:_navButtons[_selectedPage]];
        return YES;
    }
    if (_resultsScroll.hidden) return NO;
    if (command == @selector(insertNewline:)) {
        [self openSearchResult:nil];
        return YES;
    }
    if ((command == @selector(moveUp:) || command == @selector(moveDown:)) && _matches.count) {
        NSInteger row = _resultsTable.selectedRow + (command == @selector(moveUp:) ? -1 : 1);
        row = MAX(0, MIN((NSInteger)_matches.count - 1, row));
        [_resultsTable selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [_resultsTable scrollRowToVisible:row];
        return YES;
    }
    return NO;
}
- (void)installSearchInRail:(NSView *)rail {
    _searchIndex = [NSMutableArray array];
    _settingsSearch = [[NSSearchField alloc] initWithFrame:NSMakeRect(12, NSHeight(rail.bounds) - 98, 150, 24)];
    _settingsSearch.focusRingType = NSFocusRingTypeNone;
    _settingsSearch.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable;
    _settingsSearch.placeholderString = XText(@"搜索设置", @"Search settings");
    [_settingsSearch setAccessibilityLabel:_settingsSearch.placeholderString];
    _settingsSearch.delegate = self;
    _settingsSearch.sendsSearchStringImmediately = YES;
    _settingsSearch.target = self;
    _settingsSearch.action = @selector(updateSearch:);
    ((SettingsWindow *)self.window).settingsSearch = _settingsSearch;
    [rail addSubview:_settingsSearch];
}
- (void)installSearchResults {
    _resultsTable = [SettingsResultsTable new];
    _resultsTable.headerView = nil;
    _resultsTable.dataSource = self;
    _resultsTable.delegate = self;
    _resultsTable.rowHeight = 32;
    _resultsTable.style = NSTableViewStyleInset;
    _resultsTable.backgroundColor = NSColor.clearColor;
    [_resultsTable setAccessibilityLabel:XText(@"搜索结果", @"Search results")];
    for (NSString *key in @[@"name", @"location"]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
        column.width = [key isEqual:@"name"] ? 230 : 210;
        column.resizingMask = NSTableColumnAutoresizingMask;
        [_resultsTable addTableColumn:column];
    }
    _resultsTable.target = self;
    _resultsTable.action = @selector(openSearchResult:);
    _resultsTable.doubleAction = @selector(openSearchResult:);
    NSView *root = self.window.contentView;
    _resultsScroll = [[NSScrollView alloc] initWithFrame:NSInsetRect(_scroll.frame, 20, 16)];
    _resultsScroll.autoresizingMask = NSViewHeightSizable | NSViewWidthSizable;
    _resultsScroll.hasVerticalScroller = YES;
    _resultsScroll.autohidesScrollers = YES;
    _resultsScroll.drawsBackground = NO;
    _resultsScroll.documentView = _resultsTable;
    _resultsScroll.hidden = YES;
    [root addSubview:_resultsScroll];
    _noResults = [NSTextField labelWithString:XText(@"没有找到匹配的设置", @"No matching settings")];
    _noResults.textColor = NSColor.secondaryLabelColor;
    _noResults.alignment = NSTextAlignmentCenter;
    _noResults.translatesAutoresizingMaskIntoConstraints = NO;
    _noResults.hidden = YES;
    [root addSubview:_noResults];
    [NSLayoutConstraint activateConstraints:@[
        [_noResults.centerXAnchor constraintEqualToAnchor:_resultsScroll.centerXAnchor],
        [_noResults.centerYAnchor constraintEqualToAnchor:_resultsScroll.centerYAnchor]
    ]];
}
- (void)loadPage:(NSUInteger)index {
    if (![_loadedPages containsIndex:index]) {
        [_loadedPages addIndex:index];
        _section = _sections[index];
        _content = _section;
        switch (index) {
        case SettingsPageAppearance:
            [self buildAppearance];
            break;
        case SettingsPageColors:
            [self buildColors];
            break;
        case SettingsPageTerminal:
            [self buildTerminal];
            break;
        case SettingsPageShortcuts:
            [self addShortcuts];
            break;
        case SettingsPageRemoteHosts:
            [self buildRemoteHosts];
            break;
        case SettingsPageAbout:
            [self buildAbout];
            break;
        }
    }
}
- (void)setSelectedPage:(NSUInteger)index {
    if (index >= _pages.count)
        return;
    if (_settingsSearch.stringValue.length) {
        _settingsSearch.stringValue = @"";
        [self updateSearch:nil];
    }
    [self cancelRecording];
    NSButton *navigation = _navButtons[index];
    self.window.initialFirstResponder = navigation;
    [self.window makeFirstResponder:navigation];
    _selectedPage = index;
    if (![_loadedPages containsIndex:index]) {
        [self loadPage:index];
        [self refresh];
    }
    for (NSUInteger i = 0; i < _pages.count; i++) {
        BOOL selected = i == index;
        _pages[i].hidden = !selected;
        NSButton *b = _navButtons[i];
        b.font = [NSFont systemFontOfSize:13 weight:selected ? NSFontWeightSemibold : NSFontWeightRegular];
        ((SidebarButton *)b).current = selected;
        [b setNeedsDisplay:YES];
        b.contentTintColor = selected ? NSColor.labelColor : NSColor.secondaryLabelColor;
        [b setAccessibilityValue:selected ? @1 : @0];
    }
    [self resizeDocument:nil];
    [_scroll.contentView scrollToPoint:NSZeroPoint];
    [_scroll reflectScrolledClipView:_scroll.contentView];
}
- (CGFloat)constrainedSidebarWidth:(CGFloat)width {
    CGFloat maximum = MAX(144, MIN(300, NSWidth(self.window.contentView.bounds) - 310));
    return MAX(144, MIN(maximum, round(width)));
}
- (void)resizeDocument:(NSNotification *)notification {
    NSSize size = self.window.contentView.bounds.size;
    CGFloat width = [self constrainedSidebarWidth:_preferredSidebarWidth];
    _rail.frame = NSMakeRect(0, 0, width, size.height);
    _scroll.frame = NSMakeRect(width, 30, size.width - width, size.height - 30);
    _resultsScroll.frame = NSInsetRect(_scroll.frame, 20, 16);
    _status.frame = NSMakeRect(width + 18, 3, size.width - width - 36, 30);
    _divider.frame = NSMakeRect(width - 8, 0, 16, size.height);

    NSSize viewport = _scroll.contentSize;
    [_canvas setFrameSize:NSMakeSize(viewport.width, NSHeight(_canvas.frame))];
    [self.window.contentView layoutSubtreeIfNeeded];
    CGFloat height = ceil(_sections[_selectedPage].fittingSize.height + 56);
    [_canvas setFrameSize:NSMakeSize(viewport.width, MAX(viewport.height, height))];
}
- (void)showShortcuts {
    self.selectedPage = SettingsPageShortcuts;
}
- (void)cancelRecording {
    if (_keyMonitor) {
        [NSEvent removeMonitor:_keyMonitor];
        _keyMonitor = nil;
    }
    if (_recording) {
        _recording = nil;
        [self refresh];
    }
}
- (void)windowLostFocus:(NSNotification *)n {
    if (_cursorHex.currentEditor) [self.window makeFirstResponder:nil];
    [self cancelRecording];
}
- (void)changeShortcut:(NSButton *)button {
    [self cancelRecording];
    _recording = button.identifier;
    button.title = XText(@"请按键…", @"Press keys…");
    _status.stringValue = XText(@"按下新组合键，Esc 取消。", @"Press the new shortcut, or Esc to cancel.");
    __weak Settings *weak = self;
    _keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                        handler:^NSEvent *(NSEvent *event) {
                                                            Settings *panel = weak;
                                                            if (!panel || !panel.window.keyWindow)
                                                                return event;
                                                            [panel recordKey:event];
                                                            return nil;
                                                        }];
}
- (void)recordKey:(NSEvent *)e {
    if (!_recording)
        return;
    if (e.keyCode == 53) {
        [self cancelRecording];
        return;
    }
    NSUInteger flags = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption |
                                          NSEventModifierFlagControl | NSEventModifierFlagShift);
    NSString *key = e.charactersIgnoringModifiers.lowercaseString ?: @"";
    NSMutableDictionary *all = [(_config.values[@"shortcuts"] ?: @{}) mutableCopy];
    NSDictionary *proposed = @{@"key" : key, @"modifiers" : @(flags)};
    for (NSArray *cmd in XShortcutCommands()) {
        if (![cmd[1] isEqual:_recording] && [XBinding(cmd, all) isEqual:proposed]) {
            _status.stringValue =
                [NSString stringWithFormat:XText(@"%@ 已用于「%@」。", @"%@ is assigned to %@."),
                                           XKeyLabel(proposed), cmd[0]];
            NSBeep();
            return;
        }
    }
    all[_recording] = proposed;
    NSString *error = XBindingError(all);
    if (error) {
        _status.stringValue = error;
        NSBeep();
        return;
    }
    [_config setValueAt:@[ @"shortcuts" ] value:all];
    [self cancelRecording];
}
- (void)resetShortcuts:(id)sender {
    [self cancelRecording];
    [_config setValueAt:@[ @"shortcuts" ] value:@{}];
}
- (void)addShortcuts {
    _section.spacing = 3;
    _keyButtons = [NSMutableDictionary dictionary];
    NSArray *commands = XShortcutCommands();
    for (NSString *group in @[ @"general", @"tabs", @"panes" ]) {
        [self group:[group isEqual:@"general"]
                        ? XText(@"窗口与应用", @"Window and application")
                        : ([group isEqual:@"tabs"] ? XText(@"标签页", @"Tabs") : XText(@"分屏", @"Panes"))];
        _content.spacing = 12;
        for (NSArray *cmd in commands) {
            NSString *act = cmd[1];
            NSString *category =
                [act containsString:@"Tab"]
                    ? @"tabs"
                    : ([act containsString:@"Pane"] || [act hasPrefix:@"split"] ? @"panes" : @"general");
            if (![category isEqual:group])
                continue;
            NSButton *button =
                [NSButton buttonWithTitle:XKeyLabel(XBinding(cmd, _config.values[@"shortcuts"]))
                                   target:self
                                   action:@selector(changeShortcut:)];
            button.identifier = act;
            button.controlSize = NSControlSizeLarge;
            button.font = [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightMedium];
            [button.widthAnchor constraintEqualToConstant:120].active = YES;
            [button.heightAnchor constraintEqualToConstant:32].active = YES;
            [button setAccessibilityLabel:[NSString stringWithFormat:XText(@"更改%@的快捷键",
                                                                           @"Change shortcut for %@"),
                                                                     cmd[0]]];
            _keyButtons[act] = button;
            NSTextField *label = [NSTextField labelWithString:cmd[0]];
            label.font = [NSFont systemFontOfSize:14];
            NSStackView *row = [NSStackView stackViewWithViews:@[ label, [NSView new], button ]];
            [_content addArrangedSubview:row];
            [row.widthAnchor constraintEqualToAnchor:_content.widthAnchor].active = YES;
            [self indexSetting:cmd[0] view:button keys:@[[@"shortcuts." stringByAppendingString:act]]];
        }
    }
    NSButton *reset = [NSButton buttonWithTitle:XText(@"恢复默认快捷键", @"Restore Default Shortcuts")
                                         target:self
                                         action:@selector(resetShortcuts:)];
    [_section addArrangedSubview:reset];
    [self indexSetting:reset.title view:reset keys:@[]];
}
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == &SettingsAppearanceContext) {
        [self refresh];
        return;
    }
    [super observeValueForKeyPath:path ofObject:object change:change context:context];
}
- (void)dealloc {
    [NSApp removeObserver:self forKeyPath:@"effectiveAppearance" context:&SettingsAppearanceContext];
    if (_keyMonitor)
        [NSEvent removeMonitor:_keyMonitor];
}
- (void)group:(NSString *)name {
    _groupName = name;
    NSView *previous = _section.arrangedSubviews.lastObject;
    if (previous)
        [_section setCustomSpacing:24 afterView:previous];
    NSTextField *label = [NSTextField labelWithString:name];
    label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    label.textColor = NSColor.secondaryLabelColor;
    [_section addArrangedSubview:label];
    [_section setCustomSpacing:9 afterView:label];
    NSBox *surface = [NSBox new];
    surface.boxType = NSBoxCustom;
    surface.titlePosition = NSNoTitle;
    surface.borderWidth = 0;
    surface.cornerRadius = 9;
    [_groupSurfaces addObject:surface];
    surface.contentViewMargins = NSZeroSize;
    [_section addArrangedSubview:surface];
    [surface.widthAnchor constraintEqualToAnchor:_section.widthAnchor].active = YES;
    _content = [NSStackView new];
    _content.orientation = NSUserInterfaceLayoutOrientationVertical;
    _content.alignment = NSLayoutAttributeLeading;
    _content.spacing = 9;
    _content.translatesAutoresizingMaskIntoConstraints = NO;
    [surface.contentView addSubview:_content];
    [NSLayoutConstraint activateConstraints:@[
        [_content.topAnchor constraintEqualToAnchor:surface.contentView.topAnchor constant:16],
        [_content.bottomAnchor constraintEqualToAnchor:surface.contentView.bottomAnchor constant:-16],
        [_content.leadingAnchor constraintEqualToAnchor:surface.contentView.leadingAnchor constant:20],
        [_content.trailingAnchor constraintEqualToAnchor:surface.contentView.trailingAnchor constant:-20]
    ]];
}
- (void)row:(NSString *)label view:(NSView *)v {
    NSTextField *l = [NSTextField labelWithString:label];
    l.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
    NSLayoutConstraint *labelWidth = [l.widthAnchor constraintEqualToConstant:128];
    labelWidth.priority = NSLayoutPriorityDefaultHigh;
    labelWidth.active = label.length > 0;
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    NSStackView *row = [NSStackView stackViewWithViews:label.length ? @[l, v] : @[v]];
    row.spacing = 8;
    [_content addArrangedSubview:row];
    [row.widthAnchor constraintLessThanOrEqualToAnchor:_content.widthAnchor].active = YES;
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    if (label.length && [v isKindOfClass:NSControl.class])
        [v setAccessibilityLabel:label];
    if (label.length) {
        NSMutableArray *keys = [NSMutableArray array];
        for (NSControl *control in _controls) {
            if (control != v && ![control isDescendantOf:v]) continue;
            NSString *key = control.identifier;
            [keys addObject:key];
            if ([key hasPrefix:@"theme."] || [key hasPrefix:@"ansi."]) {
                NSString *part = [key hasPrefix:@"theme."] ? [key substringFromIndex:6] : key;
                [keys addObjectsFromArray:@[[@"light." stringByAppendingString:part],
                                             [@"dark." stringByAppendingString:part]]];
            }
        }
        if (v.identifier.length && ![keys containsObject:v.identifier]) [keys addObject:v.identifier];
        if ([keys containsObject:@"theme.preset"]) [keys addObjectsFromArray:@[@"light.preset", @"dark.preset"]];
        if ([keys containsObject:@"font.size"]) [keys addObject:XText(@"字体", @"Font")];
        [self indexSetting:label view:v keys:keys];
    }
}
- (void)switchRow:(NSString *)label key:(NSString *)key {
    NSSwitch *toggle = [NSSwitch new];
    // Scale the native switch in its own coordinate space. Some macOS versions
    // report the regular intrinsic width even for a small NSSwitch.
    NSSize nativeSize = toggle.intrinsicContentSize;
    NSSize size = NSMakeSize(round(nativeSize.width * .75), round(nativeSize.height * .75));
    NSView *container = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    container.boundsSize = nativeSize;
    toggle.frame = container.bounds;
    [container addSubview:toggle];
    [container.widthAnchor constraintEqualToConstant:size.width].active = YES;
    [container.heightAnchor constraintEqualToConstant:size.height].active = YES;
    [toggle setAccessibilityLabel:label];
    [self bind:toggle key:key];
    [self row:label view:container];
}
- (void)addSample {
    _sampleBox = [SampleBox new];
    _sampleBox.photo = [Wallpaper new];
    _sampleBox.boxType = NSBoxCustom;
    _sampleBox.borderWidth = 0;
    _sampleBox.titlePosition = NSNoTitle;
    _sampleBox.cornerRadius = 8;
    [_section addArrangedSubview:_sampleBox];
    [_sampleBox.widthAnchor constraintEqualToAnchor:_section.widthAnchor].active = YES;
    [_sampleBox.heightAnchor constraintEqualToConstant:116].active = YES;
    _sample = [NSTextField labelWithString:@""];
    _sample.maximumNumberOfLines = 3;
    _sample.lineBreakMode = NSLineBreakByTruncatingTail;
    _sample.translatesAutoresizingMaskIntoConstraints = NO;
    [_sampleBox.contentView addSubview:_sample];
    _samplePath = [NSTextField labelWithString:@"~/project"];
    _sampleBranch = [NSTextField labelWithString:@"git · main"];
    for (NSTextField *label in @[ _samplePath, _sampleBranch ]) {
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightMedium];
        [_sampleBox.contentView addSubview:label];
        [label.topAnchor constraintEqualToAnchor:_sampleBox.contentView.topAnchor constant:8].active = YES;
    }
    [_samplePath.leadingAnchor constraintEqualToAnchor:_sample.leadingAnchor].active = YES;
    [_sampleBranch.trailingAnchor constraintEqualToAnchor:_sampleBox.contentView.trailingAnchor constant:-14]
        .active = YES;
    [NSLayoutConstraint activateConstraints:@[
        [_sample.leadingAnchor constraintEqualToAnchor:_sampleBox.contentView.leadingAnchor constant:14],
        [_sample.trailingAnchor constraintLessThanOrEqualToAnchor:_sampleBox.contentView.trailingAnchor
                                                         constant:-8],
        [_sample.centerYAnchor constraintEqualToAnchor:_sampleBox.contentView.centerYAnchor constant:12]
    ]];
    [_sample setAccessibilityLabel:XText(@"终端样式预览", @"Terminal style preview")];
}
- (void)updateSample {
    NSDictionary *v = _config.values, *t = _config.colors, *f = v[@"font"];
    CGFloat size = [f[@"size"] doubleValue];
    NSFont *face = nil;
    if (![f[@"family"] isEqual:@"System Mono"]) {
        face = [NSFontManager.sharedFontManager fontWithFamily:f[@"family"]
            traits:NSFixedPitchFontMask weight:5 size:size];
    }
    if (!face) face = [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular];
    NSString *prompt = @"❯ ";
    NSString *line = [NSString stringWithFormat:@"%@ls\n文档/   src/   README.md\n%@", prompt, prompt];
    NSColor *accent = XColor(t[@"accent"]);
    _sampleBox.fillColor = [XColor(t[@"background"]) colorWithAlphaComponent:[v[@"opacity"] doubleValue]];
    NSMutableAttributedString *sample = [[NSMutableAttributedString alloc]
        initWithString:line
            attributes:@{
                NSFontAttributeName : face,
                NSForegroundColorAttributeName : XColor(t[@"foreground"])
            }];
    [sample addAttribute:NSForegroundColorAttributeName value:accent range:NSMakeRange(0, 1)];
    [sample addAttribute:NSForegroundColorAttributeName
                   value:accent
                   range:[line rangeOfString:@"❯" options:NSBackwardsSearch]];
    NSString *shape = v[@"cursor"][@"shape"], *ink = v[@"cursor"][@"color"];
    NSString *cursor = [shape isEqual:@"block"] ? @"▉" : ([shape isEqual:@"bar"] ? @"▏" : @"_");
    [sample appendAttributedString:[[NSAttributedString alloc]
                                       initWithString:cursor
                                           attributes:@{
                                               NSFontAttributeName : face,
                                               NSForegroundColorAttributeName :
                                                       [ink isEqual:@"accent"] ? accent : XColor(ink)
                                           }]];
    NSColor *fg = XColor(t[@"foreground"]);
    _samplePath.textColor = [fg colorWithAlphaComponent:.72];
    _sampleBranch.textColor = _samplePath.textColor;
    [sample addAttribute:NSForegroundColorAttributeName
                   value:XColor(t[@"ansi"][4])
                   range:[line rangeOfString:@"文档/   src/"]];
    _sample.attributedStringValue = sample;
}
- (void)bind:(NSControl *)c key:(NSString *)key {
    c.identifier = key;
    c.target = self;
    c.action = @selector(edit:);
    [_controls addObject:c];
}
- (NSPopUpButton *)popup:(NSString *)key label:(NSString *)label names:(NSArray *)names values:(NSArray *)values {
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSUInteger i = 0; i < names.count; i++) {
        [p addItemWithTitle:names[i]];
        p.lastItem.representedObject = values[i];
    }
    [p.widthAnchor constraintEqualToConstant:[key isEqual:@"font.size"] ? 82 : 238].active = YES;
    [self bind:p key:key];
    [self row:label view:p];
    return p;
}
- (NSColorWell *)well:(NSString *)key {
    NSColorWell *well = [NSColorWell colorWellWithStyle:NSColorWellStyleMinimal];
    [well.widthAnchor constraintEqualToConstant:38].active = YES;
    well.pulldownTarget = self;
    well.pulldownAction = @selector(showPalette:);
    [self bind:well key:key];
    return well;
}
- (void)showPalette:(NSColorWell *)well {
    [_palettePopover close];
    _paletteWell = well;
    NSString *current = XHex(well.color);
    // Keep the exact current color selectable alongside the preset shades.
    NSArray *rows = @[
        @[@"#FF9300", @"#FFFFFF", @"#D4D4D8", @"#A1A1AA", @"#71717A", @"#52525B", @"#27272A", @"#000000"],
        @[@"#FECACA", @"#FED7AA", @"#FEF08A", @"#BBF7D0", @"#A5F3FC", @"#BFDBFE", @"#DDD6FE", @"#FBCFE8"],
        @[@"#F87171", @"#FB923C", @"#FACC15", @"#4ADE80", @"#22D3EE", @"#60A5FA", @"#A78BFA", @"#F472B6"],
        @[@"#DC2626", @"#EA580C", @"#CA8A04", @"#16A34A", @"#0891B2", @"#2563EB", @"#7C3AED", @"#DB2777"],
        @[@"#7F1D1D", @"#7C2D12", @"#713F12", @"#14532D", @"#164E63", @"#1E3A8A", @"#4C1D95", @"#831843"]
    ];
    BOOL preset = NO;
    for (NSArray *row in rows) if ([row containsObject:current]) preset = YES;
    NSViewController *controller = [NSViewController new];
    controller.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 232, 202)];
    for (NSUInteger r = 0; r < rows.count; r++) {
        for (NSUInteger col = 0; col < [rows[r] count]; col++) {
            PaletteChip *chip = [[PaletteChip alloc] initWithFrame:NSMakeRect(12 + col*26, 164-r*27, 26, 26)];
            NSString *hex = !preset && !r && !col ? current : rows[r][col];
            chip.swatch = XColor(hex);
            chip.chosen = [hex isEqual:current];
            chip.bordered = NO;
            chip.title = @"";
            chip.toolTip = hex;
            [chip setAccessibilityLabel:hex];
            [chip setAccessibilityValue:@(chip.chosen)];
            chip.target = self;
            chip.action = @selector(chooseChip:);
            [controller.view addSubview:chip];
        }
    }
    NSButton *more = [NSButton buttonWithTitle:XText(@"更多颜色…", @"More Colors…") target:self action:@selector(openColorPanel:)];
    more.frame = NSMakeRect(12, 10, 208, 28);
    [controller.view addSubview:more];
    _palettePopover = [NSPopover new];
    _palettePopover.delegate = self;
    _palettePopover.behavior = NSPopoverBehaviorTransient;
    _palettePopover.contentViewController = controller;
    [_palettePopover showRelativeToRect:well.bounds ofView:well preferredEdge:NSRectEdgeMinY];
}
- (void)popoverDidClose:(NSNotification *)note {
    if (note.object == _palettePopover) {
        _palettePopover = nil;
        _paletteWell = nil;
    }
}
- (void)chooseChip:(PaletteChip *)chip {
    NSColorWell *well = _paletteWell;
    well.color = chip.swatch;
    [well sendAction:well.action to:well.target];
    [_palettePopover close];
}
- (void)openColorPanel:(id)sender {
    NSColorWell *well = _paletteWell;
    [_palettePopover close];
    [well activate:YES];
    [NSColorPanel.sharedColorPanel orderFront:nil];
}
- (NSSet *)installedMonospaceFamilies {
    // Filter font descriptors, without instantiating every installed font face.
    NSDictionary *match = @{
        (__bridge NSString *)
        kCTFontTraitsAttribute : @{(__bridge NSString *)kCTFontSymbolicTrait : @(kCTFontMonoSpaceTrait)}
    };
    CTFontDescriptorRef query = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)match);
    NSSet *required = [NSSet setWithObject:(__bridge NSString *)kCTFontTraitsAttribute];
    NSArray *matches =
        CFBridgingRelease(CTFontDescriptorCreateMatchingFontDescriptors(query, (__bridge CFSetRef)required));
    CFRelease(query);
    NSMutableSet *unique = [NSMutableSet set];
    for (id desc in matches) {
        NSString *family = CFBridgingRelease(
            CTFontDescriptorCopyAttribute((__bridge CTFontDescriptorRef)desc, kCTFontFamilyNameAttribute));
        if (family)
            [unique addObject:family];
    }
    return unique;
}
- (void)fontsChanged:(NSNotification *)notification {
    _fontsLoaded = NO;
    [self selectFont];
}
- (void)reloadFonts:(NSNotification *)notification {
    if (_fontsLoaded)
        return;
    _fontsLoaded = YES;
    NSSet *installed = [self installedMonospaceFamilies];
    [_fonts removeAllItems];
    [_fonts addItemWithTitle:XText(@"系统等宽字体", @"System Monospace")];
    _fonts.lastItem.representedObject = @"System Mono";
    if ([installed containsObject:RecommendedFamily]) {
        [_fonts addItemWithTitle:[RecommendedFamily
                                     stringByAppendingString:XText(@"（推荐）", @" (Recommended)")]];
        _fonts.lastItem.representedObject = RecommendedFamily;
    } else {
        [_fonts addItemWithTitle:XText(@"MesloLGS Nerd Font Mono（推荐）· 官方下载…",
                                       @"MesloLGS Nerd Font Mono (Recommended) · Download…")];
        _fonts.lastItem.toolTip = MesloDownload;
        _fonts.lastItem.target = self;
        _fonts.lastItem.action = @selector(downloadMeslo:);
    }
    for (NSString *family in
         [installed.allObjects sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
        if ([family isEqual:RecommendedFamily])
            continue;
        [_fonts addItemWithTitle:family];
        _fonts.lastItem.representedObject = family;
    }
    [self selectFont];
}
- (void)selectFont {
    if (!_fontsLoaded) {
        NSString *family = _config.values[@"font"][@"family"];
        if (![_fonts.selectedItem.representedObject isEqual:family]) {
            [_fonts removeAllItems];
            NSString *title =
                [family isEqual:@"System Mono"] ? XText(@"系统等宽字体", @"System Monospace") : family;
            if ([family isEqual:RecommendedFamily])
                title = [title stringByAppendingString:XText(@"（推荐）", @" (Recommended)")];
            [_fonts addItemWithTitle:title];
            _fonts.lastItem.representedObject = family;
        }
        return;
    }
    NSInteger i = [_fonts indexOfItemWithRepresentedObject:_config.values[@"font"][@"family"]];
    [_fonts selectItemAtIndex:i < 0 ? 0 : i];
}
- (void)downloadMeslo:(id)sender {
    [self selectFont];
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:MesloDownload]];
}
- (void)selectAppIcon:(IconChoiceButton *)button {
    [_config setValueAt:@[ @"appIcon" ] value:button.identifier];
}
- (void)buildAppIconChoices {
    [self group:XText(@"应用图标", @"App icon")];
    NSStackView *choices = [NSStackView new];
    choices.spacing = 4;
    choices.distribution = NSStackViewDistributionFillEqually;
    choices.edgeInsets = NSEdgeInsetsMake(4, 4, 4, 4);
    choices.wantsLayer = YES;
    choices.layer.cornerRadius = 13;
    choices.layer.backgroundColor = [NSColor colorWithSRGBRed:.35 green:.39 blue:.43 alpha:.08].CGColor;
    [choices setAccessibilityRole:NSAccessibilityRadioGroupRole];
    [choices setAccessibilityLabel:XText(@"应用图标", @"App icon")];
    for (NSString *style in @[@"cursor-cat", @"classic"]) {
        NSString *name = [style isEqual:@"cursor-cat"] ? XText(@"幻彩光标猫", @"Prism Cursor Cat") : XText(@"经典", @"Classic");
        IconChoiceButton *button = [IconChoiceButton buttonWithTitle:name target:self action:@selector(selectAppIcon:)];
        [button setButtonType:NSButtonTypeRadio];
        button.identifier = style;
        button.bordered = NO;
        button.focusRingType = NSFocusRingTypeNone;
        BOOL classic = [style isEqual:@"classic"];
        button.image = [NSBundle.mainBundle imageForResource:classic ? @"ClassicPreview" : @"CursorCatPreview"];
        if (classic) button.image.template = YES;
        [button setAccessibilityElement:YES];
        [button setAccessibilityRole:NSAccessibilityRadioButtonRole];
        [button setAccessibilityLabel:name];
        [button.heightAnchor constraintEqualToConstant:78].active = YES;
        [choices addArrangedSubview:button];
        [self indexSetting:name view:button keys:@[@"appIcon", style]];
    }
    _iconChoices = choices.arrangedSubviews;
    [_content addArrangedSubview:choices];
    [choices.widthAnchor constraintEqualToAnchor:_content.widthAnchor].active = YES;
}
- (void)buildAppearance {
    [self addSample];
    [self buildAppIconChoices];
    [self group:XText(@"文字", @"Typography")];
    _fonts = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self bind:_fonts key:@"font.family"];
    [self row:XText(@"等宽字体", @"Font family") view:_fonts];
    NSLayoutConstraint *fontWidth = [_fonts.widthAnchor constraintEqualToConstant:275];
    fontWidth.priority = NSLayoutPriorityDefaultHigh - 1;
    fontWidth.active = YES;
    [self selectFont];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(reloadFonts:)
                                               name:NSPopUpButtonWillPopUpNotification
                                             object:_fonts];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(fontsChanged:)
                                               name:NSFontSetChangedNotification
                                             object:nil];
    NSMutableArray *sizes = [NSMutableArray array];
    for (int i = 9; i <= 36; i++)
        [sizes addObject:@(i).stringValue];
    [self popup:@"font.size" label:XText(@"字号（pt）", @"Font size (pt)") names:sizes values:sizes];
    [self group:XText(@"窗口", @"Window")];
    NSSlider *slider = [NSSlider sliderWithValue:.94 minValue:0 maxValue:1 target:nil action:NULL];
    slider.continuous = YES;
    [slider.widthAnchor constraintEqualToConstant:200].active = YES;
    [self bind:slider key:@"opacity"];
    _opacityLabel = [NSTextField labelWithString:@""];
    [self row:XText(@"背景不透明度", @"Background opacity")
         view:[NSStackView stackViewWithViews:@[ slider, _opacityLabel ]]];
    [self popup:@"appearance"
          label:XText(@"主题", @"Theme")
          names:@[ XText(@"跟随系统", @"System Default"), XText(@"浅色", @"Light"), XText(@"深色", @"Dark") ]
         values:@[ @"system", @"light", @"dark" ]];
    NSButton *choose = [NSButton buttonWithTitle:XText(@"选择图片…", @"Choose Image…")
                                          target:self
                                          action:@selector(choosePhoto:)];
    _removePhoto = [NSButton buttonWithTitle:XText(@"移除", @"Remove")
                                      target:self
                                      action:@selector(removePhoto:)];
    _photoName = [NSTextField labelWithString:@""];
    _photoName.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _photoName.textColor = NSColor.secondaryLabelColor;
    [_photoName.widthAnchor constraintLessThanOrEqualToConstant:115].active = YES;
    NSStackView *photoActions = [NSStackView stackViewWithViews:@[ choose, _removePhoto, _photoName ]];
    photoActions.identifier = @"backgroundImagePath";
    [self row:XText(@"背景图片", @"Background image") view:photoActions];
    NSSlider *strength = [NSSlider sliderWithValue:.22 minValue:0 maxValue:1 target:nil action:NULL];
    [strength.widthAnchor constraintEqualToConstant:200].active = YES;
    [self bind:strength key:@"backgroundImageOpacity"];
    _photoPercent = [NSTextField labelWithString:@""];
    [self row:XText(@"图片强度", @"Image opacity")
         view:[NSStackView stackViewWithViews:@[ strength, _photoPercent ]]];
    [self group:XText(@"输入光标", @"Text cursor")];
    [self popup:@"cursor.shape"
          label:XText(@"光标", @"Cursor")
          names:@[ XText(@"方块", @"Block"), XText(@"竖线", @"Bar"), XText(@"下划线", @"Underline") ]
         values:@[ @"block", @"bar", @"underline" ]];
    _cursorHex = [HexField textFieldWithString:@""];
    ((SettingsWindow *)self.window).hexField = _cursorHex;
    _cursorHex.bordered = NO;
    _cursorHex.bezeled = NO;
    _cursorHex.drawsBackground = NO;
    _cursorHex.focusRingType = NSFocusRingTypeNone;
    _cursorHex.alignment = NSTextAlignmentCenter;
    _cursorHex.font = [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular];
    _cursorHex.placeholderString = @"#RRGGBB";
    _cursorHex.target = self;
    _cursorHex.action = @selector(saveCursorHex:);
    [_cursorHex setAccessibilityLabel:XText(@"自定义光标色值", @"Custom cursor hex color")];
    [_cursorHex.widthAnchor constraintEqualToConstant:120].active = YES;
    [_cursorHex.heightAnchor constraintEqualToConstant:28].active = YES;
    [self row:XText(@"光标颜色", @"Cursor color")
         view:[NSStackView stackViewWithViews:@[ [self well:@"cursor.color"], _cursorHex ]]];
    [self switchRow:XText(@"跟随强调色", @"Use accent color") key:@"cursor.follow"];
    [self switchRow:XText(@"光标闪烁", @"Blink cursor") key:@"cursor.blink"];
}
- (void)buildColors {
    [self group:XText(@"主题预设", @"Theme preset")];
    _preset = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _preset.target = self;
    _preset.identifier = @"theme.preset";
    _preset.action = @selector(selectPreset:);
    [self row:XText(@"配色方案", @"Color scheme") view:_preset];
    [self group:XText(@"界面颜色", @"Interface colors")];
    for (NSArray *pair in @[
             @[ XText(@"背景", @"Background"), @"background" ],
             @[ XText(@"正文", @"Foreground"), @"foreground" ], @[ XText(@"强调色", @"Accent"), @"accent" ]
         ]) {
        NSTextField *hex = [NSTextField labelWithString:@""];
        hex.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
        hex.textColor = NSColor.secondaryLabelColor;
        _hexValues[pair[1]] = hex;
        NSColorWell *swatch = [self well:[@"theme." stringByAppendingString:pair[1]]];
        [swatch setAccessibilityLabel:pair[0]];
        [self row:pair[0] view:[NSStackView stackViewWithViews:@[ hex, swatch ]]];
    }
    [self group:XText(@"ANSI 调色板", @"ANSI palette")];
    for (int base = 0; base < 16; base += 8) {
        NSMutableArray *wells = [NSMutableArray array];
        for (int i = base; i < base + 8; i++) {
            NSColorWell *well = [self well:[NSString stringWithFormat:@"ansi.%d", i]];
            well.toolTip = [NSString stringWithFormat:@"ANSI %d", i];
            [well setAccessibilityLabel:well.toolTip];
            [wells addObject:well];
        }
        NSStackView *strip = [NSStackView stackViewWithViews:wells];
        strip.spacing = 3;
        [self row:base ? @"ANSI 8–15" : @"ANSI 0–7" view:strip];
    }
}
- (void)buildAbout {
    [self group:@"xst"];
    NSStackView *about = _content;
    _aboutLogo = [NSImageView imageViewWithImage:XAppIcon(_config.values[@"appIcon"], 72)];
    [_aboutLogo setAccessibilityLabel:XText(@"xst 应用图标", @"xst app icon")];
    NSStackView *details = [NSStackView new];
    details.orientation = NSUserInterfaceLayoutOrientationVertical;
    details.alignment = NSLayoutAttributeLeading;
    details.spacing = _content.spacing;
    NSStackView *row = [NSStackView stackViewWithViews:@[_aboutLogo, details]];
    row.spacing = 16;
    [_content addArrangedSubview:row];
    _content = details;
    NSString *version = XAppVersion();
    _checkUpdates = [NSButton buttonWithTitle:XText(@"检查更新", @"Check for Updates")
                                      target:NSApp.delegate action:@selector(updates:)];
    [self row:XText(@"版本", @"Version")
         view:[NSStackView stackViewWithViews:@[ [NSTextField labelWithString:version], _checkUpdates ]]];
    NSButton *github = [NSButton buttonWithTitle:@"GitHub" target:self action:@selector(openRepository:)];
    [self row:XText(@"项目仓库", @"Repository") view:github];
    [github setAccessibilityLabel:XText(@"在 GitHub 上打开 xst 仓库", @"Open xst on GitHub")];
    _updateStatus = [NSTextField wrappingLabelWithString:@""];
    _updateStatus.selectable = YES;
    _updateStatus.hidden = YES;
    [about addArrangedSubview:_updateStatus];
    [_updateStatus.widthAnchor constraintEqualToAnchor:about.widthAnchor].active = YES;
    _viewUpdate = [NSButton buttonWithTitle:XText(@"查看更新…", @"View Update…")
                                     target:NSApp.delegate action:NSSelectorFromString(@"viewUpdate:")];
    _viewUpdate.hidden = YES;
    [about addArrangedSubview:_viewUpdate];
}
- (void)showUpdateStatus:(NSString *)message checking:(BOOL)checking canView:(BOOL)canView {
    [self loadPage:SettingsPageAbout];
    _checkUpdates.enabled = !checking;
    _updateStatus.stringValue = message ?: @"";
    _updateStatus.hidden = !message.length;
    _viewUpdate.hidden = !canView || checking;
    if (self.selectedPage == SettingsPageAbout) [self resizeDocument:nil];
}
- (void)openRepository:(id)sender {
    XOpenProjectRepository();
}
- (void)buildRemoteHosts {
    [self group:XText(@"已保存的主机", @"Saved hosts")];
    _remoteHosts = [[RemoteHostsView alloc] initWithConfig:_config];
    __weak Settings *weak = self;
    _remoteHosts.connect = ^(NSString *identifier) {
        void (^connect)(NSString *) = weak.connectRemoteHost;
        if (connect) connect(identifier);
    };
    [_content addArrangedSubview:_remoteHosts];
    [_remoteHosts.widthAnchor constraintEqualToAnchor:_content.widthAnchor].active = YES;
    [self indexSetting:_remoteHosts.addButton.title view:_remoteHosts.addButton keys:@[@"remoteHosts", @"SSH", @"SFTP"]];
}
- (void)refreshRemoteHosts {
    if (![_remoteHosts refresh]) return;
    [_searchIndex filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SettingsSearchItem *item, NSDictionary *bindings) {
        return item.page != SettingsPageRemoteHosts || item.view == self->_remoteHosts.addButton;
    }]];
    NSString *location = _navButtons[SettingsPageRemoteHosts].title;
    for (NSButton *button in _remoteHosts.hostButtons) {
        SettingsSearchItem *item = [SettingsSearchItem new];
        item.page = SettingsPageRemoteHosts;
        item.title = button.title;
        item.view = button;
        item.location = location;
        item.searchable = [NSString stringWithFormat:@"%@ %@ %@ SSH", button.title, button.toolTip, location];
        [_searchIndex addObject:item];
    }
    if (self.selectedPage == SettingsPageRemoteHosts) [self resizeDocument:nil];
    if (_settingsSearch.stringValue.length && _loadedPages.count == _pages.count) [self updateSearch:nil];
}
- (void)buildTerminal {
    [self group:XText(@"通用", @"General")];
    [self popup:@"language"
          label:XText(@"界面语言", @"Language")
          names:@[ @"简体中文", @"English" ]
         values:@[ @"zh-Hans", @"en" ]];
    [self switchRow:XText(@"显示菜单栏图标", @"Show menu bar icon") key:@"menuBarExtra"];
    NSPopUpButton *completion = [self popup:@"commandCompletionAlert"
        label:XText(@"命令完成提醒", @"Command alerts")
        names:@[ XText(@"关闭", @"Off"), XText(@"仅视觉提醒", @"Visual only"),
                 XText(@"视觉提醒和系统声音", @"Visual and system sound") ]
        values:@[ @"off", @"visual", @"sound" ]];
    completion.toolTip = XText(@"切到其他标签、窗口或应用后，运行至少 10 秒的命令结束时提醒。",
                               @"Get an alert if a command runs for at least 10 seconds and finishes while you're in another tab, window, or app.");
    [completion setAccessibilityHelp:completion.toolTip];
    NSArray *shells = XShells();
    [self popup:@"shell"
          label:XText(@"登录 shell", @"Login shell")
          names:[@[ XText(@"跟随系统", @"System Default") ] arrayByAddingObjectsFromArray:shells]
         values:[@[ @"" ] arrayByAddingObjectsFromArray:shells]];
    NSTextField *hint = [NSTextField
        labelWithString:XText(@"更换 shell 后，新建窗口时生效。", @"Shell changes apply to new windows.")];
    hint.textColor = NSColor.secondaryLabelColor;
    hint.font = [NSFont systemFontOfSize:12];
    [self row:@"" view:hint];
    [self group:XText(@"配置文件", @"Configuration file")];
    NSTextField *path = [NSTextField wrappingLabelWithString:_config.fileURL.path];
    path.selectable = YES;
    path.toolTip = _config.fileURL.path;
    path.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    [_content addArrangedSubview:path];
    [path.widthAnchor constraintEqualToAnchor:_content.widthAnchor].active = YES;
    NSButton *open = [NSButton buttonWithTitle:XText(@"打开配置文件…", @"Open Config File…")
                                        target:_config
                                        action:@selector(openFile)];
    NSButton *folder = [NSButton buttonWithTitle:XText(@"打开所在目录", @"Show in Finder")
                                          target:_config
                                          action:@selector(openDirectory)];
    open.image = [NSImage imageWithSystemSymbolName:@"doc.text" accessibilityDescription:nil];
    folder.image = [NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil];
    open.imagePosition = NSImageLeading;
    folder.imagePosition = NSImageLeading;
    NSStackView *actions = [NSStackView stackViewWithViews:@[ open, folder ]];
    actions.spacing = 10;
    [_content setCustomSpacing:12 afterView:path];
    [_content addArrangedSubview:actions];
    [self indexSetting:open.title view:open keys:@[@"config.json"]];
    [self indexSetting:folder.title view:folder keys:@[]];
}
- (instancetype)initWithConfig:(Config *)cfg {
    return [self initWithConfig:cfg page:SettingsPageAppearance];
}
- (instancetype)initWithConfig:(Config *)cfg page:(SettingsPage)page {
    NSWindow *w = [[SettingsWindow alloc] initWithContentRect:NSMakeRect(0, 0, 776, 560)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                        NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    if (!(self = [super initWithWindow:w]))
        return nil;
    _config = cfg;
    _controls = [NSMutableArray array];
    w.contentMinSize = NSMakeSize(736, 375);
    w.collectionBehavior |= NSWindowCollectionBehaviorFullScreenNone;
    w.title = XText(@"xst 设置", @"xst Settings");
    [w center];
    _groupSurfaces = [NSMutableArray array];
    w.titlebarAppearsTransparent = YES;
    w.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    _hexValues = [NSMutableDictionary dictionary];
    _sections = [NSMutableArray array];
    _loadedPages = [NSMutableIndexSet indexSet];
    _pages = [NSMutableArray array];
    _navButtons = [NSMutableArray array];
    NSView *rail = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 174, 560)];
    _rail = rail;
    _preferredSidebarWidth = NSWidth(rail.frame);
    rail.autoresizingMask = NSViewHeightSizable;
    [w.contentView addSubview:rail];
    _sidebarLogo = [NSImageView new];
    _sidebarLogo.contentTintColor = NSColor.labelColor;
    _sidebarLogo.imageScaling = NSImageScaleProportionallyUpOrDown;
    _sidebarLogo.frame = NSMakeRect(24, 504, 26, 26);
    _sidebarLogo.autoresizingMask = NSViewMinYMargin;
    [rail addSubview:_sidebarLogo];
    NSTextField *brand = [NSTextField labelWithString:@"xst"];
    brand.font = [NSFont systemFontOfSize:20 weight:NSFontWeightSemibold];
    [brand sizeToFit];
    [brand setFrameOrigin:NSMakePoint(59, round(NSMidY(_sidebarLogo.frame) - NSHeight(brand.frame) / 2))];
    brand.autoresizingMask = NSViewMinYMargin;
    [rail addSubview:brand];
    _navigation = [NSStackView new];
    _navigation.orientation = NSUserInterfaceLayoutOrientationVertical;
    _navigation.spacing = 5;
    _navigation.translatesAutoresizingMaskIntoConstraints = NO;
    [rail addSubview:_navigation];
    [NSLayoutConstraint activateConstraints:@[
        [_navigation.topAnchor constraintEqualToAnchor:rail.topAnchor constant:111],
        [_navigation.leadingAnchor constraintEqualToAnchor:rail.leadingAnchor constant:12],
        [_navigation.trailingAnchor constraintEqualToAnchor:rail.trailingAnchor constant:-12]
    ]];
    _scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(174, 30, 602, 530)];
    _scroll.autoresizingMask = NSViewHeightSizable | NSViewWidthSizable;
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = YES;
    _scroll.autohidesScrollers = YES;
    _scroll.scrollerStyle = NSScrollerStyleOverlay;
    _canvas = [[SettingsDocument alloc] initWithFrame:_scroll.bounds];
    _scroll.documentView = _canvas;
    [w.contentView addSubview:_scroll];
    [self installSearchInRail:rail];
    [self addPage:XText(@"外观", @"Appearance") symbol:@"circle.lefthalf.filled"];
    [self addPage:XText(@"配色", @"Colors") symbol:@"swatchpalette"];
    [self addPage:XText(@"终端", @"Terminal") symbol:@"terminal"];
    [self addPage:XText(@"快捷键", @"Shortcuts") symbol:@"keyboard"];
    [self addPage:XText(@"远程主机", @"Remote Hosts") symbol:@"server.rack"];
    [self addPage:XText(@"关于", @"About") symbol:@"info.circle"];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(windowLostFocus:)
                                               name:NSWindowDidResignKeyNotification
                                             object:w];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resizeDocument:)
                                               name:NSWindowDidResizeNotification object:w];
    _status = [NSTextField wrappingLabelWithString:@""];
    _status.frame = NSMakeRect(192, 3, 488, 30);
    _status.autoresizingMask = NSViewWidthSizable;
    _status.textColor = NSColor.systemRedColor;
    [w.contentView addSubview:_status];
    _divider = [SidebarDivider new];
    __weak Settings *weakPanel = self;
    _divider.resizeSidebar = ^(CGFloat width) {
        Settings *panel = weakPanel;
        if (!panel) return;
        panel->_preferredSidebarWidth = [panel constrainedSidebarWidth:width];
        [panel resizeDocument:nil];
    };
    [w.contentView addSubview:_divider];
    [NSApp addObserver:self forKeyPath:@"effectiveAppearance" options:0 context:&SettingsAppearanceContext];
    self.selectedPage = page >= SettingsPageAppearance && page < SettingsPageCount ? page : SettingsPageAppearance;
    return self;
}
- (NSArray *)path:(NSString *)key {
    NSArray *p = [key componentsSeparatedByString:@"."];
    if ([p[0] isEqual:@"theme"])
        return @[ _config.themeName, p[1] ];
    if ([p[0] isEqual:@"ansi"])
        return @[ _config.themeName, @"ansi" ];
    if ([key isEqual:@"cursor.follow"])
        return @[ @"cursor", @"color" ];
    return p;
}
- (void)edit:(NSControl *)sender {
    NSString *key = sender.identifier;
    NSArray *path = [self path:key];
    id value;
    if ([sender isKindOfClass:NSPopUpButton.class]) {
        value = ((NSPopUpButton *)sender).selectedItem.representedObject;
        if (sender == _fonts && !value) {
            [self downloadMeslo:sender];
            return;
        }
        if ([key isEqual:@"font.size"])
            value = @([value integerValue]);
    } else if ([sender isKindOfClass:NSColorWell.class]) {
        value = XHex(((NSColorWell *)sender).color);
        if ([key hasPrefix:@"ansi."]) {
            NSMutableArray *colors = [_config.colors[@"ansi"] mutableCopy];
            colors[[key.pathExtension integerValue]] = value;
            value = colors;
        }
    } else if ([key isEqual:@"cursor.follow"])
        value = ((NSSwitch *)sender).state == NSControlStateValueOn ? @"accent" : _config.colors[@"accent"];
    else if ([sender isKindOfClass:NSSwitch.class])
        value = ((NSSwitch *)sender).state == NSControlStateValueOn ? @YES : @NO;
    else
        value = @(round(sender.doubleValue * 100) / 100);
    [_config setValueAt:path value:value];
}
- (void)choosePhoto:(id)sender {
    NSOpenPanel *picker = [NSOpenPanel openPanel];
    picker.allowedContentTypes = @[ UTTypeImage ];
    picker.canChooseFiles = YES;
    picker.canChooseDirectories = NO;
    picker.allowsMultipleSelection = NO;
    [picker beginSheetModalForWindow:self.window
                   completionHandler:^(NSModalResponse r) {
                       if (r == NSModalResponseOK)
                           [self->_config setValueAt:@[ @"backgroundImagePath" ] value:picker.URL.path];
                   }];
}
- (void)removePhoto:(id)sender {
    [_config setValueAt:@[ @"backgroundImagePath" ] value:@""];
}
- (void)saveCursorHex:(NSTextField *)field {
    NSString *hex =
        [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            .uppercaseString;
    if ([hex hasPrefix:@"#"])
        hex = [hex substringFromIndex:1];
    if (hex.length != 6 ||
        [hex rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEF"]
                                         invertedSet]]
                .location != NSNotFound) {
        _status.stringValue =
            XText(@"请输入六位色值，例如 #95D9C2。", @"Enter a six-digit hex color, such as #95D9C2.");
        NSBeep();
        return;
    }
    field.stringValue = [@"#" stringByAppendingString:hex];
    [_config setValueAt:@[ @"cursor", @"color" ] value:field.stringValue];
}
- (void)selectPreset:(NSPopUpButton *)sender {
    [_config setValueAt:@[ _config.themeName, @"preset" ] value:sender.selectedItem.representedObject];
}
- (void)refresh {
    [self refreshRemoteHosts];
    NSString *style = _config.values[@"appIcon"];
    if (![_shownAppIcon isEqual:style]) {
        _shownAppIcon = [style copy];
        _sidebarLogo.image = XMenuIcon(style);
        if (_aboutLogo) _aboutLogo.image = XAppIcon(style, 72);
    }
    for (IconChoiceButton *choice in _iconChoices) {
        choice.state = [choice.identifier isEqual:style] ? NSControlStateValueOn : NSControlStateValueOff;
        [choice setAccessibilityValue:@(choice.state)];
    }
    NSDictionary *colors = _config.colors;
    NSColor *ground = XColor(colors[@"background"]);
    CGFloat brightness = .2126 * ground.redComponent + .7152 * ground.greenComponent + .0722 * ground.blueComponent;
    BOOL dark = brightness < .48;
    self.window.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    self.window.backgroundColor = ground;
    NSColor *raised = [ground blendedColorWithFraction:dark ? .065 : .045
                                               ofColor:dark ? NSColor.whiteColor : NSColor.blackColor];
    for (NSBox *group in _groupSurfaces) group.fillColor = raised;
    NSString *mode = _config.themeName;
    if (_preset && ![_presetMode isEqual:mode]) {
        _presetMode = [mode copy];
        [_preset removeAllItems];
        [_preset addItemWithTitle:XText(@"自定义", @"Custom")];
        _preset.lastItem.representedObject = @"";
        for (NSString *name in
             [XThemePresets(mode).allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
            [_preset addItemWithTitle:name];
            _preset.lastItem.representedObject = name;
        }
    }
    [_preset
        selectItemAtIndex:[_preset indexOfItemWithRepresentedObject:_config.values[mode][@"preset"] ?: @""]];
    for (NSControl *c in _controls) {
        NSString *key = c.identifier;
        if ([c isKindOfClass:NSSlider.class])
            ((NSSlider *)c).trackFillColor = XColor(_config.colors[@"accent"]);
        id value = _config.values;
        for (NSString *k in [self path:key])
            value = value[k];
        if ([key hasPrefix:@"theme."])
            value = _config.colors[key.pathExtension];
        if ([key hasPrefix:@"ansi."])
            value = _config.colors[@"ansi"];
        if ([key isEqual:@"backgroundImageOpacity"]) {
            value = value ?: @.22;
            c.enabled = [_config.values[@"backgroundImagePath"] length] > 0;
        }
        if ([c isKindOfClass:NSPopUpButton.class]) {
            NSPopUpButton *p = (id)c;
            if ([key isEqual:@"font.size"])
                value = [value stringValue];
            if (p == _fonts)
                [self selectFont];
            else
                [p selectItemAtIndex:[p indexOfItemWithRepresentedObject:value]];
        } else if ([c isKindOfClass:NSColorWell.class]) {
            if ([key hasPrefix:@"ansi."])
                value = value[[key.pathExtension integerValue]];
            if ([value isEqual:@"accent"])
                value = _config.colors[@"accent"];
            ((NSColorWell *)c).color = XColor(value);
        } else if ([c isKindOfClass:NSSwitch.class]) {
            BOOL on = [key isEqual:@"cursor.follow"] ? [value isEqual:@"accent"] : [value boolValue];
            ((NSSwitch *)c).state = on ? NSControlStateValueOn : NSControlStateValueOff;
        } else
            c.doubleValue = [value doubleValue];
    }
    NSString *cursor = _config.values[@"cursor"][@"color"];
    if (!_cursorHex.currentEditor)
        _cursorHex.stringValue = [cursor isEqual:@"accent"] ? _config.colors[@"accent"] : cursor;
    _opacityLabel.stringValue =
        [NSString stringWithFormat:@"%.0f%%", [_config.values[@"opacity"] doubleValue] * 100];
    for (NSString *key in _hexValues)
        _hexValues[key].stringValue = _config.colors[key];
    NSString *photo = _config.values[@"backgroundImagePath"] ?: @"";
    _photoName.stringValue = photo.lastPathComponent ?: @"";
    _photoName.toolTip = photo;
    _removePhoto.enabled = photo.length > 0;
    _sampleBox.strength = [(_config.values[@"backgroundImageOpacity"] ?: @.22) doubleValue];
    _photoPercent.stringValue = [NSString stringWithFormat:@"%.0f%%", 100 * _sampleBox.strength];
    __weak Settings *weak = self;
    [_sampleBox.photo loadPath:photo
                    pixelLimit:640
                       changed:^{
                           Settings *s = weak;
                           if (s) {
                               [s->_sampleBox setNeedsDisplay:YES];
                               if (s->_sampleBox.photo.unavailable)
                                   s->_photoName.stringValue = XText(@"图片不可用", @"Image unavailable");
                           }
                       }];
    if (_sampleBox.photo.unavailable)
        _photoName.stringValue = XText(@"图片不可用", @"Image unavailable");
    [_sampleBox setNeedsDisplay:YES];
    if (_sample) [self updateSample];
    for (NSArray *cmd in (_keyButtons ? XShortcutCommands() : nil)) {
        if ([_recording isEqual:cmd[1]]) continue;
        NSButton *button = _keyButtons[cmd[1]];
        NSString *keys = XKeyLabel(XBinding(cmd, _config.values[@"shortcuts"]));
        button.attributedTitle = [[NSAttributedString alloc] initWithString:keys attributes:@{
            NSFontAttributeName : button.font, NSKernAttributeName : @2, NSForegroundColorAttributeName : NSColor.labelColor
        }];
    }
    if (!_recording)
        _status.stringValue = _config.errorMessage ?: @"";
}
@end
