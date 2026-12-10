import SwiftUI

/// 启动页 —— 对应设计稿第二张：灰底、左上「准备中」、右上计时、
/// 白色大标题，一张半透明白卡片列出启动四要素，卡片下方提示「开机时将自动进入」。
struct BootView: View {

    let configuration: VMConfiguration
    let statusLine: String

    /// 引擎未链接 / 启动失败时才会传入，用于给用户一条退路。
    var onPreview: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    @State private var elapsed: TimeInterval = 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private let background = Color(white: 0.56)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("准备中")
                    .font(.system(size: 20))
                    .foregroundColor(.white)
                Spacer()
                Text(Self.format(elapsed))
                    .font(.system(size: 20))
                    .foregroundColor(.white)
                    .monospacedDigit()
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)

            Text("iOi模拟机")
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 22)
                .padding(.top, 28)
                .padding(.bottom, 18)

            infoCard
                .padding(.horizontal, 20)

            Text("开机时将自动进入")
                .font(.system(size: 19))
                .foregroundColor(.white.opacity(0.78))
                .frame(maxWidth: .infinity)
                .padding(.top, 18)

            fallbackActions

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(background.ignoresSafeArea())
        .onReceive(timer) { _ in
            elapsed += 1
        }
    }

    // MARK: - 信息卡片

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            infoRow(label: "- 系统镜像", value: AndroidImage.displayName)
            infoRow(label: "- Linux内核",
                    value: "Linux \(AndroidImage.kernelVersion) - \(configuration.kernelSummary)")
            infoRow(label: "- 存储", value: configuration.storageSummary)
            infoRow(label: "- 开始", value: statusLine)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.white.opacity(0.28))
        )
    }

    private func infoRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 17))
                .foregroundColor(.white.opacity(0.92))
            Text(value)
                .font(.system(size: 19))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 引擎不可用时的两个出口。正常情况下（引擎能启动）这里什么都不渲染，
    /// 界面与设计稿完全一致。
    @ViewBuilder
    private var fallbackActions: some View {
        if onPreview != nil || onCancel != nil {
            HStack(spacing: 12) {
                if let onCancel {
                    Button(action: onCancel) {
                        Text("返回设置")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .frame(height: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .fill(Color.white.opacity(0.24))
                            )
                    }
                    .buttonStyle(.plain)
                }
                if let onPreview {
                    Button(action: onPreview) {
                        Text("仅预览界面")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .frame(height: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .fill(Color.white.opacity(0.24))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 20)
        }
    }

    private static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
