import Foundation

/// 把 bundle 里内嵌的 Android 4.0.4 镜像准备成 QEMU 能直接用的文件路径。
///
/// - kernel / ramdisk / system：bundle 内只读，直接返回路径；
/// - userdata：bundle 里是 gzip（SDK 原始 userdata.img 有 2 GB，压完约 17 MB），
///   首次启动时解压到沙盒，之后复用。
///
/// 解压用 zlib 的 gzFile 流式接口（`-lz` 已在 OTHER_LDFLAGS 里），
/// 这样不必预先知道解压后大小，也不必把 2 GB 读进内存。
enum ImageStaging {

    // MARK: - 只读镜像

    static func kernelURL() throws -> URL {
        try bundleURL(AndroidImage.kernelFile)
    }

    static func ramdiskURL() throws -> URL {
        try bundleURL(AndroidImage.ramdiskFile)
    }

    static func systemURL() throws -> URL {
        try bundleURL(AndroidImage.systemFile)
    }

    private static func bundleURL(_ name: String) throws -> URL {
        guard let url = AndroidImage.url(for: name) else {
            throw EngineError.imageMissing(name)
        }
        return url
    }

    // MARK: - 可写数据盘

    /// 返回可写 userdata 镜像路径，必要时先从 bundle 解压。
    static func userdataURL() throws -> URL {
        let fm = FileManager.default
        let dir = try dataDirectory()
        let target = dir.appendingPathComponent("userdata.img")

        if fm.fileExists(atPath: target.path),
           let attrs = try? fm.attributesOfItem(atPath: target.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 0 {
            return target
        }

        guard let gz = AndroidImage.url(for: AndroidImage.userdataFile) else {
            throw EngineError.imageMissing(AndroidImage.userdataFile)
        }
        try inflateGzip(from: gz, to: target)
        return target
    }

    /// 可写目录：`Documents/vm/`，开启 UIFileSharingEnabled 后用户也能在
    /// 文件 App 里看到并替换镜像。
    static func dataDirectory() throws -> URL {
        let fm = FileManager.default
        let docs = try fm.url(for: .documentDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true)
        let dir = docs.appendingPathComponent("vm", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - gzip 解压

    private static func inflateGzip(from source: URL, to target: URL) throws {
        guard let gz = gzopen(source.path, "rb") else {
            throw EngineError.imageMissing("无法打开 \(source.lastPathComponent)")
        }
        defer { _ = gzclose(gz) }

        FileManager.default.createFile(atPath: target.path, contents: nil)
        guard let out = FileHandle(forWritingAtPath: target.path) else {
            throw EngineError.imageMissing("无法写入 \(target.lastPathComponent)")
        }
        defer { try? out.close() }

        let chunk = 1 << 20  // 1 MiB
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }

        while true {
            let read = gzread(gz, buffer, UInt32(chunk))
            if read < 0 {
                throw EngineError.imageMissing("解压 \(source.lastPathComponent) 失败")
            }
            if read == 0 { break }
            out.write(Data(bytes: buffer, count: Int(read)))
        }
    }
}

// zlib 的 gzFile 接口。iOS 自带 libz，链接参数里已有 -lz。
@_silgen_name("gzopen")
private func gzopen(_ path: UnsafePointer<CChar>, _ mode: UnsafePointer<CChar>) -> OpaquePointer?

@_silgen_name("gzread")
private func gzread(_ file: OpaquePointer?, _ buffer: UnsafeMutableRawPointer?, _ length: UInt32) -> Int32

@_silgen_name("gzclose")
private func gzclose(_ file: OpaquePointer?) -> Int32
