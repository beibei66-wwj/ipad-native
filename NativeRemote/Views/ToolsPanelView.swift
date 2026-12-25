import SwiftUI

struct ToolsPanelView: View {
    @ObservedObject var model: RemoteSessionModel
    let onOpenKeyboard: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showPauseConfirmation = false

    var body: some View {
        NavigationStack {
            Form {
                if model.isInputPaused {
                    Section {
                        Label(
                            model.inputPauseMessage ?? "输入已暂停；请回到电脑上的「掌上遥控」恢复。",
                            systemImage: "pause.circle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }
                }

                Section("键盘与文件") {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            onOpenKeyboard()
                        }
                    } label: {
                        Label("键盘与快捷键", systemImage: "keyboard")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    NavigationLink {
                        FileBrowserContent(model: model)
                    } label: {
                        Label("文件浏览与传输", systemImage: "folder")
                    }
                }

                Section("系统音频") {
                    Toggle(
                        "播放电脑系统声音",
                        isOn: Binding(
                            get: { model.isAudioEnabled },
                            set: { model.setAudioEnabled($0) }
                        )
                    )
                    .disabled(!model.isConfigured)

                    if model.isAudioEnabled {
                        Toggle(
                            "静音（仅本机）",
                            isOn: Binding(
                                get: { model.isAudioMuted },
                                set: { model.setAudioMuted($0) }
                            )
                        )
                    }

                    HStack(spacing: 8) {
                        Image(systemName: model.isAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .foregroundStyle(.secondary)
                        Text(model.audioStatusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Text("订阅期间电脑端会静音其默认输出；关闭音频、断开或进入后台约 1.5 秒后恢复电脑声音。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.gamepadAvailable {
                    Section("手柄") {
                        Button {
                            model.setGamepadVisible(true)
                            dismiss()
                        } label: {
                            Label("🎮 手柄", systemImage: "gamecontroller.fill")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .disabled(!model.isConfigured)

                        Text("打开手柄会收起其它工具条；关闭手柄、离开 App 或断线时会松开所有手柄按键。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("管理员输入") {
                    HStack(spacing: 8) {
                        Image(systemName: elevationIcon)
                            .foregroundStyle(elevationColor)
                        Text(elevationStatusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        model.requestElevation()
                    } label: {
                        Label("请求管理员输入", systemImage: "lock.open.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(
                        !model.isConfigured
                            || model.inputElevating
                            || model.inputElevated
                    )

                    Text("电脑会弹出 UAC；请直接在电脑上点「是」，手机端无法操作 UAC 安全桌面。启用后可操作任务管理器等管理员窗口。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("紧急暂停") {
                    Button(role: .destructive) {
                        showPauseConfirmation = true
                    } label: {
                        Label("紧急暂停操作", systemImage: "pause.circle.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(!model.isConfigured || model.isInputPaused)

                    Text("会暂停电脑端所有输入，手机只能观看；必须回到电脑上的「掌上遥控」恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
            .alert("紧急暂停操作？", isPresented: $showPauseConfirmation) {
                Button("取消", role: .cancel) {}
                Button("确认暂停", role: .destructive) {
                    model.emergencyStop()
                    dismiss()
                }
            } message: {
                Text("电脑端所有输入将被暂停，手机只能观看；请回到电脑上的「掌上遥控」恢复。")
            }
        }
    }

    private var elevationStatusText: String {
        if model.inputElevated {
            return "已启用 · 可操作任务管理器等管理员窗口"
        }
        if model.inputElevating {
            return "等待电脑上点 UAC「是」…"
        }
        if !model.inputElevationError.isEmpty {
            return "未启用 · \(model.inputElevationError)"
        }
        return "未启用 · 拖动/操作管理员窗口时需要先启用"
    }

    private var elevationIcon: String {
        if model.inputElevated { return "checkmark.shield.fill" }
        if model.inputElevating { return "hourglass" }
        if !model.inputElevationError.isEmpty { return "exclamationmark.triangle.fill" }
        return "lock.fill"
    }

    private var elevationColor: Color {
        if model.inputElevated { return .green }
        if model.inputElevating { return .orange }
        if !model.inputElevationError.isEmpty { return .red }
        return .secondary
    }
}
