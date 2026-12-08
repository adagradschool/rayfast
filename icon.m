#import "rf.h"
#define ICON_PX 48

id rfIconImage(NSData *d) {
    if (d.length != ICON_PX * ICON_PX * 4) return nil;
    static CGColorSpaceRef cs; if (!cs) cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
    id im = CFBridgingRelease(CGImageCreate(ICON_PX, ICON_PX, 8, 32, ICON_PX * 4, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little,
                                            dp, NULL, false, kCGRenderingIntentDefault));
    CGDataProviderRelease(dp);
    return im;
}
NSData *rfIconPixels(CGImageSourceRef src) {   // the image fitted and centred in a transparent ICON_PX square, or nil
    if (!src) return nil;
    CGImageRef t = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceThumbnailMaxPixelSize: @ICON_PX, (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES});
    if (!t) return nil;
    NSMutableData *px = [NSMutableData dataWithLength:ICON_PX * ICON_PX * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef g = CGBitmapContextCreate(px.mutableBytes, ICON_PX, ICON_PX, 8, ICON_PX * 4, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    size_t w = CGImageGetWidth(t), h = CGImageGetHeight(t);
    if (g) CGContextDrawImage(g, CGRectMake((ICON_PX - (double)w) / 2, (ICON_PX - (double)h) / 2, w, h), t);
    CGContextRelease(g); CGColorSpaceRelease(cs); CGImageRelease(t);
    return g ? px : nil;
}
NSData *rfFileIconPixels(NSString *path) {
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return nil;
    NSData *pixels = rfIconPixels(src);
    CFRelease(src);
    return pixels;
}
