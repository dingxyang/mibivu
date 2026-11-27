import Foundation
import RecorderCore

enum Format {
    static func memory(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        let mib = Double(bytes) / 1_048_576
        if mib >= 1_024 { return String(format: "%.2f GiB", mib / 1_024) }
        return String(format: "%.1f MiB", mib)
    }

    static func cpu(_ percent: Double?) -> String {
        percent.map { String(format: "%.1f%%", $0) } ?? "—"
    }

    static func time(_ seconds: Double) -> String {
        let value = Int(max(0, seconds).rounded(.down))
        return String(format: "%02d:%02d", value / 60, value % 60)
    }

    static func role(_ role: ProcessRole) -> String {
        switch role {
        case .main: "主进程"
        case .helper: "辅助进程"
        case .webContent: "Web 内容"
        case .webNetwork: "Web 网络"
        case .webGPU: "Web GPU"
        }
    }

    static func attribution(_ source: Attribution) -> String {
        switch source {
        case .selectedApp: "所选 App"
        case .verifiedAncestor: "进程树"
        case .resourceCoalition: "资源组"
        case .recorder: "录制器"
        }
    }
}
