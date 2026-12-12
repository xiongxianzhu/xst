#import "Shortcuts.h"

#import "Language.h"

NSArray<NSArray *> *XSessionCommands(void) {
    NSUInteger cmd = NSEventModifierFlagCommand, shift = cmd | NSEventModifierFlagShift,
               option = cmd | NSEventModifierFlagOption;
    return @[
        @[ XText(@"新建标签页", @"New Tab"), @"newTab:", @"t", @(cmd) ],
        @[ XText(@"搜索历史输出…", @"Find in Output…"), @"findOutput:", @"f", @(cmd) ],
        @[ XText(@"下一个匹配项", @"Find Next"), @"findNext:", @"g", @(cmd) ],
        @[ XText(@"上一个匹配项", @"Find Previous"), @"findPrevious:", @"G", @(shift) ],
        @[ XText(@"重命名标签页…", @"Rename Tab…"), @"renameTab:", @"R", @(shift) ],
        @[ XText(@"上一个标签页", @"Previous Tab"), @"previousTab:", @"[", @(option) ],
        @[ XText(@"下一个标签页", @"Next Tab"), @"nextTab:", @"]", @(option) ],
        @[ XText(@"放大字号", @"Increase Font Size"), @"increaseFont:", @"+", @(cmd) ],
        @[ XText(@"缩小字号", @"Decrease Font Size"), @"decreaseFont:", @"-", @(cmd) ],
        @[ XText(@"左右分屏", @"Split Left and Right"), @"splitRight:", @"d", @(cmd) ],
        @[ XText(@"上下分屏", @"Split Top and Bottom"), @"splitDown:", @"D", @(shift) ],
        @[ XText(@"上一个分屏", @"Previous Pane"), @"previousPane:", @"[", @(cmd) ],
        @[ XText(@"下一个分屏", @"Next Pane"), @"nextPane:", @"]", @(cmd) ],
        @[ XText(@"关闭当前分屏", @"Close Current Pane"), @"closePane:", @"w", @(cmd) ],
        @[ XText(@"关闭当前标签页", @"Close Current Tab"), @"closeTab:", @"W", @(shift) ]
    ];
}
NSArray<NSArray *> *XTabJumpCommands(void) {
    NSMutableArray *commands = [NSMutableArray arrayWithCapacity:9];
    for (int n = 1; n <= 9; n++) {
        NSString *label = n == 9 ? XText(@"最后一个标签页", @"Last Tab")
                                 : [NSString stringWithFormat:XText(@"切换到标签页 %d", @"Go to Tab %d"), n];
        [commands addObject:@[
            label, [NSString stringWithFormat:@"gotoTab%d", n], @(n).stringValue,
            @(NSEventModifierFlagCommand)
        ]];
    }
    return commands;
}
NSArray<NSArray *> *XShortcutCommands(void) {
    NSNumber *cmd = @(NSEventModifierFlagCommand);
    return [[@[
        @[ XText(@"拷贝", @"Copy"), @"copy:", @"c", cmd ],
        @[ XText(@"粘贴", @"Paste"), @"paste:", @"v", cmd ],
        @[ XText(@"设置", @"Settings"), @"settings:", @",", cmd ],
        @[ XText(@"新建窗口", @"New Window"), @"newWindow:", @"n", cmd ],
        @[ XText(@"保存当前布局", @"Save Current Layout"), @"saveLayout:", @"s", @(NSEventModifierFlagCommand | NSEventModifierFlagShift) ],
        @[ XText(@"恢复已存布局", @"Restore Saved Layout"), @"restoreLayout:", @"o", @(NSEventModifierFlagCommand | NSEventModifierFlagShift) ],
        @[ XText(@"最小化", @"Minimize"), @"performMiniaturize:", @"m", cmd ],
        @[ XText(@"退出 xst", @"Quit xst"), @"terminate:", @"q", cmd ]
    ] arrayByAddingObjectsFromArray:XSessionCommands()] arrayByAddingObjectsFromArray:XTabJumpCommands()];
}
NSDictionary *XBinding(NSArray *command, NSDictionary *overrides) {
    if (!overrides[command[1]] && ([command[1] isEqual:@"copy:"] || [command[1] isEqual:@"paste:"] ||
                                   [command[1] isEqual:@"saveLayout:"] || [command[1] isEqual:@"restoreLayout:"] ||
                                   [command[1] hasPrefix:@"find"] || [command[1] hasSuffix:@"Font:"] || [command[1] hasPrefix:@"gotoTab"])) {
        // An older user configuration may already own Cmd+C or Cmd+V.
        for (id b in overrides.allValues)
            if ([b isKindOfClass:NSDictionary.class] && [b[@"key"] isEqual:[command[2] lowercaseString]] &&
                [b[@"modifiers"] isEqual:command[3]])
                return @{@"key" : @"", @"modifiers" : @0};
    }
    return overrides[command[1]] ?: @{@"key" : [command[2] lowercaseString], @"modifiers" : command[3]};
}
static NSString *SpecialKey(NSString *k) {
    if (k.length != 1)
        return nil;
    unichar c = [k characterAtIndex:0];
    if (c >= NSF1FunctionKey && c <= NSF20FunctionKey)
        return [NSString stringWithFormat:@"F%d", 1 + c - NSF1FunctionKey];
    switch (c) {
    case NSLeftArrowFunctionKey:
        return @"←";
    case NSRightArrowFunctionKey:
        return @"→";
    case NSUpArrowFunctionKey:
        return @"↑";
    case NSDownArrowFunctionKey:
        return @"↓";
    case '\t':
        return @"⇥";
    case '\r':
        return @"↩";
    default:
        return nil;
    }
}
NSString *XKeyLabel(NSDictionary *b) {
    if (![b[@"key"] length])
        return @"—";
    NSUInteger m = [b[@"modifiers"] unsignedIntegerValue];
    return [NSString stringWithFormat:@"%@%@%@%@%@", m & NSEventModifierFlagControl ? @"⌃" : @"",
                                      m & NSEventModifierFlagOption ? @"⌥" : @"",
                                      m & NSEventModifierFlagShift ? @"⇧" : @"",
                                      m & NSEventModifierFlagCommand ? @"⌘" : @"",
                                      (SpecialKey(b[@"key"]) ?: [b[@"key"] uppercaseString])];
}
NSString *XBindingError(id overrides) {
    if (!overrides)
        return nil; // Configurations from before editable shortcuts.
    if (![overrides isKindOfClass:NSDictionary.class])
        return @"shortcuts";
    NSMutableSet *known = [NSMutableSet set];
    NSMutableDictionary *assigned = [NSMutableDictionary dictionary];
    NSUInteger allowed = NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagControl |
                         NSEventModifierFlagOption;
    NSString *keys = @"abcdefghijklmnopqrstuvwxyz0123456789+[]{}<>(),./?;:'\"-=+_!@#$%^&*|~`\\";
    for (NSArray *cmd in XShortcutCommands()) {
        [known addObject:cmd[1]];
        NSDictionary *b = XBinding(cmd, overrides);
        if (!overrides[cmd[1]] && [b[@"key"] isEqual:@""])
            continue;
        if (![b isKindOfClass:NSDictionary.class])
            return @"shortcuts";
        id key = b[@"key"], flags = b[@"modifiers"];
        if (![key isKindOfClass:NSString.class] || [key length] != 1 ||
            (![keys containsString:key] && !SpecialKey(key)) || ![flags isKindOfClass:NSNumber.class])
            return XText(@"请使用修饰键加字母、数字或标点。",
                         @"Use modifiers with a letter, digit or punctuation key.");
        NSUInteger mask = [flags unsignedIntegerValue];
        if ((mask & ~allowed) || !(mask & (allowed & ~NSEventModifierFlagShift)) ||
            [flags doubleValue] != (double)mask)
            return XText(@"组合键需包含 ⌘、⌥ 或 ⌃。", @"Include Command, Option or Control.");
        NSString *label = XKeyLabel(b);
        if (assigned[label])
            return [NSString stringWithFormat:XText(@"%@ 已同时分配给「%@」和「%@」。",
                                                    @"%@ is assigned to both %@ and %@."),
                                              label, assigned[label], cmd[0]];
        assigned[label] = cmd[0];
    }
    for (id key in overrides)
        if (![known containsObject:key])
            return @"shortcuts";
    return nil;
}
static void ApplyMenuBindings(NSMenu *menu, NSDictionary *bindings) {
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) {
            ApplyMenuBindings(item.submenu, bindings);
            continue;
        }
        if (!item.action)
            continue;
        NSString *action = NSStringFromSelector(item.action);
        if (item.action == @selector(jumpToTab:))
            action = [NSString stringWithFormat:@"gotoTab%ld", (long)item.tag];
        if ([action isEqual:@"dockTab:"])
            action = @"newTab:";
        NSDictionary *binding = bindings[action];
        if (binding) {
            NSUInteger flags = [binding[@"modifiers"] unsignedIntegerValue];
            item.keyEquivalent = (flags & NSEventModifierFlagShift) ? [binding[@"key"] uppercaseString] : binding[@"key"];
            item.keyEquivalentModifierMask = flags;
        }
    }
}
void XApplyShortcuts(NSMenu *menu, NSDictionary *overrides) {
    if (!menu) return;
    NSMutableDictionary *bindings = [NSMutableDictionary dictionary];
    for (NSArray *cmd in XShortcutCommands())
        bindings[cmd[1]] = XBinding(cmd, overrides);
    ApplyMenuBindings(menu, bindings);
}
