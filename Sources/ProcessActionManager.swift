import Foundation
import AppKit
import Darwin

enum ProcessActionManager {
    static func activateApp(group: AppUsageGroup) {
        if let app = findRunningApp(for: group) {
            app.unhide()
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            return
        }
        if let bundleURL = group.appBundleURL {
            NSWorkspace.shared.openApplication(
                at: bundleURL,
                configuration: NSWorkspace.OpenConfiguration(),
                completionHandler: nil
            )
        }
    }

    @discardableResult
    static func gracefulQuit(group: AppUsageGroup) -> Bool {
        guard !group.isSystemProtected else { return false }

        if let app = findRunningApp(for: group) {
            return app.terminate()
        }

        // For CLI groups or helper-only bundles, send SIGTERM gently
        var anySignaled = false
        for pid in group.pids {
            if kill(pid, SIGTERM) == 0 {
                anySignaled = true
            }
        }
        return anySignaled
    }

    static func forceQuitWithConfirmation(group: AppUsageGroup, completion: ((Bool) -> Void)? = nil) {
        guard !group.isSystemProtected else {
            completion?(false)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认强制关闭「\(group.displayName)」？"
        let procDesc = group.processCount > 1 ? "（共 \(group.processCount) 个关联进程）" : "（PID \(group.primaryPID)）"
        alert.informativeText = "当前内存足迹 \(ByteFormatter.format(group.totalFootprintBytes))\(procDesc)。\n\n强制关闭会立即终止进程，未保存的文件将会丢失。建议优先使用“安全退出 (⌘Q)”或先切换去保存。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "确认强制关闭")

        if let forceBtn = alert.buttons.last {
            forceBtn.hasDestructiveAction = true
        }

        let response = alert.runModal()
        guard response == .alertSecondButtonReturn else {
            completion?(false)
            return
        }

        var killed = false
        if let app = findRunningApp(for: group) {
            killed = app.forceTerminate()
        }
        for pid in group.pids {
            if kill(pid, SIGKILL) == 0 {
                killed = true
            }
        }
        completion?(killed)
    }

    private static func findRunningApp(for group: AppUsageGroup) -> NSRunningApplication? {
        if let direct = NSRunningApplication(processIdentifier: group.primaryPID) {
            return direct
        }
        if let bid = group.bundleIdentifier {
            if let match = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                return match
            }
        }
        if let bundlePath = group.appBundleURL?.path {
            return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == bundlePath }
        }
        return nil
    }
}

enum LaunchAgentManager {
    static let label = "com.local.macresourceguard"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static func isEnabled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let fm = FileManager.default
        if enabled {
            let execPath = resolvedExecutablePath()
            let dict: [String: Any] = [
                "Label": label,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive",
                "StandardOutPath": "/tmp/macresourceguard.out.log",
                "StandardErrorPath": "/tmp/macresourceguard.err.log"
            ]
            do {
                let dir = plistURL.deletingLastPathComponent()
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try PropertyListSerialization.data(
                    fromPropertyList: dict,
                    format: .xml,
                    options: 0
                )
                try data.write(to: plistURL, options: .atomic)
                return true
            } catch {
                NSLog("MacResourceGuard: failed to write LaunchAgent: \(error.localizedDescription)")
                return false
            }
        } else {
            do {
                if fm.fileExists(atPath: plistURL.path) {
                    try fm.removeItem(at: plistURL)
                }
                return true
            } catch {
                NSLog("MacResourceGuard: failed to remove LaunchAgent: \(error.localizedDescription)")
                return false
            }
        }
    }

    private static func resolvedExecutablePath() -> String {
        let installed = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/MacResourceGuard.app/Contents/MacOS/MacResourceGuard").path
        if FileManager.default.isExecutableFile(atPath: installed) {
            return installed
        }
        return Bundle.main.executablePath ?? installed
    }
}
