#import "InterfaceFont.h"
#import "CapsuleField.h"
#import "RemoteHostsView.h"
#import "Language.h"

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
    NSTextField *_validation;
}
- (instancetype)initWithConfig:(Config *)config {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _config = config;
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.alignment = NSLayoutAttributeLeading;
    self.spacing = 10;
    _list = [NSStackView new];
    _list.orientation = NSUserInterfaceLayoutOrientationVertical;
    _list.alignment = NSLayoutAttributeLeading;
    _list.spacing = 4;
    [self addArrangedSubview:_list];
    [_list.widthAnchor constraintEqualToAnchor:self.widthAnchor].active = YES;
    _addButton = [NSButton buttonWithTitle:XText(@"添加主机…", @"Add Host…") target:self action:@selector(add:)];
    _addButton.image = [NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:nil];
    _addButton.imagePosition = NSImageLeading;
    [self addArrangedSubview:_addButton];
    return self;
}
- (NSButton *)icon:(NSString *)symbol title:(NSString *)title action:(SEL)action identifier:(NSString *)identifier {
    NSButton *button = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]
                                         target:self action:action];
    button.identifier = identifier;
    button.bezelStyle = NSBezelStyleAccessoryBarAction;
    button.toolTip = title;
    [button setAccessibilityLabel:title];
    [button.widthAnchor constraintEqualToConstant:28].active = YES;
    [button.heightAnchor constraintEqualToConstant:28].active = YES;
    return button;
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
        NSButton *open = [NSButton buttonWithTitle:title target:self action:@selector(connect:)];
        open.identifier = identifier;
        open.bordered = NO;
        open.alignment = NSTextAlignmentLeft;
        open.font = XInterfaceFont(13, NSFontWeightSemibold);
        open.contentTintColor = NSColor.controlAccentColor;
        open.cell.lineBreakMode = NSLineBreakByTruncatingTail;
        open.toolTip = address;
        [open setAccessibilityLabel:[NSString stringWithFormat:XText(@"连接 %@", @"Connect to %@"), title]];
        [open setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSTextField *endpoint = [NSTextField labelWithString:address];
        endpoint.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
        endpoint.textColor = NSColor.secondaryLabelColor;
        endpoint.lineBreakMode = NSLineBreakByTruncatingMiddle;
        endpoint.toolTip = address;
        [endpoint setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSStackView *labels = [NSStackView stackViewWithViews:@[open, endpoint]];
        labels.orientation = NSUserInterfaceLayoutOrientationVertical;
        labels.alignment = NSLayoutAttributeLeading;
        labels.spacing = 1;
        NSButton *edit = [self icon:@"pencil" title:[NSString stringWithFormat:XText(@"编辑 %@", @"Edit %@"), title]
                              action:@selector(edit:) identifier:identifier];
        NSButton *remove = [self icon:@"trash" title:[NSString stringWithFormat:XText(@"移除 %@", @"Remove %@"), title]
                               action:@selector(remove:) identifier:identifier];
        NSStackView *row = [NSStackView stackViewWithViews:@[labels, [NSView new], edit, remove]];
        row.spacing = 6;
        [_list addArrangedSubview:row];
        [row.heightAnchor constraintGreaterThanOrEqualToConstant:46].active = YES;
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
- (void)edit:(NSButton *)sender {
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
- (void)persist:(NSDictionary *)profile replacing:(NSDictionary *)original {
    [_config reload];
    if (_config.errorMessage) { [self showError:_config.errorMessage]; return; }
    NSMutableArray *all = [_config.values[@"remoteHosts"] mutableCopy] ?: [NSMutableArray array];
    if (original) {
        NSUInteger i = [all indexOfObject:original];
        if (i == NSNotFound) {
            [self showError:XText(@"此主机配置已更改或移除。请重新打开编辑。", @"This host has changed or was removed. Reopen it to edit.")];
            return;
        }
        if (profile) all[i] = profile;
        else [all removeObjectAtIndex:i];
    } else {
        [all addObject:profile];
    }
    [_config setValueAt:@[@"remoteHosts"] value:all];
    if (_config.errorMessage) [self showError:_config.errorMessage];
}
- (void)remove:(NSButton *)sender {
    NSDictionary *profile = [self profile:sender.identifier];
    if (!profile) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:XText(@"移除已保存的主机“%@”？", @"Remove saved host “%@”?"), profile[@"name"]];
    [alert addButtonWithTitle:XText(@"取消", @"Cancel")];
    [alert addButtonWithTitle:XText(@"移除", @"Remove")].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn) [self persist:nil replacing:profile];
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
        @[@"identityFile", XText(@"私钥", @"Identity file"), XText(@"使用 SSH 配置", @"Use SSH configuration")]
    ];
    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 410, 208)];
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < rows.count; ++i) {
        NSString *key = rows[i][0], *caption = rows[i][1];
        CGFloat y = 179 - 32*i;
        NSTextField *label = [NSTextField labelWithString:caption];
        label.frame = NSMakeRect(0, y+2, 90, 19);
        [form addSubview:label];
        id value = profile[key];
        NSString *text = [value isKindOfClass:NSNumber.class] ? ([value integerValue] ? [value stringValue] : @"") : value;
        NSTextField *field = [XSTCapsuleField fieldWithText:text ?: @""];
        BOOL identity = [key isEqual:@"identityFile"];
        field.frame = NSMakeRect(95, y, identity ? 280 : 314, 24);
        field.placeholderString = rows[i][2];
        field.delegate = self;
        [field setAccessibilityLabel:caption];
        [form addSubview:field];
        fields[key] = field;
        if (identity) {
            NSButton *choose = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"folder"
                                                                   accessibilityDescription:XText(@"选择私钥文件", @"Choose identity file")]
                                                target:self action:@selector(chooseIdentity:)];
            choose.frame = NSMakeRect(378, y, 31, 25);
            choose.toolTip = XText(@"选择私钥文件", @"Choose identity file");
            [form addSubview:choose];
        }
    }
    _fields = fields;
    _validation = [NSTextField wrappingLabelWithString:@""];
    _validation.textColor = NSColor.systemRedColor;
    _validation.font = XInterfaceFont(11, NSFontWeightRegular);
    _validation.frame = NSMakeRect(0, 0, 410, 41);
    [form addSubview:_validation];
    _editor.accessoryView = form;
    _editor.window.initialFirstResponder = fields[@"name"];
    _editor.buttons.firstObject.enabled = profile != nil;
    [_editor beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        NSDictionary *draft = response == NSAlertFirstButtonReturn ? [self draft] : nil;
        NSDictionary *original = self->_original;
        self->_editor = nil;
        self->_fields = nil;
        self->_validation = nil;
        self->_original = nil;
        self->_editorID = nil;
        if (draft) [self persist:draft replacing:original];
    }];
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
    NSString *invalid = XRemoteHostError(draft);
    _validation.stringValue = invalid ?: @"";
    return invalid ? nil : draft;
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
