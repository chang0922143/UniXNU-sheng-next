import SwiftUI
import ShengCompanionKit

@main
struct ShengCompanionApp: App {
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