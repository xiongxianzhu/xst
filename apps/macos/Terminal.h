#import <Cocoa/Cocoa.h>
#import "Session.h"
#import "Config.h"
@interface Terminal : NSView <NSTextInputClient>
- (instancetype)initWithConfig:(Config *)config session:(Session *)session;
@property(nonatomic, readonly) Session *session;
@property(nonatomic, copy) void (^focused)(void);
// Drag events from the top padding. A nil event cancels the preview.
@property(nonatomic, copy) void (^paneDrag)(NSEvent *);
@property(nonatomic, copy) void (^renamePane)(void);
@property(nonatomic, copy) NSString *paneTitle;
@property(nonatomic, readonly) NSRect paneTitleRect;
- (CGImageRef)copyPaneImage CF_RETURNS_RETAINED;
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
