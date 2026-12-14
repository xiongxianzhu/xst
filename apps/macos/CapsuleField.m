#import "InterfaceFont.h"
#import "CapsuleField.h"
#import "Motion.h"

@interface CapsuleFieldCell : NSTextFieldCell
@end
@implementation CapsuleFieldCell {
    BOOL _positioningEditor;
}
- (NSRect)textFrame:(NSRect)rect {
    // Match the native single-line layout used for both text and placeholders.
    CGFloat h = MIN(NSHeight(rect), [super cellSize].height);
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

static NSColor *InputFill(BOOL focused) {
    return focused ? NSColor.textBackgroundColor : [NSColor.labelColor colorWithAlphaComponent:.08];
}

@implementation XSTCapsuleField
+ (Class)cellClass { return CapsuleFieldCell.class; }
+ (instancetype)fieldWithText:(NSString *)text {
    XSTCapsuleField *field = [[self alloc] initWithFrame:NSZeroRect];
    field.editable = YES;
    field.selectable = YES;
    field.usesSingleLineMode = YES;
    field.bordered = NO;
    field.bezeled = NO;
    field.drawsBackground = NO;
    field.font = XInterfaceFont(13, NSFontWeightRegular);
    field.focusRingType = NSFocusRingTypeNone;
    field.stringValue = text;
    return field;
}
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
    CGFloat radius = NSHeight(self.bounds) / 2;
    [InputFill(self.currentEditor != nil) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:radius yRadius:radius] fill];
    [super drawRect:dirty];
}
@end

@interface CapsuleSearchField : NSSearchField
@property(nonatomic, weak) NSBox *well;
@end
@implementation CapsuleSearchField
- (BOOL)becomeFirstResponder {
    BOOL accepted = [super becomeFirstResponder];
    if (accepted) self.well.fillColor = InputFill(YES);
    return accepted;
}
- (void)textDidEndEditing:(NSNotification *)note {
    [super textDidEndEditing:note];
    self.well.fillColor = InputFill(NO);
}
@end

@implementation XSTSearchWell
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    if (hit && [self convertPoint:point fromView:self.superview].x < NSMinX(_field.frame)) return self;
    return hit;
}
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:_field];
}
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.boxType = NSBoxCustom;
    self.titlePosition = NSNoTitle;
    self.borderWidth = 0;
    self.cornerRadius = NSHeight(frame) / 2;
    self.contentViewMargins = NSZeroSize;
    self.fillColor = InputFill(NO);
    CapsuleSearchField *field = [CapsuleSearchField new];
    field.well = self;
    // AppKit can position the borderless field editor over its built-in glyph.
    // Keep the icon outside the editable bounds in every focus state.
    ((NSSearchFieldCell *)field.cell).searchButtonCell = nil;
    NSImageView *icon = [NSImageView imageViewWithImage:
        [NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil]];
    icon.contentTintColor = NSColor.secondaryLabelColor;
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon setAccessibilityElement:NO];
    [self.contentView addSubview:icon];
    field.bezeled = NO;
    field.bordered = NO;
    field.drawsBackground = NO;
    field.font = XInterfaceFont(13, NSFontWeightRegular);
    field.focusRingType = NSFocusRingTypeNone;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:field];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:9],
        [icon.widthAnchor constraintEqualToConstant:14],
        [icon.heightAnchor constraintEqualToConstant:14],
        [icon.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [field.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:8],
        [field.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-6],
        [field.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
    ]];
    _field = field;
    return self;
}
@end

@implementation XSTSelectionGlass
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    [self setAccessibilityElement:NO];
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [NSGlassEffectView new];
        glass.style = NSGlassEffectViewStyleClear;
        glass.contentView = [NSView new];
        _material = glass;
    } else
#endif
    {
        NSVisualEffectView *frost = [NSVisualEffectView new];
        frost.material = NSVisualEffectMaterialHeaderView;
        frost.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        _material = frost;
    }
    [self addSubview:_material];
    return self;
}
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    // Crop the system rim and shadow outside the visible capsule.
    self.layer.cornerRadius = size.height / 2;
    _material.frame = NSInsetRect(self.bounds, -1, -1);
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *))
        ((NSGlassEffectView *)_material).cornerRadius = NSHeight(_material.frame) / 2;
#endif
}
- (void)applyInk:(NSColor *)ink accent:(NSColor *)accent dark:(BOOL)dark {
    NSWorkspace *settings = NSWorkspace.sharedWorkspace;
    self.hidden = settings.accessibilityDisplayShouldReduceTransparency || settings.accessibilityDisplayShouldIncreaseContrast;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = (NSGlassEffectView *)_material;
        NSColor *tint = [[ink blendedColorWithFraction:.10 ofColor:accent] colorWithAlphaComponent:dark ? .022 : .055];
        if (![glass.tintColor isEqual:tint]) glass.tintColor = tint;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
        if (@available(macOS 27.0, *)) glass.effectIsInteractive = !self.hidden && XMotionEnabled();
#endif
    }
#endif
}
@end
