import SwiftUI

/// 安卓显示表面。
///
/// 这是设计稿里说的「第一层」——安卓系统的实时画面。
/// 链接引擎时由 `QemuEngineHostView` 轮询 QEMU 帧缓冲绘制；
/// 未链接时退化为纯黑（与设计稿第三、四张的表现一致）。
struct AndroidSurfaceView: View {
    var body: some View {
#if ENGINE_LINKED
        QemuEngineHostView()
#else
        Color.black
#endif
    }
}

/// 模拟器页。
///
/// 三层叠放，自下而上：
///   1. `AndroidSurfaceView` —— 安卓实时画面
///   2. 半透明黑遮罩 —— 设计稿要求的「第二层背景颜色为半透明黑色」
///   3. `FloatingControlsView` —— 悬浮控制窗（白色 50% 透明底）
struct EmulatorView: View {

    let engine: EmulatorEngine
    @Binding var controlsExpanded: Bool

    var body: some View {
        ZStack {
            AndroidSurfaceView()
                .ignoresSafeArea()

            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            FloatingControlsView(
                expanded: $controlsExpanded,
                onBack: { engine.sendKey(.back) },
                onHome: { engine.sendKey(.home) },
                onRecents: { engine.sendKey(.appSwitch) },
                onPower: { engine.sendKey(.power) },
                onVolumeUp: { engine.sendKey(.volumeUp) },
                onVolumeDown: { engine.sendKey(.volumeDown) }
            )
            .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
    }
}
