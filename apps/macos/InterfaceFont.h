#pragma once
#import <Cocoa/Cocoa.h>

// Only application chrome uses this family. Terminal cells and previews keep
// the user's monospace face, and native symbol images keep their own glyphs.
static inline NSFont *XInterfaceFont(CGFloat size, NSFontWeight weight) {
    NSString *face = weight >= NSFontWeightSemibold ? @"PingFangSC-Semibold" :
                     weight >= NSFontWeightMedium ? @"PingFangSC-Medium" : @"PingFangSC-Regular";
    return [NSFont fontWithName:face size:size] ?: [NSFont systemFontOfSize:size weight:weight];
}

static inline void XStyleMenu(NSMenu *menu) {
    menu.font = XInterfaceFont([NSFont menuFontOfSize:0].pointSize, NSFontWeightRegular);
}
