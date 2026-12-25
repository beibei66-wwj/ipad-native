import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: RemoteSessionModel
    @Environment(\.dismiss) private var dismiss

    @State private var serverDraft: String
    @State private var tokenDraft: String
    @State private var revealToken = false
    @State private var errorText: String?

    init(model: RemoteSessionModel) {
        self.model = model
        _serverDraft = State(initialValue: model.server)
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
                } header: {
                    Text("电脑地址与配对")
                } footer: {
                    Text(
                        """
                        默认地址 http://192.168.137.1:8791 是电脑的 USB NCM 网桥地址。
                        pairToken 可在电脑端「掌上遥控」里复制；也可以直接粘贴带 ?k= 的配对链接，
                        保存时会自动提取令牌。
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
        if let error = model.saveSettings(server: serverDraft, token: tokenDraft) {
            errorText = error
            return
        }
        errorText = nil
        dismiss()
    }
}
