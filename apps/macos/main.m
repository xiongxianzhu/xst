#import "App.h"

int main(void) {
    @autoreleasepool {
        __attribute__((objc_precise_lifetime)) App *delegate;
        @autoreleasepool {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
            delegate = [App new];
            NSApp.delegate = delegate;
        }
        [NSApp run];
        (void)delegate;
    }
    return 0;
}
