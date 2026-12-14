#import "SSHPassword.h"
#import "Config.h"
#import <Security/Security.h>
#import <libproc.h>
#import <readpassphrase.h>
#import <unistd.h>

static NSMutableDictionary *PasswordQuery(NSString *account) {
    return [@{(id)kSecClass:(id)kSecClassGenericPassword,
              (id)kSecAttrService:@"com.quwei.xst.ssh",
              (id)kSecAttrAccount:account} mutableCopy];
}
BOOL XStoreSSHPassword(NSDictionary *profile, NSString *password) {
    NSString *account = XSSHPasswordAccount(profile);
    if (!account || !password.length) return NO;
    NSMutableDictionary *query = PasswordQuery(account);
    query[(id)kSecAttrLabel] = [@"xst SSH · " stringByAppendingString:XSSHDestination(profile)];
    query[(id)kSecValueData] = [password dataUsingEncoding:NSUTF8StringEncoding];
    return SecItemAdd((__bridge CFDictionaryRef)query, NULL) == errSecSuccess;
}
BOOL XDeleteSSHPassword(NSDictionary *profile) {
    NSString *account = XSSHPasswordAccount(profile);
    if (!account) return YES;
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)PasswordQuery(account));
    return status == errSecSuccess || status == errSecItemNotFound;
}

// Never serve a password to a direct invocation or to a proxy command.
static BOOL IsSessionSSH(void) {
    pid_t parent = getppid();
    struct proc_bsdinfo info = {0};
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(parent, path, sizeof(path)) <= 0 || strcmp(path, "/usr/bin/ssh") ||
        proc_pidinfo(parent, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        proc_pidpath(info.pbi_ppid, path, sizeof(path)) <= 0) return NO;
    NSURL *contents = NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
    NSString *main = [contents URLByAppendingPathComponent:@"MacOS/xst"].path;
    return [main.stringByResolvingSymlinksInPath isEqual:@(path)];
}
int XSSHAskPass(NSString *prompt) {
    NSString *account = NSProcessInfo.processInfo.environment[@"XST_SSH_ACCOUNT"];
    if (!account.length || !IsSessionSSH()) return 1;
    // OpenSSH also uses askpass for host-key confirmation. Keep that decision
    // on the controlling terminal and never reply to it with a stored secret.
    NSString *kind = NSProcessInfo.processInfo.environment[@"SSH_ASKPASS_PROMPT"];
    NSString *question = [prompt stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!kind.length && [question hasSuffix:@"'s password:"]) {
        NSMutableDictionary *query = PasswordQuery(account);
        query[(id)kSecReturnData] = @YES;
        CFTypeRef value = NULL;
        if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &value) == errSecSuccess) {
            NSData *data = CFBridgingRelease(value);
            if (data.length) {
                [NSFileHandle.fileHandleWithStandardOutput writeData:data];
                return 0;
            }
        }
    }
    if ([kind isEqual:@"none"]) {
        fprintf(stderr, "%s\n", prompt.UTF8String);
        return 0;
    }
    char answer[1024] = {};
    int flags = RPP_REQUIRE_TTY | ([kind isEqual:@"confirm"] ? RPP_ECHO_ON : RPP_ECHO_OFF);
    if (!readpassphrase(prompt.UTF8String, answer, sizeof(answer), flags)) return 1;
    size_t length = strlen(answer);
    BOOL ok = fwrite(answer, 1, length, stdout) == length;
    memset_s(answer, sizeof(answer), 0, sizeof(answer));
    return ok ? 0 : 1;
}
