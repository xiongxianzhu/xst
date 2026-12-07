#import "Wallpaper.h"
#import <ImageIO/ImageIO.h>

@implementation Wallpaper {
    NSString *_path;
    NSDate *_modified;
    NSUInteger _generation;
    NSOperationQueue *_loader;
}
- (void)loadPath:(NSString *)path pixelLimit:(NSUInteger)limit changed:(void (^)(void))changed {
    path = path.stringByExpandingTildeInPath ?: @"";
    NSDate *modified =
        path.length
            ? [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate
            : nil;
    if ([(_path ?: @"") isEqual:path] && (_modified == modified || [_modified isEqual:modified]))
        return;
    _path = [path copy];
    _modified = modified;
    NSUInteger generation = ++_generation;
    [_loader cancelAllOperations];
    _image = nil;
    _unavailable = NO;
    changed();
    if (!path.length)
        return;
    if (!_loader) {
        _loader = [NSOperationQueue new];
        _loader.maxConcurrentOperationCount = 1;
        _loader.qualityOfService = NSQualityOfServiceUtility;
    }
    __weak Wallpaper *weak = self;
    [_loader addOperationWithBlock:^{
        NSURL *url = [NSURL fileURLWithPath:path];
        CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        NSDictionary *options = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
            (__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(limit)
        };
        CGImageRef thumb =
            source ? CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options) : NULL;
        if (source)
            CFRelease(source);
        dispatch_async(dispatch_get_main_queue(), ^{
            Wallpaper *owner = weak;
            if (owner && owner->_generation == generation) {
                owner->_unavailable = !thumb;
                if (thumb)
                    owner->_image = [[NSImage alloc]
                        initWithCGImage:thumb
                                   size:NSMakeSize(CGImageGetWidth(thumb), CGImageGetHeight(thumb))];
                changed();
            }
            if (thumb)
                CGImageRelease(thumb);
        });
    }];
}
- (void)drawInRect:(NSRect)rect fraction:(CGFloat)fraction operation:(NSCompositingOperation)operation {
    if (!_image || fraction <= 0 || NSIsEmptyRect(rect))
        return;
    NSSize size = _image.size;
    CGFloat scale = MAX(NSWidth(rect) / size.width, NSHeight(rect) / size.height);
    NSSize crop = NSMakeSize(NSWidth(rect) / scale, NSHeight(rect) / scale);
    NSRect source =
        NSMakeRect((size.width - crop.width) / 2, (size.height - crop.height) / 2, crop.width, crop.height);
    [_image drawInRect:rect
              fromRect:source
             operation:operation
              fraction:fraction
        respectFlipped:YES
                 hints:nil];
}
@end
