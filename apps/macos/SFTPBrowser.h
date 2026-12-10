#import <Cocoa/Cocoa.h>

@interface SFTPBrowser : NSWindowController
- (instancetype)initWithHost:(NSString *)host port:(NSUInteger)port
                identityFile:(NSString *)identityFile controlPath:(NSString *)controlPath;
@end
