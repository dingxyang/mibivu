import Foundation
import RecorderCore

enum Format {
    static func memory(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        let mib = Double(bytes) / 1_048_576
        if mib >= 1_024 { return String(format: "%.2f GiB", mib / 1_024) }
        return String(format: "%.1f MiB", mib)
    }

    static func diskSize(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        let value = Double(bytes)
        if value >= 1_000_000_000_000 {
            return String(format: "%.2f TB", value / 1_000_000_000_000)
        } else if value >= 1_000_000_000 {
            return String(format: "%.2f GB", value / 1_000_000_000)
        } else if value >= 1_000_000 {
            return String(format: "%.1f MB", value / 1_000_000)
        } else if value >= 1_000 {
            return String(format: "%.1f KB", value / 1_000)
        }
        return "\(bytes) B"
    }

    static func percent(_ ratio: Double) -> String {
        let clamped = min(1, max(0, ratio)) * 100
        if clamped > 0 && clamped < 0.1 { return "<0.1%" }
        return String(format: "%.1f%%", clamped)
    }

    static func shortDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func snapshotTime(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
            return "今天 \(formatter.string(from: date))"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "HH:mm"
            return "昨天 \(formatter.string(from: date))"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            formatter.dateFormat = "MM-dd HH:mm"
            return formatter.string(from: date)
        } else {
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: date)
        }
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
