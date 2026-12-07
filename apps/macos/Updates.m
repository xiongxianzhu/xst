#import "Language.h"
#import "Updates.h"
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
    BOOL _busy;
    NSString *_repo, *_version;
    NSURLSession *_network;
}
- (instancetype)init {
    return [self
        initWithRepository:[NSBundle.mainBundle objectForInfoDictionaryKey:@"XSTReleaseRepository"]
                   version:[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]
                   session:NSURLSession.sharedSession];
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
- (void)message:(NSString *)message detail:(NSString *)detail url:(NSURL *)url {
    NSAlert *alert = [NSAlert new];
    alert.messageText = message;
    alert.informativeText = detail ?: @"";
    [alert addButtonWithTitle:url ? XText(@"前往下载", @"Open Download Page") : XText(@"好", @"OK")];
    if (url)
        [alert addButtonWithTitle:XText(@"稍后", @"Later")];
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] == NSAlertFirstButtonReturn && url)
        [NSWorkspace.sharedWorkspace openURL:url];
}
- (void)check {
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
        URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", repo]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 15;
    [req setValue:@"xst-updater" forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    _busy = YES;
    [[_network
        dataTaskWithRequest:req
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
              NSInteger status = [(NSHTTPURLResponse *)response statusCode];
              id result = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
              dispatch_async(dispatch_get_main_queue(), ^{
                  self->_busy = NO;
                  if (!error && status == 404) {
                      [self message:XText(@"未找到公开的稳定发布版", @"No public stable release found")
                             detail:[NSString
                                        stringWithFormat:
                                            XText(@"GitHub 暂未提供 %@ 的公开 Release（404）。",
                                                  @"GitHub has no accessible public release for %@ (404)."),
                                            repo]
                                url:nil];
                      return;
                  }
                  if (error || status != 200 || ![result isKindOfClass:NSDictionary.class]) {
                      [self message:XText(@"无法检查更新", @"Could not check for updates")
                             detail:error.localizedDescription
                                        ?: [NSString stringWithFormat:XText(@"服务器返回 %ld",
                                                                            @"Server returned %ld"),
                                                                      (long)status]
                                url:nil];
                      return;
                  }
                  NSString *tag = result[@"tag_name"];
                  BOOL valid;
                  NSComparisonResult compare = XCompareRelease(tag, current, &valid);
                  if (!valid) {
                      [self
                          message:XText(@"版本格式无法识别", @"Unrecognized version")
                           detail:XText(@"发布标签应采用 v1.2.3 格式。", @"Use a release tag such as v1.2.3.")
                              url:nil];
                      return;
                  }
                  if (compare != NSOrderedDescending) {
                      [self message:XText(@"当前已是最新版本", @"You're up to date") detail:current url:nil];
                      return;
                  }
                  NSURL *page = [NSURL
                      URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/tag/%@", repo,
                                                               tag]];
                  NSString *notes = [result[@"body"] isKindOfClass:NSString.class] ? result[@"body"] : @"";
                  [self
                      message:[NSString stringWithFormat:XText(@"发现新版本 %@", @"New version %@"), tag]
                       detail:[NSString
                                  stringWithFormat:XText(@"当前版本 %@\n\n%@", @"Current version %@\n\n%@"),
                                                   current, [notes substringToIndex:MIN(notes.length, 1200)]]
                          url:page];
              });
          }] resume];
}
@end
