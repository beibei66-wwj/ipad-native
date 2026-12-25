import Foundation

enum GestureMode: String, CaseIterable, Identifiable {
    case scroll
    case drag
    case trackpad

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scroll: return "滚动"
        case .drag: return "拖动"
        case .trackpad: return "触控板"
        }
    }
}

extension GestureMode {
    static let storageKey = "com.dsh.phonecontrol.native.gestureMode"
}
