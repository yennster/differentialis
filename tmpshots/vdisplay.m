// Temporary: a 2x (Retina) virtual display, so window captures are sharp. Prints "id x y w h scale", then stays alive.
#import <AppKit/AppKit.h>
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue; @property(retain) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(retain) NSArray *modes; @property unsigned int hiDPI;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property(readonly) unsigned int displayID;
@end
int main(void) { @autoreleasepool {
    CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
    d.queue = dispatch_get_main_queue(); d.name = @"Shots"; d.maxPixelsWide = 3200; d.maxPixelsHigh = 2000;
    d.sizeInMillimeters = CGSizeMake(345, 215); d.productID = 0x1234; d.vendorID = 0x3456; d.serialNum = 1;
    CGVirtualDisplay *v = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
    s.hiDPI = 1;
    s.modes = @[[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:1600 height:1000 refreshRate:60]];
    BOOL ok = [v applySettings:s];
    CGDirectDisplayID id = v.displayID;
    sleep(2);
    CGDirectDisplayID main = CGMainDisplayID(), all[8]; uint32_t n = 0;
    CGGetOnlineDisplayList(8, all, &n);
    CGDisplayConfigRef c; CGBeginDisplayConfiguration(&c);
    CGConfigureDisplayMirrorOfDisplay(c, id, kCGNullDirectDisplay);
    CGConfigureDisplayOrigin(c, id, 0, 0);
    if (main != id) CGConfigureDisplayOrigin(c, main, 1600, 0);
    CGError e = CGCompleteDisplayConfiguration(c, kCGConfigureForSession);
    sleep(2);
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(id); CGRect b = CGDisplayBounds(id);
    printf("applied %d id %u online %u config %d main %u bounds %.0f %.0f %.0f %.0f pixels %zu\n", ok, id, n, e, CGMainDisplayID(),
           b.origin.x, b.origin.y, b.size.width, b.size.height, m ? CGDisplayModeGetPixelWidth(m) : 0);
    fflush(stdout);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3600]];
    (void)[v description];
} }
