import UIKit

// 系统语言里繁体靠前时，CJK 字形会按繁体回退；本 App 只有简体中文，启动前固定下来。
UserDefaults.standard.set(["zh-Hans-CN"], forKey: "AppleLanguages")

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
