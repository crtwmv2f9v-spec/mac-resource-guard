import Foundation
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, AlertCardDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()

    private let monitor = SystemMonitor()
    private let alertEngine = AlertEngine()
    private let alertPanelManager = AlertPanelManager()
    private let monitorQueue = DispatchQueue(label: "com.local.macresourceguard.monitor", qos: .utility)

    private var config: AppConfig = ConfigStore.shared.load()
    private var latestSnapshot: MonitorSnapshot?
    private var pollTimer: Timer?
    private var alertsPausedUntil: Date?
    private var preferencesController: PreferencesWindowController?

    private var activeMenuGroups: [String: AppUsageGroup] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        alertPanelManager.delegate = self

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusMenu.delegate = self
        statusItem.menu = statusMenu

        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.title = " ..."
            button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: "MacResourceGuard")
        }

        // First sample primes CPU deltas; second sample 1.5s later gets accurate CPU%
        triggerSample(evaluateAlerts: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.triggerSample(evaluateAlerts: true)
            self?.restartTimer()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
        alertPanelManager.dismissAll()
    }

    private func restartTimer() {
        pollTimer?.invalidate()
        let interval = max(3.0, config.pollIntervalSeconds)
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.triggerSample(evaluateAlerts: true)
        }
        RunLoop.main.add(pollTimer!, forMode: .common)
    }

    private func triggerSample(evaluateAlerts: Bool) {
        let currentConfig = self.config
        monitorQueue.async { [weak self] in
            guard let self = self else { return }
            let snapshot = self.monitor.collectSnapshot(groupByApplication: currentConfig.groupByApplication)

            DispatchQueue.main.async {
                self.latestSnapshot = snapshot
                self.updateStatusBarTitle(snapshot: snapshot, config: currentConfig)

                if evaluateAlerts && !self.isAlertsPaused() {
                    let alerts = self.alertEngine.evaluate(snapshot: snapshot, config: currentConfig)
                    for alert in alerts.prefix(2) {
                        self.alertPanelManager.present(alert: alert, playSound: currentConfig.playSoundOnAlert)
                    }
                }
            }
        }
    }

    private func isAlertsPaused() -> Bool {
        guard let until = alertsPausedUntil else { return false }
        if until <= Date() {
            alertsPausedUntil = nil
            return false
        }
        return true
    }

    private func updateStatusBarTitle(snapshot: MonitorSnapshot, config: AppConfig) {
        guard let button = statusItem.button else { return }
        let whitelistSet = Set(config.whitelist.map { $0.lowercased() })

        let topOffenderMem = snapshot.topByMemory.first {
            !$0.isSystemProtected
                && !whitelistSet.contains($0.displayName.lowercased())
                && $0.totalFootprintBytes >= config.memoryAlertBytes
        }

        let topOffenderCPU = snapshot.topByCPU.first {
            !$0.isSystemProtected
                && !whitelistSet.contains($0.displayName.lowercased())
                && max($0.totalCPUPercent, $0.maxSingleCPUPercent) >= config.cpuAlertPercent
        }

        let swapHigh = snapshot.summary.swapUsedBytes >= config.swapAlertBytes
        let pausedTag = isAlertsPaused() ? " (静默)" : ""

        if let memApp = topOffenderMem {
            let severe = memApp.totalFootprintBytes >= config.memorySevereBytes
            let tint: NSColor = severe ? .systemRed : .systemOrange
            let iconName = severe ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill"
            setStatusButton(
                button,
                symbol: iconName,
                tint: tint,
                text: " \(truncate(memApp.displayName, maxLen: 10)) \(ByteFormatter.formatShort(memApp.totalFootprintBytes))\(pausedTag)"
            )
        } else if let cpuApp = topOffenderCPU {
            let cpuVal = max(cpuApp.totalCPUPercent, cpuApp.maxSingleCPUPercent)
            setStatusButton(
                button,
                symbol: "flame.fill",
                tint: .systemOrange,
                text: " \(truncate(cpuApp.displayName, maxLen: 10)) \(Int(cpuVal))%\(pausedTag)"
            )
        } else if swapHigh {
            setStatusButton(
                button,
                symbol: "exclamationmark.triangle.fill",
                tint: .systemOrange,
                text: " Swap \(ByteFormatter.formatShort(snapshot.summary.swapUsedBytes))\(pausedTag)"
            )
        } else {
            let ramPct = snapshot.summary.usedPercent
            let tint: NSColor? = ramPct >= 85 ? .systemOrange : nil
            setStatusButton(
                button,
                symbol: "gauge.with.dots.needle.33percent",
                tint: tint,
                text: " \(ramPct)%\(pausedTag)"
            )
        }
    }

    private func setStatusButton(_ button: NSStatusBarButton, symbol: String, tint: NSColor?, text: String) {
        if let baseImg = NSImage(systemSymbolName: symbol, accessibilityDescription: "MacResourceGuard") {
            if let tint = tint {
                let cfg = NSImage.SymbolConfiguration(paletteColors: [tint])
                let tinted = baseImg.withSymbolConfiguration(cfg) ?? baseImg
                tinted.isTemplate = false
                button.image = tinted
            } else {
                baseImg.isTemplate = true
                button.image = baseImg
            }
        }
        button.title = text
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        activeMenuGroups.removeAll()

        guard let snap = latestSnapshot else {
            menu.addItem(withTitle: "正在采样系统状态…", action: nil, keyEquivalent: "")
            addFooterItems(to: menu)
            return
        }

        let s = snap.summary
        let timeStr = DateFormatter.localizedString(from: s.timestamp, dateStyle: .none, timeStyle: .medium)

        // Header summary
        let headerTitle = "内存 \(ByteFormatter.format(s.usedRAMBytes)) / \(ByteFormatter.format(s.totalRAMBytes)) (\(s.usedPercent)%)"
        let h1 = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        h1.isEnabled = false
        menu.addItem(h1)

        let detailTitle = String(
            format: "压缩 %@ · Swap %@ / %@ · 负载 %.1f (%d核) · %@",
            ByteFormatter.format(s.compressedBytes),
            ByteFormatter.format(s.swapUsedBytes),
            ByteFormatter.format(s.swapTotalBytes),
            s.loadAvg1m,
            s.cpuCoreCount,
            timeStr
        )
        let h2 = NSMenuItem(title: detailTitle, action: nil, keyEquivalent: "")
        h2.isEnabled = false
        menu.addItem(h2)

        menu.addItem(.separator())

        // Top memory section
        let memSecTitle = String(format: "内存真实足迹 Top 8（提醒阈值 ≥ %.1f GB）", config.memoryAlertGB)
        let memHeader = NSMenuItem(title: memSecTitle, action: nil, keyEquivalent: "")
        memHeader.isEnabled = false
        menu.addItem(memHeader)

        let whitelistSet = Set(config.whitelist.map { $0.lowercased() })
        let topMem = snap.topByMemory.prefix(8)
        for group in topMem {
            activeMenuGroups[group.groupKey] = group
            menu.addItem(buildGroupMenuItem(group: group, mode: .memory, whitelistSet: whitelistSet))
        }

        menu.addItem(.separator())

        // Top CPU section
        let cpuSecTitle = String(format: "CPU 活跃进程 Top 5（提醒阈值 ≥ %.0f%%）", config.cpuAlertPercent)
        let cpuHeader = NSMenuItem(title: cpuSecTitle, action: nil, keyEquivalent: "")
        cpuHeader.isEnabled = false
        menu.addItem(cpuHeader)

        let activeCPU = snap.topByCPU.filter { $0.totalCPUPercent >= 3.0 }.prefix(5)
        if activeCPU.isEmpty {
            let idleItem = NSMenuItem(title: "  当前无高 CPU 占用程序", action: nil, keyEquivalent: "")
            idleItem.isEnabled = false
            menu.addItem(idleItem)
        } else {
            for group in activeCPU {
                activeMenuGroups[group.groupKey] = group
                menu.addItem(buildGroupMenuItem(group: group, mode: .cpu, whitelistSet: whitelistSet))
            }
        }

        menu.addItem(.separator())
        addFooterItems(to: menu)
    }

    private enum DisplayMode { case memory, cpu }

    private func buildGroupMenuItem(
        group: AppUsageGroup,
        mode: DisplayMode,
        whitelistSet: Set<String>
    ) -> NSMenuItem {
        let isWhitelisted = whitelistSet.contains(group.displayName.lowercased())
        let memOver = !group.isSystemProtected && !isWhitelisted && group.totalFootprintBytes >= config.memoryAlertBytes
        let cpuOver = !group.isSystemProtected && !isWhitelisted && max(group.totalCPUPercent, group.maxSingleCPUPercent) >= config.cpuAlertPercent

        var badge = "  "
        if group.isSystemProtected {
            badge = "🔒 "
        } else if memOver || cpuOver {
            badge = "⚠️ "
        } else if isWhitelisted {
            badge = "🔕 "
        }

        let namePart = truncate(group.displayName, maxLen: 22)
        let memStr = ByteFormatter.format(group.totalFootprintBytes)
        let cpuStr = String(format: "%.1f%%", group.totalCPUPercent)
        let procCountStr = group.processCount > 1 ? " (\(group.processCount)进程)" : ""

        let title: String
        if mode == .memory {
            title = "\(badge)\(namePart)\t\(memStr)\tCPU \(cpuStr)\(procCountStr)"
        } else {
            title = "\(badge)\(namePart)\tCPU \(cpuStr)\t\(memStr)\(procCountStr)"
        }

        let para = NSMutableParagraphStyle()
        para.tabStops = [
            NSTextTab(textAlignment: .right, location: 255, options: [:]),
            NSTextTab(textAlignment: .right, location: 345, options: [:])
        ]

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: (memOver || cpuOver) ? .semibold : .regular),
                .foregroundColor: (memOver || cpuOver) ? NSColor.systemRed : NSColor.labelColor,
                .paragraphStyle: para
            ]
        )

        let sub = NSMenu()
        let info1 = NSMenuItem(
            title: "主 PID: \(group.primaryPID) · 进程数: \(group.processCount) · 单进程峰值: \(ByteFormatter.format(group.maxSingleProcessBytes))",
            action: nil,
            keyEquivalent: ""
        )
        info1.isEnabled = false
        sub.addItem(info1)

        if !group.samplePath.isEmpty {
            let pathItem = NSMenuItem(title: "路径: \(truncatePath(group.samplePath))", action: nil, keyEquivalent: "")
            pathItem.isEnabled = false
            sub.addItem(pathItem)
        }

        sub.addItem(.separator())

        if group.isSystemProtected {
            let prot = NSMenuItem(title: "系统保护进程（仅监控展示，不提供关闭操作）", action: nil, keyEquivalent: "")
            prot.isEnabled = false
            sub.addItem(prot)
        } else {
            if group.isGUIApp {
                let actItem = NSMenuItem(title: "切换至该应用（先保存再决定）", action: #selector(handleMenuActivate(_:)), keyEquivalent: "")
                actItem.target = self
                actItem.representedObject = group.groupKey
                sub.addItem(actItem)
            }

            let quitTitle = group.isGUIApp ? "安全退出 (⌘Q)" : "温和停止进程 (SIGTERM)"
            let quitItem = NSMenuItem(title: quitTitle, action: #selector(handleMenuGracefulQuit(_:)), keyEquivalent: "")
            quitItem.target = self
            quitItem.representedObject = group.groupKey
            sub.addItem(quitItem)

            let forceItem = NSMenuItem(title: "强制关闭…（需二次确认）", action: #selector(handleMenuForceQuit(_:)), keyEquivalent: "")
            forceItem.target = self
            forceItem.representedObject = group.groupKey
            sub.addItem(forceItem)

            sub.addItem(.separator())

            let snoozeItem = NSMenuItem(title: "忽略此应用提醒 2 小时", action: #selector(handleMenuSnooze2h(_:)), keyEquivalent: "")
            snoozeItem.target = self
            snoozeItem.representedObject = group.groupKey
            sub.addItem(snoozeItem)

            let wlTitle = isWhitelisted ? "移出免打扰白名单" : "加入免打扰白名单（不再提醒）"
            let wlItem = NSMenuItem(title: wlTitle, action: #selector(handleMenuToggleWhitelist(_:)), keyEquivalent: "")
            wlItem.target = self
            wlItem.representedObject = group.displayName
            sub.addItem(wlItem)
        }

        item.submenu = sub
        return item
    }

    private func addFooterItems(to menu: NSMenu) {
        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(handleRefreshNow), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let testItem = NSMenuItem(title: "预览测试提醒卡片", action: #selector(handleSendTestAlert), keyEquivalent: "")
        testItem.target = self
        menu.addItem(testItem)

        let snoozeCount = alertEngine.activeSnoozeCount()
        if snoozeCount > 0 {
            let clearSnooze = NSMenuItem(
                title: "恢复已忽略的应用提醒（\(snoozeCount) 项）",
                action: #selector(handleClearAllSnoozes),
                keyEquivalent: ""
            )
            clearSnooze.target = self
            menu.addItem(clearSnooze)
        }

        if isAlertsPaused() {
            let resumeItem = NSMenuItem(title: "恢复弹窗提醒（当前暂停中）", action: #selector(handleTogglePause), keyEquivalent: "")
            resumeItem.target = self
            menu.addItem(resumeItem)
        } else {
            let pauseItem = NSMenuItem(title: "暂停全部弹窗提醒 1 小时", action: #selector(handleTogglePause), keyEquivalent: "")
            pauseItem.target = self
            menu.addItem(pauseItem)
        }

        menu.addItem(.separator())

        let autoItem = NSMenuItem(title: "开机自动启动", action: #selector(handleToggleAutostart), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = LaunchAgentManager.isEnabled() ? .on : .off
        menu.addItem(autoItem)

        let prefItem = NSMenuItem(title: "偏好设置…", action: #selector(handleOpenPreferences), keyEquivalent: ",")
        prefItem.target = self
        menu.addItem(prefItem)

        let actMonItem = NSMenuItem(title: "打开系统「活动监视器」", action: #selector(handleOpenActivityMonitor), keyEquivalent: "")
        actMonItem.target = self
        menu.addItem(actMonItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 MacResourceGuard", action: #selector(handleQuitSelf), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Menu Actions

    @objc private func handleMenuActivate(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let group = activeMenuGroups[key] else { return }
        ProcessActionManager.activateApp(group: group)
    }

    @objc private func handleMenuGracefulQuit(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let group = activeMenuGroups[key] else { return }
        ProcessActionManager.gracefulQuit(group: group)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.triggerSample(evaluateAlerts: false)
        }
    }

    @objc private func handleMenuForceQuit(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let group = activeMenuGroups[key] else { return }
        ProcessActionManager.forceQuitWithConfirmation(group: group) { [weak self] killed in
            if killed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self?.triggerSample(evaluateAlerts: false)
                }
            }
        }
    }

    @objc private func handleMenuSnooze2h(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        alertEngine.snooze(groupKey: key, durationSeconds: 2 * 3600)
    }

    @objc private func handleMenuToggleWhitelist(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if let idx = config.whitelist.firstIndex(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            config.whitelist.remove(at: idx)
        } else {
            config.whitelist.append(name)
        }
        ConfigStore.shared.save(config)
        preferencesController?.updateConfig(config)
        if let snap = latestSnapshot {
            updateStatusBarTitle(snapshot: snap, config: config)
        }
    }

    @objc private func handleRefreshNow() {
        triggerSample(evaluateAlerts: true)
    }

    @objc private func handleSendTestAlert() {
        let sampleGroup = latestSnapshot?.topByMemory.first(where: { !$0.isSystemProtected })
        let targetName = sampleGroup?.displayName ?? "示例应用"
        let targetMem = sampleGroup.map { ByteFormatter.format($0.totalFootprintBytes) } ?? "6.40 GB"
        let swapStr = latestSnapshot.map { ByteFormatter.format($0.summary.swapUsedBytes) } ?? "3.00 GB"

        let demo = ResourceAlert(
            kind: .memory,
            severity: .warning,
            alertKey: "demo:test",
            groupKey: "demo:test",
            title: "测试提醒：\(targetName)",
            subtitle: "当前真实内存足迹 \(targetMem) · 仅作弹窗样式预览",
            detail: "整机 Swap \(swapStr)。本程序永不自动关闭软件，你可以自由选择切换保存、安全退出或忽略 2 小时。",
            targetGroup: sampleGroup,
            triggeredAt: Date(),
            sustainedSeconds: 120
        )
        alertPanelManager.present(alert: demo, playSound: config.playSoundOnAlert)
    }

    @objc private func handleClearAllSnoozes() {
        alertEngine.clearAllSnoozes()
        triggerSample(evaluateAlerts: true)
    }

    @objc private func handleTogglePause() {
        if isAlertsPaused() {
            alertsPausedUntil = nil
        } else {
            alertsPausedUntil = Date().addingTimeInterval(3600)
        }
        if let snap = latestSnapshot {
            updateStatusBarTitle(snapshot: snap, config: config)
        }
    }

    @objc private func handleToggleAutostart() {
        let next = !LaunchAgentManager.isEnabled()
        LaunchAgentManager.setEnabled(next)
        preferencesController?.updateConfig(config)
    }

    @objc private func handleOpenPreferences() {
        if preferencesController == nil {
            preferencesController = PreferencesWindowController(config: config) { [weak self] newConfig in
                guard let self = self else { return }
                self.config = newConfig
                ConfigStore.shared.save(newConfig)
                self.restartTimer()
                self.triggerSample(evaluateAlerts: false)
            }
        } else {
            preferencesController?.updateConfig(config)
        }
        NSApp.activate(ignoringOtherApps: true)
        preferencesController?.showWindow(nil)
        preferencesController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func handleOpenActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    @objc private func handleQuitSelf() {
        NSApp.terminate(nil)
    }

    // MARK: - AlertCardDelegate

    func alertCardDidRequestActivate(_ alert: ResourceAlert) {
        if let group = alert.targetGroup {
            ProcessActionManager.activateApp(group: group)
        }
    }

    func alertCardDidRequestGracefulQuit(_ alert: ResourceAlert) {
        if let group = alert.targetGroup {
            ProcessActionManager.gracefulQuit(group: group)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.triggerSample(evaluateAlerts: false)
            }
        }
    }

    func alertCardDidRequestSnooze(_ alert: ResourceAlert, seconds: TimeInterval) {
        guard !alert.groupKey.hasPrefix("demo:") else { return }
        alertEngine.snooze(groupKey: alert.groupKey, durationSeconds: seconds)
    }

    func alertCardDidDismiss(_ alert: ResourceAlert) {
        // Already enters normal cooldown via AlertEngine; user chooses not to close now
    }

    // MARK: - Helpers

    private func truncate(_ str: String, maxLen: Int) -> String {
        guard str.count > maxLen else { return str }
        return String(str.prefix(maxLen - 1)) + "…"
    }

    private func truncatePath(_ path: String) -> String {
        guard path.count > 56 else { return path }
        return "…" + String(path.suffix(55))
    }
}
