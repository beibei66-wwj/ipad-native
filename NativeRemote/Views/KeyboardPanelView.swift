import SwiftUI

private struct KeyboardKeyItem: Identifiable {
    var id: String { key }
    let title: String
    let key: String
}

private struct KeyboardComboItem: Identifiable {
    var id: String { "\(title)-\(key)-\(modifiers.joined(separator: ","))" }
    let title: String
    let shortcut: String
    let key: String
    let modifiers: [String]
}

private let keyboardKeyItems: [KeyboardKeyItem] = [
    KeyboardKeyItem(title: "Esc", key: "Escape"),
    KeyboardKeyItem(title: "Tab", key: "Tab"),
    KeyboardKeyItem(title: "Enter", key: "Enter"),
    KeyboardKeyItem(title: "⌫", key: "Backspace"),
    KeyboardKeyItem(title: "Del", key: "Delete"),
    KeyboardKeyItem(title: "空格", key: "Space"),
    KeyboardKeyItem(title: "↑", key: "ArrowUp"),
    KeyboardKeyItem(title: "↓", key: "ArrowDown"),
    KeyboardKeyItem(title: "←", key: "ArrowLeft"),
    KeyboardKeyItem(title: "→", key: "ArrowRight"),
    KeyboardKeyItem(title: "Home", key: "Home"),
    KeyboardKeyItem(title: "End", key: "End"),
    KeyboardKeyItem(title: "PgUp", key: "PageUp"),
    KeyboardKeyItem(title: "PgDn", key: "PageDown")
]

private let keyboardComboItems: [KeyboardComboItem] = [
    KeyboardComboItem(title: "复制", shortcut: "Ctrl C", key: "C", modifiers: ["ctrl"]),
    KeyboardComboItem(title: "粘贴", shortcut: "Ctrl V", key: "V", modifiers: ["ctrl"]),
    KeyboardComboItem(title: "剪切", shortcut: "Ctrl X", key: "X", modifiers: ["ctrl"]),
    KeyboardComboItem(title: "撤销", shortcut: "Ctrl Z", key: "Z", modifiers: ["ctrl"]),
    KeyboardComboItem(title: "全选", shortcut: "Ctrl A", key: "A", modifiers: ["ctrl"]),
    KeyboardComboItem(title: "查找", shortcut: "Ctrl F", key: "F", modifiers: ["ctrl"]),
    KeyboardComboItem(title: "切换窗口", shortcut: "Alt Tab", key: "Tab", modifiers: ["alt"]),
    KeyboardComboItem(title: "显示桌面", shortcut: "Win D", key: "D", modifiers: ["win"]),
    KeyboardComboItem(title: "文件资源管理器", shortcut: "Win E", key: "E", modifiers: ["win"]),
    KeyboardComboItem(title: "任务管理器", shortcut: "Ctrl Shift Esc", key: "Escape", modifiers: ["ctrl", "shift"]),
    KeyboardComboItem(title: "锁定电脑", shortcut: "Win L", key: "L", modifiers: ["win"]),
    KeyboardComboItem(title: "运行窗口", shortcut: "Win R", key: "R", modifiers: ["win"])
]

struct KeyboardPanelView: View {
    @ObservedObject var model: RemoteSessionModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            KeyboardPanelContent(model: model)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") {
                            dismiss()
                        }
                    }
                }
        }
    }
}

/// Shared content used both by the top-bar keyboard sheet and by the
/// NavigationLink inside the Tools sheet.
struct KeyboardPanelContent: View {
    @ObservedObject var model: RemoteSessionModel
    @State private var textDraft = ""

    private let keyColumns = Array(
        repeating: GridItem(.flexible(), spacing: 8),
        count: 4
    )
    private let comboColumns = [
        GridItem(.adaptive(minimum: 160), spacing: 8)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !model.canSendInput {
                    Label(
                        inputNoticeText,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("文本输入")
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $textDraft)
                            .font(.body)
                            .frame(minHeight: 105, maxHeight: 135)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                            )
                        if textDraft.isEmpty {
                            Text("输入要发送到电脑的文字（支持中文与换行）")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    HStack {
                        Text("\(textDraft.count)/1000 字符")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            if model.sendText(textDraft) {
                                textDraft = ""
                            }
                        } label: {
                            Label("发送文本", systemImage: "paperplane.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(textDraft.isEmpty || !model.canSendInput)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("按键")
                    LazyVGrid(columns: keyColumns, spacing: 8) {
                        ForEach(keyboardKeyItems) { item in
                            Button {
                                _ = model.sendKey(item.key)
                            } label: {
                                Text(item.title)
                                    .font(.callout.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!model.canSendInput)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("常用组合")
                    LazyVGrid(columns: comboColumns, spacing: 8) {
                        ForEach(keyboardComboItems) { item in
                            Button {
                                _ = model.sendKey(item.key, modifiers: item.modifiers)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.callout.weight(.semibold))
                                    Text(item.shortcut)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!model.canSendInput)
                        }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("键盘与快捷键")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: textDraft) { _, newValue in
            if newValue.count > 1000 {
                textDraft = String(newValue.prefix(1000))
            }
        }
    }

    @ViewBuilder
    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.headline)
    }

    private var inputNoticeText: String {
        if model.isInputPaused {
            return "输入已暂停：请回到电脑上的「掌上遥控」恢复。"
        }
        return "当前没有可发送的画面（正在连接或重连）。"
    }
}
