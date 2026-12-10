import SwiftUI

/// 设置页 —— 对应设计稿第一张：白底、大标题「iOi模拟机」、
/// 一张浅灰圆角卡片承载五项参数，底部一颗绿色「开始」。
struct SettingsView: View {

    @Binding var configuration: VMConfiguration
    var onStart: () -> Void

    private let cardBackground = Color(white: 0.92)
    private let startGreen = Color(red: 0.0, green: 0.85, blue: 0.10)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("iOi模拟机")
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(.black)
                .padding(.horizontal, 24)
                .padding(.top, 56)
                .padding(.bottom, 20)

            settingsCard
                .padding(.horizontal, 20)

            Spacer(minLength: 24)

            startButton
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.white.ignoresSafeArea())
    }

    // MARK: - 卡片

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            labeledValue(title: "Android版本") {
                Text(configuration.androidVersion)
                    .font(.system(size: 21))
                    .foregroundColor(.black)
            }

            labeledValue(title: "RAM") {
                HStack(spacing: 12) {
                    PillField {
                        TextField("512", value: $configuration.ramMB, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .font(.system(size: 21))
                            .frame(width: 84)
                    }
                    Text("MB")
                        .font(.system(size: 21))
                        .foregroundColor(.black)
                }
            }

            labeledValue(title: "核心") {
                HStack(spacing: 12) {
                    PillField {
                        TextField("2", value: $configuration.cores, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .font(.system(size: 21))
                            .frame(width: 84)
                    }
                    Text("核心")
                        .font(.system(size: 21))
                        .foregroundColor(.black)
                }
            }

            labeledValue(title: "Disk大小") {
                Text("\(configuration.diskGB)GB")
                    .font(.system(size: 21))
                    .foregroundColor(.black)
            }

            labeledValue(title: "渲染方式") {
                renderModeMenu
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(cardBackground)
        )
    }

    private func labeledValue<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.black)
            content()
        }
    }

    // MARK: - 渲染方式下拉

    private var renderModeMenu: some View {
        Menu {
            ForEach(RenderMode.allCases) { mode in
                Button {
                    configuration.renderMode = mode
                } label: {
                    if mode == configuration.renderMode {
                        Label(mode.rawValue, systemImage: "checkmark")
                    } else {
                        Text(mode.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: 0) {
                Text(configuration.renderMode.rawValue)
                    .font(.system(size: 20))
                    .foregroundColor(.black)
                Spacer(minLength: 8)
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.black)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color.white)
            )
        }
    }

    // MARK: - 开始按钮

    private var startButton: some View {
        Button(action: onStart) {
            Text("开始")
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 92)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(startGreen)
                )
        }
        .buttonStyle(.plain)
        .disabled(!configuration.isValid)
        .opacity(configuration.isValid ? 1.0 : 0.45)
    }
}

/// 白色胶囊输入框。
private struct PillField<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(.vertical, 14)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color.white)
            )
    }
}
