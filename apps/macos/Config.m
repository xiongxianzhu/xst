#import "Shortcuts.h"
#import "Language.h"
#import "Config.h"
#import <fcntl.h>
#import <math.h>

NSColor *XColor(NSString *hex) {
    unsigned rgb = 0;
    [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&rgb];
    return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0
                               green:((rgb >> 8) & 255) / 255.0
                                blue:(rgb & 255) / 255.0
                               alpha:1];
}
NSString *XHex(NSColor *color) {
    NSColor *c = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return [NSString stringWithFormat:@"#%02X%02X%02X", (unsigned)lrint(c.redComponent * 255),
                                      (unsigned)lrint(c.greenComponent * 255),
                                      (unsigned)lrint(c.blueComponent * 255)];
}
static NSDictionary *Defaults(void) {
    NSArray *dark = [@"#20252B #F48686 #95CCA0 #E5C489 #8DAFE8 #C6A2D8 #83C8C0 #D9DCE0 #838C96 #FFA2A2 "
                     @"#B2E8BA #FFE0A4 #AEC9FF #E2BEF4 #A4E4DD #FFFFFF" componentsSeparatedByString:@" "];
    NSArray *light = [@"#262A31 #AA3239 #286A40 #835E12 #315E99 #815394 #226A70 #C4C8CA #616A74 #B93F47 "
                      @"#39774B #906917 #496CA4 #9066A1 #35797F #E3E5E7" componentsSeparatedByString:@" "];
    return @{
        @"language" : @"zh-Hans",
        @"menuBarExtra" : @NO,
        @"commandCompletionAlert" : @"visual",
        @"shortcuts" : @{},
        @"shell" : @"",
        @"font" : @{@"family" : @"System Mono", @"size" : @14},
        @"opacity" : @0.94,
        @"backgroundImagePath" : @"",
        @"backgroundImageOpacity" : @0.22,
        @"appearance" : @"system",
        @"appIcon" : @"cursor-cat",
        @"remoteHosts" : @[],
        @"cursor" : @{@"shape" : @"bar", @"blink" : @YES, @"color" : @"accent"},
        @"dark" : @{
            @"preset" : @"Codex",
            @"background" : @"#181818",
            @"foreground" : @"#FFFFFF",
            @"accent" : @"#339CFF",
            @"ansi" : dark
        },
        @"light" : @{
            @"preset" : @"Codex",
            @"background" : @"#FFFFFF",
            @"foreground" : @"#1A1C1F",
            @"accent" : @"#339CFF",
            @"ansi" : light
        }
    };
}
NSDictionary *XThemePresets(NSString *mode) {
    static NSDictionary *themes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *roles = @{
#include "CodexColors.inc"
        };
        NSMutableDictionary *all = [NSMutableDictionary dictionary];
        NSDictionary *defaults = Defaults();
        for (NSString *m in @[ @"light", @"dark" ]) {
            NSMutableDictionary *items = [NSMutableDictionary dictionary];
            for (NSString *name in roles) {
                NSArray *v = roles[name][m];
                if (!v)
                    continue;
                NSMutableArray *ansi = [defaults[m][@"ansi"] mutableCopy];
                for (NSUInteger n = 3; n < v.count; n++)
                    if ([v[n] length])
                        ansi[n - 2] = v[n];
                items[name] =
                    @{@"background" : v[0], @"foreground" : v[1], @"accent" : v[2], @"ansi" : [ansi copy]};
            }
            all[m] = [items copy];
        }
        themes = [all copy];
    });
    return themes[mode];
}
static BOOL Hex(id v) {
    if (![v isKindOfClass:NSString.class] || [v length] != 7 || ![v hasPrefix:@"#"])
        return NO;
    return [[v substringFromIndex:1]
               rangeOfCharacterFromSet:[[NSCharacterSet
                                           characterSetWithCharactersInString:@"0123456789abcdefABCDEF"]
                                           invertedSet]]
               .location == NSNotFound;
}
static BOOL Number(id v, double lo, double hi) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID() &&
           [v doubleValue] >= lo && [v doubleValue] <= hi;
}
NSString *XSSHDestination(NSDictionary *profile) {
    return [profile[@"user"] length] ? [NSString stringWithFormat:@"%@@%@", profile[@"user"], profile[@"host"]] : profile[@"host"];
}
NSString *XSSHPasswordAccount(NSDictionary *profile) {
    NSString *ref = profile[@"passwordRef"];
    if (!ref.length || [ref isEqual:@"prompt"]) return nil;
    return [NSString stringWithFormat:@"%@/%@/%ld/%@", profile[@"id"], ref,
            (long)[profile[@"port"] integerValue], XSSHDestination(profile)];
}
NSString *XRemoteHostError(NSDictionary *p) {
    if (![p isKindOfClass:NSDictionary.class] || ![p[@"id"] isKindOfClass:NSString.class] ||
        ![[NSUUID alloc] initWithUUIDString:p[@"id"]]) return @"remoteHosts.id";
    if (![p[@"name"] isKindOfClass:NSString.class] || ![p[@"name"] length] ||
        [p[@"name"] rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        return XText(@"请输入主机名称。", @"Enter a host name for this entry.");
    NSString *host = p[@"host"], *user = p[@"user"] ?: @"";
    NSString *letters = @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-";
    NSCharacterSet *hostChars = [NSCharacterSet characterSetWithCharactersInString:[letters stringByAppendingString:@":[]%"]];
    NSCharacterSet *userChars = [NSCharacterSet characterSetWithCharactersInString:[letters stringByAppendingString:@"+"]];
    if (![host isKindOfClass:NSString.class] || !host.length || [host hasPrefix:@"-"] ||
        [host rangeOfCharacterFromSet:hostChars.invertedSet].location != NSNotFound)
        return XText(@"请输入有效的主机地址或 SSH 别名。", @"Enter a valid host address or SSH alias.");
    if (![user isKindOfClass:NSString.class] || [user hasPrefix:@"-"] ||
        [user rangeOfCharacterFromSet:userChars.invertedSet].location != NSNotFound)
        return XText(@"请输入有效的 SSH 用户名。", @"Enter a valid SSH username.");
    id port = p[@"port"];
    if (port && (!Number(port, 0, 65535) || [port doubleValue] != [port integerValue]))
        return XText(@"端口可留空，或填写 1–65535 的整数。", @"Leave the port blank, or enter an integer from 1 to 65535.");
    NSString *key = p[@"identityFile"];
    if (key && (![key isKindOfClass:NSString.class] || (key.length && (!key.stringByExpandingTildeInPath.isAbsolutePath ||
        [key rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound))))
        return XText(@"私钥文件需要使用绝对路径或 ~/ 路径。", @"Use an absolute or ~/ path for the identity file.");
    NSString *ref = p[@"passwordRef"];
    if (p[@"password"] || (ref && (key.length || ![ref isKindOfClass:NSString.class] ||
        (![ref isEqual:@"prompt"] && ![[NSUUID alloc] initWithUUIDString:ref]))))
        return XText(@"请在设置中选择密码或私钥，配置文件不能包含明文密码。", @"Choose a password or key in Settings. Plaintext passwords are not allowed.");
    return nil;
}
static NSString *Validate(id v) {
    if (![v isKindOfClass:NSDictionary.class])
        return XText(@"配置根节点应为对象", @"The configuration root must be an object.");
    for (NSString *k in @[ @"dark", @"light", @"font", @"cursor" ])
        if (![v[k] isKindOfClass:NSDictionary.class])
            return k;
    if (v[@"menuBarExtra"] && CFGetTypeID((__bridge CFTypeRef)v[@"menuBarExtra"]) != CFBooleanGetTypeID())
        return @"menuBarExtra";
    if (![@[ @"off", @"visual", @"sound" ] containsObject:v[@"commandCompletionAlert"]])
        return @"commandCompletionAlert (off / visual / sound)";
    NSString *bindingError = XBindingError(v[@"shortcuts"]);
    if (bindingError)
        return bindingError;
    if (![@[ @"zh-Hans", @"en" ] containsObject:v[@"language"]])
        return @"language (zh-Hans / en)";
    if (![v[@"shell"] isKindOfClass:NSString.class])
        return @"shell";
    id path = v[@"backgroundImagePath"];
    if (path && (![path isKindOfClass:NSString.class] ||
                 ([path length] && ![[path stringByExpandingTildeInPath] isAbsolutePath])))
        return @"backgroundImagePath";
    if (v[@"backgroundImageOpacity"] && !Number(v[@"backgroundImageOpacity"], 0, 1))
        return @"backgroundImageOpacity (0–1)";
    if (!Number(v[@"opacity"], 0, 1))
        return @"opacity（0.00–1.00）";
    if (![v[@"font"][@"family"] isKindOfClass:NSString.class] || ![v[@"font"][@"family"] length])
        return @"font.family";
    if (!Number(v[@"font"][@"size"], 9, 36))
        return @"font.size（9–36）";
    if (![@[ @"system", @"light", @"dark" ] containsObject:v[@"appearance"]])
        return @"appearance";
    if (![@[ @"cursor-cat", @"classic" ] containsObject:v[@"appIcon"]])
        return @"appIcon (cursor-cat / classic)";
    NSArray *hosts = v[@"remoteHosts"];
    if (hosts && ![hosts isKindOfClass:NSArray.class]) return @"remoteHosts";
    NSMutableSet *ids = [NSMutableSet set];
    for (NSDictionary *profile in hosts) {
        NSString *issue = XRemoteHostError(profile);
        if (issue) return issue;
        if ([ids containsObject:profile[@"id"]]) return @"remoteHosts.id";
        [ids addObject:profile[@"id"]];
    }
    NSDictionary *c = v[@"cursor"];
    if (![@[ @"block", @"bar", @"underline" ] containsObject:c[@"shape"]])
        return @"cursor.shape";
    if (!c[@"blink"] || CFGetTypeID((__bridge CFTypeRef)c[@"blink"]) != CFBooleanGetTypeID())
        return @"cursor.blink";
    if (![c[@"color"] isEqual:@"accent"] && !Hex(c[@"color"]))
        return @"cursor.color";
    for (NSString *mode in @[ @"dark", @"light" ]) {
        NSDictionary *t = v[mode];
        id name = t[@"preset"];
        if (name && (![name isKindOfClass:NSString.class] || ([name length] && !XThemePresets(mode)[name])))
            return [mode stringByAppendingString:@".preset"];
        for (NSString *k in @[ @"background", @"foreground", @"accent" ])
            if (!Hex(t[k]))
                return [mode stringByAppendingFormat:@".%@", k];
        if (![t[@"ansi"] isKindOfClass:NSArray.class] || [t[@"ansi"] count] != 16)
            return [mode stringByAppendingString:XText(@".ansi（16 色）", @".ansi (16 colors)")];
        for (id color in t[@"ansi"])
            if (!Hex(color))
                return [mode stringByAppendingString:@".ansi"];
    }
    return nil;
}
@implementation Config {
    NSURL *_file;
    dispatch_source_t _watch, _fileWatch;
    NSData *_last;
}
- (instancetype)init {
    NSURL *dir = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@".config/xst"]
                            isDirectory:YES];
    return [self initWithDirectory:dir];
}
- (instancetype)initWithDirectory:(NSURL *)dir {
    if (!(self = [super init]))
        return nil;
    _values = Defaults();
    _file = [dir URLByAppendingPathComponent:@"config.json"];
    NSError *err = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:&err])
        _errorMessage = err.localizedDescription;
    else if (![NSFileManager.defaultManager fileExistsAtPath:_file.path])
        [self write:_values];
    else
        [self reload];
    int fd = open(dir.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (fd >= 0) {
        _watch =
            dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
                                   DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME, dispatch_get_main_queue());
        __weak Config *weak = self;
        dispatch_source_set_event_handler(_watch, ^{
            [weak scheduleReload];
        });
        dispatch_source_set_cancel_handler(_watch, ^{
            close(fd);
        });
        dispatch_resume(_watch);
    }
    // An in-place edit may change file contents without modifying the directory.
    [self armFileWatch];
    return self;
}
- (void)scheduleReload {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reloadAndWatch) object:nil];
    [self performSelector:@selector(reloadAndWatch) withObject:nil afterDelay:.12];
}
- (void)armFileWatch {
    if (_fileWatch) {
        dispatch_source_cancel(_fileWatch);
        _fileWatch = nil;
    }
    int fd = open(_file.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (fd < 0)
        return;
    _fileWatch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
                                        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_DELETE,
                                        dispatch_get_main_queue());
    __weak Config *weak = self;
    dispatch_source_set_event_handler(_fileWatch, ^{
        [weak scheduleReload];
    });
    dispatch_source_set_cancel_handler(_fileWatch, ^{
        close(fd);
    });
    dispatch_resume(_fileWatch);
}
- (void)reloadAndWatch {
    [self reload];
    [self armFileWatch];
}
- (void)reload {
    NSError *e = nil;
    NSData *data = [NSData dataWithContentsOfURL:_file options:0 error:&e];
    if (data && [data isEqual:_last] && !_errorMessage)
        return;
    id v = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&e] : nil;
    if ([v isKindOfClass:NSDictionary.class] && (!v[@"language"] || !v[@"commandCompletionAlert"] || !v[@"appIcon"])) {
        NSMutableDictionary *legacy = [v mutableCopy];
        legacy[@"language"] = v[@"language"] ?: @"zh-Hans";
        legacy[@"commandCompletionAlert"] = v[@"commandCompletionAlert"] ?: @"visual";
        legacy[@"appIcon"] = v[@"appIcon"] ?: @"cursor-cat";
        v = legacy;
    }
    NSString *bad = e.localizedDescription ?: Validate(v);
    if (!bad) {
        _values = v;
        _last = data;
    }
    _errorMessage = bad;
    if (_changed)
        _changed();
}
- (void)write:(NSDictionary *)v {
    NSError *e = nil;
    NSData *data =
        [NSJSONSerialization dataWithJSONObject:v
                                        options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                          error:&e];
    if (data && [data writeToURL:_file options:NSDataWritingAtomic error:&e]) {
        _values = v;
        _last = data;
    }
    _errorMessage = e.localizedDescription;
    if (_changed)
        _changed();
}
- (void)setValueAt:(NSArray<NSString *> *)path value:(id)value {
    [self reload];
    if (_errorMessage) {
        NSBeep();
        return;
    }
    NSMutableDictionary *root = [_values mutableCopy], *d = root;
    for (NSUInteger i = 0; i + 1 < path.count; i++) {
        NSMutableDictionary *child = [d[path[i]] mutableCopy];
        if (i == 0 && ([path[i] isEqual:@"dark"] || [path[i] isEqual:@"light"]) &&
            ![path.lastObject isEqual:@"preset"]) {
            NSDictionary *active = XThemePresets(path[i])[child[@"preset"] ?: @""];
            if (active)
                child = [active mutableCopy];
        }
        d[path[i]] = child;
        d = child;
    }
    d[path.lastObject] = value;
    if (!Validate(root))
        [self write:root];
}
- (NSDictionary *)colors {
    NSString *mode = self.themeName;
    NSDictionary *custom = _values[mode];
    NSString *name = custom[@"preset"];
    return name.length ? (XThemePresets(mode)[name] ?: custom) : custom;
}
- (NSString *)themeName {
    NSString *m = _values[@"appearance"];
    if (![m isEqual:@"system"])
        return m;
    NSString *best = [NSApp.effectiveAppearance
        bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
    return [best isEqual:NSAppearanceNameDarkAqua] ? @"dark" : @"light";
}
- (NSURL *)fileURL {
    return _file;
}
- (void)openDirectory {
    if ([NSFileManager.defaultManager fileExistsAtPath:_file.path])
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ _file ]];
    else
        [NSWorkspace.sharedWorkspace openURL:_file.URLByDeletingLastPathComponent];
}
- (void)openFile {
    NSURL *editor = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.TextEdit"];
    if (editor)
        [NSWorkspace.sharedWorkspace openURLs:@[ _file ]
                         withApplicationAtURL:editor
                                configuration:NSWorkspaceOpenConfiguration.configuration
                            completionHandler:nil];
}
- (void)dealloc {
    if (_watch)
        dispatch_source_cancel(_watch);
    if (_fileWatch)
        dispatch_source_cancel(_fileWatch);
}
@end
