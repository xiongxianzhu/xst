#import <MetalKit/MetalKit.h>
#import "Session.h"
#import "Config.h"
@interface Terminal : NSView <NSTextInputClient>
- (instancetype)initWithConfig:(Config *)config session:(Session *)session;
@property(nonatomic, readonly) Session *session;
@property(nonatomic, copy) void (^focused)(void);
- (void)consume:(NSData *)data;
- (void)applyConfig;
- (NSString *)remoteTitle;
@property(nonatomic, readonly) int cols, rows;
@end
