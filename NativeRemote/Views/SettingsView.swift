import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: RemoteSessionModel
    @Environment(\.dismiss) private var dismiss

    @State private var serverDraft: String
    @State private var fallbackDraft: String
    @State private var tokenDraft: String
    @State private var revealToken = false
    @State private var errorText: String?

    init(model: RemoteSessionModel) {
        self.model = model
        _serverDraft = State(initialValue: model.server)
        _fallbackDraft = State(initialValue: model.fallbackServer)
        _tokenDraft = State(initialValue: model.pairToken)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        "服务器地址",
                        text: $serverDraft,
                        prompt: Text("http://192.168.137.1:8791")
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .textContentType(.URL)

                    TextField(
                        "Wi‑Fi 备用地址（可留空）",
                        text: $fallbackDraft,
                        prompt: Text("http://192.168.1.108:8791")
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .textContentType(.URL)

                    Group {
                        if revealToken {
                            TextField("配对令牌 pairToken", text: $tokenDraft)
                        } else {
                            SecureField("配对令牌 pairToken", text: $tokenDraft)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .textContentType(.password)

                    Toggle("显示配对令牌", isOn: $revealToken)

                    Button("恢复默认服务器地址") {
                        serverDraft = RemoteSettings.defaultServer
                    }

                    Button("恢复默认 Wi‑Fi 备用地址") {
                        fallbackDraft = RemoteSettings.defaultFallbackServer
                    }
                } header: {
                    Text("电脑地址与配对")
                } footer: {
                    Text(
                        """
                        默认地址 http://192.168.137.1:8791 是电脑的 USB NCM 网桥地址。
                        pairToken 可在电脑端「掌上遥控」里复制；也可以直接粘贴带 ?k= 的配对链接，
                        保存时会自动提取令牌。
                        USB 主地址超时/断网（非 401）后会自动尝试上面的 Wi‑Fi 备用地址。
                        """
                    )
                }

                if let errorText = errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Picker(
                        "视频画质",
                        selection: Binding(
                            get: { model.videoQuality },
                            set: { model.setVideoQuality($0) }
                        )
                    ) {
                        ForEach(VideoQuality.allCases) { quality in
                            Text(quality.title)
                                .tag(quality)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(model.videoQuality.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("视频画质")
                } footer: {
                    Text(
                        """
                        当前桌面源是 1920×1080；1440p 是插值放大，不会增加真实细节。
                        1440p@60 的编码 CPU 负载约从 1 核涨到约 2 核。默认仍为 1080p 标准。
                        切换画质会立即重开视频流；自动重连与 Wi‑Fi 回退会保持当前选择。
                        """
                    )
                }

                Section {
                    Toggle(
                        "显示手柄按钮",
                        isOn: Binding(
                            get: { model.gamepadAvailable },
                            set: { model.setGamepadAvailable($0) }
                        )
                    )
                } header: {
                    Text("虚拟手柄")
                } footer: {
                    Text("开启后，「工具」面板里会出现「🎮 手柄」按钮。关闭开关或离开 App 会立即松开所有手柄按键。")
                }

                Section {
                    Button("保存并连接") {
                        save()
                    }
                    .disabled(!canSave)
                } footer: {
                    Text(
                        """
                        服务器地址与令牌只保存在本机 UserDefaults。
                        每个视频与输入请求都会带上 x-phone-control-pair 请求头；
                        当前版本的 /api/h264 与 /api/input 不接受 ?k= 查询参数做认证。
                        """
                    )
                }
            }
            .navigationTitle("连接设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                    .disabled(!model.isConfigured)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private var canSave: Bool {
        !serverDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        if let error = model.saveSettings(
            server: serverDraft,
            token: tokenDraft,
            fallbackServer: fallbackDraft
        ) {
            errorText = error
            return
        }
        errorText = nil
        dismiss()
    }
}
