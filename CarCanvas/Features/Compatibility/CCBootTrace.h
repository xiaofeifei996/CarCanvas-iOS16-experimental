#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// Diagnostic trace only: fixed filename in the app's own data container.
/// No CarPlay data, image payloads or arbitrary caller paths are accepted.
void CCBootTracePrepare(void);
void CCBootTraceMark(const char *stage);
int CCBootTraceIsReady(void);
NSString *CCBootTracePath(void);
NSString *CCBootTraceSnapshot(void);
NS_ASSUME_NONNULL_END
