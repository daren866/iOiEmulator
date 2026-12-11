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

/// 新增：Linux evdev keycode → goldfish_events 的按键注入通道。
/// 由 engine/host/qemu_ios_ui.c 实现，QEMU glue 侧调用 qemu_ios_ui_dequeue_key()。
@_silgen_name("qemu_ios_ui_key")
private func c_qemu_ios_ui_key(_ linuxKeyCode: Int32, _ down: Bool)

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

/// 由 exec.c 的 ios-jit 补丁导出：0 = 无 JIT 权限，1 = RWX MAP_JIT，
/// 2 = MAP_JIT + pthread_jit_write_protect_np 线程级 W^X 切换（A12+）。
@_silgen_name("qemu_ios_jit_status")
private func c_qemu_ios_jit_status() -> Int32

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

        // TCG 生成的是宿主机器码，必须写进可执行内存。iOS 上靠
        // dynamic-codesigning entitlement 授权 MAP_JIT；get-task-allow 还
        // 允许巨魔「Open with JIT」用 ptrace 追加 CS_DEBUGGED。没权限时
        // 直接拦住，否则 qemu_ios_main 会在第一条 TB 处 EXC_BAD_ACCESS。
        let jitStatus = c_qemu_ios_jit_status()
        guard jitStatus != 0 else {
            lock.lock()
            _status = .failed("JIT 权限不可用")
            launched = false
            lock.unlock()
            throw EngineError.jitUnavailable
        }
        RuntimeDiagnostics.log("iOS JIT status = \(jitStatus)，准备启动 qemu_ios_main")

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
            RuntimeDiagnostics.log("qemu_ios_main 进入，argc=\(args.count)")
            let rc = c_qemu_ios_main(Int32(args.count), QemuEngineBridge.cArgv(args))
            RuntimeDiagnostics.log("qemu_ios_main 退出，rc=\(rc)")
            DispatchQueue.main.async {
                self.lock.lock()
                self._status = rc == 0
                    ? .running(machine: QemuEngineBridge.machineName)
                    : .failed(rc == 77
                        ? "iOS 未授予 JIT 权限，请用 TrollStore 安装并点「Open with JIT」（rc=77）"
                        : "qemu_ios_main rc=\(rc)")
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
    /// goldfish_events 接收 Linux evdev keycode；Swift 侧传 `linuxKeyCode`，
    /// 宿主层把它放进按键队列，由引擎 glue 在 CPU 线程里依次注入。
    /// 引擎尚未编入时这个类的实例根本不会被创建（Project.swift 条件编译），
    /// 所以这里不需要再判断 ENGINE_LINKED。
    func sendKey(_ key: GuestKey) {
        c_qemu_ios_ui_key(key.linuxKeyCode, true)
        // 按下与抬起之间留一个可以看到的间隔，避免某些 ROM 把短按吞掉。
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.06) {
            c_qemu_ios_ui_key(key.linuxKeyCode, false)
        }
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

    /// 机器名。AOSP QEMU1 里这块板子注册的名字是 `android_arm`，不是 `goldfish`
    /// （`hw/android_arm.c` 的 `android_arm_machine`）。`goldfish` 是设备家族名，
    /// 不是 QEMU 的 machine 名 —— 传 `-M goldfish` 会直接报 "Unknown machine"。
    /// 该结论已用 SDK r21.1 的 emulator64-arm 与 4.0.4 源码双向核对。
    static let machineName = "android_arm"

    /// 内核命令行。ICS 的 `init` 靠 `androidboot.hardware` 找到
    /// `/system/etc/init.goldfish.rc`，`qemu=1` 让 HAL 走模拟器分支。
    /// `android.qemud=ttyS1` 由 vl-android.c:3869 自行追加，不要在这里重复。
    /// `androidboot.force_normal_boot` 是 Android 9+ 动态分区参数，对 ICS 无意义。
    static func kernelCommandLine(configuration: VMConfiguration) -> String {
        [
            "console=ttyS0",
            "androidboot.hardware=goldfish",
            "androidboot.console=ttyS0",
            "androidboot.serialno=iOiEmulator",
            "qemu=1",
            "qemu.gles=0",
            "android.checkjni=1",
            "ndns=2"
        ].joined(separator: " ")
    }

    /// NAND 分区大小。goldfish_nand.c 的 `nand_add_dev()` 会向上取整到
    /// erase unit（page 2048 + extra 64，erasepages 64 = 132 KiB）。
    private static func fileSize(_ path: String) -> UInt64 {
        guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
        else { return 0 }
        return size.uint64Value
    }

    /// 构造 QEMU 命令行。
    ///
    /// 关键点：AOSP 的 QEMU1 **不认** `-drive if=none,id=system,...`。
    /// Android 的块设备是 `goldfish_nand`，由私有选项 `-nand` 注册
    /// （`hw/goldfish_nand.c:nand_add_dev`，`qemu-options.hx:DEF("nand", ...)`）。
    /// 分区名必须是 `system` / `userdata` / `cache`，内核 ramdisk 的 init.rc
    /// 按 `mtd@system` / `mtd@userdata` 挂载，名字不匹配会卡在 mounting。
    /// 这组参数与 SDK r21.1 `emulator64-arm -sysdir ...` 打印出的 QEMU options 一致。
    static func makeArguments(
        configuration: VMConfiguration,
        kernel: String,
        ramdisk: String,
        system: String,
        userdata: String,
        snapshot: String?
    ) -> [String] {
        let systemSize = max(fileSize(system), 576716800) // 内嵌镜像 550 MiB
        let userdataSize = UInt64(configuration.diskGB) * 1024 * 1024 * 1024

        var a: [String] = [
            "iOiEmulator",
            "-M", machineName,
            "-kernel", kernel,
            "-initrd", ramdisk,
            "-append", kernelCommandLine(configuration: configuration),
            "-nand", "system,size=0x\(String(systemSize, radix: 16)),file=\(system),readonly",
            "-nand", "userdata,size=0x\(String(userdataSize, radix: 16)),file=\(userdata)",
            // /cache 由引擎建临时文件；ICS 的 init.rc 需要它做 OTA/cache
            "-nand", "cache,size=0x4200000",
            "-m", "\(configuration.ramMB)",
            // android_arm_init_ 固定 info.nb_cpus = 1；-smp >1 在 QEMU1 会被忽略，
            // 传 1 免得误导（设置页的核心数保留，待引擎支持 SMP 后再放开）。
            "-smp", "1",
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
