import Foundation

enum EngineStatus: Equatable {
    case notLinked
    case loading
    case running(machine: String)
    case failed(String)

    var label: String {
        switch self {
        case .notLinked: return "未接入（脚手架）"
        case .loading: return "加载中"
        case .running(let machine): return "运行中 · \(machine)"
        case .failed(let reason): return "失败 · \(reason)"
        }
    }

    /// 启动页「- 开始」一行的文案。
    var bootLine: String {
        switch self {
        case .notLinked: return "引擎未链接"
        case .loading: return "开启服务中"
        case .running: return "已进入安卓"
        case .failed: return "启动失败"
        }
    }
}

enum GuestTouchPhase {
    case began
    case moved
    case ended
}

/// 悬浮窗按钮映射到 Android `KeyEvent` 的 keycode。
/// 数值取自 `frameworks/base/core/java/android/view/KeyEvent.java`。
enum GuestKey {
    case back
    case home
    case appSwitch
    case power
    case volumeUp
    case volumeDown

    var androidKeyCode: Int32 {
        switch self {
        case .back: return 4         // KEYCODE_BACK
        case .home: return 3         // KEYCODE_HOME
        case .appSwitch: return 187  // KEYCODE_APP_SWITCH
        case .power: return 26       // KEYCODE_POWER
        case .volumeUp: return 24    // KEYCODE_VOLUME_UP
        case .volumeDown: return 25  // KEYCODE_VOLUME_DOWN
        }
    }

    /// goldfish_events 走的是 Linux input 子系统，引擎侧收到的是 evdev keycode，
    /// 不是 Android 的 KeyEvent keycode。映射取自
    /// `bionic/libc/kernel/uapi/linux/input-event-codes.h`（KEY_xxx）。
    /// Android 侧再由 InputReader 的 KeyCharacterMap 转成 KeyEvent。
    var linuxKeyCode: Int32 {
        switch self {
        case .back: return 158       // KEY_BACK
        case .home: return 102       // KEY_HOME
        case .appSwitch: return 183  // KEY_APPSELECT
        case .power: return 116      // KEY_POWER
        case .volumeUp: return 115   // KEY_VOLUMEUP
        case .volumeDown: return 114 // KEY_VOLUMEDOWN
        }
    }
}

/// 引擎抽象层。移植完成后由 `QemuEngineBridge` 实现，
/// 把 libqemu-arm 导出的宿主 ABI 包装成 Swift 可调用接口。
protocol EmulatorEngine: AnyObject {
    var status: EngineStatus { get }
    var frameWidth: Int { get }
    var frameHeight: Int { get }
    func start(configuration: VMConfiguration) throws
    func stop()
    func sendTouch(x: Double, y: Double, phase: GuestTouchPhase)
    func sendKey(_ key: GuestKey)
    func restoreSnapshot(at path: String) throws
}

/// 当前默认实现是显式占位：调用即报错，而不是伪装成「能跑的模拟器」。
final class UnavailableEngine: EmulatorEngine {
    private(set) var status: EngineStatus = .notLinked
    let frameWidth: Int = 0
    let frameHeight: Int = 0

    func start(configuration: VMConfiguration) throws {
        throw EngineError.notLinked
    }

    func stop() {}

    func sendTouch(x: Double, y: Double, phase: GuestTouchPhase) {}

    func sendKey(_ key: GuestKey) {}

    func restoreSnapshot(at path: String) throws {
        throw EngineError.notLinked
    }
}

enum EngineError: LocalizedError {
    case notLinked
    case alreadyLaunched
    case imageMissing(String)
    case invalidFrame
    /// iOS 未授予 JIT 权限：TCG 拿不到可执行内存，启动必然崩溃，必须提前拦住。
    case jitUnavailable

    var errorDescription: String? {
        switch self {
        case .notLinked:
            return "libqemu-arm 尚未编译进本 App。请按 docs/PORTING.md 完成引擎移植。"
        case .alreadyLaunched:
            return "QEMU 一个进程只能启动一次，请重启 App。"
        case .imageMissing(let detail):
            return "IPA 内缺少 Android 4.0.4 镜像：\(detail)。请用 scripts/fetch-android-image.sh 重新打包。"
        case .invalidFrame:
            return "引擎返回的帧缓冲无效。"
        case .jitUnavailable:
            return "iOS 未授予 JIT 权限，TCG 无法申请可执行内存。请用 TrollStore 安装本 IPA（已带 dynamic-codesigning + get-task-allow），并在巨魔里点 App →「Open with JIT」；AltStore / Sideloadly 重签会让 entitlement 失效。"
        }
    }
}
