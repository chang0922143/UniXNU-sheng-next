import SwiftUI
import Foundation
import Darwin
import ShengCompanionKit

@main
struct ShengCompanionApp: App {
    init() {
        AppLog.installCrashHandlers()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        AppLog.info("===== Sheng 伴侣启动：版本 \(version)，pid \(getpid()) =====")
        AppLog.info("应用路径：\(Bundle.main.bundlePath)")
        AppLog.info("资源目录：\(Bundle.main.resourceURL?.path ?? "无")")
        AppLog.info("诊断日志：\(AppLog.logPath)")
    }

    var body: some Scene {
        WindowGroup("Sheng 伴侣") {
            RootView()
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandMenu("功能") {
                Button("文件互传") {
                    NotificationCenter.default.post(name: .shengSelectModule, object: AppModule.transfer.rawValue)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("设备信息和性能") {
                    NotificationCenter.default.post(name: .shengSelectModule, object: AppModule.device.rawValue)
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("图形驱动参数") {
                    NotificationCenter.default.post(name: .shengSelectModule, object: AppModule.graphics.rawValue)
                }
                .keyboardShortcut("3", modifiers: .command)

                Divider()

                Button("刷新当前页面") {
                    NotificationCenter.default.post(name: .shengRefresh, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}