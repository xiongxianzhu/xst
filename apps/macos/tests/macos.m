// AppKit integration checks run with a private configuration directory.
#import "Workspace.h"
#import "Shortcuts.h"
#import "App.h"
#import "AppInfo.h"
#import "Motion.h"
#import "CapsuleField.h"
#import "Settings.h"
#import "RemoteHostsView.h"
#import "Updates.h"
#import <fcntl.h>

static void check(BOOL ok, NSString *reason) {
    if (!ok) {
        NSLog(@"FAIL %@", reason);
        exit(1);
    }
}
static BOOL waitFor(NSTimeInterval timeout, BOOL (^condition)(void)) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:timeout];
    do {
        if (condition())
            return YES;
        @autoreleasepool {
            NSDate *tick = [NSDate dateWithTimeIntervalSinceNow:.03];
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                untilDate:tick
                                                   inMode:NSDefaultRunLoopMode
                                                  dequeue:YES];
            if (event)
                [NSApp sendEvent:event];
            [NSApp updateWindows];
        }
    } while (limit.timeIntervalSinceNow > 0);
    return condition();
}
static void pump(double seconds) {
    waitFor(seconds, ^BOOL {
        return NO;
    });
}
static NSString *readFile(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}
static void committed(Terminal *t, NSString *text) {
    [t insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
}
static void returnKey(Terminal *t) { [t doCommandBySelector:@selector(insertNewline:)]; }

@interface ReleaseFixture : NSURLProtocol
@end
static NSString *releaseTag;
static BOOL releaseHasAssets;
static NSString *const ArmUpdateHash = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
static NSString *const IntelUpdateHash = @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
@implementation ReleaseFixture
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    return YES;
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r {
    return r;
}
- (void)startLoading {
    if (!releaseTag) {
        [self.client URLProtocol:self
                didFailWithError:[NSError errorWithDomain:NSURLErrorDomain
                                                     code:NSURLErrorNotConnectedToInternet
                                                 userInfo:nil]];
        return;
    }
    NSMutableDictionary *manifest = [@{@"version" : releaseTag, @"notes" : @"release notes"} mutableCopy];
    if (releaseHasAssets) {
        manifest[@"macos_arm64"] = @{@"file" : @"xst-0.2.0-arm64.dmg", @"sha256" : ArmUpdateHash};
        manifest[@"macos_x86_64"] = @{@"file" : @"xst-0.2.0-x86_64.dmg", @"sha256" : IntelUpdateHash};
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil];
    BOOL fallback = [self.request.HTTPMethod isEqual:@"HEAD"];
    NSString *expected = fallback ? @"/example/xst/releases/latest" : @"/example/xst/releases/latest/download/latest.json";
    check([self.request.URL.host isEqual:@"github.com"] && [self.request.URL.path isEqual:expected], @"更新请求地址");
    NSURL *finalURL = fallback ? [NSURL URLWithString:@"https://github.com/example/xst/releases/tag/v0.1.0"] : self.request.URL;
    NSHTTPURLResponse *response =
        [[NSHTTPURLResponse alloc] initWithURL:finalURL
                                    statusCode:[releaseTag isEqual:@"404"] ? 404 : (!fallback && [releaseTag isEqual:@"legacy"] ? 404 : 200)
                                   HTTPVersion:@"HTTP/1.1"
                                  headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:json];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {
}
@end
@interface UpdateProbe : Updates
@property(nonatomic, copy) NSString *result;
@property(nonatomic, copy) NSURL *releasePage;
@end
@implementation UpdateProbe
- (void)message:(NSString *)message detail:(NSString *)detail url:(NSURL *)url {
    self.result = message;
    self.releasePage = url;
}
@end
static void updateTests(void) {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.protocolClasses = @[ ReleaseFixture.class ];
    NSURLSession *network = [NSURLSession sessionWithConfiguration:config];
    for (NSArray *test in @[
             @[ @"", @"", @"尚未配置更新源" ], @[ @"example/xst", @"v0.1.0", @"当前已是最新版本" ],
             @[ @"example/xst", @"0.2.0", @"发现新版本 v0.2.0" ],
             @[ @"example/xst", NSNull.null, @"无法检查更新" ],
             @[ @"example/xst", @"legacy", @"当前已是最新版本" ],
             @[ @"example/xst", @"404", @"未找到公开的稳定发布版" ]
         ]) {
        releaseTag = test[1] == NSNull.null ? nil : test[1];
        UpdateProbe *u = [[UpdateProbe alloc] initWithRepository:test[0] version:@"0.1.0" session:network];
        [u check];
        check(waitFor(2,
                      ^BOOL {
                          return u.result != nil;
                      }) &&
                  [u.result isEqual:test[2]],
              test[2]);
        if ([releaseTag isEqual:@"0.2.0"])
            check(
                [u.releasePage.absoluteString isEqual:@"https://github.com/example/xst/releases/tag/v0.2.0"],
                @"稳定版下载页");
    }
#if defined(__x86_64__)
    NSString *key = @"xst.update.x86_64.example/xst";
    NSString *expectedHash = IntelUpdateHash;
#else
    NSString *key = @"xst.update.example/xst";
    NSString *expectedHash = ArmUpdateHash;
#endif
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id previous = [defaults objectForKey:key];
    [defaults removeObjectForKey:key];
    releaseTag = @"0.2.0";
    releaseHasAssets = YES;
    UpdateProbe *autoProbe = [[UpdateProbe alloc] initWithRepository:@"example/xst" version:@"0.1.0" session:network];
    [autoProbe startMonitoring];
    check(waitFor(8, ^BOOL { return [autoProbe.availableTag isEqual:@"v0.2.0"]; }) && !autoProbe.result,
          @"启动后静默检查，仅显示新版入口");
    [autoProbe stopMonitoring];
    NSMutableDictionary *state = [[defaults dictionaryForKey:key] mutableCopy];
    check([state[@"next"] timeIntervalSinceNow] > 86390, @"成功后 24 小时再查");
    check([state[@"sha256"] isEqual:expectedHash], @"更新识别当前架构的安装包校验值");
    state[@"ignored"] = @"v0.2.0";
    [defaults setObject:state forKey:key];
    [autoProbe startMonitoring];
    check(!autoProbe.availableTag, @"重启后保留忽略版本");
    releaseHasAssets = NO;
    [autoProbe check];
    check(waitFor(2, ^BOOL { return [autoProbe.result isEqual:@"发现新版本 v0.2.0"]; }), @"手动检查不受间隔与忽略限制");
    check(![defaults dictionaryForKey:key][@"sha256"], @"更新清单缺失对应安装包时清除旧校验值");
    [autoProbe stopMonitoring];
    if (previous) [defaults setObject:previous forKey:key]; else [defaults removeObjectForKey:key];
    [network finishTasksAndInvalidate];
}
static void capsuleAlignmentTest(void) {
    for (NSString *value in @[@"开发机", @"192.0.2.21", @"root", @"22", @"", @"#3388FF"]) {
        NSTextField *field = [XSTCapsuleField fieldWithText:value];
        field.placeholderString = @"使用 SSH 配置";
        for (CGFloat height = 24; height <= 32; height += 4) {
            field.frame = NSMakeRect(0, 0, 280, height);
            NSRect text = [field.cell drawingRectForBounds:field.bounds];
            check(NSHeight(text) == field.intrinsicContentSize.height &&
                  fabs(NSMidY(text) - NSMidY(field.bounds)) <= .5,
                  @"胶囊输入框按原生单行高度居中显示中文、地址、数字和占位提示");
        }
    }
}
static void savedRemoteHostsTest(void) {
    NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    Config *config = [[Config alloc] initWithDirectory:dir];
    NSString *identifier = NSUUID.UUID.UUIDString;
    NSDictionary *profile = @{@"id": identifier, @"name": @"开发机", @"host": @"dev.example.test",
                              @"user": @"developer", @"port": @2222, @"identityFile": @"~/test-key"};
    [config setValueAt:@[@"remoteHosts"] value:@[profile]];
    NSMutableDictionary *environment = [NSMutableDictionary dictionary];
    NSArray *keyArgs = XSSHArguments(profile, @"/tmp/xst-test/socket", environment);
    check([keyArgs containsObject:@"-i"] && !environment[@"SSH_ASKPASS"], @"旧主机仍使用 OpenSSH 私钥");
    NSMutableDictionary *passwordHost = [profile mutableCopy];
    passwordHost[@"passwordRef"] = @"prompt";
    check(XRemoteHostError(passwordHost) != nil, @"拒绝私钥与密码引用并存");
    [passwordHost removeObjectForKey:@"identityFile"];
    NSArray *promptArgs = XSSHArguments(passwordHost, @"/tmp/xst-test/socket", environment);
    check(!XRemoteHostError(passwordHost) && !XSSHPasswordAccount(passwordHost) &&
          [promptArgs containsObject:@"-oPreferredAuthentications=password"] && ![promptArgs containsObject:@"-i"] &&
          !environment[@"SSH_ASKPASS"], @"密码留空时由终端询问");
    passwordHost[@"passwordRef"] = @"invalid";
    check(XRemoteHostError(passwordHost) != nil, @"拒绝无效凭据引用");
    passwordHost[@"passwordRef"] = NSUUID.UUID.UUIDString;
    NSString *account = XSSHPasswordAccount(passwordHost);
    NSArray *storedArgs = XSSHArguments(passwordHost, @"/tmp/xst-test/socket", environment);
    check(!XRemoteHostError(passwordHost) && [environment[@"XST_SSH_ACCOUNT"] isEqual:account] &&
          [environment[@"SSH_ASKPASS_REQUIRE"] isEqual:@"force"] &&
          [environment[@"SSH_ASKPASS"] hasSuffix:@"/Contents/MacOS/xst-settings"] &&
          [storedArgs containsObject:@"-oNumberOfPasswordPrompts=1"] && ![storedArgs containsObject:@"-i"] &&
          [storedArgs containsObject:@"/tmp/xst-test/socket"], @"已存密码使用辅助进程并保留 SFTP 控制连接");
    for (NSString *key in @[@"host", @"user", @"port", @"id"]) {
        NSMutableDictionary *changed = [passwordHost mutableCopy];
        changed[key] = [key isEqual:@"port"] ? @22 : NSUUID.UUID.UUIDString;
        check(![XSSHPasswordAccount(changed) isEqual:account], @"账号、地址、端口或主机标识变更时密码不可复用");
    }
    passwordHost[@"password"] = @"invalid";
    check(XRemoteHostError(passwordHost) != nil, @"不允许配置明文密码");
    NSMutableDictionary *bad = [profile mutableCopy];
    bad[@"host"] = @"invalid host";
    [config setValueAt:@[@"remoteHosts"] value:@[bad]];
    check(XRemoteHostError(bad) && [config.values[@"remoteHosts"] isEqual:@[profile]],
          @"远程主机拒绝无效地址并保留已保存条目");
    [config setValueAt:@[@"remoteHosts"] value:@[profile, profile]];
    check([config.values[@"remoteHosts"] isEqual:@[profile]], @"拒绝重复远程主机 ID");
    Config *reopened = [[Config alloc] initWithDirectory:dir];
    check([reopened.values[@"remoteHosts"] isEqual:@[profile]] &&
          [XSSHDestination(reopened.values[@"remoteHosts"][0]) isEqual:@"developer@dev.example.test"],
          @"重开配置后保留 SSH 身份、端口和目标");
    RemoteHostsView *hosts = [[RemoteHostsView alloc] initWithConfig:reopened];
    [hosts refresh];
    __block NSString *chosen = nil;
    hosts.connect = ^(NSString *value) { chosen = value; };
    NSButton *button = hosts.hostButtons.firstObject;
    NSStackView *hostRow = (NSStackView *)button.superview;
    NSButton *more = hostRow.arrangedSubviews.lastObject;
    check(hosts.arrangedSubviews.firstObject == hosts.addButton && [hosts.addButton.title isEqual:@"添加主机"] &&
          hostRow.arrangedSubviews.count == 2 && button.image && [button.toolTip isEqual:@"developer@dev.example.test · 2222"],
          @"添加主机在列表上方，整行连接区保留地址与端口");
    check([[more.menu.itemArray valueForKey:@"title"] isEqual:@[@"编辑", @"删除"]] &&
          [more.menu.itemArray.firstObject.identifier isEqual:identifier] &&
          [more.menu.itemArray.lastObject.identifier isEqual:identifier] &&
          more.menu.itemArray.firstObject.target == hosts && more.menu.itemArray.lastObject.target == hosts,
          @"更多菜单的编辑和删除均绑定当前主机");
    check([button.title isEqual:@"开发机"] && [button sendAction:button.action to:button.target] &&
          [chosen isEqual:identifier], @"点击保存的主机通过持久 ID 请求正确目标");
    [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
}
static void settingsUpdateChecks(void) {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.protocolClasses = @[ReleaseFixture.class];
    NSURLSession *network = [NSURLSession sessionWithConfiguration:config];
    for (NSArray *fixture in @[
        @[@"v0.1.0", @"当前已是最新版本", @""],
        @[NSNull.null, @"无法检查更新", @""],
        @[@"v0.2.0", @"发现新版本 v0.2.0", @"v0.2.0"]
    ]) {
        releaseTag = fixture[0] == NSNull.null ? nil : fixture[0];
        UpdateProbe *updates = [[UpdateProbe alloc] initWithRepository:@"example/xst" version:@"0.1.0" session:network];
        __block NSUInteger replies = 0;
        void (^reply)(NSString *, NSString *) = ^(NSString *message, NSString *tag) {
            check([message containsString:fixture[1]] && [(tag ?: @"") isEqual:fixture[2]], @"设置更新返回对应状态与版本");
            if (!releaseTag) check([message containsString:@"\n"] &&
                [message componentsSeparatedByString:@"\n"].lastObject.length, @"失败状态包含实际错误详情");
            replies++;
        };
        [updates checkWithReply:reply];
        [updates checkWithReply:reply];
        check(waitFor(2, ^BOOL { return replies == 2; }) && !updates.result, @"设置查询共享进行中的检查且主终端不弹窗");
        if ([fixture[2] length]) {
            NSMutableDictionary *state = [updates valueForKey:@"state"];
            state[@"ignored"] = fixture[2];
            check(!updates.availableTag, @"已忽略版本不显示在终端标题栏");
            [updates checkWithReply:reply];
            check(replies == 3 && ![updates showReleaseForTag:@"v9.9.9"], @"手动查看已知版本立即返回且拒绝已过期的版本选择");
            check([updates showReleaseForTag:fixture[2]] && [updates.result isEqual:fixture[1]], @"显式查看复用已确认的发布信息");
            updates.result = nil;
            [updates setValue:fixture[2] forKey:@"transferTag"];
            [updates checkWithReply:^(NSString *message, NSString *tag) {
                check([message containsString:@"正在校验更新"] && [tag isEqual:fixture[2]], @"显示已有下载状态");
                replies++;
            }];
            check(replies == 4 && !updates.result, @"查询传输状态不重复请求或弹窗");
        }
    }
    [network finishTasksAndInvalidate];
}
@interface Terminal (ClipboardChecks)
- (BOOL)bracketedPasteEnabled;
- (uint64_t)boundaryAtPoint:(NSPoint)point;
- (BOOL)insertFilePathsFromBoard:(NSPasteboard *)board;
- (void)pasteFromBoard:(NSPasteboard *)board;
- (void)copyToBoard:(NSPasteboard *)board;
@end
static CALayer *firstPaintedRow(Terminal *term) {
    for (CALayer *layer in [term valueForKey:@"rowLayers"])
        if (layer.contents) return layer;
    return nil;
}
// Sample the actual row image at its displayed position, including after ring rotation.
static CALayer *paintedRowAt(Terminal *term, NSInteger index) {
    NSView *surface = [term valueForKey:@"renderer"];
    CGFloat ch = [[term valueForKey:@"ch"] doubleValue];
    NSPoint point = [surface convertPointToLayer:NSMakePoint(13, NSHeight(surface.bounds) - 12 - (index + .5) * ch)];
    for (CALayer *layer in [term valueForKey:@"rowLayers"])
        if (layer.contents && CGRectContainsPoint(layer.frame, point)) return layer;
    return nil;
}
static BOOL redOrBlueRow(CALayer *layer, BOOL red) {
    CGImageRef image = (__bridge CGImageRef)layer.contents;
    if (!image) return NO;
    uint8_t pixel[4] = {};
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(pixel, 1, 1, 8, 4, space,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    CGContextDrawImage(c, CGRectMake(0, 0, 1, 1), image);
    CGContextRelease(c);
    return pixel[3] == 255 && pixel[red ? 0 : 2] > 240 && pixel[red ? 2 : 0] < 16;
}
@interface ResizeProbe : Session
@property(nonatomic) NSUInteger changes;
@end
@implementation ResizeProbe
- (void)resizeCols:(int)cols rows:(int)rows { self.changes++; }
@end
static void liveResizeTest(Config *config) {
    ResizeProbe *session = [ResizeProbe new];
    Terminal *term = [[Terminal alloc] initWithConfig:config session:session];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 540, 320)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    win.contentView = term;
    [win center];
    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [win makeFirstResponder:term];
    [term consume:[@"stable row\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(3, ^BOOL { return win.keyWindow && firstPaintedRow(term) && [term valueForKey:@"caret"]; }),
          @"缩放前终端与光标已显示");
    for (NSAppearanceName mode in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        win.appearance = [NSAppearance appearanceNamed:mode];
        pump(.1);
        id pixels = firstPaintedRow(term).contents;
        id caret = [term valueForKey:@"caret"];
        int cols = term.cols, rows = term.rows;
        session.changes = 0;
        [term viewWillStartLiveResize];
        for (int i = 0; i < 20; ++i) {
            [win setContentSize:NSMakeSize(290 + i * 9, 170 + i * 4)];
            [win.contentView layoutSubtreeIfNeeded];
            pump(.01);
            check(term.cols == cols && term.rows == rows && session.changes == 0 &&
                  firstPaintedRow(term).contents == pixels && [term valueForKey:@"caret"] == caret,
                  @"连续缩放复用原行图像和光标，不逐帧通知 shell");
        }
        [term consume:[@"live output\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
        pump(.04);
        check(paintedRowAt(term, 1) != nil, @"缩放中仍实时显示终端输出");
        [win setContentSize:[mode isEqual:NSAppearanceNameAqua] ? NSMakeSize(380, 215) : NSMakeSize(540, 320)];
        [term viewDidEndLiveResize];
        check(session.changes == 1 && term.cols != cols && term.rows != rows &&
              firstPaintedRow(term) && win.firstResponder == term && [term valueForKey:@"caret"],
              @"缩放结束仅提交一次网格变化并保留画面和焦点");
    }
    [win close];
}
static void compositionStabilityTest(Config *config) {
    Terminal *term = [[Terminal alloc] initWithConfig:config session:[Session new]];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 320, 160)
                                               styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                 backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    win.contentView = term;
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
    [win makeFirstResponder:term];
    [term consume:[@"$ " dataUsingEncoding:NSUTF8StringEncoding]];
    for (NSAppearanceName mode in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        win.appearance = [NSAppearance appearanceNamed:mode];
        check(waitFor(2, ^BOOL { return win.keyWindow && firstPaintedRow(term) != nil; }),
              @"预编辑测试窗口完成绘制");
        NSView *surface = [term valueForKey:@"renderer"];
        [surface displayIfNeeded];
        NSRect paneFrame = surface.frame;
        check(NSEqualRects(paneFrame, term.bounds), @"输入画布与分屏对齐");
        id pixels = firstPaintedRow(term).contents;
        NSRect anchor = [term firstRectForCharacterRange:NSMakeRange(0, 0) actualRange:NULL];
        NSView *overlay = nil;
        for (NSString *text in @[@"n", @"ni", @"ni'hao", @"你好", @"拟好", @"你"]) {
            [term setMarkedText:text selectedRange:NSMakeRange(text.length, 0)
               replacementRange:NSMakeRange(NSNotFound, 0)];
            pump(.03);
            NSRect candidate = [term firstRectForCharacterRange:term.selectedRange actualRange:NULL];
            NSView *current = [term valueForKey:@"markedView"];
            check(current.window == win && (!overlay || overlay == current), @"组词和切换候选复用同一预编辑视图");
            check(NSEqualPoints(anchor.origin, candidate.origin) && NSEqualRects(paneFrame, surface.frame) &&
                  pixels == firstPaintedRow(term).contents, @"拼音、候选和退格不移动锚点或重建终端画布");
            overlay = current;
        }
        [term unmarkText];
        check(!overlay.superview && NSEqualRects(paneFrame, surface.frame) &&
              win.firstResponder == term && !term.hasMarkedText, @"取消组词恢复光标及输入焦点");
    }
    [term consume:[@"\033[H\033[2J\033[48;2;255;0;0m \033[0m\r\n\033[48;2;0;0;255m \033[0m"
        dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(2, ^BOOL { return redOrBlueRow(paintedRowAt(term, 0), YES) && redOrBlueRow(paintedRowAt(term, 1), NO); }),
          @"终端首行和次行实际呈现红、蓝背景");
    for (NSColorSpace *space in @[NSColorSpace.sRGBColorSpace, NSColorSpace.displayP3ColorSpace]) {
        win.colorSpace = space;
        // Setting a profile on one screen does not emit AppKit's display-move callback.
        [term viewDidChangeBackingProperties];
        check(waitFor(2, ^BOOL {
            CALayer *layer = paintedRowAt(term, 1);
            CGImageRef image = (__bridge CGImageRef)layer.contents;
            return image && CFEqual(CGImageGetColorSpace(image), space.CGColorSpace) && redOrBlueRow(layer, NO);
        }), @"窗口切换 sRGB / Display P3 后行位图使用新的色彩空间，蓝色校色正确");
    }
    CALayer *blue = paintedRowAt(term, 1);
    id bluePixels = blue.contents;
    NSUInteger painted = 0;
    for (CALayer *layer in [term valueForKey:@"rowLayers"]) if (layer.contents) painted++;
    check(painted == 2 && NSWidth(blue.bounds) <= [[term valueForKey:@"cw"] doubleValue] + 1,
          @"每行位图只覆盖可见字符，空行无位图");
    NSString *scroll = [NSString stringWithFormat:@"\033[%d;1H\r\n", term.rows];
    [term consume:[scroll dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(2, ^BOOL { return paintedRowAt(term, 0) == blue && blue.contents == bluePixels &&
        redOrBlueRow(blue, NO) && !paintedRowAt(term, 1); }), @"滚屏复用原图层并正确移动像素，露出的空行清除");
    [win close];
}
static void shellTest(NSString *path, Config *config, NSURL *dir) {
    Session *session = [Session new];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 740, 400)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    Terminal *term = [[Terminal alloc] initWithConfig:config session:session];
    win.contentView = term;
    [win orderFront:nil];
    [win makeFirstResponder:term];
    config.changed = ^{
        [term applyConfig];
    };
    __block BOOL ended = NO;
    NSMutableData *raw = [NSMutableData data];
    session.output = ^(NSData *d) {
        [raw appendData:d];
        [term consume:d];
    };
    session.ended = ^{
        ended = YES;
    };
    NSString *failure = [session start:path cols:term.cols rows:term.rows];
    check(failure == nil, failure);
    pump(.8);
    __block NSTimeInterval elapsed = 0;
    term.commandFinished = ^(NSTimeInterval duration) { elapsed = duration; };
    committed(term, @" sleep 0.3; false");
    returnKey(term);
    check(waitFor(5, ^BOOL { return elapsed >= .2; }),
          [path stringByAppendingString:@" 在复合命令结束时报告耗时"]);
    NSString *file = [[dir URLByAppendingPathComponent:path.lastPathComponent] path];
    if ([path isEqual:@"/bin/zsh"]) {
        NSURL *fixture = [dir URLByAppendingPathComponent:@"fullscreen.txt"];
        [@"FULLSCREEN-CONTENT\n" writeToURL:fixture atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *database = [NSFileManager.defaultManager.currentDirectoryPath
            stringByAppendingPathComponent:@"build/xst.app/Contents/Resources/terminfo"];
        check([XTerminalTypeInDatabase(database) isEqual:@"xterm-xst"], @"已编译的能力库选择 xterm-xst");
        check([XTerminalTypeInDatabase(dir.path) isEqual:@"xterm-256color"], @"缺少条目时选择 xterm-256color");
        NSArray<NSArray<NSString *> *> *programs = @[
            @[ [NSString stringWithFormat:@"/usr/bin/less -+F -+X '%@'", fixture.path], @"FULLSCREEN-CONTENT", @"q" ],
            @[ [NSString stringWithFormat:@"TERMINFO='%@' TERM=xterm-xst /usr/bin/less -+F -+X '%@'",
                database, fixture.path], @"FULLSCREEN-CONTENT", @"q" ],
            @[ [NSString stringWithFormat:@"/usr/bin/vim -Nu NONE -i NONE -n -R '%@'", fixture.path], @"FULLSCREEN-CONTENT", @":q!\r" ],
            @[ @"/usr/bin/top -n 2 -s 1", @"Processes:", @"q" ],
        ];
        for (NSArray<NSString *> *program in programs) {
            [raw setLength:0];
            committed(term, [@" " stringByAppendingString:program[0]]);
            returnKey(term);
            NSData *enter = [@"\033[?1049h" dataUsingEncoding:NSUTF8StringEncoding];
            check(waitFor(6, ^BOOL {
                return [raw rangeOfData:enter options:0 range:NSMakeRange(0, raw.length)].location != NSNotFound &&
                       [term findText:program[1] backward:YES];
            }), [program[0] stringByAppendingString:@" 使用备用屏显示内容"]);
            committed(term, program[2]);
            NSData *leave = [@"\033[?1049l" dataUsingEncoding:NSUTF8StringEncoding];
            check(waitFor(4, ^BOOL {
                return [raw rangeOfData:leave options:0 range:NSMakeRange(0, raw.length)].location != NSNotFound;
            }) && ![term findText:program[1] backward:YES], [program[0] stringByAppendingString:@" 退出后恢复主屏"]);
        }
    }
    NSString *command = @" printf '%s\\n' '";
    committed(term, command);
    [term setMarkedText:@"待取消"
           selectedRange:NSMakeRange(3, 0)
        replacementRange:NSMakeRange(NSNotFound, 0)];
    check(term.hasMarkedText, @"预编辑");
    [term unmarkText];
    [term setMarkedText:@"曲尾" selectedRange:NSMakeRange(2, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    NSRect first = [term firstRectForCharacterRange:NSMakeRange(0, 0) actualRange:NULL];
    int beforeCols = term.cols, beforeRows = term.rows;
    [term viewWillStartLiveResize];
    [win setContentSize:NSMakeSize(500, 230)];
    [win setContentSize:NSMakeSize(650, 330)];
    check(term.cols == beforeCols && term.rows == beforeRows && term.hasMarkedText,
          @"拖动窗口时保留原有网格和输入法组合文字");
    [term viewDidEndLiveResize];
    [config setValueAt:@[ @"font", @"size" ] value:@16];
    pump(.15);
    NSRect after = [term firstRectForCharacterRange:NSMakeRange(0, 0) actualRange:NULL];
    check(!NSEqualRects(first, after), @"输入法坐标随网格变化");
    committed(term, @"曲尾科技");
    check(!term.hasMarkedText, @"确认后清除预编辑");
    committed(term, [NSString stringWithFormat:@"' > '%@'; stty size >> '%@'; printf '%%s\\n' \"$TERM\" >> '%@'",
                     file, file, file]);
    BOOL usesBracketedPaste = term.bracketedPasteEnabled;
    elapsed = 0;
    returnKey(term);
    NSString *expected = [NSString stringWithFormat:@"曲尾科技\n%d %d\n%@\n", term.rows, term.cols,
                          XTerminalTypeInDatabase(@"/usr/share/terminfo")];
    BOOL ok = waitFor(15, ^BOOL {
        // The file can be complete before the shell has restored its input modes.
        return elapsed > 0 && (!usesBracketedPaste || term.bracketedPasteEnabled) && [readFile(file) isEqual:expected];
    });
    check(ok, [NSString
                  stringWithFormat:@"%@ 中文命令 / 行列 / TERM，期望 %@，收到 %@", path, expected, readFile(file)]);
    NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
    [board setString:@"第一行\r\n\r\nlast" forType:NSPasteboardTypeString];
    NSString *dest = [file stringByAppendingString:@".paste"];
    committed(term, @" printf '%s' '");
    [term pasteFromBoard:board];
    committed(term, [NSString stringWithFormat:@"' > '%@'", dest]);
    returnKey(term);
    check(waitFor(6,
                  ^BOOL {
                      return [readFile(dest) isEqual:@"第一行\n\nlast"];
                  }),
          @"多行剪贴板保留空行");
    [board clearContents];
    NSString *odd = [file stringByAppendingString:@". 中文'$(x)\\a"];
    [board writeObjects:@[[NSURL fileURLWithPath:odd], dir]];
    NSString *dropResult = [file stringByAppendingString:@".drop"];
    committed(term, [NSString stringWithFormat:@" printf '%%s\\n' > '%@' ", dropResult]);
    check([term insertFilePathsFromBoard:board], @"接受多项文件路径拖放");
    pump(.1);
    check(!readFile(dropResult), @"拖入路径后等待回车");
    returnKey(term);
    NSString *arguments = [NSString stringWithFormat:@"%@\n%@\n", odd, dir.path];
    check(waitFor(6, ^BOOL { return [readFile(dropResult) isEqual:arguments]; }), @"文件与目录路径作为独立参数传递");
    [board releaseGlobally];
    committed(term, @" sleep 20");
    returnKey(term);
    pump(.15);
    unsigned char intr = 3;
    [session send:[NSData dataWithBytes:&intr length:1]];
    pump(.1);
    committed(term, @"exit");
    returnKey(term);
    check(waitFor(4,
                  ^BOOL {
                      return ended;
                  }),
          @"Ctrl+C 后 exit 回收");
    NSData *warning = [@"could not read response to Primary Device" dataUsingEncoding:NSUTF8StringEncoding];
    check([raw rangeOfData:warning options:0 range:NSMakeRange(0, raw.length)].location == NSNotFound,
          @"fish 设备协商超时");
    config.changed = nil;
    session.output = nil;
    [win close];
    NSLog(@"PASS %@ 登录、中文提交、缩放、Ctrl+C 和退出", path);
}
static void menuAction(NSMenu *menu, NSString *name) {
    [menu update];
    NSInteger idx = [menu indexOfItemWithTitle:name];
    check(idx >= 0, name);
    NSMenuItem *item = [menu itemAtIndex:idx];
    check([NSApp sendAction:item.action to:item.target from:item], name);
}
static void shortcut(NSMenu *menu, NSWindow *win, NSString *letters, NSEventModifierFlags modifiers,
                     unsigned short code) {
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                      location:NSZeroPoint
                                 modifierFlags:modifiers
                                     timestamp:NSProcessInfo.processInfo.systemUptime
                                  windowNumber:win.windowNumber
                                       context:nil
                                    characters:letters
                   charactersIgnoringModifiers:letters
                                     isARepeat:NO
                                       keyCode:code];
    check([menu performKeyEquivalent:event], [NSString stringWithFormat:@"快捷键 %@", letters]);
}
static void tabMouse(NSWindow *window, NSEventType type, NSPoint point, NSInteger clicks) {
    NSEvent *event = [NSEvent mouseEventWithType:type
                                        location:point
                                   modifierFlags:0
                                       timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:window.windowNumber
                                         context:nil
                                     eventNumber:1
                                      clickCount:clicks
                                        pressure:1];
    [window sendEvent:event];
}
static NSPoint tabCenter(NSButton *button) {
    return [button convertPoint:NSMakePoint(NSMidX(button.bounds), NSMidY(button.bounds)) toView:nil];
}
static void verifyShellInput(NSWindow *window) {
    NSString *probe = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *command = [NSString stringWithFormat:@"echo ok > '%@'", probe];
    for (NSString *input in @[command, @"\r"]) {
        [window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                         timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                                           context:nil characters:input charactersIgnoringModifiers:input
                                         isARepeat:NO keyCode:[input isEqual:@"\r"] ? 36 : 14]];
    }
    check(waitFor(4, ^BOOL { return [readFile(probe) isEqual:@"ok\n"]; }), @"当前终端直接接受键盘输入并执行命令");
    [NSFileManager.defaultManager removeItemAtPath:probe error:nil];
}
static void checkSearchInsets(NSSearchField *field) {
    [field.window.contentView layoutSubtreeIfNeeded];
    NSImageView *icon = nil;
    for (NSView *view in field.superview.subviews)
        if ([view isKindOfClass:NSImageView.class]) icon = (NSImageView *)view;
    NSText *editor = field.currentEditor;
    NSRect text = [editor convertRect:NSIntersectionRect(editor.visibleRect, editor.bounds) toView:field.superview];
    check(icon && editor && NSMaxX(icon.frame) + 4 <= NSMinX(text) &&
          fabs(NSMidY(icon.frame) - NSMidY(field.frame)) <= 1 &&
          ![(NSSearchFieldCell *)field.cell searchButtonCell] && [(NSSearchFieldCell *)field.cell cancelButtonCell],
          @"搜索图标、编辑区和原生清空操作独立，不遮挡占位文字与光标");
}
static NSData *buttonSnapshot(NSButton *button) {
    NSBitmapImageRep *rep = [button bitmapImageRepForCachingDisplayInRect:button.bounds];
    [button cacheDisplayInRect:button.bounds toBitmapImageRep:rep];
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}
static void searchPanelTest(Config *cfg) {
    NSWindow *win = [[NSClassFromString(@"TerminalWindow") alloc] initWithContentRect:NSMakeRect(0, 0, 295, 180)
                                               styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    [NSApp activateIgnoringOtherApps:YES];
    Workspace *ws = [[Workspace alloc] initWithConfig:cfg shell:@"/bin/sh"];
    [win setValue:ws forKey:@"workspace"];
    win.contentView = ws;
    [win makeKeyAndOrderFront:nil];
    [ws newTab:nil];
    Terminal *first = (id)win.firstResponder;
    NSMenu *menu = ws.sessionMenu;
    pump(.5);
    [first consume:[@"\r\nfind-test-output find-test-output\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    int cols = first.cols, rows = first.rows;
    for (NSAppearanceName appearance in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        win.appearance = [NSAppearance appearanceNamed:appearance];
        [win makeKeyAndOrderFront:nil];
        check(waitFor(2, ^BOOL { return win.keyWindow && NSApp.active; }), @"搜索测试窗口获得焦点");
        menuAction(menu, @"搜索历史输出…");
        NSSearchField *field = [ws valueForKey:@"searchField"];
        NSTextField *counter = [ws valueForKey:@"matchCount"];
        NSView *bar = [ws valueForKey:@"searchBar"];
        [ws layoutSubtreeIfNeeded];
        NSBox *well = [ws valueForKey:@"searchWell"];
        NSRect inner = [well convertRect:well.bounds toView:bar];
        check([(NSBox *)bar cornerRadius] == 18 && well.cornerRadius == 14 &&
              fabs(NSMinX(inner) - 4) < 1 && fabs(NSHeight(inner) - 28) < 1,
              @"搜索栏内外圆角同心，输入区内缩四点");
        checkSearchInsets(field);
        check(field.focusRingType == NSFocusRingTypeNone, @"搜索输入框聚焦时关闭系统粗边框");
        check(!win.attachedSheet && field.currentEditor == win.firstResponder && first.cols == cols && first.rows == rows &&
              NSContainsRect(ws.bounds, bar.frame) && NSMaxX(bar.frame) >= NSMaxX(ws.bounds)-6 &&
              NSMaxY(bar.frame) >= NSMaxY(ws.bounds)-6, [NSString stringWithFormat:@"右上角搜索栏 %@，窗口 %@，焦点 %@，网格 %d×%d -> %d×%d", NSStringFromRect(bar.frame), NSStringFromRect(ws.bounds), win.firstResponder, cols, rows, first.cols, first.rows]);
        NSTextView *editor = (NSTextView *)field.currentEditor;
        [editor selectAll:nil];
        [editor insertText:@"find-test-output" replacementRange:editor.selectedRange];
        checkSearchInsets(field);
        check([counter.stringValue isEqual:@"2/2"], @"显示当前项和匹配总数");
        [ws layoutSubtreeIfNeeded];
        NSPoint input = [field convertPoint:NSMakePoint(NSMidX(field.searchTextBounds), NSMidY(field.searchTextBounds)) toView:nil];
        NSPoint clear = [field convertPoint:NSMakePoint(NSMidX(field.cancelButtonBounds), NSMidY(field.cancelButtonBounds)) toView:nil];
        check([ws searchCursorAtWindowPoint:input] == NSCursor.IBeamCursor &&
              [ws searchCursorAtWindowPoint:clear] == NSCursor.arrowCursor &&
              [ws searchCursorAtWindowPoint:[well convertPoint:NSMakePoint(12, 14) toView:nil]] == NSCursor.arrowCursor &&
              ![ws searchCursorAtWindowPoint:NSMakePoint(8, 8)], @"仅搜索文字区显示 I 形光标，清空与放大镜显示箭头");
        tabMouse(win, NSEventTypeMouseMoved, input, 0);
        check(NSCursor.currentCursor == NSCursor.IBeamCursor, @"搜索框文字区鼠标显示 I 形");
        NSStackView *stack = (NSStackView *)counter.superview;
        for (NSView *item in stack.arrangedSubviews) {
            if (item == well) continue;
            NSPoint center = [item convertPoint:NSMakePoint(NSMidX(item.bounds), NSMidY(item.bounds)) toView:nil];
            tabMouse(win, NSEventTypeMouseMoved, center, 0);
            check(NSCursor.currentCursor == NSCursor.arrowCursor && field.currentEditor == win.firstResponder,
                  @"计数、匹配导航和关闭按钮显示箭头且不改变输入焦点");
            if (![item isKindOfClass:NSButton.class]) continue;
            NSButton *action = (NSButton *)item;
            [action mouseExited:[NSEvent new]];
            NSData *rest = buttonSnapshot(action);
            [action mouseEntered:[NSEvent new]];
            check(NSEqualSizes(action.bounds.size, NSMakeSize(28, 28)) && !action.bordered &&
                  ![rest isEqual:buttonSnapshot(action)] && field.currentEditor == win.firstResponder,
                  @"搜索操作悬停时出现圆形底色且保留输入焦点");
            [action mouseExited:[NSEvent new]];
            check([rest isEqual:buttonSnapshot(action)], @"移出后清除搜索按钮底色");
        }
        [editor doCommandBySelector:@selector(moveUp:)];
        check([counter.stringValue isEqual:@"1/2"], @"向上切换命中");
        [[ws valueForKey:@"nextMatch"] performClick:nil];
        check([counter.stringValue isEqual:@"2/2"], @"向下按钮切换命中");
        [win makeFirstResponder:field];
        [(NSTextView *)field.currentEditor doCommandBySelector:@selector(insertNewline:)];
        verifyShellInput(win);
        check(bar.window == win && win.firstResponder == first, @"搜索栏打开时仍然可以执行 shell 命令");
        menuAction(menu, @"搜索历史输出…");
        [(NSTextView *)field.currentEditor doCommandBySelector:@selector(cancelOperation:)];
        check(!bar.window && win.firstResponder == first, @"关闭后返回原分屏");
    }
    win.appearance = nil;
    [ws stop];
    [win close];
}
@interface TabHoverTestWindow : NSWindow
@property(nonatomic) NSPoint testMouse;
@property(nonatomic) BOOL useTestMouse;
@end
@implementation TabHoverTestWindow
- (NSPoint)mouseLocationOutsideOfEventStream {
    return self.useTestMouse ? self.testMouse : super.mouseLocationOutsideOfEventStream;
}
@end
static void moveTabPointer(TabHoverTestWindow *win, Workspace *ws, NSPoint point) {
    win.testMouse = point;
    win.useTestMouse = YES;
    [ws mouseMoved:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:point
        modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber
        context:nil eventNumber:0 clickCount:0 pressure:0]];
}
static void pointAtTab(TabHoverTestWindow *win, Workspace *ws, NSButton *button) {
    moveTabPointer(win, ws, tabCenter(button));
}
static void tabHoverTest(Config *cfg) {
    TabHoverTestWindow *win = [[TabHoverTestWindow alloc] initWithContentRect:NSMakeRect(0, 0, 290, 180)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    Workspace *ws = [[Workspace alloc] initWithConfig:cfg shell:@"/bin/sh"];
    win.contentView = ws;
    [win center];
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
    check(waitFor(3, ^BOOL { return NSApp.active && win.keyWindow; }), @"悬停测试窗口已激活");
    for (NSUInteger i = 0; i < 4; i++) [ws newTab:nil];
    [ws layoutSubtreeIfNeeded];
    NSScrollView *scroll = [ws valueForKey:@"strip"];
    NSClipView *clip = scroll.contentView;
    NSView *glass = [ws valueForKey:@"selectedGlass"];
    NSArray *tabs = [[ws valueForKey:@"tabs"] valueForKey:@"button"];
    NSView *material = [glass valueForKey:@"material"];
    check(glass.layer.masksToBounds && glass.layer.cornerRadius == 15 && glass.layer.borderWidth == 0 &&
          NSContainsRect(material.frame, NSInsetRect(glass.bounds, -1, -1)), @"玻璃边缘和投影裁切到可见区域之外");
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        check([material isKindOfClass:NSGlassEffectView.class] && ((NSGlassEffectView *)material).style == NSGlassEffectViewStyleClear,
              @"选中标签使用系统清透玻璃");
    } else
#endif
    {
        check([material isKindOfClass:NSVisualEffectView.class], @"旧系统使用单层磨砂材质");
    }
    NSButton *selected = tabs.lastObject;
    NSRect titleFrame = [[tabs[0] valueForKey:@"titleView"] frame];
    NSString *originalTheme = cfg.values[@"appearance"];
    check(NSContainsRect(clip.bounds, selected.frame) && ![[selected valueForKey:@"showsHint"] boolValue],
          @"窄窗口优先显示完整选中标签，收起快捷键");
    BOOL solid = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ||
                 NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast;
    check(glass.hidden == solid &&
          scroll.borderType == NSNoBorder && !selected.bordered && selected.focusRingType == NSFocusRingTypeNone,
          @"当前标签选中底色稳定，标签栏与焦点无描边");
    NSButton *close = [tabs[0] valueForKey:@"closeButton"];
    NSButton *add = [ws valueForKey:@"add"];
    NSResponder *focus = win.firstResponder;
    [win setContentSize:NSMakeSize(1439, 180)];
    [ws layoutSubtreeIfNeeded];
    check(NSWidth(scroll.documentView.frame) == NSWidth(clip.bounds) &&
          NSMaxX(selected.frame) == NSWidth(clip.bounds) - 8 &&
          NSMinX(add.frame) == NSMaxX(scroll.frame) + 4 && NSWidth(add.frame) == 32,
          @"宽窗口四个标签填满可用区域，余数不产生空白或滚动");
    [win setContentSize:NSMakeSize(290, 180)];
    [ws layoutSubtreeIfNeeded];
    NSWindow *other = [[NSWindow alloc] initWithContentRect:win.frame styleMask:NSWindowStyleMaskTitled
                                                 backing:NSBackingStoreBuffered defer:NO];
    other.releasedWhenClosed = NO;
    for (NSAppearanceName mode in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        win.appearance = [NSAppearance appearanceNamed:mode];
        [cfg setValueAt:@[@"appearance"] value:[mode isEqual:NSAppearanceNameAqua] ? @"light" : @"dark"];
        [ws applyConfig];
        win.backgroundColor = XColor(cfg.colors[@"background"]);
        [clip scrollToPoint:NSZeroPoint];
        NSPoint targetPoint = [win convertPointToScreen:tabCenter(tabs[0])];
        check(waitFor(3, ^BOOL {
            return [NSWindow windowNumberAtPoint:targetPoint belowWindowWithWindowNumber:0] == win.windowNumber;
        }), @"标签栏测试位置未被其他窗口遮挡");
        pointAtTab(win, ws, tabs[0]);
        for (NSNumber *index in @[@0, @1, @0]) {
            NSButton *target = tabs[index.unsignedIntegerValue];
            NSButton *first = tabs[0];
            [clip scrollToPoint:NSMakePoint(NSMinX(target.frame) - NSMinX(first.frame), 0)];
            check(NSMidX(glass.frame) == NSMidX(selected.frame) && NSHeight(glass.frame) == 30 &&
                  NSEqualRects(titleFrame, [[first valueForKey:@"titleView"] frame]),
                  @"滚动悬停不移动选中标签的玻璃底层，关闭按钮不挤动标题");
            for (NSButton *button in tabs) {
                BOOL expected = button == target;
                check([[button valueForKey:@"hover"] boolValue] == expected &&
                      [[button valueForKey:@"closeButton"] isHidden] != expected,
                      [NSString stringWithFormat:@"期望标签 %@，实际标签 %ld hover=%@ hidden=%d clip=%@ mouse=%@",
                       index, (long)button.tag, [button valueForKey:@"hover"], [[button valueForKey:@"closeButton"] isHidden],
                       NSStringFromRect(clip.bounds), NSStringFromPoint(win.testMouse)]);
            }
        }
        NSView *hoverFill = [tabs[0] valueForKey:@"fill"];
        check(waitFor(1, ^BOOL {
            return hoverFill.alphaValue > 0 && (glass.hidden || hoverFill.alphaValue < .5) &&
                   [[tabs[1] valueForKey:@"fill"] alphaValue] == 0;
        }), @"快速悬停仅保留最后一个标签的淡色填充");
        NSData *closeRest = buttonSnapshot(close);
        NSData *addRest = buttonSnapshot(add);
        pointAtTab(win, ws, close);
        check(closeRest && ![closeRest isEqual:buttonSnapshot(close)] &&
              [addRest isEqual:buttonSnapshot(add)], @"只有鼠标下的关闭按钮显示圆形底色");
        pointAtTab(win, ws, tabs[0]);
        check([closeRest isEqual:buttonSnapshot(close)], @"鼠标离开关闭按钮时立即清除圆形底色");
        pointAtTab(win, ws, add);
        check(![[tabs[0] valueForKey:@"hover"] boolValue] && close.hidden && ![addRest isEqual:buttonSnapshot(add)], @"移到加号时只高亮新标签按钮");
        [other makeKeyAndOrderFront:nil];
        check(waitFor(3, ^BOOL { return other.keyWindow; }) &&
              ![[add valueForKey:@"hover"] boolValue], @"其他窗口获得焦点时清除加号的悬停状态");
        [other orderOut:nil];
        [win makeKeyAndOrderFront:nil];
        check(waitFor(3, ^BOOL { return win.keyWindow; }), @"悬停测试窗口重新获得焦点");
        moveTabPointer(win, ws, NSMakePoint(10, 10));
        check([addRest isEqual:buttonSnapshot(add)], @"鼠标离开加号时立即清除圆形底色");
        check(win.firstResponder == focus, @"滚动标签栏保留输入焦点");
    }
    [cfg setValueAt:@[@"appearance"] value:originalTheme];
    verifyShellInput(win);
    [other close];
    [ws stop];
    [win close];
}
@interface Workspace (ContextMenuFixture)
- (NSString *)start:(Terminal *)pane shell:(NSString *)shell;
@end
// Exercise the SSH pane lifecycle with a real private PTY and no network dependency.
@interface ContextMenuWorkspace : Workspace
@end
@implementation ContextMenuWorkspace
- (NSString *)start:(Terminal *)pane shell:(NSString *)shell {
    NSDictionary *profile = pane.session.remoteHost;
    pane.session.remoteHost = nil;
    NSString *error = [super start:pane shell:shell];
    pane.session.remoteHost = profile;
    return error;
}
@end
static NSMenu *paneMenu(Terminal *pane) {
    NSWindow *win = pane.window;
    NSPoint point = [pane convertPoint:NSMakePoint(NSMidX(pane.bounds), NSMidY(pane.bounds)) toView:nil];
    NSView *hit = [win.contentView hitTest:[win.contentView.superview convertPoint:point fromView:nil]];
    check(hit == pane, @"右击终端内容命中对应分屏");
    NSEvent *event = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:point modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil
        eventNumber:0 clickCount:1 pressure:1];
    return [hit menuForEvent:event];
}
static NSMenu *remoteMenu(Terminal *pane) {
    return [paneMenu(pane) itemWithTitle:@"连接 SSH 主机"].submenu;
}
static void paneContextMenuTest(void) {
    NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    Config *cfg = [[Config alloc] initWithDirectory:dir];
    [cfg setValueAt:@[@"remoteHosts"] value:@[@{@"id":NSUUID.UUID.UUIDString, @"name":@"测试主机", @"host":@"test.invalid"}]];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 480)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    Workspace *ws = [[ContextMenuWorkspace alloc] initWithConfig:cfg shell:@"/bin/sh"];
    win.contentView = ws;
    [win center];
    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [ws newTab:nil];
    Terminal *original = (id)win.firstResponder;
    NSMenu *menu = paneMenu(original);
    check([menu itemWithTitle:@"拷贝"].target == original && [menu itemWithTitle:@"粘贴"].target == original,
          @"上下文编辑操作指向命中的终端");
    menuAction(menu, @"向右分屏");
    Terminal *other = (id)win.firstResponder;
    for (NSString *name in @[@"向左分屏", @"向右分屏", @"向上分屏", @"向下分屏"]) {
        [win makeFirstResponder:other];
        menuAction(paneMenu(original), name);
        Terminal *added = (id)win.firstResponder;
        NSRect a = [added convertRect:added.bounds toView:nil], b = [original convertRect:original.bounds toView:nil];
        BOOL positioned = [name isEqual:@"向左分屏"] ? NSMaxX(a) <= NSMinX(b) :
            [name isEqual:@"向右分屏"] ? NSMinX(a) >= NSMaxX(b) :
            [name isEqual:@"向上分屏"] ? NSMinY(a) >= NSMaxY(b) : NSMaxY(a) <= NSMinY(b);
        check(positioned && added.superview == original.superview && other.superview != original.superview,
              [@"在命中面板的正确一侧创建并聚焦新终端：" stringByAppendingString:name]);
        [win makeFirstResponder:other];
        menuAction(paneMenu(added), @"关闭当前终端");
        check(!added.window && win.firstResponder == other && original.window == win, @"关闭上下文目标保留活动的旁侧终端");
    }
    NSString *file = [dir.path stringByAppendingPathComponent:@"typed"];
    [original.session send:[[NSString stringWithFormat:@"cat > '%@'\r",file] dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(3, ^BOOL { return [NSFileManager.defaultManager fileExistsAtPath:file]; }), @"原终端正在运行交互程序");
    menuAction(remoteMenu(original), @"测试主机");
    Terminal *remote = (id)win.firstResponder;
    check([[ws valueForKey:@"tabs"] count] == 1 && !original.window && remote.window == win && other.window == win &&
          [remote.session.remoteHost[@"name"] isEqual:@"测试主机"] && [readFile(file) isEqual:@""],
          @"SSH 只替换命中面板的显示，原程序未收到命令");
    [ws newTab:nil];
    Terminal *front = (id)win.firstResponder;
    [remote.session send:[@"exit\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(4, ^BOOL { return !remote.session.ended; }) && win.firstResponder == front,
          @"后台标签 SSH 退出保留当前焦点");
    menuAction(ws.sessionMenu, @"上一个标签页");
    check(win.firstResponder == original && original.window == win && other.window == win, @"回到后台恢复的原终端");
    [original.session send:[@"kept\r\004" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(3, ^BOOL { return [readFile(file) isEqual:@"kept\n"]; }), @"恢复后继续使用同一个交互程序");
    menuAction(remoteMenu(original), @"测试主机");
    remote = (id)win.firstResponder;
    menuAction(remoteMenu(remote), @"测试主机");
    Terminal *nested = (id)win.firstResponder;
    [remote.session send:[@"exit\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(3, ^BOOL { return !remote.session.ended; }) && win.firstResponder == nested,
          @"被覆盖的 SSH 退出时不会抢占仍在使用的终端");
    menuAction(paneMenu(nested), @"关闭当前终端");
    check(!original.session.workingDirectory && !nested.session.workingDirectory && win.firstResponder == other,
          @"关闭整块面板释放覆盖中的 SSH 及原始 PTY");
    menuAction(paneMenu(other), @"向右分屏");
    Terminal *endingShell = (id)win.firstResponder;
    menuAction(remoteMenu(endingShell), @"测试主机");
    remote = (id)win.firstResponder;
    menuAction(remoteMenu(remote), @"测试主机");
    nested = (id)win.firstResponder;
    [win makeFirstResponder:other];
    [endingShell.session send:[@"exit\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(3, ^BOOL { return !endingShell.session.ended; }), @"覆盖期间退出的底层 shell 已回收");
    [nested.session send:[@"exit\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(3, ^BOOL { return remote.window == win; }) && win.firstResponder == other,
          @"非活动分屏恢复上一层连接且不影响旁侧焦点");
    [remote.session send:[@"exit\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(3, ^BOOL { return !remote.window; }) && !endingShell.window && win.firstResponder == other,
          @"没有存活的前一会话时移除该分屏，不恢复已退出的 shell");
    [ws stop];
    [win close];
    [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
}
static void dragPaneTo(Terminal *source, Terminal *target, CGFloat x, CGFloat y) {
    NSWindow *win = source.window;
    // Occluded terminals release their backing layers. Only drag after the
    // test window is visible and AppKit has restored both surfaces.
    [win.contentView layoutSubtreeIfNeeded];
    if (!win.keyWindow) {
        [win makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
    check(waitFor(3, ^BOOL {
        return win.keyWindow && (win.occlusionState & NSWindowOcclusionStateVisible) &&
               firstPaintedRow(source) && firstPaintedRow(target);
    }), @"拖动窗口可见且两侧终端已绘制");
    pump(.05);
    NSPoint start = [source convertPoint:NSMakePoint(NSMidX(source.bounds), NSMaxY(source.bounds) - (source.paneTitle.length ? 14 : 6)) toView:nil];
    NSPoint end = [target convertPoint:NSMakePoint(NSWidth(target.bounds) * x, NSHeight(target.bounds) * y) toView:nil];
    Workspace *workspace = (Workspace *)win.contentView;
    NSRect original = source.frame, destination = target.frame;
    tabMouse(win, NSEventTypeLeftMouseDown, start, 1);
    check(![workspace valueForKey:@"paneBadge"], @"单击和双击手柄不会显示胶囊");
    tabMouse(win, NSEventTypeLeftMouseDragged, NSMakePoint(start.x + 4, start.y), 1);
    check([workspace valueForKey:@"paneBadge"] && ![workspace valueForKey:@"panePreview"],
          @"达到四点门槛后显示胶囊，仍在原分屏时不显示落点");
    NSPoint middle = [target convertPoint:NSMakePoint(NSMidX(target.bounds), NSMidY(target.bounds)) toView:nil];
    tabMouse(win, NSEventTypeLeftMouseDragged, middle, 1);
    NSView *initialPreview = [workspace valueForKey:@"panePreview"];
    CAAnimationGroup *entry = (CAAnimationGroup *)[initialPreview.layer animationForKey:@"xst.drop"];
    check(XMotionEnabled() ? entry.animations.count == 1 && fabs(entry.duration - .12) < .001 : !entry,
          @"进入目标时仅淡入高亮，减少动效时立即显示");
    tabMouse(win, NSEventTypeLeftMouseDragged, end, 1);
    NSView *preview = [workspace valueForKey:@"panePreview"];
    CAAnimationGroup *move = (CAAnimationGroup *)[preview.layer animationForKey:@"xst.drop"];
    check(preview == initialPreview && fabs(preview.layer.opacity - .18) < .001 &&
          (!XMotionEnabled() || move.animations.count == ((x == .5 && y == .5) ? 1 : 3)),
          @"同一分屏内从中央移到边缘时复用高亮层并过渡位置和尺寸");
    NSView *badge = [workspace valueForKey:@"paneBadge"];
    NSRect region = [preview convertRect:preview.bounds toView:target];
    NSRect expected = target.bounds;
    if (x != .5) expected.size.width /= 2;
    if (y != .5) expected.size.height /= 2;
    if (x > .5) expected.origin.x += expected.size.width;
    if (y > .5) expected.origin.y += expected.size.height;
    check(preview && NSContainsRect(target.bounds, region) &&
          fabs(NSMidX(region)-NSMidX(expected)) <= 1 && fabs(NSMidY(region)-NSMidY(expected)) <= 1 &&
          fabs(NSWidth(region)-NSWidth(expected)+8) <= 1 && fabs(NSHeight(region)-NSHeight(expected)+8) <= 1 &&
          preview.layer.borderWidth == 0 && ![preview hitTest:preview.frame.origin],
          @"中央高亮整个目标，四边仅高亮目标对应半区");
    check(badge && NSHeight(badge.frame) == 30 && NSWidth(badge.frame) <= 220 &&
          NSContainsRect(badge.superview.bounds, badge.frame) && ![badge hitTest:badge.frame.origin] &&
          NSEqualRects(source.frame, original) && NSEqualRects(target.frame, destination),
          @"玻璃胶囊跟手且不越界，拖动期间不改变真实终端尺寸");
    NSRect startRect = [source convertRect:source.bounds toView:workspace];
    tabMouse(win, NSEventTypeLeftMouseUp, end, 1);
    [workspace layoutSubtreeIfNeeded];
    check(![workspace valueForKey:@"panePreview"] && ![workspace valueForKey:@"paneBadge"], @"松手移除高亮和胶囊");
    NSRect finalRect = [source convertRect:source.bounds toView:workspace];
    CAAnimation *placement = [source.layer animationForKey:@"xst.place"];
    check((XMotionEnabled() && !NSEqualRects(startRect, finalRect)) ? placement && fabs(placement.duration - .20) < .001 : !placement,
          @"确认换位后分屏从原位置过渡，原位或减少动效时立即完成");
    check(win.firstResponder == source, @"拖动后焦点跟随原会话");
}
static NSTextView *editPaneByDoubleClick(Workspace *ws, Terminal *pane) {
    NSRect beforeEdit = pane.frame;
    NSPoint point = [pane convertPoint:NSMakePoint(NSMidX(pane.bounds), NSMaxY(pane.bounds) - (pane.paneTitle.length ? 14 : 6)) toView:nil];
    for (NSInteger clicks = 1; clicks <= 2; clicks++) {
        tabMouse(pane.window, NSEventTypeLeftMouseDown, point, clicks);
        if (clicks == 1) {
            tabMouse(pane.window, NSEventTypeLeftMouseDragged, NSMakePoint(point.x + 3, point.y + 1), clicks);
            tabMouse(pane.window, NSEventTypeLeftMouseDragged, NSMakePoint(point.x - 2, point.y), clicks);
            check(![ws valueForKey:@"paneBadge"] && ![ws valueForKey:@"panePreview"],
                  @"双击时轻微往返抖动不触发拖动反馈");
        }
        tabMouse(pane.window, NSEventTypeLeftMouseUp, point, clicks);
    }
    pump(.05);
    NSTextField *field = [ws valueForKey:@"paneTitleField"];
    NSTextView *editor = (NSTextView *)field.currentEditor;
    NSBox *well = [ws valueForKey:@"paneTitleWell"];
    check(NSEqualRects(beforeEdit, pane.frame), @"编辑标题不改变分屏宽度或位置");
    NSRect editRect = [editor convertRect:editor.bounds toView:pane];
    check(well.borderWidth == 0 && NSHeight(well.frame) == 24 &&
          fabs(NSMidY(editRect) - NSMidY(pane.paneTitleRect)) <= 1, @"编辑文字、光标与分屏标题垂直居中");
    check(editor && pane.window.firstResponder == editor && NSContainsRect(pane.bounds, well.frame),
          @"双击手柄或标题后原位编辑，输入框保持焦点且位于分屏内");
    check([editor.string isEqual:pane.paneTitle ?: @""] && NSEqualRanges(editor.selectedRange, NSMakeRange(0, editor.string.length)),
          @"默认全选已有分屏标题");
    return editor;
}
static void workspaceTest(Config *cfg) {
    TabHoverTestWindow *win = [[TabHoverTestWindow alloc] initWithContentRect:NSMakeRect(0, 0, 840, 500)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    Workspace *ws = [[Workspace alloc] initWithConfig:cfg shell:([NSFileManager.defaultManager isExecutableFileAtPath:@"/opt/homebrew/bin/fish"] ? @"/opt/homebrew/bin/fish" : @"/bin/sh")];
    win.contentView = ws;
    [win center];
    [win makeKeyAndOrderFront:nil];
    [ws newTab:nil];
    NSMenu *menu = ws.sessionMenu;
    Terminal *first = (id)win.firstResponder;
    check([first isKindOfClass:Terminal.class], @"首个会话焦点");
    // The first tab does not allocate a hidden strip; rename must still create a working field.
    menuAction(menu, @"重命名标签页…");
    NSTextField *initialTitle = [ws valueForKey:@"titleField"];
    check(initialTitle.window == win && initialTitle.currentEditor, @"首个隐藏标签栏按需进入重命名");
    [(NSTextView *)initialTitle.currentEditor doCommandBySelector:@selector(cancelOperation:)];
    [first.session send:[@"cd /tmp\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(5,
                  ^BOOL {
                      return [win.title isEqual:@"tmp"];
                  }),
          @"标题跟随 shell 当前目录");
    [NSApp activateIgnoringOtherApps:YES];
    pump(.1);
    [ws newTab:nil];
    Terminal *rightNeighbor = (Terminal *)win.firstResponder;
    menuAction(menu, @"上一个标签页");
    shortcut(menu, win, @"t", NSEventModifierFlagCommand, 17);
    Terminal *inserted = (Terminal *)win.firstResponder;
    check(waitFor(3, ^BOOL { return [inserted.session.workingDirectory isEqual:first.session.workingDirectory]; }),
          @"新标签继承活动 shell 的工作目录");
    check(inserted != first && inserted != rightNeighbor, @"新建标签立即获得焦点");
    menuAction(menu, @"下一个标签页");
    check(win.firstResponder == rightNeighbor, @"原右侧标签顺延");
    menuAction(menu, @"上一个标签页");
    check(win.firstResponder == inserted, @"新标签位于当前标签和原右邻之间");
    menuAction(menu, @"关闭当前标签页");
    menuAction(menu, @"上一个标签页");
    const int originalCols = first.cols;
    NSString *prefix = [@"" stringByPaddingToLength:originalCols - 5 withString:@"x" startingAtIndex:0];
    NSString *logLine = [prefix stringByAppendingString:@"尾END"];
    [first consume:[[NSString stringWithFormat:@"\033[H\033[2J%@续", logLine] dataUsingEncoding:NSUTF8StringEncoding]];
    for (int i = 0; i < 3; i++) {
        menuAction(menu, @"下一个标签页");
        NSSize size = first.frame.size;
        [first setFrameSize:NSMakeSize(size.width - 48, size.height)];
        check(first.cols == originalCols, @"后台布局过渡保留终端列数");
        menuAction(menu, @"上一个标签页");
        NSView *glass = [ws valueForKey:@"selectedGlass"];
        check(firstPaintedRow(first) && ![glass.layer animationForKey:@"xst.reveal"] &&
              win.firstResponder == first && !rightNeighbor.window,
              @"连续切换时新标签首帧已有终端内容，选中玻璃不重复淡入");
        uint64_t origin = [first boundaryAtPoint:NSMakePoint(0, NSMaxY(first.bounds))];
        [first setValue:@(origin) forKey:@"anchor"];
        [first setValue:@(origin + first.cols + 3) forKey:@"head"];
        check(first.cols == originalCols && [[first valueForKey:@"selectionText"] isEqual:[logLine stringByAppendingString:@"续"]],
              @"切换后保留右边缘及续行的完整文字");
    }
    menuAction(menu, @"下一个标签页");
    menuAction(menu, @"关闭当前标签页");
    shortcut(menu, win, @"d", NSEventModifierFlagCommand, 2);
    Terminal *rightPane = (Terminal *)win.firstResponder;
    check(waitFor(3, ^BOOL { return [rightPane.session.workingDirectory isEqual:first.session.workingDirectory]; }),
          @"左右分屏继承当前目录");
    [rightPane.session send:[@"cd /\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(5, ^BOOL { return [rightPane.session.workingDirectory isEqual:@"/"]; }), @"右侧分屏独立切换目录");
    NSAppearance *originalAppearance = win.appearance;
    NSSize originalSize = win.contentView.bounds.size;
    [win setContentSize:NSMakeSize(340, 220)];
    [win.contentView layoutSubtreeIfNeeded];
    win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    NSTextView *paneEditor = editPaneByDoubleClick(ws, rightPane);
    [paneEditor insertText:@"编译 · Build" replacementRange:NSMakeRange(NSNotFound, 0)];
    [paneEditor doCommandBySelector:@selector(insertNewline:)];
    check([rightPane.paneTitle isEqual:@"编译 · Build"] && win.firstResponder == rightPane, @"保存标题后回到原终端");
    win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    paneEditor = editPaneByDoubleClick(ws, rightPane);
    [paneEditor insertText:@"取消修改" replacementRange:NSMakeRange(NSNotFound, 0)];
    [paneEditor doCommandBySelector:@selector(cancelOperation:)];
    check([rightPane.paneTitle isEqual:@"编译 · Build"] && win.firstResponder == rightPane, @"Esc 保留原分屏标题并恢复焦点");
    paneEditor = editPaneByDoubleClick(ws, rightPane);
    [paneEditor insertText:@"  " replacementRange:NSMakeRange(NSNotFound, 0)];
    [paneEditor doCommandBySelector:@selector(insertNewline:)];
    check(!rightPane.paneTitle.length, @"清空分屏标题恢复三点手柄");
    paneEditor = editPaneByDoubleClick(ws, rightPane);
    [paneEditor insertText:@"  编译 · Build  " replacementRange:NSMakeRange(NSNotFound, 0)];
    [paneEditor doCommandBySelector:@selector(insertNewline:)];
    dragPaneTo(rightPane, first, .5, .5);
    check(rightPane.superview.subviews.firstObject == rightPane, @"拖到中央交换分屏");
    NSSplitView *pair = (NSSplitView *)rightPane.superview;
    NSView *sourceSurface = [rightPane valueForKey:@"renderer"], *targetSurface = [first valueForKey:@"renderer"];
    // Each half is smaller than the minimum for a new split, but the pair fits.
    [win setContentSize:NSMakeSize(270, 150)];
    [win.contentView layoutSubtreeIfNeeded];
    pump(.1);
    const NSPoint drops[] = {
        {.9, .5}, {.1, .5},  // left/right -> left/right
        {.5, .9},            // left/right -> top/bottom
        {.5, .1}, {.5, .9},  // top/bottom -> top/bottom
        {.1, .5}, {.9, .5}   // top/bottom -> left/right, then reorder again
    };
    for (NSUInteger i = 0; i < sizeof drops / sizeof drops[0]; i++) {
        NSPoint point = drops[i];
        BOOL side = point.x != .5;
        win.appearance = [NSAppearance appearanceNamed:side ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
        dragPaneTo(rightPane, first, point.x, point.y);
        pump(.05);
        NSRect a = [rightPane convertRect:rightPane.bounds toView:ws];
        NSRect b = [first convertRect:first.bounds toView:ws];
        check(rightPane.superview == pair && first.superview == pair && pair.vertical == side &&
              (side ? (NSMidX(a) < NSMidX(b)) == (point.x < .5) : (NSMidY(a) > NSMidY(b)) == (point.y > .5)) &&
              !NSIntersectsRect(a, b) && fabs(NSWidth(a)-NSWidth(b)) <= 1 && fabs(NSHeight(a)-NSHeight(b)) <= 1,
              @"四边停靠切换左右与上下布局，按落点等分并排");
        check([rightPane valueForKey:@"renderer"] == sourceSurface && [first valueForKey:@"renderer"] == targetSurface &&
              firstPaintedRow(rightPane) && firstPaintedRow(first) && [rightPane.paneTitle isEqual:@"编译 · Build"],
              @"切换方向保留两侧终端画面及分屏标题");
    }
    win.appearance = originalAppearance;
    [win setContentSize:originalSize];
    [win.contentView layoutSubtreeIfNeeded];
    [win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    check(waitFor(3, ^BOOL { return win.keyWindow && win.firstResponder == rightPane; }), @"恢复窗口尺寸后原终端接收快捷键");
    verifyShellInput(win);
    shortcut(menu, win, @"D", NSEventModifierFlagCommand | NSEventModifierFlagShift, 2);
    Terminal *bottom = (Terminal *)win.firstResponder;
    check(waitFor(3, ^BOOL { return [bottom.session.workingDirectory isEqual:@"/"]; }),
          @"嵌套分屏从活动分屏继承最新目录");
    check(bottom != rightPane && rightPane != first, @"保存前已建立嵌套布局");
    dragPaneTo(bottom, first, .5, .5);
    check(bottom.superview.subviews.firstObject == bottom && first.superview == rightPane.superview,
          @"跨层换位保留嵌套结构");
    dragPaneTo(bottom, first, .5, .5);
    check(bottom.superview == rightPane.superview && bottom.superview.subviews.lastObject == bottom,
          @"交换后仍能拖回原位置");
    [ws saveLayout:nil];
    [ws restoreLayout:nil];
    Terminal *restored = (Terminal *)win.firstResponder;
    NSSplitView *inner = (NSSplitView *)restored.superview;
    NSSplitView *outer = (NSSplitView *)inner.superview;
    check(restored != bottom && [outer isKindOfClass:NSSplitView.class] && outer.vertical &&
          !inner.vertical && inner.subviews.lastObject == restored, @"恢复嵌套布局和活动分屏");
    Terminal *restoredLeft = outer.subviews.firstObject;
    check([((Terminal *)inner.subviews.firstObject).paneTitle isEqual:@"编译 · Build"], @"恢复独立的分屏标题");
    check(waitFor(4, ^BOOL {
        return [restoredLeft.session.workingDirectory isEqual:first.session.workingDirectory] &&
               [restored.session.shell isEqual:bottom.session.shell];
    }), @"恢复各分屏的目录和 shell");
    verifyShellInput(win);
    menuAction(menu, @"关闭当前标签页");
    check(win.firstResponder == bottom, @"恢复操作保留原标签");
    check(waitFor(3, ^BOOL {
        return [bottom valueForKey:@"blink"] && ![rightPane valueForKey:@"blink"] &&
               ![first valueForKey:@"blink"] && ![rightPane valueForKey:@"caret"] && ![first valueForKey:@"caret"];
    }), @"嵌套分屏只有最新分屏闪烁");
    shortcut(menu, win, @"w", NSEventModifierFlagCommand, 13);
    check(win.firstResponder == rightPane, @"关闭嵌套分屏恢复相邻分屏");
    NSView *survivingSurface = [first valueForKey:@"renderer"];
    shortcut(menu, win, @"w", NSEventModifierFlagCommand, 13);
    check(survivingSurface && survivingSurface == [first valueForKey:@"renderer"], @"合并时保留终端显示层");
    check(win.firstResponder == first, @"⌘W 优先关闭活动分屏");
    check(waitFor(3, ^BOOL {
        return [first valueForKey:@"blink"] && [first valueForKey:@"caret"] != nil;
    }), @"合并至单分屏后恢复光标");
    verifyShellInput(win);
    shortcut(menu, win, @"d", NSEventModifierFlagCommand, 2);
    Terminal *second = (id)win.firstResponder;
    check(second != first && second.cols > 8 && first.cols > 8 && second.superview == first.superview,
          @"左右拆分");
    shortcut(menu, win, @"D", NSEventModifierFlagCommand | NSEventModifierFlagShift, 2);
    Terminal *third = (id)win.firstResponder;
    check(third != second && third.rows > 3 && second.rows > 3 && second.superview == third.superview,
          @"嵌套上下拆分");
    shortcut(menu, win, @"t", NSEventModifierFlagCommand, 17);
    Terminal *other = (id)win.firstResponder;
    check(other != third && !third.window, @"后台标签脱离显示");
    NSArray *tabButtons = [[ws valueForKey:@"tabs"] valueForKey:@"button"];
    NSButton *left = tabButtons.firstObject, *right = tabButtons.lastObject;
    NSPoint start = tabCenter(right), end = tabCenter(left);
    end.x -= 3;
    NSRect originalTab = right.frame;
    tabMouse(win, NSEventTypeLeftMouseDown, start, 1);
    tabMouse(win, NSEventTypeLeftMouseDragged, NSMakePoint(start.x - 3, start.y), 1);
    check(![ws valueForKey:@"tabBadge"], @"轻微抖动不启动标签拖动");
    tabMouse(win, NSEventTypeLeftMouseDragged, end, 1);
    NSView *badge = [ws valueForKey:@"tabBadge"], *highlight = [ws valueForKey:@"tabPreview"];
    check(badge && highlight && NSEqualRects(originalTab, right.frame) && right.tag == 1 &&
          NSContainsRect(ws.bounds, badge.frame) && NSMidX(highlight.frame) == NSMidX(left.frame) &&
          ![badge hitTest:badge.frame.origin] && ![highlight hitTest:highlight.frame.origin],
          @"标签保持原位，跟手胶囊和目标高亮不拦截输入");
    check([ws cancelTabDrag], @"取消进行中的标签拖动");
    tabMouse(win, NSEventTypeLeftMouseUp, end, 1);
    check(right.tag == 1 && !badge.superview && !highlight.superview && win.firstResponder == other,
          @"取消后松手不排序、不残留浮层且保持终端焦点");
    tabMouse(win, NSEventTypeLeftMouseDown, start, 1);
    tabMouse(win, NSEventTypeLeftMouseDragged, end, 1);
    tabMouse(win, NSEventTypeLeftMouseUp, NSMakePoint(10, 10), 1);
    check(right.tag == 1 && ![ws valueForKey:@"tabBadge"], @"在标签区外松手取消排序");
    tabMouse(win, NSEventTypeLeftMouseDown, start, 1);
    tabMouse(win, NSEventTypeLeftMouseDragged, end, 1);
    tabMouse(win, NSEventTypeLeftMouseUp, end, 1);
    CAAnimation *slide = [right.layer animationForKey:@"xst.place"];
    check(XMotionEnabled() ? slide && fabs(slide.duration - .20) < .001 && [left.layer animationForKey:@"xst.place"] :
                             !slide, @"标签松手后被移动项和让位项同步过渡");
    NSButton *addTab = [ws valueForKey:@"add"];
    NSRect lastTab = [left convertRect:left.bounds toView:ws];
    check(fabs(NSWidth(right.frame) - NSWidth(left.frame)) <= 1 &&
          fabs(NSMinX(addTab.frame) - NSMaxX(lastTab) - 12) <= 1 &&
          NSMaxX(addTab.frame) == NSWidth(ws.bounds) - 8, @"两个标签均分整栏并给右侧加号留出独立空间");
    check(right.tag == 0 && NSMinX(right.frame) < NSMinX(left.frame) && win.firstResponder == other,
          @"拖动排序保留会话");
    menuAction(menu, @"上一个标签页");
    check(win.firstResponder == third, @"还原标签焦点");
    menuAction(menu, @"上一个分屏");
    check(win.firstResponder == second, @"分屏切换");
    menuAction(menu, @"关闭当前分屏");
    check(win.firstResponder == third && first.superview == third.superview, @"合并嵌套分屏");
    menuAction(menu, @"下一个标签页");
    tabMouse(win, NSEventTypeLeftMouseDown, tabCenter(left), 1);
    tabMouse(win, NSEventTypeLeftMouseUp, tabCenter(left), 1);
    check(win.firstResponder == third, @"单击选中待重命名标签");
    NSTextField *displayTitle = [left valueForKey:@"titleView"];
    NSRect titleFrame = displayTitle.frame;
    tabMouse(win, NSEventTypeLeftMouseDown, tabCenter(left), 2);
    NSTextField *field = [ws valueForKey:@"titleField"];
    check(field.window == win && !win.attachedSheet && field.currentEditor != nil, [NSString stringWithFormat:@"双击进入标签内编辑：field=%@ win=%@ key=%d editor=%@ responder=%@",field,field.window,win.keyWindow,field.currentEditor,win.firstResponder]);
    check(field == displayTitle && NSEqualRects(field.frame, titleFrame) &&
          !field.bordered && !field.bezeled && !field.drawsBackground && field.focusRingType == NSFocusRingTypeNone,
          @"编辑时沿用原位标题且无边框或焦点环");
    field.currentEditor.string = @"  开发  ";
    [win makeFirstResponder:third];
    check([win.title isEqual:@"开发"] && ![ws valueForKey:@"titleField"], @"移开焦点保存标签名称");
    menuAction(menu, @"重命名标签页…");
    field = [ws valueForKey:@"titleField"];
    field.currentEditor.string = @"取消修改";
    [(NSTextView *)field.currentEditor doCommandBySelector:@selector(cancelOperation:)];
    check([win.title isEqual:@"开发"] && ![ws valueForKey:@"titleField"], @"Esc 保留原名");
    menuAction(menu, @"下一个标签页");
    check(win.firstResponder == other, @"切换到独立标签");
    [third.session send:[@"exit\r" dataUsingEncoding:NSUTF8StringEncoding]];
    check(waitFor(10,
                  ^BOOL {
                      return !third.superview && NSEqualSizes(first.frame.size, first.superview.bounds.size);
                  }),
          @"后台 shell 退出");
    check(win.firstResponder == other, @"后台退出保留焦点");
    menuAction(menu, @"关闭当前标签页");
    check(win.firstResponder == first && [win.title isEqual:@"开发"], @"关闭标签恢复邻页");
    [ws newTab:nil];
    Terminal *fresh = (id)win.firstResponder;
    NSButton *background =
        [[[ws valueForKey:@"tabs"] valueForKey:@"button"]
            filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"title == %@", @"开发"]]
            .firstObject;
    pointAtTab(win, ws, background);
    NSButton *closeButton = [background valueForKey:@"closeButton"];
    check(closeButton && !closeButton.hidden, @"悬停显示关闭按钮");
    check(NSMidX(closeButton.frame) > NSMidX(background.bounds), @"关闭按钮位于标签右侧");
    NSPoint hit = [background convertPoint:NSMakePoint(NSMidX(closeButton.frame), NSMidY(closeButton.frame))
                                    toView:background.superview];
    check([background hitTest:hit] == closeButton, @"右侧按钮单独接收点击");
    [closeButton performClick:nil];
    check(win.firstResponder == fresh && !first.window, @"关闭后台标签保留前台焦点");
    __block BOOL empty = NO;
    ws.empty = ^{
        empty = YES;
    };
    menuAction(menu, @"关闭当前分屏");
    check(empty, @"最后会话关闭");
    [ws stop];
    [win close];
    NSLog(@"PASS 多标签嵌套分屏、重命名、后台退出与焦点恢复");
}
@interface Settings (RecordingTests)
- (void)recordKey:(NSEvent *)event;
- (void)resetShortcuts:(id)sender;
@end
static void settingsSearchTest(Settings *panel) {
    NSWindow *window = panel.window;
    NSRect previousFrame = window.frame;
    NSUInteger previousPage = panel.selectedPage;
    [window setContentSize:window.contentMinSize];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    NSSearchField *field = [panel valueForKey:@"settingsSearch"];
    NSView *well = [field valueForKey:@"well"];
    NSView *navigation = [panel valueForKey:@"navigation"];
    [window.contentView layoutSubtreeIfNeeded];
    check(NSHeight(well.frame) == 32 && NSMinY(well.frame) - NSMaxY(navigation.frame) == 12 &&
          NSMinY(navigation.frame) >= 0, @"最小设置窗口保留 32 pt 搜索框和完整侧栏导航");
    check(![panel valueForKey:@"resultsTable"], @"首次输入查询时才创建搜索结果列表");
    NSScrollView *content = [panel valueForKey:@"scroll"];
    NSEvent *find = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:window.windowNumber context:nil
        characters:@"f" charactersIgnoringModifiers:@"f" isARepeat:NO keyCode:3];
    check([window performKeyEquivalent:find] && field.currentEditor &&
          field.focusRingType == NSFocusRingTypeNone,
          @"⌘F 聚焦设置搜索，保留编辑光标并隐藏系统粗焦点框");
    checkSearchInsets(field);
    void (^query)(NSString *) = ^(NSString *term) {
        [field selectText:nil];
        [(NSTextView *)field.currentEditor insertText:term replacementRange:NSMakeRange(NSNotFound, 0)];
        pump(.1);
    };
    query(@"shortcuts.newTab:");
    NSTableView *results = [panel valueForKey:@"resultsTable"];
    check(content.hidden && results.numberOfRows == 1, @"首次搜索可按完整配置键查找未加载的快捷键页");
    [(NSTextView *)field.currentEditor doCommandBySelector:@selector(insertNewline:)];
    NSView *shortcut = [panel valueForKey:@"keyButtons"][@"newTab:"];
    check(panel.selectedPage == SettingsPageShortcuts && !content.hidden && !NSIsEmptyRect(shortcut.visibleRect) &&
          window.firstResponder == shortcut, @"回车定位快捷键，滚动并聚焦可编辑操作");
    query(@"appIcon");
    check(results.numberOfRows == 2 && results.selectedRow == 0, @"按应用图标键找到两个图标选项");
    [(NSTextView *)field.currentEditor doCommandBySelector:@selector(moveDown:)];
    check(results.selectedRow == 1 && field.currentEditor, @"搜索框内的下方向键选择下一条结果");
    check([results sendAction:results.action to:results.target] && panel.selectedPage == SettingsPageAppearance &&
          [[(NSView *)window.firstResponder identifier] isEqual:@"classic"], @"点击结果定位经典图标且不更改配置");
    query(@"font.family");
    check(results.numberOfRows == 1, @"查找字体配置键");
    query(@"__unmatched__");
    check(results.numberOfRows == 0 && ![[panel valueForKey:@"noResults"] isHidden], @"无结果提示");
    [(NSTextView *)field.currentEditor doCommandBySelector:@selector(cancelOperation:)];
    check(!content.hidden && !field.stringValue.length && panel.selectedPage == SettingsPageAppearance,
          @"Esc 清空查询并恢复原页");
    [window setFrame:previousFrame display:YES];
    panel.selectedPage = previousPage;
}
static void verifyRecording(Settings *guide, Config *cfg) {
    NSButton *button = [guide valueForKey:@"keyButtons"][@"newTab:"];
    check(button != nil, @"录入控件");
    check([button sendAction:button.action to:button.target], @"开始录入");
    NSEvent * (^key)(NSString *, unsigned short) = ^NSEvent *(NSString *letter, unsigned short code) {
        return [NSEvent keyEventWithType:NSEventTypeKeyDown
                                location:NSZeroPoint
                           modifierFlags:NSEventModifierFlagCommand
                               timestamp:NSProcessInfo.processInfo.systemUptime
                            windowNumber:guide.window.windowNumber
                                 context:nil
                              characters:letter
             charactersIgnoringModifiers:letter
                               isARepeat:NO
                                 keyCode:code];
    };
    [guide recordKey:key(@"w", 13)];
    check(!cfg.values[@"shortcuts"][@"newTab:"], @"拒绝与关闭分屏冲突的快捷键");
    [guide recordKey:key(@"j", 38)];
    check([cfg.values[@"shortcuts"][@"newTab:"][@"key"] isEqual:@"j"],
          [NSString stringWithFormat:@"快捷键写入：%@, %@, %@ / %@", cfg.values[@"shortcuts"],
                                     cfg.errorMessage, [guide valueForKey:@"recording"],
                                     [[guide valueForKey:@"status"] stringValue]]);
    NSMenuItem *tab = [[NSApp.mainMenu itemWithTitle:@"File"].submenu itemWithTitle:@"New Tab"];
    check([tab.keyEquivalent isEqual:@"j"], @"菜单即时采用新快捷键");
    Config *reread = [[Config alloc] initWithDirectory:cfg.fileURL.URLByDeletingLastPathComponent];
    check([reread.values[@"shortcuts"] isEqual:cfg.values[@"shortcuts"]], @"重新读取快捷键");
    check([button sendAction:button.action to:button.target], @"开始录入");
    [guide recordKey:key(@"\033", 53)];
    check([tab.keyEquivalent isEqual:@"j"], @"取消录入");
    [guide resetShortcuts:nil];
    tab = [[NSApp.mainMenu itemWithTitle:@"File"].submenu itemWithTitle:@"New Tab"];
    check([cfg.values[@"shortcuts"] count] == 0 && [tab.keyEquivalent isEqual:@"t"],
          [NSString stringWithFormat:@"恢复默认键位：%@ / %@ / %@", cfg.values[@"shortcuts"],
                                     tab.keyEquivalent, cfg.errorMessage]);
}
#import "SettingsProcess.h"
static void settingsUpdatePipeTest(Config *cfg) {
    NSURL *dir = cfg.fileURL.URLByDeletingLastPathComponent;
    NSURL *fixture = [dir URLByAppendingPathComponent:@"settings-child.sh"];
    // Speak the settings helper's wire protocol without requiring accessibility automation.
    NSString *script = @"#!/bin/sh\nprintf U\nIFS= read -r result || exit 0\n"
        "printf '%s' \"$result\" > \"$2/result\"\nprintf V\n"
        "IFS= read -r result || exit 0\nprintf '%s' \"$result\" > \"$2/viewed\"\n";
    check([script writeToURL:fixture atomically:YES encoding:NSUTF8StringEncoding error:nil] &&
          [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions:@0700}
                                        ofItemAtPath:fixture.path error:nil], @"创建临时设置助手");
    SettingsProcess *process = [[SettingsProcess alloc] initWithConfig:cfg executable:fixture];
    __block XSettingsUpdateReply previous = nil;
    NSString *message = @"包含页码 4 与换行\n的状态";
    process.checkUpdates = ^(XSettingsUpdateReply reply) {
        if (!previous) { previous = reply; return; }
        previous(@"旧助手的回复", @"v9.0.0");
        reply(message, @"v0.2.0");
    };
    process.viewUpdate = ^(NSString *tag, XSettingsUpdateReply reply) {
        check([tag isEqual:@"v0.2.0"], @"显式查看绑定刚送达当前助手的版本");
        reply(@"已处理", nil);
    };
    [process showPage:SettingsPageAbout];
    check(waitFor(3, ^BOOL { return previous != nil; }), @"父进程收到检查请求");
    [process stop];
    [process showPage:SettingsPageAbout];
    check(waitFor(3, ^BOOL { return [readFile([dir URLByAppendingPathComponent:@"viewed"].path) length] > 0; }),
          @"设置收到检查结果后可单独请求查看");
    NSString *frame = readFile([dir URLByAppendingPathComponent:@"result"].path);
    check([frame hasPrefix:@"R"] && [[NSJSONSerialization JSONObjectWithData:
          [[frame substringFromIndex:1] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]
          isEqual:@[message, @"v0.2.0"]], @"回复分帧保留真实详情，关闭的助手不能向新实例投递");
    [process stop];
}
@interface FixtureApplication : NSApplication
@property(nonatomic) BOOL requestedExit;
@property(nonatomic) NSUInteger attentionRequests;
@end
@implementation FixtureApplication
- (NSInteger)requestUserAttention:(NSRequestUserAttentionType)type {
    if (type == NSInformationalRequest) self.attentionRequests++;
    return [super requestUserAttention:type];
}
- (void)terminate:(id)sender {
    self.requestedExit = YES;
}
@end
static void commandAlertTest(Config *cfg, NSURL *dir) {
    FixtureApplication *app = (FixtureApplication *)NSApp;
    NSUInteger requests = app.attentionRequests;
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 290, 180)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    Workspace *ws = [[Workspace alloc] initWithConfig:cfg shell:@"/bin/zsh"];
    win.contentView = ws;
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
    check(waitFor(3, ^BOOL { return NSApp.active && win.keyWindow; }), @"命令提醒测试窗口已激活");

    // Exercise the packaged zsh shim with a user's own login and prompt files.
    [@"xst_startup=env\n" writeToURL:[dir URLByAppendingPathComponent:@".zshenv"]
                          atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"xst_startup+=,rc\nPROMPT='xst-ready> '\n" writeToURL:[dir URLByAppendingPathComponent:@".zshrc"]
                          atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"xst_startup+=,login\n" writeToURL:[dir URLByAppendingPathComponent:@".zlogin"]
                          atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *previous = NSProcessInfo.processInfo.environment[@"ZDOTDIR"];
    setenv("ZDOTDIR", dir.fileSystemRepresentation, 1);
    [ws newTab:nil];
    Terminal *first = (Terminal *)win.firstResponder;
    [ws newTab:nil];
    Terminal *second = (Terminal *)win.firstResponder;
    if (previous) setenv("ZDOTDIR", previous.fileSystemRepresentation, 1);
    else unsetenv("ZDOTDIR");
    NSArray<NSButton *> *buttons = [[ws valueForKey:@"tabs"] valueForKey:@"button"];
    NSButton *source = buttons[0], *current = buttons[1];
    NSMenu *menu = ws.sessionMenu;
    check(waitFor(4, ^BOOL { return [first findText:@"xst-ready" backward:YES]; }),
          @"自定义 ZDOTDIR 的提示符生效");
    for (NSString *mode in @[@"light", @"dark"]) {
        [cfg setValueAt:@[@"appearance"] value:mode];
        win.appearance = [NSAppearance appearanceNamed:[mode isEqual:@"dark"] ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        win.backgroundColor = XColor(cfg.colors[@"background"]);
        [ws applyConfig];
        NSData *rest = buttonSnapshot(source);
        second.commandFinished(10);
        first.commandFinished(9.99);
        check(![[current valueForKey:@"unseenCompletion"] boolValue] &&
              ![[source valueForKey:@"unseenCompletion"] boolValue], @"当前标签和短命令保持安静");
        first.commandFinished(10);
        check([source.accessibilityLabel containsString:@"命令已结束"] && rest &&
              ![rest isEqual:buttonSnapshot(source)] && win.firstResponder == second &&
              app.attentionRequests == requests, @"小窗口后台标签显示标记并保持当前输入焦点");
        menuAction(menu, @"上一个标签页");
        check(![[source valueForKey:@"unseenCompletion"] boolValue], @"查看原标签清除标记");
        menuAction(menu, @"下一个标签页");
    }

    menuAction(menu, @"上一个标签页");
    committed(first, @" sleep 10.3; print -r -- \"$xst_startup\" > \"$ZDOTDIR/startup-result\"; false");
    returnKey(first);
    menuAction(menu, @"下一个标签页");
    [NSApp hide:nil];
    check(waitFor(3, ^BOOL { return !NSApp.active; }), @"终端转入后台");
    check(waitFor(15, ^BOOL { return app.attentionRequests == requests + 1; }) &&
          [[source valueForKey:@"unseenCompletion"] boolValue] && !NSApp.active &&
          [readFile([dir URLByAppendingPathComponent:@"startup-result"].path) isEqual:@"env,rc,login\n"],
          @"真实 zsh 耗时命令结束时请求程序坞提醒并保留用户启动文件");
    second.commandFinished(10);
    check([[current valueForKey:@"unseenCompletion"] boolValue] && app.attentionRequests == requests + 1,
          @"应用在后台时也标记选中标签，相邻的完成只请求一次程序坞提醒");
    [NSApp unhide:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
    check(waitFor(3, ^BOOL { return NSApp.active && win.keyWindow && ![[current valueForKey:@"unseenCompletion"] boolValue]; }) &&
          [[source valueForKey:@"unseenCompletion"] boolValue], @"回到应用只清除可见标签的标记");
    [cfg setValueAt:@[@"commandCompletionAlert"] value:@"off"];
    [ws applyConfig];
    first.commandFinished(30);
    check(![[source valueForKey:@"unseenCompletion"] boolValue], @"关闭提醒清除并停用标记");
    [cfg setValueAt:@[@"commandCompletionAlert"] value:@"visual"];
    [cfg setValueAt:@[@"appearance"] value:@"system"];
    [ws stop];
    [win close];
    NSLog(@"PASS 后台命令提醒、程序坞请求、标签标记和焦点恢复");
}
static NSButton *buttonNamed(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [((NSButton *)view).title isEqual:title])
        return (NSButton *)view;
    for (NSView *child in view.subviews) {
        NSButton *button = buttonNamed(child, title);
        if (button) return button;
    }
    return nil;
}
static BOOL showsDockIcon(NSView *view, NSString *style) {
    if (view.hiddenOrHasHiddenAncestor || NSIsEmptyRect(view.visibleRect))
        return NO;
    if ([view isKindOfClass:NSImageView.class]) {
        NSImage *image = ((NSImageView *)view).image;
        if (image && [image.TIFFRepresentation isEqualToData:XAppIcon(style, image.size.width).TIFFRepresentation])
            return YES;
    }
    for (NSView *child in view.subviews)
        if (showsDockIcon(child, style)) return YES;
    return NO;
}
@interface Updates (RestartChecks)
- (void)sampleDownload;
- (void)updateReadyWithConsent:(NSFileHandle *)consent;
@end
static NSButton *waitForSheetButton(NSWindow *host, NSString *title) {
    check(waitFor(3, ^BOOL {
        NSWindow *sheet = host.attachedSheet;
        return sheet.visible && sheet.keyWindow && buttonNamed(sheet.contentView, title);
    }), [@"窗口附属弹窗显示按钮 " stringByAppendingString:title]);
    return buttonNamed(host.attachedSheet.contentView, title);
}
static void restartPromptTest(void) {
    FixtureApplication *application = (FixtureApplication *)NSApp;
    application.requestedExit = NO;
    NSWindow *host = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 270, 150)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    host.releasedWhenClosed = NO;
    [host center];
    [host makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    check(waitFor(3, ^BOOL { return NSApp.isActive && host.keyWindow; }), @"更新测试窗口获得焦点");

    Updates *updates = [[Updates alloc] initWithRepository:@"example/xst" version:@"0.1.0" session:nil];
    [updates setValue:@"v0.2.0" forKey:@"transferTag"];
    NSAlert *other = [NSAlert new];
    other.messageText = @"其他弹窗";
    [other addButtonWithTitle:@"关闭其他弹窗"];
    [other beginSheetModalForWindow:host completionHandler:nil];
    waitForSheetButton(host, @"关闭其他弹窗");

    [NSApp hide:nil];
    check(waitFor(3, ^BOOL { return !NSApp.isActive; }), @"xst 已切到后台");
    NSPipe *pipe = [NSPipe pipe];
    __block BOOL readyHandled = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [updates updateReadyWithConsent:pipe.fileHandleForWriting];
        dispatch_async(dispatch_get_main_queue(), ^{ readyHandled = YES; });
    });
    check(waitFor(3, ^BOOL { return readyHandled; }) && !NSApp.isActive && !NSApp.modalWindow,
          @"后台准备完成后主队列继续处理事件，xst 留在后台");
    [NSApp unhide:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [waitForSheetButton(host, @"关闭其他弹窗") performClick:nil];
    NSButton *later = waitForSheetButton(host, @"稍后重启");
    NSWindow *restart = host.attachedSheet;
    [updates check];
    [updates showAvailableRelease];
    __block BOOL handledWhileShowing = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ handledWhileShowing = YES; });
    check(waitFor(3, ^BOOL { return handledWhileShowing; }) && host.attachedSheet == restart,
          @"弹窗显示时主队列继续执行，重复检查复用重启提示");
    check([later.keyEquivalent isEqual:@"\r"], [NSString stringWithFormat:@"回车默认稍后重启 (%@)", later.keyEquivalent]);
    NSEvent *enter = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:restart.windowNumber context:nil
        characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
    check([restart performKeyEquivalent:enter], @"重启确认响应回车");
    check(waitFor(3, ^BOOL { return !host.attachedSheet; }), @"回车关闭重启提示");
    pump(.2);
    check(!host.attachedSheet, @"取消后没有重复重启提示");
    check(!application.requestedExit && [updates.availabilitySymbol isEqual:@"arrow.clockwise.circle.fill"],
          @"稍后重启保留已准备好的更新");
    [host makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [updates check];
    [waitForSheetButton(host, @"立即重启") performClick:nil];
    char bytes[2];
    int fd = pipe.fileHandleForReading.fileDescriptor;
    fcntl(fd, F_SETFL, O_NONBLOCK);
    check(waitFor(3, ^BOOL { return application.requestedExit; }) &&
          read(fd, bytes, sizeof bytes) == 1 && bytes[0] == 'Y' && read(fd, bytes, sizeof bytes) == 0,
          @"立即重启只向安装助手发送一次确认并关闭管道");
    application.requestedExit = NO;
    [updates stopMonitoring];
    check(waitFor(3, ^BOOL { return !host.attachedSheet; }), @"重启确认已关闭");
    [host makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    [updates setValue:@"v0.2.0" forKey:@"transferTag"];
    [updates check];
    waitForSheetButton(host, @"关闭");
    NSPipe *prepared = [NSPipe pipe];
    [updates updateReadyWithConsent:prepared.fileHandleForWriting];
    waitForSheetButton(host, @"立即重启");
    [updates stopMonitoring];
    check(waitFor(3, ^BOOL { return !host.attachedSheet; }) && !application.requestedExit,
          @"重启确认替换下载提示，退出时清理弹窗");
    [host close];
    NSLog(@"PASS 后台更新、弹窗排队、键盘焦点和重启确认");
}
@interface FixtureApp : App
@end
@implementation FixtureApp
- (NSURL *)settingsExecutable {
    return [NSURL
        fileURLWithPath:[NSFileManager.defaultManager.currentDirectoryPath
                            stringByAppendingPathComponent:@"build/xst.app/Contents/Helpers/xst-settings.app/"
                                                           @"Contents/MacOS/xst-settings"]];
}
@end
static void closeRootSplitTest(NSWindow *win, Config *cfg) {
    NSString *appearance = cfg.values[@"appearance"];
    NSSize originalSize = [win contentRectForFrameRect:win.frame].size;
    for (NSString *mode in @[@"dark", @"light"]) {
        BOOL compact = [mode isEqual:@"light"];
        [cfg setValueAt:@[@"appearance"] value:mode];
        if (compact) [win setContentSize:NSMakeSize(290, 182)];
        [win.contentView layoutSubtreeIfNeeded];
        NSMenu *menu = NSApp.mainMenu;
        Terminal *left = (Terminal *)win.firstResponder;
        shortcut(menu, win, @"D", NSEventModifierFlagCommand | NSEventModifierFlagShift, 2);
        Terminal *bottom = (Terminal *)win.firstResponder;
        [win makeFirstResponder:left];
        shortcut(menu, win, @"d", NSEventModifierFlagCommand, 2);
        Terminal *right = (Terminal *)win.firstResponder;
        NSSplitView *top = (NSSplitView *)left.superview;
        NSSplitView *root = (NSSplitView *)bottom.superview;
        check([top isKindOfClass:NSSplitView.class] && top.vertical && top == right.superview &&
              [root isKindOfClass:NSSplitView.class] && !root.vertical &&
              root.subviews.firstObject == top && root.subviews.lastObject == bottom &&
              [win makeFirstResponder:bottom] && win.firstResponder == bottom, @"上方两个分屏、下方通栏并聚焦底部");
        verifyShellInput(win);
        CGFloat topHeight = NSHeight(left.bounds);
        if (compact) {
            committed(bottom, @" exit");
            returnKey(bottom);
        } else {
            shortcut(menu, win, @"w", NSEventModifierFlagCommand, 13);
        }
        check(waitFor(3, ^BOOL {
            return !bottom.window && left.window == win && right.window == win &&
                   NSHeight(left.visibleRect) > topHeight && NSHeight(right.visibleRect) > topHeight &&
                   firstPaintedRow(left) && firstPaintedRow(right) &&
                   win.firstResponder == left && [left valueForKey:@"caret"];
        }), @"关闭底部分屏后左右终端填满窗口并恢复绘制和光标");
        verifyShellInput(win);
        check([win makeFirstResponder:right] && win.firstResponder == right, @"右侧分屏可获得键盘焦点");
        verifyShellInput(win);
        shortcut(menu, win, @"w", NSEventModifierFlagCommand, 13);
        check(win.firstResponder == left && !right.window, @"再次关闭分屏后恢复到左侧终端");
    }
    [win setContentSize:originalSize];
    [cfg setValueAt:@[@"appearance"] value:appearance];
}
// AppKit returns the Dock image in the display's color space and pixel format.
static BOOL dockShowsIcon(NSString *style) {
    uint8_t pixels[2][32 * 32 * 4] = {};
    NSImage *images[] = { NSApp.applicationIconImage, XAppIcon(style, 512) };
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    for (int i = 0; i < 2; i++) {
        CGImageRef image = [images[i] CGImageForProposedRect:NULL context:nil hints:nil];
        check(image != NULL, @"程序坞图标资源可读取");
        CGContextRef context = CGBitmapContextCreate(pixels[i], 32, 32, 8, 32 * 4, space,
                                                      (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGContextDrawImage(context, CGRectMake(0, 0, 32, 32), image);
        CGContextRelease(context);
    }
    CGColorSpaceRelease(space);
    unsigned total = 0;
    for (NSUInteger i = 0; i < sizeof pixels[0]; i++)
        total += abs((int)pixels[0][i] - pixels[1][i]);
    return total < 3 * sizeof pixels[0];
}
@interface DownloadFixture : NSObject
@property(nonatomic) int64_t countOfBytesReceived, countOfBytesExpectedToReceive;
@end
@implementation DownloadFixture
@end
static void downloadProgressTest(App *app, NSWindow *window) {
    Updates *updates = [app valueForKey:@"updates"];
    DownloadFixture *task = [DownloadFixture new];
    [updates setValue:@"v0.2.0" forKey:@"transferTag"];
    [updates setValue:task forKey:@"download"];
    NSResponder *focus = window.firstResponder;
    NSSize size = [window contentRectForFrameRect:window.frame].size;
    [window setContentSize:NSMakeSize(290, 182)];
    NSAppearance *appearance = window.appearance;
    for (NSAppearanceName mode in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        window.appearance = [NSAppearance appearanceNamed:mode];
        task.countOfBytesReceived = 1024;
        task.countOfBytesExpectedToReceive = -1;
        [updates sampleDownload];
        check(!updates.downloadPercent && ![updates.availabilityText containsString:@"%"], @"未知总量不显示虚假百分比");
        task.countOfBytesReceived = 0;
        task.countOfBytesExpectedToReceive = 4096;
        [updates sampleDownload];
        check([updates.downloadPercent isEqual:@0], @"已知总量且尚未收到数据时显示零进度");
        task.countOfBytesReceived = 1024;
        [updates sampleDownload];
        pump(.1);
        NSTitlebarAccessoryViewController *accessory = [window valueForKey:@"releaseAccessory"];
        NSButton *button = (NSButton *)accessory.view;
        NSData *quarter = buttonSnapshot(button);
        check([button.accessibilityLabel containsString:@"25%"] && !NSIsEmptyRect(button.visibleRect), @"小窗口显示下载进度");
        task.countOfBytesReceived = 3072;
        [updates sampleDownload];
        pump(.1);
        check([button.toolTip containsString:@"75%"] && quarter && ![quarter isEqual:buttonSnapshot(button)] &&
              window.firstResponder == focus, @"圆环随下载变化并保持终端焦点");
    }
    [updates showAvailableRelease];
    NSButton *close = waitForSheetButton(window, @"关闭");
    NSProgressIndicator *bar = [updates valueForKey:@"progressBar"];
    check(!bar.indeterminate && bar.doubleValue == 75, @"详情同步当前下载进度");
    task.countOfBytesReceived = 4096;
    [updates sampleDownload];
    check(bar.doubleValue == 100, @"打开的详情实时更新");
    [close performClick:nil];
    check(waitFor(3, ^BOOL { return !window.attachedSheet; }) && updates.downloadPercent.intValue == 100,
          @"关闭详情保留后台下载");
    [updates setValue:nil forKey:@"download"];
    [updates setValue:nil forKey:@"transferTag"];
    [updates sampleDownload];
    window.appearance = appearance;
    [window setContentSize:size];
    [window makeKeyAndOrderFront:nil];
    NSLog(@"PASS 后台下载圆环、详情与终端焦点");
}
static void dockTest(Config *cfg) {
    [cfg setValueAt:@[@"appIcon"] value:@"classic"];
    App *app = [[FixtureApp alloc] initWithConfig:cfg];
    [app applicationDidFinishLaunching:[NSNotification
                                           notificationWithName:NSApplicationDidFinishLaunchingNotification
                                                         object:NSApp]];
    check([[NSApp.mainMenu.itemArray valueForKey:@"title"]
              isEqual:@[ @"xst", @"文件", @"编辑", @"视图", @"窗口", @"帮助" ]],
          @"中文菜单顺序");
    check(waitFor(3, ^BOOL { return [NSApp.keyWindow.contentView respondsToSelector:@selector(updateBackground)]; }), @"终端窗口已完成显示");
    NSWindow *first = NSApp.keyWindow;
    downloadProgressTest(app, first);
    check(dockShowsIcon(@"classic"), @"启动时使用已保存的经典图标");
    Config *preferences = [[Config alloc] initWithDirectory:cfg.fileURL.URLByDeletingLastPathComponent];
    [preferences setValueAt:@[@"menuBarExtra"] value:@YES];
    for (NSString *style in @[@"cursor-cat", @"classic", @"cursor-cat"]) {
        [preferences setValueAt:@[@"appIcon"] value:style];
        NSData *menuIcon = XMenuIcon(style).TIFFRepresentation;
        check(waitFor(3, ^BOOL {
            NSStatusItem *extra = [app valueForKey:@"extra"];
            return [cfg.values[@"appIcon"] isEqual:style] && dockShowsIcon(style) &&
                   extra.button.image.isTemplate && [extra.button.image.TIFFRepresentation isEqual:menuIcon];
        }), @"外部设置切换后立即更新程序坞和菜单栏图标");
    }
    [cfg setValueAt:@[@"menuBarExtra"] value:@NO];
    NSMenu *appMenu = NSApp.mainMenu.itemArray.firstObject.submenu;
    check([[appMenu itemWithTitle:@"设置"].keyEquivalent isEqual:@","] &&
          [appMenu itemWithTitle:@"检查更新"].action == @selector(updates:), @"应用菜单完整显示设置和检查更新");
    NSAppearance *appearance = NSApp.appearance;
    NSWindow *native = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 270, 150)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable |
                  NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    native.releasedWhenClosed = NO;
    for (NSAppearanceName mode in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        NSApp.appearance = [NSAppearance appearanceNamed:mode];
        for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
            NSButton *button = [first standardWindowButton:kind], *reference = [native standardWindowButton:kind];
            check(button && reference && !button.hidden && button.controlSize == reference.controlSize &&
                  NSEqualSizes(button.frame.size, reference.frame.size), @"终端窗口按钮使用系统默认尺寸");
        }
        menuAction(appMenu, @"关于 xst");
        waitForSheetButton(first, @"GitHub");
        check(showsDockIcon(first.attachedSheet.contentView, cfg.values[@"appIcon"]), @"关于弹窗显示程序坞图标");
        [waitForSheetButton(first, @"好") performClick:nil];
        check(waitFor(3, ^BOOL { return !first.attachedSheet; }), @"关于弹窗正常关闭");
        [first makeKeyAndOrderFront:nil];
    }
    [native close];
    NSApp.appearance = appearance;
    CGFloat originalOpacity = [cfg.values[@"opacity"] doubleValue];
    for (NSNumber *level in @[@1, @0.45, @0]) {
        [cfg setValueAt:@[@"opacity"] value:level];
        [first displayIfNeeded];
        CALayer *ground = [first.contentView valueForKey:@"ground"];
        uint8_t pixel[4] = {};
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef bitmap = CGBitmapContextCreate(pixel, 1, 1, 8, 4, space,
                                                     kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(space);
        CGRect bounds = first.contentView.layer.bounds;
        CGContextTranslateCTM(bitmap, -CGRectGetMidX(bounds), -CGRectGetMidY(bounds));
        [first.contentView.layer renderInContext:bitmap];
        CGContextRelease(bitmap);
        check(fabs(pixel[3] / 255. - level.doubleValue) < .02,
              [NSString stringWithFormat:@"窗口中心背景渲染 alpha=%d，设置 %@", pixel[3], level]);
        check(!first.opaque && first.backgroundColor.alphaComponent == 0 &&
              ![first.contentView isKindOfClass:NSVisualEffectView.class] &&
              fabs(ground.opacity - level.floatValue) < .001 && first.alphaValue == 1,
              [NSString stringWithFormat:@"期望背景 %@，实际 %g，底色 alpha=%g，窗口 opaque=%d alpha=%g", level, ground.opacity, first.backgroundColor.alphaComponent, first.opaque, first.alphaValue]);
    }
    [cfg setValueAt:@[@"opacity"] value:@(originalOpacity)];
    NSMenu *dock = [app applicationDockMenu:NSApp];
    menuAction(dock, @"新建窗口");
    NSWindow *second = NSApp.keyWindow;
    check(second && second != first, @"Dock 新建独立窗口");
    menuAction(dock, @"新建标签页");
    check(second == NSApp.keyWindow && [second.title isEqual:@"主目录 · 2"], @"Dock 新建标签路由");
    [cfg setValueAt:@[ @"language" ] value:@"en"];
    dock = [app applicationDockMenu:NSApp];
    check([dock indexOfItemWithTitle:@"New Tab"] >= 0 &&
              [[NSApp.mainMenu.itemArray valueForKey:@"title"]
                  isEqual:@[ @"xst", @"File", @"Edit", @"View", @"Window", @"Help" ]],
          @"切换英文菜单");
    menuAction(NSApp.helpMenu, @"Keyboard Shortcuts…");
    SettingsProcess *panel = [app valueForKey:@"settings"];
    pid_t panelPID = panel.pid;
    check(panelPID > 0, @"帮助入口启动独立设置进程");
    [panel showPage:SettingsPageCurrent];
    check(panel.pid == panelPID, @"重复打开复用同一个设置进程");
    [panel stop];
    check(waitFor(5,
                  ^BOOL {
                      return kill(panelPID, 0) == -1 && errno == ESRCH;
                  }),
          @"关闭通道后设置进程完全退出");
    Settings *guide = [[Settings alloc] initWithConfig:cfg];
    [guide showShortcuts];
    [guide showWindow:nil];
    check(guide.selectedPage == 3, @"快捷键页");
    verifyRecording(guide, cfg);
    NSArray<NSButton *> *navigation = [guide valueForKey:@"navButtons"];
    check(navigation.count == SettingsPageCount && [navigation[4].title isEqual:@"Remote Hosts"] &&
          [navigation.lastObject.title isEqual:@"About"], @"设置导航以远程主机、关于收尾");
    [navigation[4] performClick:nil];
    check(guide.selectedPage == SettingsPageRemoteHosts && [guide valueForKey:@"remoteHosts"], @"倒数第二项打开远程主机");
    [navigation.lastObject performClick:nil];
    check(guide.selectedPage == SettingsPageAbout, @"最后一项打开关于");
    NSButton *github = buttonNamed(guide.window.contentView, @"GitHub");
    [guide.window setContentSize:guide.window.contentMinSize];
    [guide.window.contentView layoutSubtreeIfNeeded];
    NSView *aboutPage = [guide valueForKey:@"pages"][SettingsPageAbout];
    check(showsDockIcon(aboutPage, cfg.values[@"appIcon"]), @"最小窗口下的关于设置页显示程序坞图标");
    check(github.target == guide && github.action == @selector(openRepository:) &&
          NSContainsRect(guide.window.contentView.bounds, [github convertRect:github.bounds toView:guide.window.contentView]) &&
          [guide.window makeFirstResponder:github], @"最小窗口下 GitHub 按钮可见且可获得焦点");
    [guide close];
    [NSApp activateIgnoringOtherApps:YES];
    [second makeKeyAndOrderFront:nil];
    check(waitFor(3, ^BOOL { return NSApp.active && second.keyWindow; }), @"终端窗口重新获得键盘焦点");
    NSInteger baseSize = [cfg.values[@"font"][@"size"] integerValue];
    shortcut(NSApp.mainMenu, second, @"=", NSEventModifierFlagCommand, 24);
    check([cfg.values[@"font"][@"size"] integerValue] == baseSize + 1, @"⌘= 放大字号");
    shortcut(NSApp.mainMenu, second, @"+", NSEventModifierFlagCommand | NSEventModifierFlagShift, 24);
    check([cfg.values[@"font"][@"size"] integerValue] == baseSize + 2, @"⌘+ 放大字号");
    shortcut(NSApp.mainMenu, second, @"-", NSEventModifierFlagCommand, 27);
    check([cfg.values[@"font"][@"size"] integerValue] == baseSize + 1, @"⌘− 缩小字号");
    [cfg setValueAt:@[ @"font", @"size" ] value:@(baseSize)];
    NSMenu *jump = [[NSApp.mainMenu itemWithTitle:@"Window"].submenu itemWithTitle:@"Go to Tab"].submenu;
    shortcut(jump, second, @"1", NSEventModifierFlagCommand, 18);
    check([second.title isEqual:@"Home"], @"按位置跳转第一个标签");
    shortcut(jump, second, @"9", NSEventModifierFlagCommand, 25);
    check([second.title hasSuffix:@" · 2"], @"跳转最后一个标签");
    Terminal *closing = (Terminal *)second.firstResponder;
    shortcut(NSApp.mainMenu, second, @"d", NSEventModifierFlagCommand, 2);
    shortcut(NSApp.mainMenu, second, @"w", NSEventModifierFlagCommand, 13);
    check(second.firstResponder == closing, @"⌘W 优先关闭活动分屏");
    shortcut(NSApp.mainMenu, second, @"w", NSEventModifierFlagCommand, 13);
    Terminal *survivor = (Terminal *)second.firstResponder;
    check([survivor isKindOfClass:Terminal.class] && survivor != closing && survivor.window == second &&
          !closing.window && [[survivor valueForKey:@"hasFocus"] boolValue] && [second.title isEqual:@"Home"],
          @"关闭第二个标签后焦点回到仅剩的终端");
    check(waitFor(3, ^BOOL {
        return [survivor valueForKey:@"renderer"] && [survivor valueForKey:@"caret"] != nil;
    }), @"剩余终端已绘制光标");
    verifyShellInput(second);
    closeRootSplitTest(second, cfg);
    NSRect original = second.frame;
    NSPoint top = NSMakePoint(NSWidth(second.frame) / 2, NSMaxY(second.contentLayoutRect) + 8);
    tabMouse(second, NSEventTypeLeftMouseDown, top, 2);
    pump(.3);
    check(!NSEqualRects(original, second.frame), @"标题栏双击缩放");
    top = NSMakePoint(NSWidth(second.frame) / 2, NSMaxY(second.contentLayoutRect) + 8);
    tabMouse(second, NSEventTypeLeftMouseDown, top, 2);
    pump(.3);
    check(NSEqualRects(original, second.frame), @"标题栏双击恢复");
    NSMenu *windowList = [NSApp.mainMenu itemWithTitle:@"Window"].submenu;
    [windowList.delegate menuNeedsUpdate:windowList];
    NSMenuItem *firstItem = nil;
    for (NSMenuItem *item in windowList.itemArray)
        if (item.target == first) firstItem = item;
    check(firstItem && !firstItem.representedObject &&
          [NSApp sendAction:firstItem.action to:firstItem.target from:firstItem] &&
          waitFor(2, ^BOOL { return NSApp.keyWindow == first; }),
          @"窗口菜单通过弱目标激活对应窗口");
    [second close];
    check(![(FixtureApplication *)NSApp requestedExit], @"其他窗口还有标签时继续运行");
    [first close];
    check([(FixtureApplication *)NSApp requestedExit], @"最后一个终端关闭时退出应用");
    [cfg setValueAt:@[ @"language" ] value:@"zh-Hans"];
    [app applicationWillTerminate:[NSNotification notificationWithName:NSApplicationWillTerminateNotification
                                                                object:NSApp]];
    cfg.changed = nil;
    NSLog(@"PASS 数字切换、标题栏缩放、设置进程回收与最后标签退出");
}
@interface FontListFixture : Settings
@end
static BOOL hasMeslo;
@implementation FontListFixture
- (NSSet *)installedMonospaceFamilies {
    return hasMeslo ? [NSSet setWithObjects:@"Menlo", @"MesloLGS Nerd Font Mono", nil]
                    : [NSSet setWithObject:@"Menlo"];
}
@end
static NSPopUpButton *fontPicker(NSView *view) {
    if ([view.identifier isEqual:@"font.family"])
        return (NSPopUpButton *)view;
    for (NSView *child in view.subviews) {
        NSPopUpButton *found = fontPicker(child);
        if (found)
            return found;
    }
    return nil;
}
static void fontMenuTest(Config *cfg) {
    hasMeslo = NO;
    FontListFixture *panel = [[FontListFixture alloc] initWithConfig:cfg];
    NSPopUpButton *picker = fontPicker(panel.window.contentView);
    check([picker.selectedItem.representedObject isEqual:@"System Mono"], @"默认系统等宽字体");
    check(picker.numberOfItems == 1, @"展开字体菜单前只加载已选字体");
    [NSNotificationCenter.defaultCenter postNotificationName:NSPopUpButtonWillPopUpNotification
                                                      object:picker];
    NSMenuItem *entry = [picker itemAtIndex:1];
    check(entry.action == @selector(downloadMeslo:) && [entry.toolTip hasSuffix:@"/Meslo.zip"],
          @"未安装时官方下载入口");
    hasMeslo = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:NSFontSetChangedNotification object:nil];
    [NSNotificationCenter.defaultCenter postNotificationName:NSPopUpButtonWillPopUpNotification
                                                      object:picker];
    entry = [picker itemAtIndex:1];
    check([entry.title containsString:@"推荐"] &&
              [entry.representedObject isEqual:@"MesloLGS Nerd Font Mono"],
          @"安装后显示推荐标记");
    check([picker.selectedItem.representedObject isEqual:@"System Mono"], @"安装不改变设置");
}
static NSRect caretInTerminal(Terminal *term) {
    CALayer *caret = [term valueForKey:@"caret"];
    NSView *renderer = [term valueForKey:@"renderer"];
    check(caret && caret.superlayer == renderer.layer, @"活动终端已绘制光标");
    return [renderer convertRect:[renderer convertRectFromLayer:caret.frame] toView:term];
}
static void clipboardSelectionTest(Config *cfg) {
    Session *session = [Session new];
    Terminal *term = [[Terminal alloc] initWithConfig:cfg session:session];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 160)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    win.contentView = term;
    [win makeKeyAndOrderFront:nil];
    [win makeFirstResponder:term];
    pump(.1);
    [term consume:[@"中文  A\r\n\r\nlast" dataUsingEncoding:NSUTF8StringEncoding]];
    CGFloat ch = [[term valueForKey:@"ch"] doubleValue], cw = [[term valueForKey:@"cw"] doubleValue];
    NSPoint start = [term convertPoint:NSMakePoint(12, NSHeight(term.bounds) - 12 - ch / 2) toView:nil];
    NSPoint end = [term convertPoint:NSMakePoint(12 + 4 * cw, NSHeight(term.bounds) - 12 - 2.5 * ch)
                              toView:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
    pump(.2);
    NSView *renderer = [term valueForKey:@"renderer"];
    NSRect originalCaret = caretInTerminal(term);
    check(NSEqualRects(renderer.frame, term.bounds), @"少量输出时保持分屏画布");
    tabMouse(win, NSEventTypeLeftMouseDown, start, 1);
    tabMouse(win, NSEventTypeLeftMouseDragged, end, 1);
    tabMouse(win, NSEventTypeLeftMouseUp, end, 1);
    check(NSEqualRects(renderer.frame, term.bounds) && NSEqualRects(originalCaret, caretInTerminal(term)),
          @"跨行拖选时光标留在原输入位置");
    NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
    [term copyToBoard:board];
    check([[board stringForType:NSPasteboardTypeString] isEqual:@"中文  A\n\nlast"],
          [NSString stringWithFormat:@"选择复制一次，起点 %@ 终点 %@，文本 %@", [term valueForKey:@"anchor"],
                                     [term valueForKey:@"head"],
                                     [board stringForType:NSPasteboardTypeString]]);
    tabMouse(win, NSEventTypeLeftMouseDown, end, 1);
    tabMouse(win, NSEventTypeLeftMouseUp, end, 1);
    check(NSEqualRects(renderer.frame, term.bounds) && NSEqualRects(originalCaret, caretInTerminal(term)),
          @"清除选区后光标仍对齐");
    NSPoint word = NSMakePoint(start.x + cw * 3.8, start.y);
    tabMouse(win, NSEventTypeLeftMouseDown, word, 2);
    tabMouse(win, NSEventTypeLeftMouseUp, word, 2);
    [term copyToBoard:board];
    check([[board stringForType:NSPasteboardTypeString] isEqual:@"中文"], @"双击宽字符右半格选择并复制词块");
    [term consume:[@"\033[0m\033[2J\033[Hx" dataUsingEncoding:NSUTF8StringEncoding]];
    NSRect backingBounds = [renderer convertRectToBacking:renderer.bounds];
    for (int i = 0; i < 20; ++i) {
        [term consume:[@"\r\n\033[44m ~ \033[0m " dataUsingEncoding:NSUTF8StringEncoding]];
        check(NSEqualRects(renderer.frame, term.bounds) && NSEqualRects([renderer convertRectToBacking:renderer.bounds], backingBounds),
              @"彩色提示符连续换行和滚屏时保持画布尺寸");
    }
    NSInteger colsBefore = term.cols, rowsBefore = term.rows;
    NSString *edge = [NSString stringWithFormat:@"\0337\033[%ld;%ldH中\0338", (long)term.rows, (long)term.cols - 1];
    [term consume:[edge dataUsingEncoding:NSUTF8StringEncoding]];
    check(NSEqualRects([[term valueForKey:@"renderer"] frame], term.bounds) &&
          term.cols == colsBefore && term.rows == rowsBefore, @"右下角内容保留原画布和网格");
    NSMutableString *log = [NSMutableString stringWithString:@"\033[H\033[2J\033[3J"];
    for (int i = 0; i < 120; i++)
        [log appendFormat:@"line %03d\r\n", i];
    [term consume:[log dataUsingEncoding:NSUTF8StringEncoding]];
    NSString *(^firstRow)(void) = ^{
        uint64_t origin = [term boundaryAtPoint:NSMakePoint(0, NSMaxY(term.bounds))];
        [term setValue:@(origin) forKey:@"anchor"];
        [term setValue:@(origin + term.cols) forKey:@"head"];
        [term copyToBoard:board];
        return [board stringForType:NSPasteboardTypeString];
    };
    NSControl *outputBar = [term valueForKey:@"scroller"];
    check(outputBar.window == win, @"日志自动滚动时也显示滑块");
    NSBitmapImageRep *rep = [outputBar bitmapImageRepForCachingDisplayInRect:outputBar.bounds];
    [outputBar cacheDisplayInRect:outputBar.bounds toBitmapImageRep:rep];
    NSColor *thumb = [rep colorAtX:rep.pixelsWide / 2 y:rep.pixelsHigh - 12];
    NSColor *opposite = [rep colorAtX:rep.pixelsWide / 2 y:12];
    check(fabs(thumb.alphaComponent - opposite.alphaComponent) > .3, @"滑块和轨道实际绘制不同透明度");
    NSString *latest = firstRow();
    CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, 500);
    [term scrollWheel:[NSEvent eventWithCGEvent:wheel]];
    CFRelease(wheel);
    NSControl *indicator = [term valueForKey:@"scroller"];
    check(indicator.window == win && indicator.doubleValue == 0 && [[indicator valueForKey:@"knobProportion"] doubleValue] < 1 &&
          NSHeight([[indicator valueForKey:@"knobRect"] rectValue]) >= 28, @"滚动到顶部显示滑块");
    check([firstRow() isEqual:@"line 000"] && ![latest isEqual:@"line 000"], @"滚轮可向上查看并复制最早输出");
    NSPoint top = [term convertPoint:NSMakePoint(12, NSMaxY(term.bounds)-8) toView:nil];
    NSPoint bottom = [term convertPoint:NSMakePoint(12 + 8*cw, 8) toView:nil];
    tabMouse(win, NSEventTypeLeftMouseDown, top, 1);
    tabMouse(win, NSEventTypeLeftMouseDragged, bottom, 1);
    check(waitFor(3, ^BOOL {
        return [[term valueForKey:@"selectionText"] containsString:@"line 015"];
    }), @"拖到下边缘并停住可选中屏外行");
    tabMouse(win, NSEventTypeLeftMouseUp, bottom, 1);
    [term copyToBoard:board];
    NSString *across = [board stringForType:NSPasteboardTypeString];
    pump(.15);
    check([across hasPrefix:@"line 000\nline 001"] && [across isEqual:[term valueForKey:@"selectionText"]],
          @"跨屏复制包含起始行，松手后停止滚动");
    tabMouse(win, NSEventTypeLeftMouseDown, bottom, 1);
    tabMouse(win, NSEventTypeLeftMouseDragged, top, 1);
    check(waitFor(3, ^BOOL { return [[term valueForKey:@"selectionText"] hasPrefix:@"line 000\n"]; }),
          @"向上拖选回到首行");
    tabMouse(win, NSEventTypeLeftMouseUp, top, 1);
    [term copyToBoard:board];
    check([[board stringForType:NSPasteboardTypeString] isEqual:across], @"反向跨屏拖选复制相同文本");
    indicator.doubleValue = .5;
    [indicator sendAction:indicator.action to:indicator.target];
    NSString *middle = firstRow();
    check(![middle isEqual:@"line 000"] && ![middle isEqual:latest], @"滑块可定位中间历史");
    wheel = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, -10000);
    [term scrollWheel:[NSEvent eventWithCGEvent:wheel]];
    CFRelease(wheel);
    check([firstRow() isEqual:latest] && indicator.doubleValue == 1, @"连续像素滚动返回底部");
    check(waitFor(2, ^BOOL { return !indicator.superview; }), @"停止滚动后隐藏滑块");
    check([term findText:@"line 037" backward:YES] &&
          [[term valueForKey:@"selectionText"] isEqual:@"line 037"], @"搜索定位并选中历史行");
    [board releaseGlobally];
    [win close];
}
static void presetTest(Config *cfg) {
    [cfg setValueAt:@[ @"appearance" ] value:@"dark"];
    NSDictionary *custom = cfg.colors;
    [cfg setValueAt:@[ @"dark", @"preset" ] value:@"Catppuccin"];
    check([cfg.colors[@"background"] isEqual:@"#1E1E2E"] && [cfg.colors[@"ansi"][4] isEqual:@"#89B4FA"],
          @"Codex 源配色映射");
    [cfg setValueAt:@[ @"dark", @"preset" ] value:@""];
    check([cfg.colors[@"foreground"] isEqual:custom[@"foreground"]], @"恢复自定义配色");
    [cfg setValueAt:@[ @"dark", @"preset" ] value:@"Dracula"];
    [cfg setValueAt:@[ @"dark", @"accent" ] value:@"#123456"];
    check([cfg.colors[@"background"] isEqual:@"#282A36"] && [cfg.colors[@"accent"] isEqual:@"#123456"] &&
              ![cfg.values[@"dark"][@"preset"] length],
          @"编辑预设派生自定义主题");
    [cfg setValueAt:@[ @"appearance" ] value:@"system"];
}
int main(void) {
    @autoreleasepool {
        [FixtureApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];
        NSURL *dir = [NSURL
            fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        Config *cfg = [[Config alloc] initWithDirectory:dir];
        NSURL *file = [dir URLByAppendingPathComponent:@"config.json"];
        NSDictionary *defaults = cfg.values;
        check([defaults[@"appIcon"] isEqual:@"cursor-cat"], @"新配置默认使用幻彩光标猫");
        NSArray *cases = @[
            @[ @"v0.2.0", @(NSOrderedDescending) ], @[ @"0.0.9", @(NSOrderedAscending) ],
            @[ @"0.1.0", @(NSOrderedSame) ], @[ @"v0.10.0", @(NSOrderedDescending) ]
        ];
        for (NSArray *tc in cases) {
            BOOL valid;
            check(XCompareRelease(tc[0], @"0.1.0", &valid) == [tc[1] integerValue] && valid, @"版本比较");
        }
        updateTests();
        settingsUpdateChecks();
        settingsUpdatePipeTest(cfg);
        capsuleAlignmentTest();
        savedRemoteHostsTest();
        BOOL valid;
        XCompareRelease(@"v1.2.beta", @"0.1.0", &valid);
        check(!valid, @"无效标签");
        [cfg setValueAt:@[ @"opacity" ] value:@.75];
        check([readFile(file.path) containsString:@"0.75"], @"设置写入磁盘");
        [@"{" writeToURL:file atomically:NO encoding:NSUTF8StringEncoding error:nil];
        check(waitFor(2,
                      ^BOOL {
                          return cfg.errorMessage.length > 0;
                      }),
              @"原地编辑触发无效 JSON 提示");
        [cfg setValueAt:@[ @"opacity" ] value:@1];
        check([readFile(file.path) isEqual:@"{"] && [cfg.values[@"opacity"] isEqual:@.75], @"无效文件保留");
        NSMutableDictionary *legacy = [defaults mutableCopy];
        [legacy removeObjectForKey:@"commandCompletionAlert"];
        [legacy removeObjectForKey:@"appIcon"];
        legacy[@"language"] = @"en";
        [[NSJSONSerialization dataWithJSONObject:legacy options:0 error:nil] writeToURL:file atomically:YES];
        check(waitFor(2, ^BOOL { return !cfg.errorMessage && [cfg.values[@"language"] isEqual:@"en"]; }) &&
              [cfg.values[@"commandCompletionAlert"] isEqual:@"visual"], @"旧配置自动采用视觉提醒并保留所选语言");
        check([cfg.values[@"appIcon"] isEqual:@"cursor-cat"], @"旧配置缺少图标项时使用幻彩光标猫");
        [cfg setValueAt:@[@"appIcon"] value:@"unknown"];
        check([cfg.values[@"appIcon"] isEqual:@"cursor-cat"], @"拒绝未提供的图标");
        [[NSJSONSerialization dataWithJSONObject:defaults options:0
                                           error:nil] writeToURL:file atomically:YES];
        check(waitFor(2,
                      ^BOOL {
                          return !cfg.errorMessage && [cfg.values isEqual:defaults];
                      }),
              @"原子替换恢复");
        liveResizeTest(cfg);
        compositionStabilityTest(cfg);
        clipboardSelectionTest(cfg);
        presetTest(cfg);
        fontMenuTest(cfg);
        Settings *settings = [[Settings alloc] initWithConfig:cfg];
        [settings showWindow:nil];
        NSWindow *preferences = settings.window;
        settingsSearchTest(settings);
        NSArray<NSButton *> *iconChoices = [settings valueForKey:@"iconChoices"];
        check([iconChoices.firstObject.identifier isEqual:@"cursor-cat"] &&
              iconChoices.firstObject.image && iconChoices.lastObject.image &&
              iconChoices.firstObject.state == NSControlStateValueOn, @"两张预览卡默认选中幻彩光标猫");
        NSImageView *sidebarLogo = [settings valueForKey:@"sidebarLogo"];
        check(!sidebarLogo.image.isTemplate &&
              [sidebarLogo.image.TIFFRepresentation isEqual:iconChoices.firstObject.image.TIFFRepresentation] &&
              !sidebarLogo.contentTintColor && XMenuIcon(@"cursor-cat").isTemplate,
              @"侧栏复用彩色猫预览，菜单栏仍使用独立的单色模板");
        NSButton *classicChoice = iconChoices.lastObject;
        NSRect originalChoiceFrame = classicChoice.frame;
        NSResponder *originalFocus = preferences.firstResponder;
        [classicChoice mouseEntered:[NSEvent new]];
        check(classicChoice.layer.borderWidth == 0 && classicChoice.focusRingType == NSFocusRingTypeNone &&
              CGColorGetAlpha(classicChoice.layer.backgroundColor) > 0 &&
              iconChoices.firstObject.state == NSControlStateValueOn && preferences.firstResponder == originalFocus &&
              [cfg.values[@"appIcon"] isEqual:@"cursor-cat"], @"悬停只改变底色，不切换图标或抢占焦点");
        [classicChoice mouseExited:[NSEvent new]];
        check(NSEqualRects(originalChoiceFrame, classicChoice.frame) && [preferences makeFirstResponder:classicChoice],
              @"图标选项悬停前后位置稳定并支持键盘聚焦");
        for (NSButton *choice in iconChoices.reverseObjectEnumerator) {
            NSImageView *preview = [choice valueForKey:@"preview"];
            NSPoint center = [preview convertPoint:NSMakePoint(NSMidX(preview.bounds), NSMidY(preview.bounds))
                                             toView:choice.superview];
            check([choice hitTest:center] == choice, @"点击预览图仍命中整个图标选项");
            [choice performClick:nil];
            CAKeyframeAnimation *pulse = (CAKeyframeAnimation *)[preview.layer animationForKey:@"xst.icon"];
            check(![sidebarLogo.layer animationForKey:@"xst.icon"] &&
                  (XMotionEnabled() ? pulse.values.count == 3 && fabs(pulse.duration - .18) < .001 : !pulse),
                  @"只在选项内的图标播放缩放反馈");
            [settings refresh];
            check([sidebarLogo.image.TIFFRepresentation isEqual:choice.image.TIFFRepresentation],
                  @"切换图标后侧栏与当前选项一致");
            Config *reopened = [[Config alloc] initWithDirectory:dir];
            check([reopened.values[@"appIcon"] isEqual:choice.identifier] && choice.state == NSControlStateValueOn,
                  @"图标预览卡保存选择，重新读取一致");
        }
        for (NSString *mode in @[@"light", @"dark"]) {
            [cfg setValueAt:@[@"appearance"] value:mode];
            [settings refresh];
            NSView *backdrop = [settings valueForKey:@"backdrop"];
            BOOL solid = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ||
                         NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast;
            NSView *selection = [settings valueForKey:@"selectionGlass"];
            NSButton *active = [settings valueForKey:@"navButtons"][settings.selectedPage];
            check(selection.hidden == solid && selection.layer.borderWidth == 0 &&
                  NSEqualRects(selection.frame, [active convertRect:active.bounds toView:selection.superview]) &&
                  ![selection hitTest:NSMakePoint(NSMidX(selection.frame), NSMidY(selection.frame))],
                  @"侧栏选中玻璃与当前分类对齐且不拦截点击");
            NSView *veil = [settings valueForKey:@"veil"];
            CGFloat expectedAlpha = [mode isEqual:@"dark"] ? .42 : .50;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
            if (@available(macOS 26.0, *)) {
                check([backdrop isKindOfClass:NSGlassEffectView.class] &&
                      ((NSGlassEffectView *)backdrop).style == NSGlassEffectViewStyleRegular &&
                      ((NSGlassEffectView *)backdrop).contentView == veil, @"设置窗口使用常规液态玻璃，保留局部透光");
            } else
#endif
            {
                check([backdrop isKindOfClass:NSVisualEffectView.class] &&
                      ((NSVisualEffectView *)backdrop).blendingMode == NSVisualEffectBlendingModeBehindWindow,
                      @"旧系统设置窗口使用桌面磨砂");
            }
            check(backdrop.alphaValue == 1 && NSEqualRects(veil.frame, backdrop.bounds) &&
                  fabs(CGColorGetAlpha(veil.layer.backgroundColor) - expectedAlpha) < .01,
                  @"设置窗口保持完整磨砂，只在主题底色上调整透明度");
            check(backdrop.hidden == solid && preferences.opaque == solid && preferences.alphaValue == 1 &&
                  NSContainsRect(backdrop.frame, preferences.contentView.bounds) &&
                  NSContainsRect(preferences.contentLayoutRect, [[settings valueForKey:@"rail"] frame]),
                  @"设置背景覆盖标题栏，侧栏避开窗口按钮，控件保持不透明");
            check(solid ? [XHex(preferences.backgroundColor) isEqual:XHex(XColor(cfg.colors[@"background"]))] :
                  preferences.backgroundColor.alphaComponent == 0, @"设置窗口使用透明背景或主题实色回退");
            for (NSBox *surface in [settings valueForKey:@"groupSurfaces"])
                check(surface.borderWidth == 0 && (solid ? surface.fillColor.alphaComponent == 1 :
                      surface.fillColor.alphaComponent < 1), @"设置分组无边框，透明效果跟随系统");
        }
        [cfg setValueAt:@[@"appearance"] value:@"system"];
        [settings refresh];
        NSTextField *hexField = [settings valueForKey:@"cursorHex"];
        check(!hexField.currentEditor, @"打开设置不聚焦色值");
        [preferences makeFirstResponder:hexField];
        check(hexField.currentEditor != nil, @"色值可主动编辑");
        NSTextView *editor = (NSTextView *)hexField.currentEditor;
        NSRect editorRect = [hexField convertRect:editor.bounds fromView:editor];
        check(fabs(NSMidY(editorRect) - NSMidY(hexField.bounds)) <= 1, @"编辑文字垂直居中");
        settings.selectedPage = SettingsPageTerminal;
        settings.selectedPage = SettingsPageAppearance;
        check(!hexField.currentEditor && NSWidth(hexField.bounds) >= 120 && NSHeight(hexField.bounds) >= 28,
              @"切回外观保留留白并移开色值焦点");
        [preferences setContentSize:NSMakeSize(800, 490)];
        NSRect chosen = preferences.frame;
        settings.selectedPage = SettingsPageShortcuts;
        NSScrollView *scroll = [settings valueForKey:@"scroll"];
        check(NSEqualRects(chosen, preferences.frame) &&
              fabs(NSWidth(scroll.documentView.frame) - scroll.contentSize.width) < 1 &&
              NSHeight(scroll.documentView.frame) > scroll.contentSize.height, @"设置调整大小后切页保留尺寸并可滚动");
        for (int i = 0; i < 2; i++) {
            NSPoint top = NSMakePoint(NSWidth(preferences.frame) * .75, NSMaxY(preferences.contentLayoutRect) + 8);
            tabMouse(preferences, NSEventTypeLeftMouseDown, top, 2);
            pump(.3);
            check(NSEqualRects(chosen, preferences.frame) == (i == 1), [NSString stringWithFormat:@"设置标题栏双击缩放与恢复 %d %@ -> %@",i,NSStringFromRect(chosen),NSStringFromRect(preferences.frame)]);
        }
        [preferences performMiniaturize:nil];
        check(waitFor(2, ^BOOL { return preferences.miniaturized; }), @"设置最小化");
        [preferences deminiaturize:nil];
        check(waitFor(2, ^BOOL { return !preferences.miniaturized; }), @"设置还原");
        settings.selectedPage = SettingsPageTerminal;
        NSArray *controls = [settings valueForKey:@"controls"];
        NSPopUpButton *alerts = [controls filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"identifier == 'commandCompletionAlert'"]].firstObject;
        check([alerts.selectedItem.representedObject isEqual:@"visual"], @"默认使用静音视觉提醒");
        for (NSString *mode in @[@"sound", @"off", @"visual"]) {
            [alerts selectItemAtIndex:[alerts indexOfItemWithRepresentedObject:mode]];
            [alerts sendAction:alerts.action to:alerts.target];
            [settings refresh];
            check([cfg.values[@"commandCompletionAlert"] isEqual:mode] &&
                  [alerts.selectedItem.representedObject isEqual:mode], @"命令完成提醒设置保存并回显");
        }
        for (NSString *key in @[ @"cursor.follow", @"cursor.blink", @"menuBarExtra" ]) {
            NSSwitch *toggle = [controls filteredArrayUsingPredicate:
                [NSPredicate predicateWithFormat:@"identifier == %@", key]].firstObject;
            check([toggle isKindOfClass:NSSwitch.class], key);
            [settings.window.contentView layoutSubtreeIfNeeded];
            NSRect visibleFrame = [toggle convertRect:toggle.bounds toView:nil];
            check(NSWidth(visibleFrame) > 0 && NSWidth(visibleFrame) < toggle.intrinsicContentSize.width &&
                  NSHeight(visibleFrame) > 0 && NSHeight(visibleFrame) < toggle.intrinsicContentSize.height,
                  @"设置开关宽高均小于原生默认尺寸");
            NSControlStateValue original = toggle.state;
            for (NSNumber *state in @[ @(!original), @(original) ]) {
                toggle.state = state.integerValue;
                [toggle sendAction:toggle.action to:toggle.target];
                id saved = [key isEqual:@"cursor.follow"]
                    ? @([cfg.values[@"cursor"][@"color"] isEqual:@"accent"])
                    : [cfg.values valueForKeyPath:key];
                check([saved boolValue] == state.boolValue, @"开关写入配置");
                [settings refresh];
                check(toggle.state == state.integerValue, @"开关回显配置");
            }
        }
        [settings refresh];
        pump(.15);
        settings.selectedPage = SettingsPageAppearance;
        [preferences makeFirstResponder:hexField];
        NSPoint blank = NSMakePoint(90, 80);
        tabMouse(preferences, NSEventTypeLeftMouseDown, blank, 1);
        tabMouse(preferences, NSEventTypeLeftMouseUp, blank, 1);
        check(!hexField.currentEditor, @"点击空白处结束色值编辑");
        NSColorWell *well = [[settings valueForKey:@"controls"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"identifier == 'cursor.color'"]].firstObject;
        [NSApp activateIgnoringOtherApps:YES];
        [preferences makeKeyAndOrderFront:nil];
        [well scrollRectToVisible:well.bounds];
        pump(.2);
        [NSApp sendAction:well.pulldownAction to:well.pulldownTarget from:well];
        NSPopover *palette = [settings valueForKey:@"palettePopover"];
        NSArray *chips = [palette.contentViewController.view.subviews filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:^BOOL(id item, NSDictionary *bindings) {
                return [item respondsToSelector:NSSelectorFromString(@"chosen")];
            }]];
        check(palette.shown && [[chips filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"chosen == YES"]] count] == 1,
              @"色盘用单个标记显示当前选色");
        NSButton *chip = chips.lastObject;
        [chip performClick:nil];
        check([cfg.values[@"cursor"][@"color"] isEqual:chip.toolTip], @"点击色块保存光标颜色");
        [settings close];
        check([cfg.fileURL.path isEqual:file.path], @"配置文件实际路径");
        tabHoverTest(cfg);
        paneContextMenuTest();
        workspaceTest(cfg);
        searchPanelTest(cfg);
        dockTest(cfg);
        shellTest(@"/bin/zsh", cfg, dir);
        NSString *fish = NSProcessInfo.processInfo.environment[@"XST_TEST_FISH"] ?: @"/opt/homebrew/bin/fish";
        if ([NSFileManager.defaultManager isExecutableFileAtPath:fish])
            shellTest(fish, cfg, dir);
        else
            NSLog(@"SKIP fish 未安装");
        restartPromptTest();
        commandAlertTest(cfg, dir);
        [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
        NSLog(@"PASS 配置、设置面板、版本比较及 AppKit/PTY 集成");
    }
    return 0;
}
