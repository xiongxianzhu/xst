// Runs from the installed bundle. stdin is a private consent pipe from the GUI.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <stdio.h>
#import <sys/stat.h>
#import <unistd.h>

static BOOL run(NSString *tool, NSArray *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = args;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) return NO;
    [task waitUntilExit];
    return task.terminationStatus == 0;
}

static NSString *digest(NSString *path) {
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    [stream open];
    uint8_t bytes[65536], hash[CC_SHA256_DIGEST_LENGTH];
    NSInteger count;
    while ((count = [stream read:bytes maxLength:sizeof(bytes)]) > 0)
        CC_SHA256_Update(&ctx, bytes, (CC_LONG)count);
    [stream close];
    if (count < 0) return nil;
    CC_SHA256_Final(hash, &ctx);
    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof(hash); i++) [hex appendFormat:@"%02x", hash[i]];
    return hex;
}

// Preserve the signing requirement when upgrading a publisher-signed installation.
// Today's ad-hoc builds rely on the official HTTPS manifest and its SHA-256.
static BOOL validCode(NSURL *original, NSURL *candidate) {
    SecStaticCodeRef old = NULL, new = NULL;
    SecRequirementRef requirement = NULL;
    CFDictionaryRef info = NULL;
    BOOL ok = NO;
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)original, 0, &old) ||
        SecStaticCodeCreateWithPath((__bridge CFURLRef)candidate, 0, &new) ||
        SecCodeCopySigningInformation(old, kSecCSSigningInformation, &info)) goto done;
    if ([(__bridge NSDictionary *)info objectForKey:(__bridge id)kSecCodeInfoCertificates] &&
        SecCodeCopyDesignatedRequirement(old, 0, &requirement)) goto done;
    ok = SecStaticCodeCheckValidity(new, kSecCSCheckNestedCode | kSecCSStrictValidate, requirement) == errSecSuccess;
done:
    if (info) CFRelease(info);
    if (requirement) CFRelease(requirement);
    if (new) CFRelease(new);
    if (old) CFRelease(old);
    return ok;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 5) return 1;
        NSURL *target = [NSURL fileURLWithPath:@(argv[1])];
        NSString *image = @(argv[2]), *hash = @(argv[3]), *version = @(argv[4]);
        pid_t parent = getppid();
        struct stat initial, now;
        if (parent <= 1 || lstat(target.fileSystemRepresentation, &initial) || !S_ISDIR(initial.st_mode) ||
            access(target.URLByDeletingLastPathComponent.fileSystemRepresentation, W_OK) ||
            ![digest(image) isEqual:hash]) return 2;
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *stage = [fm URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask
                         appropriateForURL:target create:YES error:nil];
        if (!stage) return 3;
        NSURL *mount = [stage URLByAppendingPathComponent:@"volume"];
        NSURL *next = [stage URLByAppendingPathComponent:@"xst.app"];
        int result = 4;
        BOOL mounted = NO, preserveBackup = NO;
        do {
            if (![fm createDirectoryAtURL:mount withIntermediateDirectories:NO attributes:nil error:nil]) break;
            mounted = run(@"/usr/bin/hdiutil", @[@"attach", @"-readonly", @"-nobrowse", @"-quiet", @"-mountpoint", mount.path, image]);
            if (!mounted) break;
            NSURL *source = [mount URLByAppendingPathComponent:@"xst.app"];
            if (lstat(source.fileSystemRepresentation, &now) || !S_ISDIR(now.st_mode) ||
                !run(@"/usr/bin/ditto", @[source.path, next.path])) break;
            if (!run(@"/usr/bin/hdiutil", @[@"detach", @"-quiet", mount.path])) break;
            mounted = NO;
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[next URLByAppendingPathComponent:@"Contents/Info.plist"]];
            if (![info[@"CFBundleIdentifier"] isEqual:@"com.quwei.xst"] ||
                ![info[@"CFBundleShortVersionString"] isEqual:version] || !validCode(target, next)) break;
            if (write(STDOUT_FILENO, "R", 1) != 1) break;
            char consent;
            if (read(STDIN_FILENO, &consent, 1) != 1 || consent != 'Y') break;
            for (int i = 0; i < 300 && getppid() == parent; i++) usleep(100000);
            if (getppid() == parent || lstat(target.fileSystemRepresentation, &now) ||
                now.st_ino != initial.st_ino || now.st_dev != initial.st_dev) break;
            if (renamex_np(next.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_SWAP)) {
                run(@"/usr/bin/open", @[@"-n", target.path]);
                break;
            }
            if (!run(@"/usr/bin/open", @[@"-n", target.path])) {
                preserveBackup = renamex_np(next.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_SWAP) != 0;
                if (!preserveBackup) run(@"/usr/bin/open", @[@"-n", target.path]);
                break;
            }
            result = 0;
        } while (0);
        if (mounted) mounted = !run(@"/usr/bin/hdiutil", @[@"detach", @"-quiet", mount.path]);
        if (!mounted && !preserveBackup) [fm removeItemAtURL:stage error:nil];
        return result;
    }
}
