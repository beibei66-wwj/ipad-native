import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// File panel content. It is shown as a NavigationLink destination inside the
/// Tools sheet, so it does not create its own NavigationStack.
struct FileBrowserContent: View {
    @ObservedObject var model: RemoteSessionModel

    @State private var currentPath = ""
    @State private var entries: [RemoteFileEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var uploadInProgress = false
    @State private var downloadInProgressName: String?
    @State private var showImporter = false
    @State private var shareItem: ShareItem?
    @State private var loadGeneration = 0

    var body: some View {
        List {
            Section {
                if isLoading && entries.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取文件夹…")
                            .foregroundStyle(.secondary)
                    }
                } else if let errorMessage = errorMessage {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button("重新加载") {
                            loadCurrentDirectory()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                } else if entries.isEmpty {
                    Label("此文件夹为空", systemImage: "folder")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sortedEntries) { entry in
                        Button {
                            open(entry)
                        } label: {
                            row(for: entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text(currentPath.isEmpty ? "共享根目录" : currentPath)
                    .textCase(nil)
            } footer: {
                if let statusMessage = statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("文件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    goUp()
                } label: {
                    Image(systemName: "arrow.up")
                }
                .accessibilityLabel("上一级")
                .disabled(currentPath.isEmpty || isLoading)

                Button {
                    loadCurrentDirectory()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新")
                .disabled(isLoading)

                Button {
                    showImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("上传文件")
                .disabled(uploadInProgress || downloadInProgressName != nil)
            }
        }
        .onAppear {
            loadCurrentDirectory()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    upload(url)
                }
            case .failure(let error):
                statusMessage = "无法选择文件：\(error.localizedDescription)"
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheetView(fileURL: item.url)
        }
    }

    private var sortedEntries: [RemoteFileEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    @ViewBuilder
    private func row(for entry: RemoteFileEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                .font(.title3)
                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.body)
                    .lineLimit(2)
                if !entry.isDirectory {
                    Text(ByteCountFormatter.string(
                        fromByteCount: entry.byteSize,
                        countStyle: .file
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if entry.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            } else if downloadInProgressName == entry.name {
                ProgressView()
            } else {
                Image(systemName: "arrow.down.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    private func open(_ entry: RemoteFileEntry) {
        if entry.isDirectory {
            currentPath = joinPath(currentPath, entry.name)
            entries = []
            loadCurrentDirectory()
        } else {
            download(entry)
        }
    }

    private func goUp() {
        guard !currentPath.isEmpty else { return }
        currentPath = parentPath(currentPath)
        entries = []
        loadCurrentDirectory()
    }

    private func joinPath(_ directory: String, _ name: String) -> String {
        if directory.isEmpty { return name }
        if directory.hasSuffix("/") { return directory + name }
        return directory + "/" + name
    }

    private func parentPath(_ path: String) -> String {
        guard let index = path.lastIndex(of: "/") else { return "" }
        return String(path[..<index])
    }

    private func loadCurrentDirectory() {
        guard let endpoint = model.fileServiceEndpoint else {
            errorMessage = "尚未配置电脑地址。"
            isLoading = false
            return
        }
        let path = currentPath
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil

        model.fileService.listFiles(endpoint: endpoint, path: path) { result in
            guard generation == loadGeneration else { return }
            isLoading = false
            switch result {
            case .success(let loaded):
                entries = loaded
                errorMessage = nil
            case .failure(let error):
                entries = []
                errorMessage = error.message
                if case .unauthorized = error {
                    model.handleToolUnauthorized(error.message)
                }
            }
        }
    }

    private func download(_ entry: RemoteFileEntry) {
        guard downloadInProgressName == nil, !uploadInProgress else { return }
        guard let endpoint = model.fileServiceEndpoint else {
            statusMessage = "尚未配置电脑地址。"
            return
        }
        let path = joinPath(currentPath, entry.name)
        downloadInProgressName = entry.name
        statusMessage = "正在下载：\(entry.name)…"

        model.fileService.download(
            endpoint: endpoint,
            path: path,
            suggestedName: entry.name
        ) { result in
            downloadInProgressName = nil
            switch result {
            case .success(let url):
                statusMessage = "已下载：\(entry.name)"
                shareItem = ShareItem(url: url)
            case .failure(let error):
                statusMessage = "下载失败：\(error.message)"
                if case .unauthorized = error {
                    model.handleToolUnauthorized(error.message)
                }
            }
        }
    }

    private func upload(_ url: URL) {
        guard !uploadInProgress, downloadInProgressName == nil else { return }
        guard let endpoint = model.fileServiceEndpoint else {
            statusMessage = "尚未配置电脑地址。"
            return
        }
        let directory = currentPath
        uploadInProgress = true
        statusMessage = "正在上传：\(url.lastPathComponent)…"

        model.fileService.upload(
            endpoint: endpoint,
            directoryPath: directory,
            fileURL: url
        ) { result in
            uploadInProgress = false
            switch result {
            case .success(let name):
                statusMessage = "上传成功：\(name)"
                loadCurrentDirectory()
            case .failure(let error):
                statusMessage = "上传失败：\(error.message)"
                if case .unauthorized = error {
                    model.handleToolUnauthorized(error.message)
                }
            }
        }
    }
}

private struct ShareSheetView: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(
            activityItems: [fileURL],
            applicationActivities: nil
        )
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        // No updates needed.
    }
}
