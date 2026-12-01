import LatticeOrchestrator
import SwiftUI

struct OnboardingView: View {
    let controller: TilingController
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.split.2x2.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.tint)

                VStack(alignment: .leading, spacing: 4) {
                    Text("欢迎使用 Lattice")
                        .font(.title2.weight(.semibold))
                    Text("开源原生 macOS 窗口平铺管理器")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("需要“辅助功能”权限")
                    .font(.headline)

                Text("Lattice 仅使用 macOS 公开的 Accessibility API 来读取并调整窗口位置，不涉及任何私有接口或网络遥测。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("如果在系统设置列表里找不到 Lattice：可点“打开系统设置”后，再点“在访达中显示 App”，将 Lattice.app 直接拖入辅助功能列表（或点列表左下角 + 选择）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(controller.permissionManager.isTrusted ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(controller.permissionManager.isTrusted ? "已获得辅助功能权限，可以开始平铺" : "等待授权中…")
                        .font(.callout.weight(.medium))
                }

                Text(controller.permissionManager.appBundleURL.path)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if let hint = controller.permissionManager.statusHint, !controller.permissionManager.isTrusted {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
                if !controller.permissionManager.isTrusted {
                    Button("授权并打开系统设置") {
                        controller.permissionManager.requestAccess()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("在访达中显示 App") {
                        controller.permissionManager.revealAppInFinder()
                    }
                    .buttonStyle(.bordered)

                    Button("立即检查") {
                        controller.permissionManager.refresh()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if controller.permissionManager.isTrusted {
                    Button("开始使用 Lattice") {
                        controller.retileAll()
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("稍后再说") {
                        onClose()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}
