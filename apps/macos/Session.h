#import <Foundation/Foundation.h>
@interface Session : NSObject
@property(nonatomic, copy) void (^output)(NSData *);
@property(nonatomic, copy) void (^ended)(void);
@property(nonatomic, copy) NSString *initialDirectory;
@property(nonatomic, copy) NSDictionary *remoteHost;
@property(nonatomic, readonly, copy) NSString *controlPath;
@property(nonatomic, readonly, copy) NSString *shell;
- (NSString *)start:(NSString *)shell cols:(int)cols rows:(int)rows;
- (void)send:(NSData *)bytes;
- (void)resizeCols:(int)cols rows:(int)rows;
- (NSString *)workingDirectory;
- (pid_t)foregroundSSH;
- (NSString *)sshDestinationForPID:(pid_t)pid;
- (void)stop;
@end
NSArray<NSString *> *XShells(void);
NSString *XDefaultShell(void);
NSString *XTerminalTypeInDatabase(NSString *directory);
NSArray<NSString *> *XSSHArguments(NSDictionary *profile, NSString *controlPath, NSMutableDictionary *environment);
