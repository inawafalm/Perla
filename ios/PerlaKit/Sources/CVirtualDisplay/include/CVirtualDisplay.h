#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// A screen that exists only in software, so a Mac with its lid closed (or a
/// Mac mini with nothing plugged in) still has a desktop to stream. Built on
/// CoreGraphics' private CGVirtualDisplay, looked up at run time: on a macOS
/// without it, `create` returns nil instead of failing to load.
@interface PerlaVirtualDisplay : NSObject
/// The display lives until this object is released.
+ (nullable instancetype)createWithName:(NSString *)name
                                 serial:(unsigned int)serial
                                  width:(unsigned int)width
                                 height:(unsigned int)height;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end

NS_ASSUME_NONNULL_END
