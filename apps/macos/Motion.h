#pragma once
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

static inline BOOL XMotionEnabled(void) {
    NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
    return !workspace.accessibilityDisplayShouldReduceMotion &&
           !workspace.accessibilityDisplayShouldIncreaseContrast;
}

// Keep the model layer at its final opacity so input and dismissal are immediate.
static inline void XRevealContent(NSView *view, NSTimeInterval duration) {
    [view.layer removeAnimationForKey:@"xst.reveal"];
    if (!XMotionEnabled()) return;
    view.wantsLayer = YES;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(view.layer.opacity * .74);
    fade.toValue = @(view.layer.opacity);
    fade.duration = duration;
    fade.timingFunction = [CAMediaTimingFunction functionWithControlPoints:.2 :0 :.2 :1];
    [view.layer addAnimation:fade forKey:@"xst.reveal"];
}
