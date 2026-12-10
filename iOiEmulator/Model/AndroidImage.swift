import Foundation

/// 内嵌在 IPA 里的 Android 4.0.4 系统镜像清单。
///
/// 三个文件由 `scripts/fetch-android-image.sh` 从 Android SDK 的
/// `system-images;android-15;default;armeabi-v7a` 取出、改名后放进
/// `iOiEmulator/AndroidImage/`，再由 `Project.swift` 条件化打进 bundle。
///
/// - kernel / ramdisk 是 goldfish 板子的启动件，只读；
/// - system 是 ext4 只读根分区（约 550 MB，安装包里最大的一块）；
/// - userdata **不内嵌**（SDK 里那个 2 GB 的空 ext4 没必要塞进 IPA），
///   首次启动时按用户在设置页选的 Disk 大小在沙盒里现建。
enum AndroidImage {

    // MARK: - 版本标识

    static let version = "4.0"
    static let apiLevel = 15
    static let release = "4.0.4"
    static let buildTag = "android-4.0.4_r2.1"
    static let kernelVersion = "2.6.39"

    /// 启动页「系统镜像」一行显示的内容。
    static let displayName = "android4.0 只读"

    /// system 分区实际占用（MiB），优先读 bundle 里的真实文件大小。
    static var systemSizeMiB: Int {
        guard let url = url(for: systemFile),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 333
        }
        return max(1, Int(size.int64Value / (1024 * 1024)))
    }

    /// 可写数据盘大小（GiB）。SDK 的 userdata.img 固定 2 GiB。
    static let userdataSizeGiB = 2

    // MARK: - bundle 内文件名

    static let kernelFile = "android404_kernel"
    static let ramdiskFile = "android404_ramdisk"
    static let systemFile = "android404_system"
    /// gzip 压缩的 userdata 模板，首启解压到沙盒。
    static let userdataFile = "android404_userdata.gz"

    /// 四个启动件是否都已打进本 IPA。
    static var isEmbedded: Bool {
        missingDescription == nil
    }

    /// 在 bundle 里定位镜像文件。
    ///
    /// Tuist 既可能把资源平铺到 bundle 根，也可能保留 `AndroidImage/` 子目录，
    /// 两种布局都探测一次，避免因工程配置差异导致「镜像明明打进去了却找不到」。
    static func url(for name: String) -> URL? {
        let candidates = [
            Bundle.main.url(forResource: name, withExtension: nil),
            Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "AndroidImage"),
            Bundle.main.bundleURL.appendingPathComponent("AndroidImage/\(name)")
        ]
        for candidate in candidates {
            if let url = candidate, FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// 供状态页显示的缺失项说明。
    static var missingDescription: String? {
        var missing: [String] = []
        if url(for: kernelFile) == nil { missing.append("kernel") }
        if url(for: ramdiskFile) == nil { missing.append("ramdisk") }
        if url(for: systemFile) == nil { missing.append("system") }
        if url(for: userdataFile) == nil { missing.append("userdata") }
        return missing.isEmpty ? nil : "缺少 " + missing.joined(separator: " / ")
    }
}
