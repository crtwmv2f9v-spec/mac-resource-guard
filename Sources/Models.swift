import Foundation

struct AppConfig: Codable, Equatable {
    var memoryAlertGB: Double = 4.0
    var memorySevereGB: Double = 8.0
    var memorySustainedSeconds: Int = 120

    var cpuAlertPercent: Double = 150.0
    var cpuSustainedSeconds: Int = 180

    var swapAlertGB: Double = 5.0
    var swapSustainedSeconds: Int = 120

    var pollIntervalSeconds: Double = 10.0
    var cooldownMinutes: Int = 30

    var groupByApplication: Bool = true
    var playSoundOnAlert: Bool = true
    var whitelist: [String] = []

    var memoryAlertBytes: UInt64 {
        UInt64(max(0.5, memoryAlertGB) * 1_073_741_824.0)
    }

    var memorySevereBytes: UInt64 {
        UInt64(max(memoryAlertGB + 1.0, memorySevereGB) * 1_073_741_824.0)
    }

    var swapAlertBytes: UInt64 {
        UInt64(max(1.0, swapAlertGB) * 1_073_741_824.0)
    }
}

final class ConfigStore {
    static let shared = ConfigStore()

    let appSupportDir: URL
    let configURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appSupportDir = base.appendingPathComponent("MacResourceGuard", isDirectory: true)
        configURL = appSupportDir.appendingPathComponent("config.json")
    }

    func load() -> AppConfig {
        guard FileManager.default.fileExists(atPath: configURL.path),
              let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            let defaults = AppConfig()
            save(defaults)
            return defaults
        }
        return decoded
    }

    func save(_ config: AppConfig) {
        do {
            try FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: configURL, options: .atomic)
        } catch {
            NSLog("MacResourceGuard: failed to save config: \(error.localizedDescription)")
        }
    }
}

struct ProcessSample {
    let pid: pid_t
    let name: String
    let groupKey: String
    let displayName: String
    let executablePath: String
    let bundleIdentifier: String?
    let appBundleURL: URL?
    let footprintBytes: UInt64
    let cpuPercent: Double
    let isGUIApp: Bool
    let isSystemProtected: Bool
}

struct AppUsageGroup {
    let groupKey: String
    let displayName: String
    let bundleIdentifier: String?
    let appBundleURL: URL?
    let pids: [pid_t]
    let primaryPID: pid_t
    let totalFootprintBytes: UInt64
    let maxSingleProcessBytes: UInt64
    let totalCPUPercent: Double
    let maxSingleCPUPercent: Double
    let processCount: Int
    let isGUIApp: Bool
    let isSystemProtected: Bool
    let samplePath: String
}

struct SystemMemorySummary {
    let totalRAMBytes: UInt64
    let usedRAMBytes: UInt64
    let compressedBytes: UInt64
    let wiredBytes: UInt64
    let swapTotalBytes: UInt64
    let swapUsedBytes: UInt64
    let usedPercent: Int
    let loadAvg1m: Double
    let cpuCoreCount: Int
    let timestamp: Date
}

struct MonitorSnapshot {
    let summary: SystemMemorySummary
    let groups: [AppUsageGroup]
    let topByMemory: [AppUsageGroup]
    let topByCPU: [AppUsageGroup]
}

enum AlertKind: String {
    case memory
    case cpu
    case swap
}

enum AlertSeverity: Int {
    case warning = 1
    case critical = 2
}

struct ResourceAlert {
    let id = UUID()
    let kind: AlertKind
    let severity: AlertSeverity
    let alertKey: String
    let groupKey: String
    let title: String
    let subtitle: String
    let detail: String
    let targetGroup: AppUsageGroup?
    let triggeredAt: Date
    let sustainedSeconds: Int
}

enum ByteFormatter {
    static func format(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 10.0 {
            return String(format: "%.1f GB", gb)
        } else if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 10.0 {
            return String(format: "%.0f MB", mb)
        }
        return String(format: "%.1f MB", mb)
    }

    static func formatShort(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 {
            return String(format: "%.1fG", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        return String(format: "%.0fM", mb)
    }

    static func formatDuration(_ seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds) 秒"
        }
        let mins = seconds / 60
        let secs = seconds % 60
        if secs == 0 {
            return "\(mins) 分钟"
        }
        return "\(mins) 分 \(secs) 秒"
    }
}
