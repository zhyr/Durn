// 最小 IMK 基线：只做 IMKServer 启动 + 一个空控制器，用于隔离
// 「本机能否加载任意第三方输入法」与「Durn 自身 bundle 内容」两个变量。
// 结构照抄 HallelujahIM 的 main.mm 入口形态（IMKServer
// initWithName:bundleIdentifier: 后用 NSApplication run），但去掉候选面板、
// 词库与 nib 依赖，保证在只有 Command Line Tools 的本机上可编译。
#import <Cocoa/Cocoa.h>
#import <InputMethodKit/InputMethodKit.h>

// 控制器类名可用 -DHIM_CONTROLLER_CLASS=... 覆盖：变体实验里用它编译出一个
// 「类名与 Durn 完全相同、只有实现与链接不同」的基线，从而把「二进制实现」这一变量
// 与类名/连接名拆开。
#ifndef HIM_CONTROLLER_CLASS
#define HIM_CONTROLLER_CLASS HimBaselineController
#endif

@interface HIM_CONTROLLER_CLASS : IMKInputController
@end

@implementation HIM_CONTROLLER_CLASS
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
        __unused id controllerClass = [HIM_CONTROLLER_CLASS class];
        [[NSApplication sharedApplication] run];
    }
    return 0;
}
