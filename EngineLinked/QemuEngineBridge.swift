import Foundation
import UIKit

// =============================================================================
// QEMU 的 iOS 宿主 ABI 绑定。
//
// 头文件：qemu-ios/contrib/ios-app/qemu-ios-ui.h（v0.0.13，52 个 qemu_ios_* 符号）
// 用 @_silgen_name 直接声明 C 函数，避免引入 modulemap；
// 这些符号由 build-engine-lib.sh 归档进 libqemu-arm.a。
//
// 本文件仅在 engine/prebuilt/libqemu-arm.a 存在时由 Project.swift 纳入编译，
// 因此未链接引擎的外壳 IPA 不会因缺少符号而链接失败。
//
// 目标从「模拟老 Apple 设备」改为「跑 Android 4.0.4」后，**宿主 ABI 保持不变**：
// 这层契约只关心「启动 QEMU / 取帧 / 送输入」，与 guest 是 iOS 还是 Android 无关。
// 变化的是 makeArguments() 生成的 QEMU 命令行与机器类型（goldfish）。
// =============================================================================

@_silgen_name("qemu_ios_main")
private func c_qemu_ios_main(_ argc: Int32,
                             _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

@_silgen_name("qemu_ios_ui_frame")
private func c_qemu_ios_ui_frame(_ pixels: UnsafeMutablePointer<UnsafeRawPointer?>,
                                 _ width: UnsafeMutablePointer<Int32>,
                                 _ height: UnsafeMutablePointer<Int32>,
                                 _ serial: UnsafeMutablePointer<UInt64>) -> Bool

@_silgen_name("qemu_ios_ui_frame_size")
private func c_qemu_ios_ui_frame_size(_ width: UnsafeMutablePointer<Int32>,
                                      _ height: UnsafeMutablePointer<Int32>)

@_silgen_name("qemu_ios_ui_touch")
private func c_qemu_ios_ui_touch(_ slot: Int32, _ phase: Int32,
                                 _ nx: Double, _ ny: Double)

@_silgen_name("qemu_ios_ui_button")
private func c_qemu_ios_ui_button(_ button: Int32, _ down: Bool)

@_silgen_name("qemu_ios_ui_ready")
private func c_qemu_ios_ui_ready() -> Bool

@_silgen_name("qemu_ios_ui_paused")
private func c_qemu_ios_ui_paused() -> Bool

@_silgen_name("qemu_ios_ui_vm_started")
private func c_qemu_ios_ui_vm_started()

@_silgen_name("qemu_ios_ui_vm_stopped")
private func c_qemu_ios_ui_vm_stopped()

@_silgen_name("qemu_ios_snapshot_save2")
private func c_qemu_ios_snapshot_save2(_ path: UnsafePointer<CChar>)

@_silgen_name("qemu_ios_snapshot_resume")
private func c_qemu_ios_snapshot_resume()

@_silgen_name("qemu_ios_set_foreground")
private func c_qemu_ios_set_foreground(_ foreground: Bool)

@_silgen_name("qemu_ios_ui_cancel_input")
private func c_qemu_ios_ui_cancel_input()

/// 把 libqemu-arm 的 C ABI 包装成 Swift 侧的 EmulatorEngine。
/// 注意：QEMU 一个进程只能启动一次（qemu-ios-ui.h 明确说明），因此用单例。
final class QemuEngineBridge: EmulatorEngine, @unchecked Sendable {

    static let shared = QemuEngineBridge()

    private let lock = NSLock()
    private var _status: EngineStatus = .notLinked
    private var launched = false
    private var pendingSnapshot: String?

    private(set) var frameWidth: Int = 0
    private(set) var frameHeight: Int = 0

    var status: EngineStatus {
        lock.lock(); defer { lock.unlock() }
        return _status
    }

    private init() {
        var w: Int32 = 0, h: Int32 = 0
        c_qemu_ios_ui_frame_size(&w, &h)
        frameWidth = Int(w)
        frameHeight = Int(h)
        _status = .notLinked
    }

    // MARK: - 启动

    func start(configuration: VMConfiguration) throws {
        lock.lock()
        if launched {
            lock.unlock()
            throw EngineError.alreadyLaunched
        }
        launched = true
        _status = .loading
        lock.unlock()

        // 镜像必须先就位，缺任何一个都不该把 QEMU 拉起来。
        let kernel = try ImageStaging.kernelURL()
        let ramdisk = try ImageStaging.ramdiskURL()
        let system = try ImageStaging.systemURL()
        let userdata = try ImageStaging.userdataURL()

        let args = QemuEngineBridge.makeArguments(
            configuration: configuration,
            kernel: kernel.path,
            ramdisk: ramdisk.path,
            system: system.path,
            userdata: userdata.path,
            snapshot: pendingSnapshot
        )

        // qemu_ios_main 会占用调用线程直到 VM 停止，必须放在后台线程。
        // App 主线程留给 UIKit / SwiftUI。
        DispatchQueue.global(qos: .userInitiated).async {
            let rc = c_qemu_ios_main(Int32(args.count), QemuEngineBridge.cArgv(args))
            DispatchQueue.main.async {
                self.lock.lock()
                self._status = rc == 0
                    ? .running(machine: QemuEngineBridge.machineName)
                    : .failed("qemu_ios_main rc=\(rc)")
                self.lock.unlock()
            }
        }
        c_qemu_ios_ui_vm_started()
        c_qemu_ios_set_foreground(true)
    }

    func stop() {
        c_qemu_ios_ui_cancel_input()
        c_qemu_ios_ui_vm_stopped()
        lock.lock(); _status = .notLinked; lock.unlock()
    }

    // MARK: - 输入

    func sendTouch(x: Double, y: Double, phase: GuestTouchPhase) {
        let p: Int32
        switch phase {
        case .began:  p = 0   // QEMU_IOS_TOUCH_BEGIN
        case .moved:  p = 1   // QEMU_IOS_TOUCH_UPDATE
        case .ended:  p = 2   // QEMU_IOS_TOUCH_END
        }
        c_qemu_ios_ui_touch(0, p, x, y)
    }

    /// 悬浮窗的返回 / 桌面 / 多任务 / 电源 / 音量键。
    ///
    /// 宿主 ABI 目前只导出触摸与鼠标键（`qemu_ios_ui_touch` / `qemu_ios_ui_button`），
    /// 没有按键注入通道。要真正按下 Android 的 `KEYCODE_BACK` 等，需要在引擎侧
    /// 新增一个 `qemu_ios_ui_key(keycode, down)` 并接到 goldfish 的
    /// `goldfish_events` 设备上。引擎未提供之前这里只记录，不做假动作。
    func sendKey(_ key: GuestKey) {
        NSLog("[iOiEmulator] sendKey %@ (android keycode %d) —— 引擎尚未提供按键注入 ABI",
              String(describing: key), key.androidKeyCode)
    }

    func restoreSnapshot(at path: String) throws {
        pendingSnapshot = path
        c_qemu_ios_snapshot_resume()
    }

    // MARK: - 取帧

    /// 取最新一帧（紧密打包 BGRA）。返回 false 表示没有新帧。
    func latestFrame(lastSerial: UInt64) -> (pixels: UnsafeRawPointer, width: Int, height: Int, serial: UInt64)? {
        var pixels: UnsafeRawPointer?
        var w: Int32 = 0, h: Int32 = 0
        var serial = lastSerial
        guard c_qemu_ios_ui_frame(&pixels, &w, &h, &serial), let p = pixels else { return nil }
        return (p, Int(w), Int(h), serial)
    }

    var isReady: Bool { c_qemu_ios_ui_ready() }
    var isPaused: Bool { c_qemu_ios_ui_paused() }

    // MARK: - 命令行

    /// 机器名。Android 4.0.4 的 SDK 镜像是给 goldfish 板子编译的。
    static let machineName = "goldfish"

    /// 内核命令行。ICS 的 `init` 靠 `androidboot.hardware` 找到
    /// `/system/etc/init.goldfish.rc`，`qemu=1` 让 HAL 走模拟器分支。
    static func kernelCommandLine(configuration: VMConfiguration) -> String {
        [
            "console=ttyS0",
            "androidboot.hardware=goldfish",
            "androidboot.console=ttyS0",
            "androidboot.serialno=iOiEmulator",
            "qemu=1",
            "qemu.gles=0",
            "androidboot.force_normal_boot=1"
        ].joined(separator: " ")
    }

    /// 构造 QEMU 命令行。
    ///
    /// 与原来给 iPod/iPhone 用的版本相比：
    ///   - `-M` 从 `iPod-Touch-1G,bootrom=…` 换成 `goldfish`；
    ///   - 不再用机器选项传 NAND，改用 `-kernel` / `-initrd` / `-drive`；
    ///   - `-m` / `-smp` 来自设置页；
    ///   - 去掉 `-snapshot`：/data 需要持久化，否则每次重启都回到初始状态。
    static func makeArguments(
        configuration: VMConfiguration,
        kernel: String,
        ramdisk: String,
        system: String,
        userdata: String,
        snapshot: String?
    ) -> [String] {
        var a: [String] = [
            "iOiEmulator",
            "-M", machineName,
            "-kernel", kernel,
            "-initrd", ramdisk,
            "-append", kernelCommandLine(configuration: configuration),
            // system 只读挂载；userdata 可写，Android 起来后会写 /data
            "-drive", "if=none,id=system,file=\(system),readonly=on,format=raw",
            "-drive", "if=none,id=userdata,file=\(userdata),format=raw",
            "-m", "\(configuration.ramMB)",
            "-smp", "\(configuration.cores)",
            // 显示走 qemu_ios_ui_frame() 轮询，不用 QEMU 自带显示后端
            "-display", "none",
            "-rtc", "base=localtime"
        ]
        if let snapshot = snapshot {
            a += ["-incoming", "file:\(snapshot)"]
        }
        return a
    }

    /// 把 Swift 字符串数组转成 C argv，并保持在进程生命周期内有效。
    private static var argvStorage: [UnsafeMutablePointer<CChar>?] = []
    private static func cArgv(_ args: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
        argvStorage = args.map { strdup($0) }
        let buf = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: argvStorage.count + 1)
        buf.initialize(from: argvStorage, count: argvStorage.count)
        buf[argvStorage.count] = nil
        return buf
    }
}
