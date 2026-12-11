import SwiftUI
import Darwin

// =============================================================================
// 真机运行时诊断。
//
// QEMU 1 的 TCG 在 iOS 上需要可执行内存，任何一处失败都会变成 EXC_BAD_ACCESS
// 或 exit(1)——用户只看到「闪退」，拿不到原因。这里做两件事：
//   1) 把 stderr 重定向到 Documents/qemu-runtime.log（Info.plist 已开启
//      UIFileSharingEnabled / LSSupportsOpeningDocumentsInPlace，可在「文件」App
//      里直接取出），QEMU 的 fprintf(stderr, ...) 与 Swift 日志都落在这里；
//   2) 挂 SIGSEGV / SIGBUS / SIGILL / SIGABRT 处理器，用 backtrace_symbols_fd
//      写一份崩溃栈，再恢复默认行为让系统正常生成崩溃报告。
//
// 只在真机上需要；不影响任何构建/链接逻辑。
// =============================================================================

/// 崩溃信号处理器：只使用 async-signal-safe 的 C 调用。
private let crashSignalHandler: @convention(c) (Int32) -> Void = { sig in
    let header = "\n===== iOiEmulator crash: signal \(sig) =====\n"
    header.withCString { p in _ = write(STDERR_FILENO, p, strlen(p)) }
    var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
    let count = backtrace(&frames, Int32(frames.count))
    backtrace_symbols_fd(&frames, count, STDERR_FILENO)
    signal(sig, SIG_DFL)
    raise(sig)
}

enum RuntimeDiagnostics {
    /// 日志文件路径（同时也是「文件」App 里可见的名字）。
    static var logURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qemu-runtime.log")
    }

    static func install() {
        let path = logURL.path
        if let stream = path.withCString({ freopen($0, "a", stderr) }) {
            setvbuf(stream, nil, _IONBF, 0)
        }
        for sig in [SIGSEGV, SIGBUS, SIGILL, SIGABRT] {
            signal(sig, crashSignalHandler)
        }
        log("=== App 启动 === bundle=\(Bundle.main.bundleIdentifier ?? "?") " +
            "iOS=\(UIDevice.current.systemVersion) " +
            "build=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")")
        log("日志文件：\(path)")
    }

    /// 写一行带时间戳的日志（stderr 已被重定向到 Documents）。
    static func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)\n"
        line.withCString { p in _ = write(STDERR_FILENO, p, strlen(p)) }
    }
}

@main
struct IOiEmulatorApp: App {
    init() {
        RuntimeDiagnostics.install()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
