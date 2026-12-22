#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

// The Unity player creates a desktop cursor even when the only input is touch.
// Its caller fills the bitmap immediately after constructing the representation.
@interface NSBitmapImageRep : NSObject
@property(nonatomic, readonly) NSInteger pixelsWide, pixelsHigh, bytesPerRow, bitsPerPixel;
@property(nonatomic) CGSize size;
@property(nonatomic, readonly) unsigned char *bitmapData;
@end

@implementation NSBitmapImageRep {
    NSMutableData *_storage;
    unsigned char *_external;
}
- (instancetype)initWithBitmapDataPlanes:(unsigned char **)planes
                              pixelsWide:(NSInteger)width pixelsHigh:(NSInteger)height
                           bitsPerSample:(NSInteger)bits samplesPerPixel:(NSInteger)samples
                                hasAlpha:(BOOL)alpha isPlanar:(BOOL)planar
                          colorSpaceName:(NSString *)space bitmapFormat:(NSUInteger)format
                             bytesPerRow:(NSInteger)stride bitsPerPixel:(NSInteger)bpp {
    if (!(self = [super init])) return nil;
    if (planar || width <= 0 || height <= 0 || width > 16384 || height > 16384 ||
        bits <= 0 || bits > 64 || samples <= 0 || samples > 8 || bpp < 0 || bpp > 512) return nil;
    _bitsPerPixel = bpp ?: bits * samples;
    NSInteger minimum = (width * _bitsPerPixel + 7) / 8;
    _bytesPerRow = stride ?: minimum;
    if (_bytesPerRow < minimum || _bytesPerRow > NSIntegerMax / height) return nil;
    _pixelsWide = width;
    _pixelsHigh = height;
    _size = CGSizeMake(width, height);
    _external = planes ? planes[0] : NULL;
    if (!_external) _storage = [NSMutableData dataWithLength:(NSUInteger)(_bytesPerRow * height)];
    return self;
}
- (unsigned char *)bitmapData { return _external ?: _storage.mutableBytes; }
@end
