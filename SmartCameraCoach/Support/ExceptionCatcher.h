#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// AVFoundation reports bad camera settings by raising an Objective-C exception,
/// which Swift cannot catch and which closes the app. This runs a block and
/// returns the exception's reason instead of crashing.
@interface ExceptionCatcher : NSObject
+ (nullable NSString *)catchException:(void (NS_NOESCAPE ^)(void))block;
@end

NS_ASSUME_NONNULL_END
