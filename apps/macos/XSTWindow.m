#import "XSTWindow.h"

@implementation XSTWindow
- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeLeftMouseDown && event.clickCount == 2 && !self.attachedSheet) {
        NSPoint p = event.locationInWindow;
        if (p.y >= NSMaxY(self.contentLayoutRect) && p.y < NSHeight(self.frame)) {
            for (NSNumber *kind in
                 @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ]) {
                NSButton *button = [self standardWindowButton:kind.integerValue];
                if (button && NSPointInRect(p, [button convertRect:button.bounds toView:nil])) {
                    [super sendEvent:event];
                    return;
                }
            }
            [self performZoom:nil];
            return;
        }
    }
    [super sendEvent:event];
}
@end
