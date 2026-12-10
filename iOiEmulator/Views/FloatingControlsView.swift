import SwiftUI

/// 悬浮控制窗 —— 对应设计稿第三、四张。
///
/// 展开前：屏幕右缘一颗半透明白色圆球「G」，左侧一个小三角提示可点。
/// 展开后：圆球左移，右侧展开两列圆角面板 —— 左列「返回 / 桌面 / 多任务」，
/// 右列「电源 / 音量+ / 音量−」。
///
/// 面板底色是 **白色 50% 透明**，叠在纯黑的安卓画面上呈现为灰色，
/// 与设计稿一致；底色若直接写死灰色，叠在亮色画面上就会偏白。
struct FloatingControlsView: View {

    @Binding var expanded: Bool

    var onBack: () -> Void = {}
    var onHome: () -> Void = {}
    var onRecents: () -> Void = {}
    var onPower: () -> Void = {}
    var onVolumeUp: () -> Void = {}
    var onVolumeDown: () -> Void = {}

    private let panelFill = Color.white.opacity(0.5)
    private let glyph = Color.white
    private let bubbleSize: CGFloat = 52
    private let panelWidth: CGFloat = 56
    private let panelHeight: CGFloat = 200

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "arrowtriangle.left.fill")
                .font(.system(size: 13))
                .foregroundColor(glyph)
                .opacity(0.9)

            bubble

            if expanded {
                panel {
                    panelButton(systemName: "arrowtriangle.left.fill", size: 20, action: onBack)
                    panelButton(shape: .circle, action: onHome)
                    panelButton(shape: .square, action: onRecents)
                }
                panel {
                    panelButton(systemName: "power", size: 24, action: onPower)
                    panelButton(systemName: "plus", size: 22, action: onVolumeUp)
                    panelButton(systemName: "minus", size: 22, action: onVolumeDown)
                }
            }
        }
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .animation(.easeInOut(duration: 0.22), value: expanded)
    }

    // MARK: - 圆球

    private var bubble: some View {
        Button {
            expanded.toggle()
        } label: {
            ZStack {
                Circle()
                    .fill(panelFill)
                    .frame(width: bubbleSize, height: bubbleSize)
                Text("G")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(glyph)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 面板

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .frame(width: panelWidth, height: panelHeight)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(panelFill)
        )
    }

    private enum GlyphShape {
        case circle
        case square
    }

    private func panelButton(
        systemName: String,
        size: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(glyph)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func panelButton(
        shape: GlyphShape,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                switch shape {
                case .circle:
                    Circle().fill(glyph).frame(width: 19, height: 19)
                case .square:
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(glyph)
                        .frame(width: 19, height: 19)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
