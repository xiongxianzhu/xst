#import <Cocoa/Cocoa.h>

static const CGFloat XSTSettingsFieldHeight = 32;

// Plain single-line input with matching display and field-editor insets.
@interface XSTCapsuleField : NSTextField
+ (instancetype)fieldWithText:(NSString *)text;
@end

// Separate the icon from the native search editor, clear button and IME.
@interface XSTSearchWell : NSBox
@property(nonatomic, readonly) NSSearchField *field;
@end

// A single non-interactive glass capsule shared by the items in a selection group.
@interface XSTSelectionGlass : NSView
@property(nonatomic, readonly) NSView *material;
- (void)applyInk:(NSColor *)ink accent:(NSColor *)accent dark:(BOOL)dark;
@end
