#import "ExceptionCatcher.h"

@implementation ExceptionCatcher
+ (nullable NSString *)catchException:(void (NS_NOESCAPE ^)(void))block {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        return exception.reason ?: exception.name;
    }
}
@end
