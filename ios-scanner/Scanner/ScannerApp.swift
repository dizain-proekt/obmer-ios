import SwiftUI

@main
struct ScannerApp: App {
    @StateObject private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            ProjectsView()
                .environmentObject(store)
        }
    }
}

/// 0.7.3: режим автотеста на симуляторе (XCUITest). Включается аргументом запуска `-uiTest`;
/// картинка плана — путь в переменной `UITEST_PLAN` (план загружается без галереи).
/// В обычном запуске ничего не меняет.
enum UITestMode {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-uiTest")
    static var planPath: String? { ProcessInfo.processInfo.environment["UITEST_PLAN"] }
    /// Папка с готовыми сканами (scan0.json, scan1.json…) вместо камеры: LiDAR у симулятора нет.
    static var scansPath: String? { ProcessInfo.processInfo.environment["UITEST_SCANS"] }
}
