import SwiftUI
import UIKit

// MARK: - Key layout models

private struct KeyboardKeySpec: Identifiable {
    let id: String
    let title: String
    let key: String
    let modifier: String?
    let weight: CGFloat

    /// Every non-modifier key repeats while held. Modifier keys only toggle
    /// their sticky state and therefore never repeat.
    var repeats: Bool { modifier == nil }

    init(
        _ id: String,
        _ title: String,
        _ key: String,
        _ weight: CGFloat = 1,
        modifier: String? = nil
    ) {
        self.id = id
        self.title = title
        self.key = key
        self.weight = weight
        self.modifier = modifier
    }
}

private struct KeyboardRowSpec: Identifiable {
    let id: String
    let keys: [KeyboardKeySpec]
}

private struct KeyboardShortcutItem: Identifiable {
    var id: String { "\(title)-\(key)-\(modifiers.joined(separator: ","))" }
    let title: String
    let shortcut: String
    let key: String
    let modifiers: [String]
}

private let keyboardRows: [KeyboardRowSpec] = [
    KeyboardRowSpec(id: "numberRow", keys: [
        KeyboardKeySpec("esc", "Esc", "Escape", 1.3),
        KeyboardKeySpec("k1", "1", "1"), KeyboardKeySpec("k2", "2", "2"),
        KeyboardKeySpec("k3", "3", "3"), KeyboardKeySpec("k4", "4", "4"),
        KeyboardKeySpec("k5", "5", "5"), KeyboardKeySpec("k6", "6", "6"),
        KeyboardKeySpec("k7", "7", "7"), KeyboardKeySpec("k8", "8", "8"),
        KeyboardKeySpec("k9", "9", "9"), KeyboardKeySpec("k0", "0", "0"),
        KeyboardKeySpec("minus", "-", "Minus"),
        KeyboardKeySpec("equal", "=", "Equal"),
        KeyboardKeySpec("backspace", "⌫", "Backspace", 1.8)
    ]),
    KeyboardRowSpec(id: "qwertyRow", keys: [
        KeyboardKeySpec("tab", "Tab", "Tab", 1.4),
        KeyboardKeySpec("q", "Q", "Q"), KeyboardKeySpec("w", "W", "W"),
        KeyboardKeySpec("e", "E", "E"), KeyboardKeySpec("r", "R", "R"),
        KeyboardKeySpec("t", "T", "T"), KeyboardKeySpec("y", "Y", "Y"),
        KeyboardKeySpec("u", "U", "U"), KeyboardKeySpec("i", "I", "I"),
        KeyboardKeySpec("o", "O", "O"), KeyboardKeySpec("p", "P", "P"),
        KeyboardKeySpec("bracketLeft", "[", "BracketLeft"),
        KeyboardKeySpec("bracketRight", "]", "BracketRight"),
        KeyboardKeySpec("backslash", "\\", "Backslash", 1.3)
    ]),
    KeyboardRowSpec(id: "homeRow", keys: [
        KeyboardKeySpec("caps", "Caps", "CapsLock", 1.8),
        KeyboardKeySpec("a", "A", "A"), KeyboardKeySpec("s", "S", "S"),
        KeyboardKeySpec("d", "D", "D"), KeyboardKeySpec("f", "F", "F"),
        KeyboardKeySpec("g", "G", "G"), KeyboardKeySpec("h", "H", "H"),
        KeyboardKeySpec("j", "J", "J"), KeyboardKeySpec("k", "K", "K"),
        KeyboardKeySpec("l", "L", "L"),
        KeyboardKeySpec("semicolon", ";", "Semicolon"),
        KeyboardKeySpec("quote", "'", "Quote"),
        KeyboardKeySpec("enter", "Enter", "Enter", 2.1)
    ]),
    KeyboardRowSpec(id: "shiftRow", keys: [
        KeyboardKeySpec("shiftL", "Shift", "", 2.0, modifier: "shift"),
        KeyboardKeySpec("z", "Z", "Z"), KeyboardKeySpec("x", "X", "X"),
        KeyboardKeySpec("c", "C", "C"), KeyboardKeySpec("v", "V", "V"),
        KeyboardKeySpec("b", "B", "B"), KeyboardKeySpec("n", "N", "N"),
        KeyboardKeySpec("m", "M", "M"),
        KeyboardKeySpec("comma", ",", "Comma"),
        KeyboardKeySpec("period", ".", "Period"),
        KeyboardKeySpec("slash", "/", "Slash"),
        KeyboardKeySpec("shiftR", "Shift", "", 2.0, modifier: "shift")
    ]),
    KeyboardRowSpec(id: "bottomRow", keys: [
        KeyboardKeySpec("ctrlL", "Ctrl", "", 1.45, modifier: "ctrl"),
        KeyboardKeySpec("win", "Win", "", 1.15, modifier: "win"),
        KeyboardKeySpec("altL", "Alt", "", 1.15, modifier: "alt"),
        KeyboardKeySpec("space", "空格", "Space", 5.6),
        KeyboardKeySpec("altR", "Alt", "", 1.15, modifier: "alt"),
        KeyboardKeySpec("ctrlR", "Ctrl", "", 1.45, modifier: "ctrl"),
        KeyboardKeySpec("left", "←", "ArrowLeft"),
        KeyboardKeySpec("up", "↑", "ArrowUp"),
        KeyboardKeySpec("down", "↓", "ArrowDown"),
        KeyboardKeySpec("right", "→", "ArrowRight")
    ])
]

private let keyboardShortcutItems: [KeyboardShortcutItem] = [
    KeyboardShortcutItem(title: "复制", shortcut: "Ctrl C", key: "C", modifiers: ["ctrl"]),
    KeyboardShortcutItem(title: "粘贴", shortcut: "Ctrl V", key: "V", modifiers: ["ctrl"]),
    KeyboardShortcutItem(title: "剪切", shortcut: "Ctrl X", key: "X", modifiers: ["ctrl"]),
    KeyboardShortcutItem(title: "撤销", shortcut: "Ctrl Z", key: "Z", modifiers: ["ctrl"]),
    KeyboardShortcutItem(title: "全选", shortcut: "Ctrl A", key: "A", modifiers: ["ctrl"]),
    KeyboardShortcutItem(title: "查找", shortcut: "Ctrl F", key: "F", modifiers: ["ctrl"]),
    KeyboardShortcutItem(title: "切换窗口", shortcut: "Alt Tab", key: "Tab", modifiers: ["alt"]),
    KeyboardShortcutItem(title: "显示桌面", shortcut: "Win D", key: "D", modifiers: ["win"]),
    KeyboardShortcutItem(title: "文件资源管理器", shortcut: "Win E", key: "E", modifiers: ["win"]),
    KeyboardShortcutItem(title: "任务管理器", shortcut: "Ctrl Shift Esc", key: "Escape", modifiers: ["ctrl", "shift"]),
    KeyboardShortcutItem(title: "锁定电脑", shortcut: "Win L", key: "L", modifiers: ["win"]),
    KeyboardShortcutItem(title: "运行窗口", shortcut: "Win R", key: "R", modifiers: ["win"])
]

// MARK: - Full PC-style keyboard

/// Bottom-docked PC-style keyboard. Each key sends immediately on touch-down.
/// Holding a non-modifier key repeats it after 0.40 s every 35 ms while keeping
/// the sticky modifiers captured at touch-down for the whole hold.
struct ComputerKeyboardView: View {
    @ObservedObject var model: RemoteSessionModel
    let onClose: () -> Void
    let onOpenTextInput: () -> Void

    @State private var stickyModifiers: Set<String> = []

    private let keyHeight: CGFloat = 41
    private let keySpacing: CGFloat = 4

    var body: some View {
        VStack(spacing: 6) {
            header
            shortcutsRow
            ForEach(keyboardRows) { row in
                keyboardRow(row)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.80))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 1)
        }
        .onChange(of: model.canSendInput) { _, enabled in
            if !enabled {
                stickyModifiers.removeAll()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Capsule()
                .fill(Color.white.opacity(0.32))
                .frame(width: 30, height: 4)
            Text("电脑键盘")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
            Spacer(minLength: 4)

            keyCap(
                for: KeyboardKeySpec("deleteKey", "Del", "Delete"),
                height: 30
            )
            .frame(width: 52)

            Button {
                onOpenTextInput()
            } label: {
                Label("文字输入", systemImage: "text.cursor")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                onClose()
            } label: {
                Label("收起", systemImage: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
    }

    private var shortcutsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(keyboardShortcutItems) { item in
                    Button {
                        _ = model.sendKey(item.key, modifiers: item.modifiers)
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.title)
                                .font(.caption.weight(.semibold))
                            Text(item.shortcut)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.62))
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canSendInput)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 30)
    }

    private func keyboardRow(_ row: KeyboardRowSpec) -> some View {
        GeometryReader { proxy in
            let totalWeight = row.keys.reduce(CGFloat(0)) { $0 + $1.weight }
            let available = max(
                0,
                proxy.size.width - keySpacing * CGFloat(max(0, row.keys.count - 1))
            )
            HStack(spacing: keySpacing) {
                ForEach(row.keys) { key in
                    keyCap(for: key, height: keyHeight)
                        .frame(width: available * key.weight / max(totalWeight, 0.001))
                }
            }
        }
        .frame(height: keyHeight)
    }

    private func keyCap(for spec: KeyboardKeySpec, height: CGFloat) -> some View {
        let active = spec.modifier.map { stickyModifiers.contains($0) } ?? false
        return KeyboardKeyCap(
            title: spec.title,
            isActive: active,
            height: height,
            makeRepeat: {
                self.makeRepeatAction(for: spec)
            },
            onRelease: {}
        )
    }

    /// Called on touch-down. Sends the first key immediately, clears sticky
    /// modifiers, then returns a repeat closure carrying the same modifiers.
    private func makeRepeatAction(for spec: KeyboardKeySpec) -> (() -> Void)? {
        if let modifier = spec.modifier {
            toggleModifier(modifier)
            return nil
        }

        let modifiers = orderedStickyModifiers
        guard model.sendKey(spec.key, modifiers: modifiers) else { return nil }
        if !modifiers.isEmpty {
            stickyModifiers.removeAll()
        }
        guard spec.repeats else { return nil }

        let repeatModel = model
        let repeatKey = spec.key
        let repeatModifiers = modifiers
        return {
            guard repeatModel.canSendInput else { return }
            _ = repeatModel.sendKey(repeatKey, modifiers: repeatModifiers)
        }
    }

    private var orderedStickyModifiers: [String] {
        ["ctrl", "alt", "shift", "win"].filter { stickyModifiers.contains($0) }
    }

    private func toggleModifier(_ modifier: String) {
        if stickyModifiers.contains(modifier) {
            stickyModifiers.remove(modifier)
        } else {
            stickyModifiers.insert(modifier)
        }
    }
}

// MARK: - Key cap with true touch-down + auto repeat

private struct KeyboardKeyCap: View {
    let title: String
    let isActive: Bool
    let height: CGFloat
    let makeRepeat: () -> (() -> Void)?
    let onRelease: () -> Void

    @State private var isPressed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(backgroundColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.7)
                )

            Text(title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.horizontal, 3)
                .allowsHitTesting(false)

            // Last in the ZStack = topmost: receives the actual touches.
            KeyboardKeyPressView(
                makeRepeat: {
                    isPressed = true
                    return makeRepeat()
                },
                onRelease: {
                    isPressed = false
                    onRelease()
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
    }

    private var backgroundColor: Color {
        if isPressed {
            return Color.white.opacity(0.42)
        }
        if isActive {
            return Color.accentColor.opacity(0.85)
        }
        return Color.white.opacity(0.16)
    }
}

private struct KeyboardKeyPressView: UIViewRepresentable {
    let makeRepeat: () -> (() -> Void)?
    let onRelease: () -> Void

    func makeUIView(context: Context) -> KeyboardKeyUIView {
        let view = KeyboardKeyUIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.makeRepeat = makeRepeat
        view.onRelease = onRelease
        return view
    }

    func updateUIView(_ uiView: KeyboardKeyUIView, context: Context) {
        uiView.makeRepeat = makeRepeat
        uiView.onRelease = onRelease
    }
}

/// UIView that sends on touch-down and owns the one repeat timer for this key.
/// Removing the view (keyboard hidden / sheet / background) calls `willMove`
/// and invalidates the timer immediately.
private final class KeyboardKeyUIView: UIView {
    var makeRepeat: (() -> (() -> Void)?)?
    var onRelease: (() -> Void)?

    private var activeTouch: UITouch?
    private var repeatAction: (() -> Void)?
    private var repeatTimer: Timer?

    private let initialDelay: TimeInterval = 0.40
    private let repeatInterval: TimeInterval = 0.035

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        repeatAction = makeRepeat?()

        guard repeatAction != nil else { return }
        let delayTimer = Timer(timeInterval: initialDelay, repeats: false) { [weak self] _ in
            self?.beginFastRepeat()
        }
        RunLoop.main.add(delayTimer, forMode: .common)
        repeatTimer = delayTimer
    }

    private func beginFastRepeat() {
        guard activeTouch != nil, repeatAction != nil else {
            finishPress()
            return
        }
        repeatTimer?.invalidate()
        let timer = Timer(timeInterval: repeatInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard self.activeTouch != nil else {
                self.finishPress()
                return
            }
            self.repeatAction?()
        }
        RunLoop.main.add(timer, forMode: .common)
        repeatTimer = timer
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        finishPress()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        finishPress()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            finishPress()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            finishPress()
        }
    }

    override func removeFromSuperview() {
        finishPress()
        super.removeFromSuperview()
    }

    private func finishPress() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        let wasActive = activeTouch != nil
        activeTouch = nil
        repeatAction = nil
        if wasActive {
            onRelease?()
        }
    }
}

// MARK: - Streaming UITextField (IME-aware)

struct TextInputSheet: View {
    @ObservedObject var model: RemoteSessionModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("直接在下方输入，拼音候选等未提交文字不会发到电脑。每次候选提交/文字变更后，新提交的文字会立刻作为 text 发送；Return 发送 Enter。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                StreamingTextFieldView(model: model)
                    .frame(height: 48)
                    .padding(.horizontal, 12)
                    .background(
                        Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.secondary.opacity(0.32), lineWidth: 1)
                    )

                Label("已提交文字自动发送，无需再点「发送」", systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(20)
            .navigationTitle("文字输入")
            .navigationBarTitleDisplayMode(.inline)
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

struct StreamingTextFieldView: UIViewRepresentable {
    let model: RemoteSessionModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.keyboardAppearance = .dark
        field.returnKeyType = .send
        field.textColor = .white
        field.tintColor = .white
        field.font = .systemFont(ofSize: 18)
        field.backgroundColor = .clear
        field.borderStyle = .none
        field.clearButtonMode = .never
        field.textContentType = nil
        field.attributedPlaceholder = NSAttributedString(
            string: "点这里输入文字（中文 / 英文 / 换行）",
            attributes: [
                .foregroundColor: UIColor.white.withAlphaComponent(0.45)
            ]
        )
        // The sheet is specifically the text-entry mode, so open the system
        // keyboard immediately.
        DispatchQueue.main.async {
            field.becomeFirstResponder()
        }
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.model = model
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var model: RemoteSessionModel?
        private var lastSentText = ""

        init(model: RemoteSessionModel) {
            self.model = model
        }

        @objc func editingChanged(_ field: UITextField) {
            // Do not send pinyin / marked composition text.
            guard field.markedTextRange == nil else { return }
            processCommittedText(in: field)
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if textField.markedTextRange == nil {
                processCommittedText(in: textField)
                _ = model?.sendKey("Enter")
            }
            // Keep focus so the user can continue typing into the PC.
            return false
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if textField.markedTextRange == nil {
                processCommittedText(in: textField)
            }
        }

        /// Sends only the newly committed suffix as `type:"text"`. If the user
        /// deletes committed characters with the iOS keyboard, the matching
        /// number of Backspace key actions is sent instead.
        private func processCommittedText(in field: UITextField) {
            guard let model = model else { return }
            let current = field.text ?? ""
            guard current != lastSentText else { return }

            let oldCharacters = Array(lastSentText)
            let newCharacters = Array(current)
            var prefixLength = 0
            while prefixLength < oldCharacters.count,
                  prefixLength < newCharacters.count,
                  oldCharacters[prefixLength] == newCharacters[prefixLength] {
                prefixLength += 1
            }

            let removedCount = oldCharacters.count - prefixLength
            if removedCount > 0 {
                for _ in 0..<removedCount {
                    _ = model.sendKey("Backspace")
                }
            }

            if prefixLength < newCharacters.count {
                let added = String(newCharacters[prefixLength...])
                _ = model.sendText(added)
            }
            lastSentText = current
        }
    }
}
