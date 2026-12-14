#import "Language.h"
#import "Updates.h"
#import <errno.h>
#import <fcntl.h>
#import <unistd.h>

#if defined(__x86_64__)
static NSString *const UpdateArchitecture = @"x86_64";
static NSString *const UpdateStatePrefix = @"xst.update.x86_64.";
#else
static NSString *const UpdateArchitecture = @"arm64";
static NSString *const UpdateStatePrefix = @"xst.update.";
#endif

static NSString *UpdateFileName(NSString *version) {
    return [NSString stringWithFormat:@"xst-%@-%@.dmg", version, UpdateArchitecture];
}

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
typedef void (^UpdateAlertResponse)(Updates *, NSModalResponse);

@implementation Updates {
    BOOL _busy, _manual, _monitoring;
    NSTimer *_timer;
    NSMutableDictionary *_state;
    NSString *_stateKey;
    NSString *_repo, *_version;
    NSURLSession *_network;
    NSURLSessionDownloadTask *_download;
    NSTimer *_progressTimer;
    int64_t _received, _expected;
    __weak NSTextField *_progressLabel;
    __weak NSProgressIndicator *_progressBar;
    NSString *_transferTag;
    NSFileHandle *_consent;
    NSAlert *_pendingAlert, *_shownAlert;
    UpdateAlertResponse _pendingResponse;
    NSMutableArray<void (^)(NSString *, NSString *)> *_checkReplies;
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
        _state = [NSMutableDictionary dictionary];
        _checkReplies = [NSMutableArray array];
        _network = session;
        NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
        [notifications addObserver:self selector:@selector(retryAlert:) name:NSApplicationDidBecomeActiveNotification object:nil];
        [notifications addObserver:self selector:@selector(retryAlert:) name:NSWindowDidBecomeKeyNotification object:nil];
        [notifications addObserver:self selector:@selector(retryAlert:) name:NSWindowDidEndSheetNotification object:nil];
    }
    return self;
}
- (void)presentPendingAlert {
    if (!_pendingAlert || _shownAlert || !NSApp.isActive || NSApp.modalWindow)
        return;
    NSWindow *window = NSApp.keyWindow ?: NSApp.mainWindow;
    if (!window.canBecomeMainWindow || !window.visible || window.miniaturized || window.sheetParent || window.attachedSheet)
        return;

    NSAlert *alert = _pendingAlert;
    UpdateAlertResponse response = _pendingResponse;
    _pendingAlert = nil;
    _pendingResponse = nil;
    _shownAlert = alert;
    __weak Updates *weak = self;
    __weak NSAlert *shown = alert;
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse choice) {
        Updates *updates = weak;
        if (!updates || !shown || updates->_shownAlert != shown) return;
        updates->_shownAlert = nil;
        if (response) response(updates, choice);
        [updates retryAlert:nil];
    }];
}
- (void)retryAlert:(NSNotification *)note {
    if (!_pendingAlert) return;
    // Activation and sheet notifications can precede AppKit's key-window update.
    dispatch_async(dispatch_get_main_queue(), ^{ [self presentPendingAlert]; });
}
- (void)presentAlert:(NSAlert *)alert response:(UpdateAlertResponse)response {
    _pendingAlert = alert;
    _pendingResponse = [response copy];
    // A completed transfer supersedes its own progress sheet.
    NSWindow *sheet = _shownAlert.window;
    [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseAbort];
    [self retryAlert:nil];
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
    _stateKey = [UpdateStatePrefix stringByAppendingString:_repo];
    _state = [[NSUserDefaults.standardUserDefaults dictionaryForKey:_stateKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    _monitoring = YES;
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(wake:)
                                                          name:NSWorkspaceDidWakeNotification object:nil];
    if (_availabilityChanged) _availabilityChanged();
    [self scheduleAfter:5];
}
- (void)stopMonitoring {
    _monitoring = NO;
    _manual = NO;
    [_checkReplies removeAllObjects];
    [self stopDownloadProgress];
    [_download cancel];
    _download = nil;
    _transferTag = nil;
    [_consent closeFile];
    _consent = nil;
    _pendingAlert = nil;
    _pendingResponse = nil;
    NSWindow *sheet = _shownAlert.window;
    _shownAlert = nil;
    [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseAbort];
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
- (NSString *)knownTag {
    if (_transferTag) return _transferTag;
    NSString *tag = _state[@"tag"];
    BOOL valid;
    return XCompareRelease(tag, _version, &valid) == NSOrderedDescending && valid ? tag : nil;
}
- (NSString *)availableTag {
    NSString *tag = self.knownTag;
    return !_transferTag && [tag isEqual:_state[@"ignored"]] ? nil : tag;
}
- (NSString *)availabilitySymbol {
    if (_transferTag && !_download && !_consent) return @"checkmark.shield";
    return _consent ? @"arrow.clockwise.circle.fill" : (_transferTag ? @"arrow.down.circle.fill" : @"arrow.down.circle");
}
- (NSNumber *)downloadPercent {
    if (!_download || _expected <= 0) return nil;
    return @((NSInteger)MIN(100.0, 100.0 * _received / _expected));
}
- (NSString *)availabilityText {
    if (_download) {
        NSNumber *percent = self.downloadPercent;
        NSString *amount = percent ? [NSString stringWithFormat:@"%@%%", percent] :
            [NSByteCountFormatter stringFromByteCount:_received countStyle:NSByteCountFormatterCountStyleFile];
        return [NSString stringWithFormat:XText(@"正在下载 %@ · %@", @"Downloading %@ · %@"), _transferTag, amount];
    }
    NSString *format = _consent ? XText(@"重启更新到 %@", @"Restart to update to %@") :
        (_transferTag ? XText(@"正在校验更新 %@", @"Verifying update %@") : XText(@"发现新版本 %@", @"New version %@"));
    return [NSString stringWithFormat:format, self.availableTag ?: @""];
}
- (void)refreshProgress {
    if (_progressLabel) {
        _progressLabel.stringValue = self.availabilityText;
        NSNumber *percent = self.downloadPercent;
        _progressBar.indeterminate = !percent;
        if (percent) {
            [_progressBar stopAnimation:nil];
            _progressBar.doubleValue = percent.doubleValue;
        } else {
            [_progressBar startAnimation:nil];
        }
    }
    if (_availabilityChanged) _availabilityChanged();
}
- (void)sampleDownload {
    int64_t received = MAX(0, _download.countOfBytesReceived);
    int64_t expected = _download.countOfBytesExpectedToReceive;
    if (_received == received && _expected == expected) return;
    NSNumber *previous = self.downloadPercent;
    _received = received;
    _expected = expected;
    if (![previous isEqual:self.downloadPercent]) [self refreshProgress];
}
- (void)stopDownloadProgress {
    [_progressTimer invalidate];
    _progressTimer = nil;
    _received = _expected = 0;
}
- (void)showProgress {
    NSAlert *alert = [NSAlert new];
    alert.messageText = XText(@"后台更新", @"Background Update");
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 248, 42)];
    NSTextField *label = [NSTextField labelWithString:@""];
    label.frame = NSMakeRect(0, 20, 248, 20);
    label.alignment = NSTextAlignmentCenter;
    [view addSubview:label];
    NSProgressIndicator *bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 248, 16)];
    [view addSubview:bar];
    alert.accessoryView = view;
    _progressLabel = label;
    _progressBar = bar;
    [self refreshProgress];
    [alert addButtonWithTitle:XText(@"关闭", @"Close")];
    [self presentAlert:alert response:nil];
}
- (void)showAvailableRelease {
    if (_pendingAlert || _shownAlert) { [self presentPendingAlert]; return; }
    if (_consent) { [self confirmRestart]; return; }
    if (_transferTag) { [self showProgress]; return; }
    if (self.availableTag) [self presentTag:self.availableTag notes:_state[@"notes"] ?: @""];
}
- (BOOL)showReleaseForTag:(NSString *)tag {
    if (![tag isEqual:self.knownTag]) return NO;
    if (_transferTag) [self showAvailableRelease];
    else [self presentTag:tag notes:_state[@"notes"] ?: @""];
    return YES;
}
- (void)replyToChecks:(NSString *)message tag:(NSString *)tag {
    NSArray *callbacks = [_checkReplies copy];
    [_checkReplies removeAllObjects];
    for (void (^reply)(NSString *, NSString *) in callbacks) reply(message, tag);
}
- (void)failure:(NSString *)message detail:(NSString *)detail {
    [self recordResult:NO];
    [self replyToChecks:detail.length ? [NSString stringWithFormat:@"%@\n%@", message, detail] : message tag:nil];
    if (_manual && !_transferTag && !_shownAlert && !_pendingAlert)
        [self message:message detail:detail url:nil];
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
    [self presentAlert:alert response:^(Updates *updates, NSModalResponse choice) {
        if (choice == NSAlertThirdButtonReturn && url && updates->_monitoring) {
            updates->_state[@"ignored"] = url.lastPathComponent;
            [NSUserDefaults.standardUserDefaults setObject:updates->_state forKey:updates->_stateKey];
            if (updates->_availabilityChanged) updates->_availabilityChanged();
        }
        if (choice == NSAlertFirstButtonReturn && url)
            [NSWorkspace.sharedWorkspace openURL:url];
    }];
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
        [self replyToChecks:XText(@"当前已是最新版本", @"You're up to date") tag:nil];
        if (_manual && !_transferTag && !_shownAlert && !_pendingAlert)
            [self message:XText(@"当前已是最新版本", @"You're up to date") detail:current url:nil];
        return;
    }
    if (![tag hasPrefix:@"v"]) tag = [@"v" stringByAppendingString:tag];
    notes = [notes substringToIndex:MIN(notes.length, 1200)];
    _state[@"tag"] = tag;
    _state[@"notes"] = notes;
    [self recordResult:YES];
    [self replyToChecks:[NSString stringWithFormat:XText(@"发现新版本 %@", @"New version %@"), tag] tag:tag];
    if (_manual && !_transferTag && !_shownAlert && !_pendingAlert)
        [self presentTag:tag notes:notes];
}
- (void)updateReadyWithConsent:(NSFileHandle *)consent {
    _consent = consent;
    if (_availabilityChanged) _availabilityChanged();
    [self confirmRestart];
}
- (void)confirmRestart {
    NSFileHandle *consent = _consent;
    if (!consent) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:XText(@"%@ 已准备好安装", @"%@ is ready to install"), _transferTag];
    alert.informativeText = XText(@"重启将关闭所有终端窗口和正在运行的会话。请先保存工作。", @"Restarting closes all terminal windows and running sessions. Save your work first.");
    [alert addButtonWithTitle:XText(@"稍后重启", @"Restart Later")];
    [alert addButtonWithTitle:XText(@"立即重启", @"Restart Now")];
    [self presentAlert:alert response:^(Updates *updates, NSModalResponse choice) {
        if (choice != NSAlertSecondButtonReturn || updates->_consent != consent) return;
        char yes = 'Y';
        ssize_t sent;
        do {
            sent = write(consent.fileDescriptor, &yes, 1);
        } while (sent < 0 && errno == EINTR);
        [consent closeFile];
        updates->_consent = nil;
        if (sent == 1) [NSApp terminate:nil];
        else [updates transferFailed:[updates releasePageForTag:updates->_transferTag]];
    }];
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
    NSString *file = UpdateFileName(version);
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/download/%@/%@", _repo, tag, file]];
    if (!_network) _network = NSURLSession.sharedSession;
    _transferTag = tag;
    _download = [_network downloadTaskWithURL:url completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *dir = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSURL *image = [dir URLByAppendingPathComponent:file];
        BOOL saved = !error && [(NSHTTPURLResponse *)response statusCode] == 200 &&
            [fm createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:nil] &&
            [fm moveItemAtURL:location toURL:image error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self stopDownloadProgress];
            self->_download = nil;
            BOOL prepare = saved && self->_monitoring;
            if (prepare) [self refreshProgress];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                NSFileHandle *consent = nil;
                if (prepare) {
                    NSURL *bundle = NSBundle.mainBundle.bundleURL;
                    NSTask *helper = [NSTask new];
                    helper.executableURL = [bundle URLByAppendingPathComponent:@"Contents/Helpers/xst-install"];
                    helper.arguments = @[bundle.path, image.path, hash, version];
                    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
                    helper.standardInput = input;
                    helper.standardOutput = output;
                    fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1);
                    if ([helper launchAndReturnError:nil]) {
                        NSData *reply = [output.fileHandleForReading readDataOfLength:1];
                        if (reply.length && *(const char *)reply.bytes == 'R')
                            consent = input.fileHandleForWriting;
                    }
                    if (!consent) [input.fileHandleForWriting closeFile];
                }
                [fm removeItemAtURL:dir error:nil];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!self->_monitoring) [consent closeFile];
                    else if (consent) [self updateReadyWithConsent:consent];
                    else [self transferFailed:page];
                });
            });
        });
    }];
    [self refreshProgress];
    __weak Updates *weak = self;
    _progressTimer = [NSTimer scheduledTimerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
        [weak sampleDownload];
    }];
    [_download resume];
}
- (NSURL *)releasePageForTag:(NSString *)tag {
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/tag/%@", _repo, tag]];
}
- (void)presentTag:(NSString *)tag notes:(NSString *)notes {
    NSURL *page = [self releasePageForTag:tag];
    NSString *hash = _state[@"sha256"];
    if (hash.length && [_state[@"tag"] isEqual:tag] && !_transferTag) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = [NSString stringWithFormat:XText(@"发现新版本 %@", @"New version %@"), tag];
        alert.informativeText = notes.length ? notes : XText(@"可以在继续使用终端时下载更新。", @"Download the update while continuing to use the terminal.");
        [alert addButtonWithTitle:XText(@"后台下载", @"Download in Background")];
        [alert addButtonWithTitle:XText(@"稍后", @"Later")];
        [alert addButtonWithTitle:XText(@"忽略此版本", @"Ignore This Version")];
        [self presentAlert:alert response:^(Updates *updates, NSModalResponse choice) {
            if (choice == NSAlertFirstButtonReturn) [updates downloadTag:tag hash:hash page:page];
            if (choice == NSAlertThirdButtonReturn) {
                updates->_state[@"ignored"] = tag;
                [NSUserDefaults.standardUserDefaults setObject:updates->_state forKey:updates->_stateKey];
                if (updates->_availabilityChanged) updates->_availabilityChanged();
            }
        }];
        return;
    }
    [self
        message:[NSString stringWithFormat:XText(@"发现新版本 %@", @"New version %@"), tag]
         detail:[NSString
                    stringWithFormat:XText(@"当前版本 %@\n\n%@", @"Current version %@\n\n%@"),
                                     _version, [notes substringToIndex:MIN(notes.length, 1200)]]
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
    if (_pendingAlert || _shownAlert) { [self presentPendingAlert]; return; }
    if (_transferTag) { [self showAvailableRelease]; return; }
    _manual = YES;
    if (!_busy) [self beginCheck];
}
- (void)checkWithReply:(void (^)(NSString *message, NSString *tag))reply {
    NSString *tag = self.knownTag;
    if (tag) {
        NSString *status = _transferTag ? self.availabilityText :
            [NSString stringWithFormat:XText(@"发现新版本 %@", @"New version %@"), tag];
        reply(status, tag);
        return;
    }
    [_checkReplies addObject:[reply copy]];
    if (!_busy) {
        _manual = NO;
        [self beginCheck];
    }
}
- (void)beginCheck {
    if (_busy)
        return;
    NSString *repo = _repo;
    NSString *current = _version;
    if (!repo.length) {
        [self failure:XText(@"尚未配置更新源", @"Update source not configured")
               detail:current.length ? [XText(@"当前版本 ", @"Current version ") stringByAppendingString:current] : nil];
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
                      NSString *detail = error.localizedDescription;
                      if ([error.domain isEqual:NSURLErrorDomain] && error.code == NSURLErrorNotConnectedToInternet)
                          detail = XText(@"当前设备未连接到互联网。", @"The device is offline.");
                      if (!detail.length)
                          detail = status == 200 ? XText(@"更新清单格式无效。", @"The update manifest is invalid.") :
                              [NSString stringWithFormat:XText(@"服务器返回 %ld", @"Server returned %ld"), (long)status];
                      [self failure:XText(@"无法检查更新", @"Could not check for updates")
                             detail:detail];
                      return;
                  }
                  id entry = result[[@"macos_" stringByAppendingString:UpdateArchitecture]];
                  NSDictionary *asset = [entry isKindOfClass:NSDictionary.class] ? entry : nil;
                  NSString *sha = asset[@"sha256"];
                  NSString *v = result[@"version"];
                  NSString *bare = Parts(v) && [v hasPrefix:@"v"] ? [v substringFromIndex:1] : v;
                  NSString *expected = UpdateFileName(bare);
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
