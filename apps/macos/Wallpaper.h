#import <Cocoa/Cocoa.h>
@interface Wallpaper : NSObject
@property(nonatomic, readonly) NSImage *image;
@property(nonatomic, readonly) BOOL unavailable;
- (void)loadPath:(NSString *)path pixelLimit:(NSUInteger)limit changed:(void (^)(void))changed;
- (void)drawInRect:(NSRect)rect fraction:(CGFloat)fraction operation:(NSCompositingOperation)operation;
@end
