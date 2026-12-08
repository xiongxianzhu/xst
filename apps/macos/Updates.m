#import "Language.h"
#import "Updates.h"
#import <fcntl.h>
#import <unistd.h>
static NSArray *Parts(NSString *s) {
    if (![s isKindOfClass:NSString.class])
        return nil;
    if ([s hasPrefix:@"v"])
        s = [s substringFromIndex:1];
    NSArray *p = [s componentsSeparatedByString:@"."];
    if (p.count != 3)
        return nil;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    for (NSString *v in p)
        if (!v.length || v.length > 9 || [v rangeOfCharacterFromSet:invalid].location != NSNotFound)
            return nil;
    return p;
}
NSComparisonResult XCompareRelease(NSString *tag, NSString *current, BOOL *valid) {
    NSArray *a = Parts(tag), *b = Parts(current);
    *valid = a && b;
    if (*valid)
        for (int i = 0; i < 3; i++) {
            NSInteger l = [a[i] integerValue], r = [b[i] integerValue];
            if (l != r)
                return l > r ? NSOrderedDescending : NSOrderedAscending;
        }
    return NSOrderedSame;
}
@implementation Updates {
    BOOL _busy, _manual, _monitoring, _showingRestartPrompt;
    NSTimer *_timer;
    NSMutableDictionary *_state;
    NSString *_stateKey;
    NSString *_repo, *_version;
    NSURLSession *_network;
    NSURLSessionDownloadTask *_download;
    NSString *_transferTag;
    NSFileHandle *_consent;
}
- (instancetype)init {
    return [self
        initWithRepository:[NSBundle.mainBundle objectForInfoDictionaryKey:@"XSTReleaseRepository"]
                   version:[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]
                   session:nil];
}
- (instancetype)initWithRepository:(NSString *)repo
                           version:(NSString *)version
                           session:(NSURLSession *)session {
    if ((self = [super init])) {
        _repo = [repo copy];
        _version = [version copy];
        _network = session;
    }
    return self;
}
- (void)scheduleAfter:(NSTimeInterval)delay {
    [_timer invalidate];
    if (!_monitoring) return;
    __weak Updates *weak = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:MAX(0.1, delay) repeats:NO block:^(NSTimer *timer) {
        [weak checkIfDue];
    }];
}
- (void)checkIfDue {
    if (!_monitoring || _busy) return;
    NSTimeInterval delay = [_state[@"next"] timeIntervalSinceNow];
    if (delay > 0) [self scheduleAfter:MIN(delay, 86400)];
    else { _manual = NO; [self beginCheck]; }
}
- (void)wake:(NSNotification *)note { [self checkIfDue]; }
- (void)startMonitoring {
    if (_monitoring || !_repo.length) return;
    _stateKey = [@"xst.update." stringByAppendingString:_repo];
    _state = [[NSUserDefaults.standardUserDefaults dictionaryForKey:_stateKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    _monitoring = YES;
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(wake:)
                                                          name:NSWorkspaceDidWakeNotification object:nil];
    if (_availabilityChanged) _availabilityChanged();
    [self scheduleAfter:5];
}
- (void)stopMonitoring {
    [_download cancel];
    [_consent closeFile];
    _consent = nil;
    _monitoring = NO;
    [_timer invalidate];
    _timer = nil;
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
}
- (void)recordResult:(BOOL)success {
    if (!_monitoring) return;
    NSTimeInterval delay = success ? 86400 : 3600;
    _state[@"next"] = [NSDate dateWithTimeIntervalSinceNow:delay];
    [NSUserDefaults.standardUserDefaults setObject:_state forKey:_stateKey];
    [self scheduleAfter:delay];
    if (_availabilityChanged) _availabilityChanged();
}
- (NSString *)availableTag {
    if (_transferTag) return _transferTag;
    NSString *tag = _state[@"tag"];
    BOOL valid;
    return XCompareRelease(tag, _version, &valid) == NSOrderedDescending && valid &&
           ![tag isEqual:_state[@"ignored"]] ? tag : nil;
}
- (NSString *)availabilitySymbol {
    return _consent ? @"arrow.clockwise.circle.fill" : (_transferTag ? @"arrow.down.circle.fill" : @"arrow.down.circle");
}
- (NSString *)availabilityText {
    NSString *format = _consent ? XText(@"重启更新到 %@", @"Restart to update to %@") :
        (_transferTag ? XText(@"正在准备更新 %@", @"Preparing update %@") : XText(@"发现新版本 %@", @"New version %@"));
    return [NSString stringWithFormat:format, self.availableTag ?: @""];
}
- (void)showAvailableRelease {
    if (_consent) { [self confirmRestart]; return; }
    if (_transferTag) { [self message:self.availabilityText detail:XText(@"下载和校验在后台进行。", @"Downloading and verifying in the background.") url:nil]; return; }
    if (self.availableTag) [self presentTag:self.availableTag notes:_state[@"notes"] ?: @""];
}
- (void)failure:(NSString *)message detail:(NSString *)detail {
    [self recordResult:NO];
    if (_manual) [self message:message detail:detail url:nil];
}
- (void)message:(NSString *)message detail:(NSString *)detail url:(NSURL *)url {
    NSAlert *alert = [NSAlert new];
    alert.messageText = message;
    alert.informativeText = detail ?: @"";
    [alert addButtonWithTitle:url ? XText(@"前往下载", @"Open Download Page") : XText(@"好", @"OK")];
    if (url) {
        [alert addButtonWithTitle:XText(@"稍后", @"Later")];
        [alert addButtonWithTitle:XText(@"忽略此版本", @"Ignore This Version")];
    }
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse choice = [alert runModal];
    if (choice == NSAlertThirdButtonReturn && url && _monitoring) {
        _state[@"ignored"] = url.lastPathComponent;
        [NSUserDefaults.standardUserDefaults setObject:_state forKey:_stateKey];
        if (_availabilityChanged) _availabilityChanged();
    }
    if (choice == NSAlertFirstButtonReturn && url)
        [NSWorkspace.sharedWorkspace openURL:url];
}
- (void)showTag:(NSString *)tag notes:(NSString *)notes {
    NSString *current = _version;
    BOOL valid;
    NSComparisonResult compare = XCompareRelease(tag, current, &valid);
    if (!valid) {
        [self
            failure:XText(@"版本格式无法识别", @"Unrecognized version")
             detail:XText(@"发布标签应采用 v1.2.3 格式。", @"Use a release tag such as v1.2.3.")];
        return;
    }
    if (compare != NSOrderedDescending) {
        [_state removeObjectForKey:@"tag"];
        [_state removeObjectForKey:@"notes"];
        [self recordResult:YES];
        if (_manual) [self message:XText(@"当前已是最新版本", @"You're up to date") detail:current url:nil];
        return;
    }
    if (![tag hasPrefix:@"v"]) tag = [@"v" stringByAppendingString:tag];
    notes = [notes substringToIndex:MIN(notes.length, 1200)];
    _state[@"tag"] = tag;
    _state[@"notes"] = notes;
    [self recordResult:YES];
    if (_manual) [self presentTag:tag notes:notes];
}
- (void)updateReadyWithConsent:(NSFileHandle *)consent {
    _consent = consent;
    if (_availabilityChanged) _availabilityChanged();
    [self confirmRestart];
}
- (void)confirmRestart {
    if (!_consent || _showingRestartPrompt) return;
    _showingRestartPrompt = YES;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:XText(@"%@ 已准备好安装", @"%@ is ready to install"), _transferTag];
    alert.informativeText = XText(@"重启将关闭所有终端窗口和正在运行的会话。请先保存工作。", @"Restarting closes all terminal windows and running sessions. Save your work first.");
    [alert addButtonWithTitle:XText(@"稍后重启", @"Restart Later")];
    [alert addButtonWithTitle:XText(@"立即重启", @"Restart Now")];
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse choice = [alert runModal];
    _showingRestartPrompt = NO;
    if (choice == NSAlertSecondButtonReturn && _consent) {
        char yes = 'Y';
        if (write(_consent.fileDescriptor, &yes, 1) == 1) [NSApp terminate:nil];
    }
}
- (void)transferFailed:(NSURL *)page {
    _transferTag = nil;
    _download = nil;
    if (_availabilityChanged) _availabilityChanged();
    if (_monitoring)
        [self message:XText(@"无法准备更新", @"Could not prepare update")
               detail:XText(@"请检查网络、安装包及应用目录的写入权限，也可以从发布页手动安装。", @"Check your connection and app folder permissions, or install manually from the release page.") url:page];
}
- (void)downloadTag:(NSString *)tag hash:(NSString *)hash page:(NSURL *)page {
    if (_transferTag) return;
    NSString *version = [tag substringFromIndex:1];
    NSString *file = [NSString stringWithFormat:@"xst-%@-arm64.dmg", version];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/download/%@/%@", _repo, tag, file]];
    if (!_network) _network = NSURLSession.sharedSession;
    _transferTag = tag;
    if (_availabilityChanged) _availabilityChanged();
    _download = [_network downloadTaskWithURL:url completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *dir = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSURL *image = [dir URLByAppendingPathComponent:file];
        BOOL saved = !error && [(NSHTTPURLResponse *)response statusCode] == 200 &&
            [fm createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:nil] &&
            [fm moveItemAtURL:location toURL:image error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_download = nil;
            NSURL *bundle = NSBundle.mainBundle.bundleURL;
            NSTask *helper = [NSTask new];
            helper.executableURL = [bundle URLByAppendingPathComponent:@"Contents/Helpers/xst-install"];
            helper.arguments = @[bundle.path, image.path, hash, version];
            NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
            helper.standardInput = input;
            helper.standardOutput = output;
            fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1);
            if (!saved || !self->_monitoring || ![helper launchAndReturnError:nil]) {
                [fm removeItemAtURL:dir error:nil];
                [self transferFailed:page];
                return;
            }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                NSData *reply = [output.fileHandleForReading readDataOfLength:1];
                [fm removeItemAtURL:dir error:nil];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_monitoring && reply.length && *(const char *)reply.bytes == 'R') {
                        [self updateReadyWithConsent:input.fileHandleForWriting];
                    } else {
                        [input.fileHandleForWriting closeFile];
                        [self transferFailed:page];
                    }
                });
            });
        });
    }];
    [_download resume];
}
- (void)presentTag:(NSString *)tag notes:(NSString *)notes {
    NSString *current = _version, *repo = _repo;
    NSURL *page = [NSURL
        URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/tag/%@", repo,
                                                 tag]];
    NSString *hash = _state[@"sha256"];
    if (hash.length && [_state[@"tag"] isEqual:tag] && !_transferTag) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = [NSString stringWithFormat:XText(@"发现新版本 %@", @"New version %@"), tag];
        alert.informativeText = notes.length ? notes : XText(@"可以在继续使用终端时下载更新。", @"Download the update while continuing to use the terminal.");
        [alert addButtonWithTitle:XText(@"后台下载", @"Download in Background")];
        [alert addButtonWithTitle:XText(@"稍后", @"Later")];
        [alert addButtonWithTitle:XText(@"忽略此版本", @"Ignore This Version")];
        NSModalResponse choice = [alert runModal];
        if (choice == NSAlertFirstButtonReturn) [self downloadTag:tag hash:hash page:page];
        if (choice == NSAlertThirdButtonReturn) {
            _state[@"ignored"] = tag;
            [NSUserDefaults.standardUserDefaults setObject:_state forKey:_stateKey];
            if (_availabilityChanged) _availabilityChanged();
        }
        return;
    }
    [self
        message:[NSString stringWithFormat:XText(@"发现新版本 %@", @"New version %@"), tag]
         detail:[NSString
                    stringWithFormat:XText(@"当前版本 %@\n\n%@", @"Current version %@\n\n%@"),
                                     current, [notes substringToIndex:MIN(notes.length, 1200)]]
            url:page];
}
- (void)checkReleasePage {
    NSString *prefix = [NSString stringWithFormat:@"/%@/releases/tag/", _repo];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/latest", _repo]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    request.HTTPMethod = @"HEAD";
    [[_network dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSURL *page = response.URL;
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            if (!error && status == 200 && [page.scheme isEqual:@"https"] &&
                [page.host.lowercaseString isEqual:@"github.com"] && [page.path hasPrefix:prefix]) {
                [self->_state removeObjectForKey:@"sha256"];
                [self showTag:[page.path substringFromIndex:prefix.length] notes:@""];
            } else if (!error && status == 404) {
                [self failure:XText(@"未找到公开的稳定发布版", @"No public stable release found") detail:self->_repo];
            } else {
                [self failure:XText(@"无法检查更新", @"Could not check for updates")
                       detail:error.localizedDescription ?: XText(@"无法从 GitHub 发布页确认最新版本，请稍后重试。",
                                                                  @"Could not confirm the latest version from the GitHub release page. Try again later.")];
            }
        });
    }] resume];
}
- (void)check {
    if (_transferTag) { [self showAvailableRelease]; return; }
    _manual = YES;
    if (!_busy) [self beginCheck];
}
- (void)beginCheck {
    if (_busy)
        return;
    NSString *repo = _repo;
    NSString *current = _version;
    if (!repo.length) {
        [self message:XText(@"尚未配置更新源", @"Update source not configured")
               detail:[XText(@"当前版本 ", @"Current version ") stringByAppendingString:current]
                  url:nil];
        return;
    }
    NSURL *url = [NSURL
        URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/latest/download/latest.json", repo]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 15;
    [req setValue:@"xst-updater" forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"application/octet-stream" forHTTPHeaderField:@"Accept"];
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    _busy = YES;
    if (!_network) _network = NSURLSession.sharedSession;
    [[_network
        dataTaskWithRequest:req
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
              NSInteger status = [(NSHTTPURLResponse *)response statusCode];
              id result = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
              dispatch_async(dispatch_get_main_queue(), ^{
                  if (!error && (status == 404 || status == 403 || status == 429)) {
                      [self checkReleasePage];
                      return;
                  }
                  self->_busy = NO;
                  if (error || status != 200 || ![result isKindOfClass:NSDictionary.class]) {
                      [self failure:XText(@"无法检查更新", @"Could not check for updates")
                             detail:error.localizedDescription
                                        ?: [NSString stringWithFormat:XText(@"服务器返回 %ld",
                                                                            @"Server returned %ld"),
                                                                      (long)status]];
                      return;
                  }
                  NSDictionary *asset = [result[@"macos_arm64"] isKindOfClass:NSDictionary.class] ? result[@"macos_arm64"] : nil;
                  NSString *sha = asset[@"sha256"];
                  NSString *v = result[@"version"];
                  NSString *bare = Parts(v) && [v hasPrefix:@"v"] ? [v substringFromIndex:1] : v;
                  NSString *expected = [NSString stringWithFormat:@"xst-%@-arm64.dmg", bare];
                  if ([asset[@"file"] isEqual:expected] && [sha isKindOfClass:NSString.class] && sha.length == 64 &&
                      [sha rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location == NSNotFound)
                      self->_state[@"sha256"] = sha.lowercaseString;
                  else [self->_state removeObjectForKey:@"sha256"];
                  NSString *notes = [result[@"notes"] isKindOfClass:NSString.class] ? result[@"notes"] : @"";
                  [self showTag:result[@"version"] notes:notes];
              });
          }] resume];
}
@end
