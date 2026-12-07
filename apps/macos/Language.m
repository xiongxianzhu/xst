#import "Language.h"
static BOOL english;
BOOL XSetLanguage(NSString *code) {
    BOOL requested = [code isEqualToString:@"en"], changed = requested != english;
    english = requested;
    return changed;
}
NSString *XText(NSString *zh, NSString *en) { return english ? en : zh; }
