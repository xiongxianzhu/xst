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
            SEL action = NULL;
            switch (bytes[i]) {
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
                action = @selector(updates:);
                break;
            default:
                if (bytes[i] <= SettingsPageAbout)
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
