#import <MetalKit/MetalKit.h>
#import "Session.h"
#import "Config.h"
@interface Terminal : NSView <NSTextInputClient>
- (instancetype)initWithConfig:(Config *)config session:(Session *)session;
@property(nonatomic, readonly) Session *session;
@property(nonatomic, copy) void (^focused)(void);
@property(nonatomic, copy) void (^addContextItems)(NSMenu *);
@property(nonatomic, copy) void (^commandFinished)(NSTimeInterval duration);
@property(nonatomic, copy) void (^searchNeedsRefresh)(void);
- (uint32_t)search:(NSString *)text step:(int)step current:(uint32_t *)current;
- (BOOL)findText:(NSString *)text backward:(BOOL)backward;
- (void)consume:(NSData *)data;
- (void)applyConfig;
- (void)updateDirectoryCursor:(NSEventModifierFlags)flags;
- (NSString *)remoteTitle;
@property(nonatomic, readonly) int cols, rows;
@end
