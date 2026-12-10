#import <Cocoa/Cocoa.h>

static inline NSString *XAppVersion(void) {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev";
}

static inline NSImage *XAppIcon(CGFloat side) {
    NSURL *url = [NSBundle.mainBundle URLForResource:@"DockPrompt" withExtension:@"png"];
    if (!url) return nil;
    NSImage *icon = [[NSImage alloc] initByReferencingURL:url];
    icon.size = NSMakeSize(side, side);
    icon.cacheMode = NSImageCacheNever;
    return icon;
}

static inline void XOpenProjectRepository(void) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/xiongxianzhu/xst"]];
}
