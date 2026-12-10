import Foundation

/// 渲染后端。Android 4.0.4 的 guest 侧走 goldfish 的 GLES 1.1 固定管线，
/// iOS 的 OpenGLES.framework 仍完整提供，因此「GPU 渲染」在引擎移植完成后
/// 走 EAGLContext 直通；「CPU 渲染」用 libyuv 风格的软件 blit 到 CoreGraphics。
enum RenderMode: String, CaseIterable, Identifiable {
    case cpu = "CPU渲染"
    case gpu = "GPU渲染"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .cpu: return "软件光栅，兼容性最好，帧率较低"
        case .gpu: return "EAGL 直通，需引擎提供 GLES 桥"
        }
    }
}

/// 虚拟机配置。对应设置页上的五项可调参数。
///
/// 默认值与 Android 4.0.4（API 15）时代的入门设备一致：
/// 512 MB RAM、2 核、4 GB 数据盘 —— 这也是 ICS 在 TCG 软件模拟下
/// 还能跑得动实用交互的上限区间。
struct VMConfiguration: Equatable {
    /// Android 版本号，固定 4.0（API 15）。镜像只读，不提供多版本切换。
    let androidVersion: String = AndroidImage.version

    var ramMB: Int = 512
    var cores: Int = 2
    var diskGB: Int = 4
    var renderMode: RenderMode = .cpu

    static let ramRange = 256...2048
    static let coreRange = 1...4
    static let diskRange = 1...8

    var isValid: Bool {
        VMConfiguration.ramRange.contains(ramMB)
            && VMConfiguration.coreRange.contains(cores)
            && VMConfiguration.diskRange.contains(diskGB)
    }

    /// 内核命令行里报告的 CPU 数与内存，供启动页与引擎共用。
    var kernelSummary: String {
        "\(cores) vCPUs · \(ramMB) MiB RAM"
    }

    /// 启动页「存储」一行：系统镜像只读占用 + 可写数据盘。
    ///
    /// 这里显示的是**实际内嵌镜像**的尺寸，而不是用户在设置页填的 `diskGB`。
    /// 原因：ext4 扩容需要 resize2fs，iOS 侧暂无等价实现，数据盘大小由
    /// 内嵌的 userdata 模板决定（SDK 的 android-15 镜像是 2 GiB）。
    /// `diskGB` 已作为参数传给引擎，待引擎支持在线 resize 后即可生效。
    var storageSummary: String {
        "\(AndroidImage.systemSizeMiB)Mib or \(AndroidImage.userdataSizeGiB)Gib"
    }
}
