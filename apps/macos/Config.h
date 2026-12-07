#import <Cocoa/Cocoa.h>
@interface Config : NSObject
@property(nonatomic, readonly) NSDictionary *values;
@property(nonatomic, readonly) NSString *errorMessage;
@property(nonatomic, copy) void (^changed)(void);
- (instancetype)initWithDirectory:(NSURL *)directory;
- (void)setValueAt:(NSArray<NSString *> *)path value:(id)value;
@property(nonatomic, readonly) NSURL *fileURL;
- (void)openDirectory;
- (void)openFile;
- (NSDictionary *)colors;
- (NSString *)themeName;
@end
NSColor *XColor(NSString *hex);
NSString *XHex(NSColor *color);

NSDictionary *XThemePresets(NSString *mode);
