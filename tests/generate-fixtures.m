#import <AppKit/AppKit.h>

// Clearly labelled synthetic album covers for deterministic renderer tests.
// These fixtures do not assert that a live music service is available.
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 2;
        NSString *directory = [NSString stringWithUTF8String:argv[1]];
        NSError *error;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
                                     withIntermediateDirectories:YES attributes:nil error:&error]) {
            NSLog(@"Cannot create fixtures: %@", error); return 3;
        }
        NSArray<NSColor *> *palette = @[
            [NSColor colorWithSRGBRed:0.13 green:0.22 blue:0.34 alpha:1],
            [NSColor colorWithSRGBRed:0.79 green:0.28 blue:0.21 alpha:1],
            [NSColor colorWithSRGBRed:0.18 green:0.43 blue:0.38 alpha:1],
            [NSColor colorWithSRGBRed:0.41 green:0.24 blue:0.48 alpha:1],
            [NSColor colorWithSRGBRed:0.82 green:0.58 blue:0.18 alpha:1],
            [NSColor colorWithSRGBRed:0.20 green:0.39 blue:0.61 alpha:1],
            [NSColor colorWithSRGBRed:0.72 green:0.36 blue:0.43 alpha:1],
            [NSColor colorWithSRGBRed:0.24 green:0.47 blue:0.53 alpha:1],
        ];
        for (NSUInteger index = 0; index < 96; index++) {
            NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
                initWithBitmapDataPlanes:NULL pixelsWide:300 pixelsHigh:300 bitsPerSample:8
                samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
                bytesPerRow:0 bitsPerPixel:0];
            NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = context;
            NSColor *base = palette[index % palette.count];
            [base setFill]; NSRectFill(NSMakeRect(0, 0, 300, 300));
            [[NSColor.whiteColor colorWithAlphaComponent:0.09] setFill];
            for (NSUInteger band = 0; band < 6; band++) {
                CGFloat diameter = 45 + band * 48;
                NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:
                    NSMakeRect(155 - diameter / 2, 145 - diameter / 2, diameter, diameter)];
                circle.lineWidth = 12;
                [[NSColor.whiteColor colorWithAlphaComponent:0.1] setStroke]; [circle stroke];
            }
            NSBezierPath *line = [NSBezierPath bezierPath];
            [line moveToPoint:NSMakePoint(-30, 70 + (index % 4) * 24)];
            [line lineToPoint:NSMakePoint(330, 170 + (index % 4) * 24)];
            line.lineWidth = 40;
            [[NSColor.blackColor colorWithAlphaComponent:0.15] setStroke]; [line stroke];
            [@"MUSAICFM" drawAtPoint:NSMakePoint(20, 267) withAttributes:@{
                NSFontAttributeName:[NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                NSForegroundColorAttributeName:NSColor.whiteColor,
                NSKernAttributeName:@2.0}];
            [@"TEST ALBUM" drawAtPoint:NSMakePoint(20, 42) withAttributes:@{
                NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                NSForegroundColorAttributeName:[NSColor.whiteColor colorWithAlphaComponent:0.8],
                NSKernAttributeName:@1.5}];
            [[NSString stringWithFormat:@"%02lu", (unsigned long)index + 1]
                drawAtPoint:NSMakePoint(17, 65) withAttributes:@{
                NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:86 weight:NSFontWeightBold],
                NSForegroundColorAttributeName:NSColor.whiteColor}];
            [@"LOCAL RENDER FIXTURE" drawAtPoint:NSMakePoint(20, 20) withAttributes:@{
                NSFontAttributeName:[NSFont systemFontOfSize:8 weight:NSFontWeightRegular],
                NSForegroundColorAttributeName:[NSColor.whiteColor colorWithAlphaComponent:0.65]}];
            [NSGraphicsContext restoreGraphicsState];
            NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            NSString *name = [NSString stringWithFormat:@"fixture-%02lu.png", (unsigned long)index + 1];
            if (![png writeToFile:[directory stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:&error]) {
                NSLog(@"Cannot save fixture: %@", error); return 4;
            }
        }
        puts("Generated 96 labelled local artwork fixtures.");
    }
    return 0;
}
