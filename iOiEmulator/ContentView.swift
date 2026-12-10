import SwiftUI

/// 根流程：设置 → 启动 → 安卓画面。
///
/// 三段式而不是 TabView —— 设计稿是「填参数 → 看开机 → 进系统」的单向流程，
/// 中途没有并列的二级页面。
struct ContentView: View {

    private enum Phase {
        case settings
        case booting
        case running
    }

    @State private var phase: Phase = .settings
    @State private var configuration = VMConfiguration()
    @State private var controlsExpanded = false
    @State private var failureDetail: String?

    /// QEMU 一个进程只能启动一次，引擎因此是单例、只创建一次。
    private let engine: EmulatorEngine = ContentView.makeEngine()

    private let statusTimer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            switch phase {
            case .settings:
                SettingsView(configuration: $configuration, onStart: start)

            case .booting:
                BootView(
                    configuration: configuration,
                    statusLine: statusLine,
                    onPreview: canPreview ? { enterPreview() } : nil,
                    onCancel: canCancel ? { cancel() } : nil
                )

            case .running:
                EmulatorView(engine: engine, controlsExpanded: $controlsExpanded)
            }
        }
        .onReceive(statusTimer) { _ in
            guard phase == .booting else { return }
            if case .running = engine.status {
                phase = .running
            }
        }
    }

    // MARK: - 状态

    private var statusLine: String {
        if let failureDetail {
            return "启动失败：\(failureDetail)"
        }
        return engine.status.bootLine
    }

    /// 引擎未链接时允许进入界面预览：这样设计稿第三、四张的悬浮窗
    /// 在没有可运行引擎的构建里也能看到，而不是把用户卡在启动页。
    private var canPreview: Bool {
        engine.status == .notLinked
    }

    private var canCancel: Bool {
        engine.status == .notLinked || failureDetail != nil
    }

    // MARK: - 动作

    private func start() {
        failureDetail = nil
        phase = .booting
        do {
            try engine.start(configuration: configuration)
        } catch {
            failureDetail = error.localizedDescription
        }
    }

    private func cancel() {
        engine.stop()
        failureDetail = nil
        phase = .settings
    }

    private func enterPreview() {
        phase = .running
    }

    // MARK: - 引擎选择

    /// 链接与否由 Project.swift 在生成工程时决定：
    /// 存在 engine/prebuilt/libqemu-arm.a 时定义 ENGINE_LINKED 并编入桥接源码。
    private static func makeEngine() -> EmulatorEngine {
#if ENGINE_LINKED
        return QemuEngineBridge.shared
#else
        return UnavailableEngine()
#endif
    }
}
