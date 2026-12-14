#import "Session.h"
#import "Config.h"
#import <util.h>
#import <libproc.h>
#import <sys/ioctl.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <pwd.h>
#import <sys/wait.h>
#import <fcntl.h>
#import <poll.h>
#import <time.h>
#import <signal.h>
#import <stdatomic.h>

NSArray *XShells(void) {
    NSMutableArray *paths = [NSMutableArray array];
    setusershell();
    const char *p;
    while ((p = getusershell()))
        if (!access(p, X_OK))
            [paths addObject:@(p)];
    endusershell();
    return paths;
}
NSString *XDefaultShell(void) {
    struct passwd *pw = getpwuid(getuid());
    return pw && pw->pw_shell[0] && !access(pw->pw_shell, X_OK) ? @(pw->pw_shell) : @"/bin/zsh";
}
NSString *XTerminalTypeInDatabase(NSString *directory) {
    // Apple's ncurses uses hexadecimal directory names (78 is 'x').
    NSString *entry = [directory stringByAppendingPathComponent:@"78/xterm-xst"];
    const char *path = entry.fileSystemRepresentation;
    struct stat info;
    if (!stat(path, &info) && S_ISREG(info.st_mode) && info.st_size > 0 && !access(path, R_OK))
        return @"xterm-xst";
    return @"xterm-256color";
}
static dispatch_queue_t PTYReadQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("xst.pty.read", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
NSArray<NSString *> *XSSHArguments(NSDictionary *profile, NSString *controlPath, NSMutableDictionary *environment) {
    NSMutableArray *args = [@[@"ssh", @"-t", @"-M", @"-S", controlPath, @"-oControlPersist=no"] mutableCopy];
    NSNumber *port = profile[@"port"];
    if (port.integerValue) [args addObjectsFromArray:@[@"-p", port.stringValue]];
    NSString *key = profile[@"identityFile"];
    if (profile[@"passwordRef"]) {
        [args addObjectsFromArray:@[@"-oPreferredAuthentications=password", @"-oPasswordAuthentication=yes"]];
        [environment removeObjectsForKeys:@[@"SSH_ASKPASS", @"SSH_ASKPASS_REQUIRE", @"SSH_ASKPASS_PROMPT", @"XST_SSH_ACCOUNT"]];
        NSString *account = XSSHPasswordAccount(profile);
        if (account) {
            environment[@"SSH_ASKPASS"] = [NSBundle.mainBundle.bundleURL
                URLByAppendingPathComponent:@"Contents/Helpers/xst-settings.app/Contents/MacOS/xst-settings"].path;
            environment[@"SSH_ASKPASS_REQUIRE"] = @"force";
            environment[@"XST_SSH_ACCOUNT"] = account;
            [args addObject:@"-oNumberOfPasswordPrompts=1"];
        }
    } else if (key.length) {
        [args addObjectsFromArray:@[@"-i", key.stringByExpandingTildeInPath]];
    }
    [args addObjectsFromArray:@[@"--", XSSHDestination(profile)]];
    return args;
}
@implementation Session {
    int _master;
    pid_t _pid;
    dispatch_source_t _reader;
    dispatch_queue_t _writer;
    atomic_bool _closed;
    atomic_uint _queuedWrites;
}
- (instancetype)init {
    if ((self = [super init])) {
        _master = -1;
        _writer = dispatch_queue_create("xst.pty.write", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}
- (NSString *)start:(NSString *)shell cols:(int)cols rows:(int)rows {
    _shell = [shell copy];
    BOOL remote = self.remoteHost != nil;
    if (remote) {
        NSString *invalid = XRemoteHostError(self.remoteHost);
        if (invalid) return invalid;
        // A short, per-session path also fits sockaddr_un on macOS.
        char directory[] = "/tmp/xst-ssh.XXXXXXXX";
        if (!mkdtemp(directory)) return @(strerror(errno));
        _controlPath = [@(directory) stringByAppendingPathComponent:@"socket"];
    }
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    // Use the system database that setuid programs such as top can also read.
    env[@"TERM"] = remote ? @"xterm-256color" : XTerminalTypeInDatabase(@"/usr/share/terminfo");
    env[@"COLORTERM"] = @"truecolor";
    env[@"SHELL"] = shell;
    env[@"TERM_PROGRAM"] = @"xst";
    env[@"TERM_PROGRAM_VERSION"] =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev";
    NSString *hooks = [NSBundle.mainBundle pathForResource:@"shell-integration" ofType:nil];
    BOOL initFish = !remote && hooks && [shell.lastPathComponent isEqual:@"fish"];
    if (initFish) {
        env[@"XST_FISH_INTEGRATION"] = [hooks stringByAppendingPathComponent:@"xst.fish"];
    } else if (!remote && hooks && [shell.lastPathComponent isEqual:@"zsh"]) {
        env[@"XST_ORIGINAL_ZDOTDIR"] = env[@"ZDOTDIR"];
        env[@"ZDOTDIR"] = hooks;
    }
    if (!env[@"LANG"])
        env[@"LANG"] = @"en_US.UTF-8";
    NSString *program = remote ? @"/usr/bin/ssh" : shell;
    NSArray<NSString *> *arguments;
    if (remote) {
        arguments = XSSHArguments(self.remoteHost, _controlPath, env);
    } else {
        NSString *login = [@"-" stringByAppendingString:shell.lastPathComponent];
        arguments = initFish ? @[login, @"-i", @"-C", @"source \"$XST_FISH_INTEGRATION\"; set -e XST_FISH_INTEGRATION"] :
                               @[login, @"-i"];
    }
    char **envp = calloc(env.count + 1, sizeof(char *));
    NSUInteger i = 0;
    for (NSString *k in env)
        envp[i++] = strdup([[NSString stringWithFormat:@"%@=%@", k, env[k]] UTF8String]);
    char **argv = calloc(arguments.count + 1, sizeof(*argv));
    for (i = 0; i < arguments.count; i++) argv[i] = strdup(arguments[i].UTF8String);
    char *path = strdup(program.fileSystemRepresentation),
         *home = strdup(NSHomeDirectory().fileSystemRepresentation);
    char *directory = _initialDirectory.length ? strdup(_initialDirectory.fileSystemRepresentation) : NULL;
    struct winsize sz = {.ws_row = rows, .ws_col = cols};
    _pid = forkpty(&_master, NULL, NULL, &sz);
    int saved = errno;
    if (_pid == 0) {
        signal(SIGPIPE, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        if ((directory && chdir(directory) == 0) || chdir(home) == 0)
            execve(path, argv, envp);
        const char msg[] = "xst: could not start the shell\r\n";
        write(STDERR_FILENO, msg, sizeof(msg) - 1);
        _exit(127);
    }
    for (i = 0; envp[i]; i++)
        free(envp[i]);
    free(envp);
    free(path);
    free(home);
    free(directory);
    for (i = 0; argv[i]; i++) free(argv[i]);
    free(argv);
    if (_pid < 0)
        return @(strerror(saved));
    fcntl(_master, F_SETFD, FD_CLOEXEC);
    fcntl(_master, F_SETFL, fcntl(_master, F_GETFL) | O_NONBLOCK);
    int fd = dup(_master);
    if (fd < 0) {
        NSString *error = @(strerror(errno));
        [self stop];
        return error;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, PTYReadQueue());
    __weak Session *weak = self;
    __weak dispatch_source_t sourceRef = _reader;
    dispatch_source_set_event_handler(_reader, ^{
        // A macOS PTY can wake for individual 1 KiB packets. Combine bursts
        // on the reader thread so the main thread parses and updates once.
        char buf[32768];
        size_t length = 0;
        BOOL ended = NO;
        uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        while (length < sizeof(buf)) {
            ssize_t n = read(fd, buf + length, sizeof(buf) - length);
            if (n > 0) {
                length += (size_t)n;
                continue;
            }
            if (n < 0 && errno == EINTR) continue;
            if (n < 0 && errno == EAGAIN) {
                if (length >= 1024 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start < 1000000) {
                    struct pollfd watch = {fd, POLLIN, 0};
                    if (poll(&watch, 1, 1) > 0) continue;
                }
            } else ended = YES;
            break;
        }
        if (!length && !ended) return;
        NSData *chunk = length ? [NSData dataWithBytes:buf length:length] : nil;
        dispatch_source_t source = sourceRef;
        if (!source) return;
        // One outstanding batch per PTY. Other sources keep draining while
        // AppKit consumes this one, including when it closes the session.
        dispatch_suspend(source);
        dispatch_async(dispatch_get_main_queue(), ^{
            Session *s = weak;
            if (s && !atomic_load(&s->_closed)) {
                if (chunk && s.output) s.output(chunk);
                if (ended) {
                    [s stop];
                    if (s.ended) s.ended();
                }
            }
            dispatch_resume(source);
        });
    });
    dispatch_source_set_cancel_handler(_reader, ^{
        close(fd);
    });
    dispatch_resume(_reader);
    return nil;
}
- (pid_t)foregroundSSH {
    pid_t pid = _master >= 0 ? tcgetpgrp(_master) : -1;
    char name[PROC_PIDPATHINFO_MAXSIZE];
    return pid > 0 && proc_name(pid, name, sizeof(name)) > 0 && !strcmp(name, "ssh") ? pid : 0;
}
- (NSString *)sshDestinationForPID:(pid_t)pid {
    int mib[] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) || size <= sizeof(int) || size > 4 * 1024 * 1024)
        return nil;
    NSMutableData *buffer = [NSMutableData dataWithLength:size];
    if (sysctl(mib, 3, buffer.mutableBytes, &size, NULL, 0) || size <= sizeof(int))
        return nil;
    int argc;
    memcpy(&argc, buffer.bytes, sizeof(argc));
    const char *end = (const char *)buffer.bytes + size;
    const char *p = (const char *)buffer.bytes + sizeof(argc);
    p += strnlen(p, end - p);
    while (p < end && !*p) p++;
    BOOL skip = NO, options = YES;
    for (int i = 0; i < argc && p < end; i++) {
        size_t n = strnlen(p, end - p);
        if (n == (size_t)(end - p)) break;
        const char *arg = p;
        p += n + 1;
        if (!i || skip) { skip = NO; continue; }
        if (options && !strcmp(arg, "--")) { options = NO; continue; }
        if (options && *arg == '-') {
            const char *value = strpbrk(arg + 1, "BbcDEeFIiJLlmOoPpQRSWw");
            skip = value && !value[1];
            continue;
        }
        NSString *dest = [[NSString alloc] initWithBytes:arg length:n encoding:NSUTF8StringEncoding];
        if ([dest hasPrefix:@"ssh://"]) return [NSURL URLWithString:dest].host;
        NSString *host = [dest componentsSeparatedByString:@"@"].lastObject;
        NSCharacterSet *valid = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-:[]%"];
        return host.length && host.length <= 255 && [host rangeOfCharacterFromSet:valid.invertedSet].location == NSNotFound ? host : nil;
    }
    return nil;
}
- (NSString *)workingDirectory {
    struct proc_vnodepathinfo info;
    if (_pid <= 0 || proc_pidinfo(_pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof(info)) != sizeof(info))
        return nil;
    const char *path = info.pvi_cdir.vip_path;
    size_t n = strnlen(path, sizeof(info.pvi_cdir.vip_path));
    return n ? [NSFileManager.defaultManager stringWithFileSystemRepresentation:path length:n] : nil;
}
- (void)send:(NSData *)bytes {
    if (!bytes.length || _master < 0)
        return;
    // UI-thread input and terminal replies are ordered. A short nonblocking
    // write avoids a queue hop; never bypass bytes pending on the writer queue.
    size_t sent = 0;
    if (bytes.length <= 256 && atomic_load(&_queuedWrites) == 0) {
        ssize_t n = write(_master, bytes.bytes, bytes.length);
        if (n == (ssize_t)bytes.length) return;
        if (n > 0) sent = (size_t)n;
    }
    int fd = dup(_master);
    if (fd < 0)
        return;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    atomic_fetch_add(&_queuedWrites, 1);
    dispatch_async(_writer, ^{
        NSUInteger off = sent;
        while (off < bytes.length && !atomic_load(&self->_closed)) {
            ssize_t n = write(fd, (const char *)bytes.bytes + off, bytes.length - off);
            if (n > 0)
                off += n;
            else if (n < 0 && errno == EINTR)
                continue;
            else if (n < 0 && errno == EAGAIN) {
                struct pollfd p = {fd, POLLOUT, 0};
                poll(&p, 1, 50);
            } else
                break;
        }
        close(fd);
        atomic_fetch_sub(&self->_queuedWrites, 1);
    });
}
- (void)resizeCols:(int)cols rows:(int)rows {
    struct winsize sz = {.ws_row = rows, .ws_col = cols};
    if (_master >= 0)
        ioctl(_master, TIOCSWINSZ, &sz);
}
- (void)stop {
    if (_controlPath) {
        unlink(_controlPath.fileSystemRepresentation);
        rmdir(_controlPath.stringByDeletingLastPathComponent.fileSystemRepresentation);
        _controlPath = nil;
    }
    if (atomic_exchange(&_closed, true))
        return;
    if (_reader) {
        dispatch_source_cancel(_reader);
        _reader = nil;
    }
    if (_master >= 0) {
        pid_t group = tcgetpgrp(_master);
        if (group > 0 && _pid > 0 && getsid(group) == _pid)
            kill(-group, SIGHUP);
        close(_master);
        _master = -1;
    }
    if (_pid > 0) {
        pid_t child = _pid;
        _pid = 0;
        kill(child, SIGHUP);
        // Closing the last PTY descriptor can require the read handler to
        // finish on the main queue. Reaping here synchronously can deadlock.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            for (int i = 0; i < 25; i++) {
                pid_t r = waitpid(child, NULL, WNOHANG);
                if (r == child || (r < 0 && errno == ECHILD))
                    return;
                usleep(10000);
            }
            kill(child, SIGKILL);
            while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {
            }
        });
    }
}
@end
