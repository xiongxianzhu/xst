#import "InterfaceFont.h"
#import "CapsuleField.h"

@interface CapsuleFieldCell : NSTextFieldCell
@end
@implementation CapsuleFieldCell {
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
    field.bezeled = NO;
    field.bordered = NO;
    field.drawsBackground = NO;
    field.font = XInterfaceFont(13, NSFontWeightRegular);
    field.focusRingType = NSFocusRingTypeNone;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:field];
    [NSLayoutConstraint activateConstraints:@[
        [field.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:6],
        [field.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-6],
        [field.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
    ]];
    _field = field;
    return self;
}
@end
