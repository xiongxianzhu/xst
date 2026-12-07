#import <Cocoa/Cocoa.h>
NSArray<NSArray *> *XShortcutCommands(void);
NSDictionary *XBinding(NSArray *command, NSDictionary *overrides);
NSString *XBindingError(id overrides);
NSString *XKeyLabel(NSDictionary *binding);
void XApplyShortcuts(NSMenu *menu, NSDictionary *overrides);

NSArray<NSArray *> *XTabJumpCommands(void);

NSArray<NSArray *> *XSessionCommands(void);
