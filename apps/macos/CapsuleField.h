#import <Cocoa/Cocoa.h>

// Plain single-line input with matching display and field-editor insets.
@interface XSTCapsuleField : NSTextField
+ (instancetype)fieldWithText:(NSString *)text;
@end

// Keep NSSearchField's built-in search, clear, accessibility and IME behavior.
@interface XSTSearchWell : NSBox
@property(nonatomic, readonly) NSSearchField *field;
@end
