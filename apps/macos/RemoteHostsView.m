#import "InterfaceFont.h"
#import "CapsuleField.h"
#import "RemoteHostsView.h"
#import "Language.h"
#import "SSHPassword.h"

// The server summary is one keyboard and pointer target. The trailing menu is separate.
@interface HostButton : NSButton
@property(nonatomic, copy) NSString *endpoint;
@end
@implementation HostButton {
    BOOL _hover;
    NSTrackingArea *_pointerArea;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (!_pointerArea) {
        _pointerArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingActiveInKeyWindow | NSTrackingMouseEnteredAndExited | NSTrackingInVisibleRect
            owner:self userInfo:nil];
        [self addTrackingArea:_pointerArea];
    }
}
- (void)mouseEntered:(NSEvent *)event { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { _hover = NO; self.needsDisplay = YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { self.needsDisplay = YES; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { self.needsDisplay = YES; return [super resignFirstResponder]; }
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    BOOL focused = self.window.keyWindow && self.window.firstResponder == self;
    BOOL add = !self.endpoint && !self.image;
    CGFloat alpha = self.highlighted ? .19 : focused ? .15 : _hover ? (add ? .12 : .075) : add ? .08 : 0;
    if (alpha) {
        [[NSColor.labelColor colorWithAlphaComponent:alpha] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:8 yRadius:8] fill];
    }
    CGFloat mid = NSMidY(self.bounds);
    if (self.image) {
        NSImage *symbol = [self.image imageWithSymbolConfiguration:
            [NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.labelColor]]];
        CGFloat factor = 18 / MAX(1, MAX(symbol.size.width, symbol.size.height));
        NSSize size = NSMakeSize(symbol.size.width * factor, symbol.size.height * factor);
        [symbol drawInRect:NSMakeRect(18 - size.width / 2, mid - size.height / 2, size.width, size.height)
                  fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
    if (!self.title.length) return;
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    style.alignment = add ? NSTextAlignmentCenter : NSTextAlignmentLeft;
    CGFloat left = add ? 6 : 40, width = MAX(0, NSWidth(self.bounds) - left - 6);
    BOOL detail = self.endpoint.length && ![self.endpoint isEqual:self.title];
    NSFont *font = XInterfaceFont(add ? 13 : 14, add ? NSFontWeightRegular : NSFontWeightSemibold);
    [self.title drawInRect:NSMakeRect(left, mid - (detail ? 20 : 10), width, 21)
            withAttributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:NSColor.labelColor,
                             NSParagraphStyleAttributeName:style}];
    if (detail)
        [self.endpoint drawInRect:NSMakeRect(left, mid + 2, width, 18)
                  withAttributes:@{NSFontAttributeName:XInterfaceFont(12, NSFontWeightRegular),
                                   NSForegroundColorAttributeName:[NSColor.labelColor colorWithAlphaComponent:.76],
                                   NSParagraphStyleAttributeName:style}];
}
@end

@interface RemoteHostsView () <NSTextFieldDelegate>
@end
@implementation RemoteHostsView {
    Config *_config;
    NSStackView *_list;
    NSArray<NSDictionary *> *_profiles;
    NSAlert *_editor;
    NSDictionary *_original;
    NSDictionary<NSString *, NSTextField *> *_fields;
    NSString *_editorID;
    NSTextField *_validation, *_credentialLabel, *_storageNote;
    NSPopUpButton *_method;
    NSButton *_chooseKey;
    NSBox *_passwordWell;
    NSSecureTextField *_password;
}
- (instancetype)initWithConfig:(Config *)config {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _config = config;
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.alignment = NSLayoutAttributeLeading;
    self.spacing = 8;
    _addButton = [HostButton buttonWithTitle:XText(@"添加主机", @"Add Host") target:self action:@selector(add:)];
    _addButton.bordered = NO;
    _addButton.focusRingType = NSFocusRingTypeNone;
    _addButton.font = XInterfaceFont(13, NSFontWeightRegular);
    [_addButton.heightAnchor constraintEqualToConstant:32].active = YES;
    [_addButton.widthAnchor constraintEqualToConstant:ceil([_addButton.title sizeWithAttributes:
        @{NSFontAttributeName:_addButton.font}].width) + 28].active = YES;
    [self addArrangedSubview:_addButton];
    _list = [NSStackView new];
    _list.orientation = NSUserInterfaceLayoutOrientationVertical;
    _list.alignment = NSLayoutAttributeLeading;
    _list.spacing = 8;
    [self addArrangedSubview:_list];
    [_list.widthAnchor constraintEqualToAnchor:self.widthAnchor].active = YES;
    return self;
}
- (void)showActions:(NSButton *)sender {
    [sender.menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(sender.bounds)) inView:sender];
}
- (NSButton *)actionsForProfile:(NSDictionary *)profile {
    NSButton *more = [HostButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:nil]
                                         target:self action:@selector(showActions:)];
    more.bordered = NO;
    more.focusRingType = NSFocusRingTypeNone;
    more.toolTip = XText(@"更多操作", @"More Actions");
    [more setAccessibilityLabel:[NSString stringWithFormat:XText(@"更多操作 %@", @"More actions for %@"), profile[@"name"]]];
    [more.widthAnchor constraintEqualToConstant:36].active = YES;
    [more.heightAnchor constraintEqualToConstant:36].active = YES;
    NSMenu *menu = [NSMenu new];
    XStyleMenu(menu);
    [menu addItemWithTitle:XText(@"编辑", @"Edit") action:@selector(edit:) keyEquivalent:@""];
    [menu addItemWithTitle:XText(@"删除", @"Delete") action:@selector(remove:) keyEquivalent:@""];
    for (NSMenuItem *item in menu.itemArray) {
        item.target = self;
        item.identifier = profile[@"id"];
    }
    more.menu = menu;
    return more;
}
- (BOOL)refresh {
    NSArray *profiles = _config.values[@"remoteHosts"] ?: @[];
    if ([_profiles isEqualToArray:profiles]) return NO;
    _profiles = [profiles copy];
    for (NSView *row in _list.arrangedSubviews.copy) {
        [_list removeArrangedSubview:row];
        [row removeFromSuperview];
    }
    NSMutableArray<NSButton *> *buttons = [NSMutableArray arrayWithCapacity:profiles.count];
    for (NSDictionary *p in profiles) {
        NSString *title = p[@"name"], *identifier = p[@"id"];
        NSString *address = XSSHDestination(p);
        if ([p[@"port"] integerValue]) address = [NSString stringWithFormat:@"%@ · %@", address, p[@"port"]];
        HostButton *open = [HostButton buttonWithTitle:title target:self action:@selector(connect:)];
        open.identifier = identifier;
        open.endpoint = address;
        open.image = [NSImage imageWithSystemSymbolName:@"server.rack" accessibilityDescription:nil];
        open.imagePosition = NSImageLeading;
        open.bordered = NO;
        open.focusRingType = NSFocusRingTypeNone;
        open.toolTip = address;
        [open setAccessibilityLabel:[NSString stringWithFormat:XText(@"连接 %@", @"Connect to %@"), title]];
        [open setAccessibilityHelp:address];
        [open setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [open setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSStackView *row = [NSStackView stackViewWithViews:@[open, [self actionsForProfile:p]]];
        row.distribution = NSStackViewDistributionFill;
        row.spacing = 8;
        row.alignment = NSLayoutAttributeCenterY;
        [_list addArrangedSubview:row];
        [open.widthAnchor constraintEqualToAnchor:row.widthAnchor constant:-44].active = YES;
        [open.heightAnchor constraintEqualToConstant:[address isEqual:title] ? 36 : 56].active = YES;
        [row.widthAnchor constraintEqualToAnchor:_list.widthAnchor].active = YES;
        [buttons addObject:open];
    }
    _list.hidden = !buttons.count;
    _hostButtons = [buttons copy];
    return YES;
}
- (NSDictionary *)profile:(NSString *)identifier {
    for (NSDictionary *profile in _config.values[@"remoteHosts"])
        if ([profile[@"id"] isEqual:identifier]) return profile;
    return nil;
}
- (void)connect:(NSButton *)button {
    if (self.connect) self.connect(button.identifier);
}
- (void)add:(id)sender { [self editProfile:nil]; }
- (void)edit:(NSMenuItem *)sender {
    NSDictionary *profile = [self profile:sender.identifier];
    if (profile) [self editProfile:profile];
}
- (void)showError:(NSString *)error {
    NSAlert *alert = [NSAlert new];
    alert.messageText = XText(@"无法保存远程主机", @"Could not save remote hosts");
    alert.informativeText = error;
    [alert addButtonWithTitle:XText(@"好", @"OK")];
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)persist:(NSDictionary *)profile replacing:(NSDictionary *)original password:(NSString *)password {
    [_config reload];
    if (_config.errorMessage) { [self showError:_config.errorMessage]; return; }
    NSMutableArray *all = [_config.values[@"remoteHosts"] mutableCopy] ?: [NSMutableArray array];
    NSUInteger index = original ? [all indexOfObject:original] : all.count;
    if (index == NSNotFound) {
        [self showError:XText(@"此主机配置已更改或移除。请重新打开编辑。", @"This host has changed or was removed. Reopen it to edit.")];
        return;
    }
    // Store a fresh item first. Until the config is committed, the old reference remains usable.
    if (password.length) {
        NSMutableDictionary *updated = [profile mutableCopy];
        updated[@"passwordRef"] = NSUUID.UUID.UUIDString;
        if (!XStoreSSHPassword(updated, password)) {
            [self showError:XText(@"无法将密码保存到钥匙串，请检查钥匙串访问权限。", @"Could not save the password. Check Keychain access.")];
            return;
        }
        profile = updated;
    }
    if (profile) all[index] = profile;
    else [all removeObjectAtIndex:index];
    [_config setValueAt:@[@"remoteHosts"] value:all];
    if (_config.errorMessage || ![_config.values[@"remoteHosts"] isEqual:all]) {
        if (password.length) XDeleteSSHPassword(profile);
        [self showError:_config.errorMessage ?: XText(@"主机配置未保存。", @"Host settings were not saved.")];
        return;
    }
    if (XSSHPasswordAccount(original) && ![XSSHPasswordAccount(original) isEqual:XSSHPasswordAccount(profile)] &&
        !XDeleteSSHPassword(original)) {
        NSAlert *notice = [NSAlert new];
        notice.messageText = XText(@"主机配置已更新", @"Host settings updated");
        notice.informativeText = XText(@"旧密码未能移除，请在钥匙串访问中清理。", @"Remove the old password in Keychain Access.");
        [notice beginSheetModalForWindow:self.window completionHandler:nil];
    }
}
- (void)remove:(NSMenuItem *)sender {
    NSDictionary *profile = [self profile:sender.identifier];
    if (!profile) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:XText(@"移除已保存的主机“%@”？", @"Remove saved host “%@”?"), profile[@"name"]];
    [alert addButtonWithTitle:XText(@"取消", @"Cancel")];
    [alert addButtonWithTitle:XText(@"移除", @"Remove")].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn) [self persist:nil replacing:profile password:nil];
    }];
}
- (void)editProfile:(NSDictionary *)profile {
    if (_editor) return;
    _original = profile;
    _editorID = profile[@"id"] ?: NSUUID.UUID.UUIDString;
    _editor = [NSAlert new];
    _editor.messageText = profile ? XText(@"编辑远程主机", @"Edit Remote Host") : XText(@"添加远程主机", @"Add Remote Host");
    [_editor addButtonWithTitle:XText(@"保存", @"Save")];
    [_editor addButtonWithTitle:XText(@"取消", @"Cancel")];
    NSArray *rows = @[
        @[@"name", XText(@"名称", @"Name"), XText(@"主机名称", @"Display name")],
        @[@"host", XText(@"主机地址", @"Host"), XText(@"主机地址或 SSH 别名", @"Hostname or SSH alias")],
        @[@"user", XText(@"用户名", @"User"), XText(@"使用 SSH 配置", @"Use SSH configuration")],
        @[@"port", XText(@"端口", @"Port"), XText(@"使用 SSH 配置", @"Use SSH configuration")],
        @[@"method", XText(@"认证方式", @"Authentication"), @""],
        @[@"identityFile", XText(@"私钥", @"Identity file"), XText(@"使用 SSH 配置", @"Use SSH configuration")]
    ];
    const CGFloat height = XSTSettingsFieldHeight, gap = 8, footer = 56;
    const CGFloat formHeight = 4 + rows.count * height + (rows.count - 1) * gap + footer;
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 410, formHeight)];
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < rows.count; ++i) {
        NSString *key = rows[i][0], *caption = rows[i][1];
        CGFloat y = footer + (rows.count - 1 - i) * (height + gap);
        NSRect input = NSMakeRect(95, y, 314, height);
        NSTextField *label = [NSTextField labelWithString:caption];
        CGFloat labelHeight = ceil(label.intrinsicContentSize.height);
        label.frame = NSMakeRect(0, NSMidY(input) - labelHeight / 2, 90, labelHeight);
        [form addSubview:label];
        if ([key isEqual:@"method"]) {
            _method = [[NSPopUpButton alloc] initWithFrame:input pullsDown:NO];
            _method.controlSize = NSControlSizeLarge;
            _method.font = XInterfaceFont(13, NSFontWeightRegular);
            [_method addItemsWithTitles:@[XText(@"私钥 / SSH 配置", @"Private key / SSH config"), XText(@"密码", @"Password")]];
            [_method selectItemAtIndex:profile[@"passwordRef"] ? 1 : 0];
            [_method setAccessibilityLabel:caption];
            _method.target = self;
            _method.action = @selector(changeMethod:);
            [form addSubview:_method];
            continue;
        }
        id value = profile[key];
        NSString *text = [value isKindOfClass:NSNumber.class] ? ([value integerValue] ? [value stringValue] : @"") : value;
        NSTextField *field = [XSTCapsuleField fieldWithText:text ?: @""];
        BOOL identity = [key isEqual:@"identityFile"];
        field.frame = NSMakeRect(NSMinX(input), y, NSWidth(input) - (identity ? height + gap : 0), height);
        field.placeholderString = rows[i][2];
        field.delegate = self;
        [field setAccessibilityLabel:caption];
        [form addSubview:field];
        fields[key] = field;
        if (identity) {
            _credentialLabel = label;
            NSButton *choose = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"folder"
                                                                   accessibilityDescription:XText(@"选择私钥文件", @"Choose identity file")]
                                                target:self action:@selector(chooseIdentity:)];
            choose.controlSize = NSControlSizeLarge;
            choose.frame = NSMakeRect(NSMaxX(input) - height, y, height, height);
            choose.toolTip = XText(@"选择私钥文件", @"Choose identity file");
            _chooseKey = choose;
            [form addSubview:choose];
            _passwordWell = [[NSBox alloc] initWithFrame:input];
            _passwordWell.boxType = NSBoxCustom;
            _passwordWell.borderWidth = 0;
            _passwordWell.titlePosition = NSNoTitle;
            _passwordWell.cornerRadius = height / 2;
            _passwordWell.contentViewMargins = NSZeroSize;
            _passwordWell.fillColor = [NSColor.labelColor colorWithAlphaComponent:.08];
            _password = [NSSecureTextField new];
            _password.bordered = NO;
            _password.bezeled = NO;
            _password.drawsBackground = NO;
            _password.focusRingType = NSFocusRingTypeNone;
            _password.font = XInterfaceFont(13, NSFontWeightRegular);
            _password.delegate = self;
            [_password setAccessibilityLabel:XText(@"主机密码", @"Host password")];
            CGFloat h = _password.intrinsicContentSize.height;
            _password.frame = NSMakeRect(10, (height - h) / 2, NSWidth(input) - 20, h);
            [_passwordWell.contentView addSubview:_password];
            [form addSubview:_passwordWell];
            _storageNote = [NSTextField labelWithString:XText(@"填写的密码将保存在当前用户的钥匙串中。", @"Entered passwords are saved in your login keychain.")];
            _storageNote.font = XInterfaceFont(11, NSFontWeightRegular);
            _storageNote.textColor = NSColor.secondaryLabelColor;
            _storageNote.frame = NSMakeRect(NSMinX(input), y - 22, NSWidth(input), 18);
            [form addSubview:_storageNote];
        }
    }
    _fields = fields;
    _validation = [NSTextField wrappingLabelWithString:@""];
    _validation.textColor = NSColor.systemRedColor;
    _validation.font = XInterfaceFont(11, NSFontWeightRegular);
    _validation.frame = NSMakeRect(0, 0, NSWidth(form.bounds), footer - 24);
    [form addSubview:_validation];
    _editor.accessoryView = form;
    _editor.window.initialFirstResponder = fields[@"name"];
    [self changeMethod:nil];
    [_editor beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        NSDictionary *draft = response == NSAlertFirstButtonReturn ? [self draft] : nil;
        NSString *password = draft[@"passwordRef"] ? self->_password.stringValue : nil;
        self->_password.stringValue = @"";
        NSDictionary *original = self->_original;
        self->_password = nil;
        self->_passwordWell = nil;
        self->_method = nil;
        self->_storageNote = nil;
        self->_chooseKey = nil;
        self->_credentialLabel = nil;
        self->_editor = nil;
        self->_fields = nil;
        self->_validation = nil;
        self->_original = nil;
        self->_editorID = nil;
        if (draft) [self persist:draft replacing:original password:password];
    }];
}
- (void)changeMethod:(id)sender {
    BOOL password = _method.indexOfSelectedItem == 1;
    _fields[@"identityFile"].hidden = _chooseKey.hidden = password;
    _passwordWell.hidden = _storageNote.hidden = !password;
    _credentialLabel.stringValue = password ? XText(@"密码", @"Password") : XText(@"私钥", @"Identity file");
    if (!password) _password.stringValue = @"";
    _editor.buttons.firstObject.enabled = [self draft] != nil;
    if (sender) [_editor.window makeFirstResponder:password ? _password : _fields[@"identityFile"]];
}
- (NSDictionary *)draft {
    NSMutableDictionary *draft = [_original mutableCopy] ?: [NSMutableDictionary dictionary];
    draft[@"id"] = _editorID;
    for (NSString *key in _fields) {
        NSString *value = _fields[key].stringValue;
        if (![key isEqual:@"identityFile"])
            value = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [draft removeObjectForKey:key];
        if ([key isEqual:@"port"]) {
            if (!value.length) continue;
            NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
            if ([value rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound || value.longLongValue > UINT16_MAX) {
                _validation.stringValue = XText(@"端口应为 0 到 65535 之间的整数。", @"Port must be an integer from 0 to 65535.");
                return nil;
            }
            if (value.integerValue) draft[key] = @(value.integerValue);
        } else if (value.length) draft[key] = value;
    }
    if (_method.indexOfSelectedItem == 1) {
        [draft removeObjectForKey:@"identityFile"];
        BOOL reuse = XSSHPasswordAccount(_original) &&
            [XSSHPasswordAccount(_original) isEqual:XSSHPasswordAccount(draft)];
        draft[@"passwordRef"] = reuse ? _original[@"passwordRef"] : @"prompt";
        _password.placeholderString = reuse ? XText(@"留空保留已保存的密码", @"Leave blank to keep the saved password")
                                            : XText(@"留空则在连接时输入", @"Leave blank to enter when connecting");
        NSString *secret = _password.stringValue;
        if ([secret lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 1022 ||
            [secret rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound ||
            [secret rangeOfString:@"\0"].location != NSNotFound) {
            _validation.stringValue = XText(@"密码不得含换行或空字符，最长 1022 字节。", @"Use up to 1022 bytes without line breaks or null characters.");
            return nil;
        }
    } else {
        [draft removeObjectForKey:@"passwordRef"];
    }
    NSString *invalid = XRemoteHostError(draft);
    if (!_original && !_fields[@"name"].stringValue.length && !_fields[@"host"].stringValue.length) {
        _validation.stringValue = @"";
        return nil;
    }
    _validation.stringValue = invalid ?: @"";
    return invalid ? nil : draft;
}
- (void)controlTextDidBeginEditing:(NSNotification *)note {
    if (note.object == _password) _passwordWell.fillColor = NSColor.textBackgroundColor;
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    if (note.object == _password) _passwordWell.fillColor = [NSColor.labelColor colorWithAlphaComponent:.08];
}
- (void)controlTextDidChange:(NSNotification *)note { _editor.buttons.firstObject.enabled = [self draft] != nil; }
- (void)chooseIdentity:(id)sender {
    NSOpenPanel *picker = [NSOpenPanel openPanel];
    picker.canChooseDirectories = NO;
    picker.canChooseFiles = YES;
    picker.showsHiddenFiles = YES;
    [picker beginSheetModalForWindow:_editor.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK) return;
        self->_fields[@"identityFile"].stringValue = picker.URL.path;
        self->_editor.buttons.firstObject.enabled = [self draft] != nil;
    }];
}
@end
