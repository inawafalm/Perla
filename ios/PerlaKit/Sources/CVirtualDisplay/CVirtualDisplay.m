#import "CVirtualDisplay.h"

// The private interfaces, declared for the selectors only. Classes are fetched
// with NSClassFromString so nothing links against private symbols.
@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nullable) dispatch_queue_t queue;
@property (retain, nullable) NSString *name;
@property unsigned int maxPixelsWide;
@property unsigned int maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property unsigned int productID;
@property unsigned int vendorID;
@property unsigned int serialNum;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain, nullable) NSArray *modes;
@property unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (readonly) CGDirectDisplayID displayID;
@end

@implementation PerlaVirtualDisplay {
    CGVirtualDisplay *_display;
}

+ (instancetype)createWithName:(NSString *)name serial:(unsigned int)serial width:(unsigned int)width height:(unsigned int)height {
    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    if (!descriptorClass || !modeClass || !settingsClass || !displayClass) return nil;

    CGVirtualDisplayDescriptor *descriptor = [[descriptorClass alloc] init];
    descriptor.queue = dispatch_get_main_queue();
    descriptor.name = name;
    // Retina: twice the points in pixels.
    descriptor.maxPixelsWide = width * 2;
    descriptor.maxPixelsHigh = height * 2;
    // A 14" laptop panel's density, so text comes out at a familiar size.
    descriptor.sizeInMillimeters = CGSizeMake(width * 302.0 / 1470.0, height * 302.0 / 1470.0);
    descriptor.vendorID = 0x5045; // "PE"
    descriptor.productID = 0x0001;
    // macOS remembers a display's arrangement by these ids.
    descriptor.serialNum = serial;

    CGVirtualDisplay *display = [[displayClass alloc] initWithDescriptor:descriptor];
    if (!display || display.displayID == 0) return nil;

    CGVirtualDisplaySettings *settings = [[settingsClass alloc] init];
    settings.hiDPI = 1;
    settings.modes = @[[[modeClass alloc] initWithWidth:width height:height refreshRate:60]];
    if (![display applySettings:settings]) return nil;

    PerlaVirtualDisplay *result = [[PerlaVirtualDisplay alloc] init];
    result->_display = display;
    return result;
}

- (CGDirectDisplayID)displayID {
    return _display.displayID;
}

@end
