// 最小 IMK 基线：只做 IMKServer 启动 + 一个空控制器，用于隔离
// 「本机能否加载任意第三方输入法」与「Durn 自身 bundle 内容」两个变量。
// 结构照抄 HallelujahIM 的 main.mm 入口形态（IMKServer
// initWithName:bundleIdentifier: 后用 NSApplication run），但去掉候选面板、
// 词库与 nib 依赖，保证在只有 Command Line Tools 的本机上可编译。
#import <Cocoa/Cocoa.h>
#import <InputMethodKit/InputMethodKit.h>

@interface HimBaselineController : IMKInputController
@end

@implementation HimBaselineController
- (id)initWithServer:(IMKServer *)server delegate:(id)delegate client:(id)inputClient {
    if (self = [super initWithServer:server delegate:delegate client:inputClient]) {
        NSLog(@"[HimBaseline] controller created for client %@", inputClient);
    }
    return self;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *identifier = [[NSBundle mainBundle] bundleIdentifier];
        NSString *connectionName = [[[NSBundle mainBundle] infoDictionary]
            objectForKey:@"InputMethodConnectionName"];
        NSLog(@"[HimBaseline] launching id=%@ connection=%@", identifier, connectionName);
        __unused IMKServer *server =
            [[IMKServer alloc] initWithName:connectionName bundleIdentifier:identifier];
        // 与 Durn 相同：显式引用控制器类，避免链接器把它丢掉。
        __unused id controllerClass = [HimBaselineController class];
        [[NSApplication sharedApplication] run];
    }
    return 0;
}
