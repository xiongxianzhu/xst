#import <Cocoa/Cocoa.h>

static inline NSString *XAppVersion(void) {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev";
}

static inline NSImage *XAppIcon(NSString *style, CGFloat side) {
    NSString *name = [style isEqual:@"classic"] ? @"DockPrompt" : @"DockCursorCat";
    NSURL *url = [NSBundle.mainBundle URLForResource:name withExtension:@"png"];
    if (!url) return nil;
    NSImage *icon = [[NSImage alloc] initByReferencingURL:url];
    icon.size = NSMakeSize(side, side);
    icon.cacheMode = NSImageCacheNever;
    return icon;
}

static inline NSImage *XMenuIcon(NSString *style) {
    NSString *name = [style isEqual:@"classic"] ? @"MenuPromptTemplate" : @"MenuCursorCatTemplate";
    NSImage *image = [NSBundle.mainBundle imageForResource:name];
    image.size = NSMakeSize(18, 18);
    image.template = YES;
    return image;
}

static inline void XOpenProjectRepository(void) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/xiongxianzhu/xst"]];
}
