#import <Cocoa/Cocoa.h>

static inline NSString *XAppVersion(void) {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev";
}

static inline void XOpenProjectRepository(void) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/xiongxianzhu/xst"]];
}
