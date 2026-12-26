import Foundation

/// H.264 quality profiles exposed by the PC server's `/api/h264?q=`.
/// Raw values are the exact query values; `high` (1600×900) is deliberately
/// not offered in the native UI.
enum VideoQuality: String, CaseIterable, Identifiable {
    case standard = "max"
    case ultra = "ultra"
    case smooth = "lite"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "1080p 标准"
        case .ultra: return "1440p 超清"
        case .smooth: return "720p 流畅"
        }
    }

    var detail: String {
        switch self {
        case .standard:
            return "1920×1080 @ 60fps · 默认"
        case .ultra:
            return "2560×1440 @ 60fps · 插值放大"
        case .smooth:
            return "1280×720 @ 60fps · 更省电脑"
        }
    }
}

extension VideoQuality {
    static let storageKey = "com.dsh.phonecontrol.native.videoQuality"
}
