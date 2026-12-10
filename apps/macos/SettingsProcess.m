#import "SettingsProcess.h"

#import <errno.h>
#import <fcntl.h>
#import <unistd.h>

@implementation SettingsProcess {
    Config *_config;
    NSURL *_executable;
    NSTask *_task;
    NSFileHandle *_input;
    NSUInteger _page;
    dispatch_source_t _reader;
    NSString *_updateTag;
    NSUInteger _updateRequest;
}
- (instancetype)initWithConfig:(Config *)config executable:(NSURL *)executable {
    if ((self = [super init])) {
        _config = config;
        _executable = executable;
    }
    return self;
}
- (pid_t)pid {
    return _task.running ? _task.processIdentifier : 0;
}
- (XSettingsUpdateReply)updateReplyForTask:(NSTask *)task {
    NSUInteger request = ++_updateRequest;
    __weak SettingsProcess *weak = self;
    return ^(NSString *message, NSString *tag) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SettingsProcess *s = weak;
            if (!s || s->_task != task || s->_updateRequest != request || !task.running)
                return;
            NSString *text = message ?: @"";
            if (text.length > 2000) {
                NSUInteger end = CFStringIsSurrogateHighCharacter([text characterAtIndex:1999]) ? 1999 : 2000;
                text = [text substringToIndex:end];
            }
            NSData *json = [NSJSONSerialization dataWithJSONObject:@[text, tag ?: @""] options:0 error:nil];
            if (!json) return;
            NSMutableData *frame = [NSMutableData dataWithBytes:"R" length:1];
            [frame appendData:json];
            [frame appendBytes:"\n" length:1];
            const uint8_t *bytes = frame.bytes;
            size_t remaining = frame.length;
            while (remaining) {
                ssize_t n = write(s->_input.fileDescriptor, bytes, remaining);
                if (n < 0 && errno == EINTR) continue;
                if (n <= 0) return;
                bytes += n;
                remaining -= (size_t)n;
            }
            s->_updateTag = tag.length ? [tag copy] : nil;
        });
    };
}
- (void)showPage:(SettingsPage)page {
    char command = page == SettingsPageCurrent ? 'S' : '0' + (char)page;
    if (_task.running && write(_input.fileDescriptor, &command, 1) == 1)
        return;
    [self stop];
    NSTask *task = [NSTask new];
    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
    task.executableURL = _executable;
    task.arguments = @[
        @"--settings-panel", _config.fileURL.URLByDeletingLastPathComponent.path,
        @(page == SettingsPageCurrent ? _page : (NSUInteger)page).stringValue
    ];
    task.standardInput = input;
    task.standardOutput = output;
    fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1);
    __weak SettingsProcess *weak = self;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        if (self.launchFailed) self.launchFailed(error);
        return;
    }
    _task = task;
    _input = input.fileHandleForWriting;
    NSFileHandle *readEnd = output.fileHandleForReading;
    int fd = readEnd.fileDescriptor;
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    __block NSMutableData *hostID = nil;
    dispatch_source_set_event_handler(_reader, ^{
        SettingsProcess *s = weak;
        if (!s || s->_task != task)
            return;
        unsigned char bytes[64];
        ssize_t n = read(fd, bytes, sizeof bytes);
        if (n < 0 && errno == EINTR)
            return;
        if (n <= 0) {
            [s stop];
            return;
        }
        for (ssize_t i = 0; i < n; i++) {
            // H + a 36-byte UUID; ordinary one-byte commands may follow in the same read.
            if (hostID) {
                [hostID appendBytes:bytes + i length:1];
                if (hostID.length == 36) {
                    NSString *identifier = [[NSString alloc] initWithData:hostID encoding:NSASCIIStringEncoding];
                    if (identifier && [[NSUUID alloc] initWithUUIDString:identifier] && s.connectRemoteHost)
                        s.connectRemoteHost(identifier);
                    hostID = nil;
                }
                continue;
            }
            SEL action = NULL;
            switch (bytes[i]) {
            case 'H':
                hostID = [NSMutableData dataWithCapacity:36];
                break;
            case 'N':
                action = @selector(newWindow:);
                break;
            case 'T':
                action = @selector(dockTab:);
                break;
            case 'Q':
                action = @selector(terminate:);
                break;
            case 'A':
                action = @selector(about:);
                break;
            case 'U':
                s->_updateTag = nil;
                if (s.checkUpdates)
                    s.checkUpdates([s updateReplyForTask:task]);
                else
                    action = @selector(updates:);
                break;
            case 'V':
                if (s->_updateTag.length && s.viewUpdate)
                    s.viewUpdate(s->_updateTag, [s updateReplyForTask:task]);
                break;
            default:
                if (bytes[i] < SettingsPageCount)
                    s->_page = bytes[i];
                break;
            }
            if (action && s.action)
                s.action(action);
        }
    });
    dispatch_source_set_cancel_handler(_reader, ^{
        [readEnd closeFile];
    });
    dispatch_resume(_reader);
}
- (void)stop {
    _updateTag = nil;
    if (_reader) {
        dispatch_source_cancel(_reader);
        _reader = nil;
    }
    [_input closeFile];
    _input = nil;
    _task = nil;
}
- (void)dealloc {
    [self stop];
}
@end
