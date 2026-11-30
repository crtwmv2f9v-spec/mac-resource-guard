import Foundation
import AppKit

final class PreferencesWindowController: NSWindowController {
    private var config: AppConfig
    private let onSave: (AppConfig) -> Void

    private let memWarnField = NSTextField()
    private let memSevereField = NSTextField()
    private let memDurField = NSTextField()
    private let cpuWarnField = NSTextField()
    private let cpuDurField = NSTextField()
    private let swapWarnField = NSTextField()
    private let pollField = NSTextField()
    private let cooldownField = NSTextField()

    private let groupAppCheckbox = NSButton(checkboxWithTitle: "聚合同一应用的多个子进程（如 Chrome / WeChat Helper）", target: nil, action: nil)
    private let soundCheckbox = NSButton(checkboxWithTitle: "提醒时播放系统提示音", target: nil, action: nil)
    private let autostartCheckbox = NSButton(checkboxWithTitle: "登录 macOS 时自动启动 MacResourceGuard", target: nil, action: nil)

    private let whitelistView = NSTextView()

    init(config: AppConfig, onSave: @escaping (AppConfig) -> Void) {
        self.config = config
        self.onSave = onSave

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "MacResourceGuard 偏好设置"
        window.center()
        window.isReleasedWhenClosed = false

        super.init(window: window)
        buildContent(in: window)
        populateFields()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func updateConfig(_ newConfig: AppConfig) {
        self.config = newConfig
        populateFields()
    }

    private func buildContent(in window: NSWindow) {
        let root = NSView(frame: window.contentRect(forFrameRect: window.frame))
        var y: CGFloat = 478

        func addRow(label: String, field: NSTextField, unit: String) {
            let lbl = NSTextField(labelWithString: label)
            lbl.frame = NSRect(x: 24, y: y, width: 245, height: 20)
            lbl.alignment = .right
            lbl.font = NSFont.systemFont(ofSize: 12.5)
            root.addSubview(lbl)

            field.frame = NSRect(x: 278, y: y - 2, width: 82, height: 22)
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
            root.addSubview(field)

            let unitLbl = NSTextField(labelWithString: unit)
            unitLbl.frame = NSRect(x: 368, y: y, width: 80, height: 20)
            unitLbl.textColor = .secondaryLabelColor
            unitLbl.font = NSFont.systemFont(ofSize: 12)
            root.addSubview(unitLbl)

            y -= 30
        }

        addRow(label: "单应用内存提醒阈值：", field: memWarnField, unit: "GB")
        addRow(label: "单应用严重内存阈值：", field: memSevereField, unit: "GB")
        addRow(label: "内存超标持续时长：", field: memDurField, unit: "分钟")
        addRow(label: "CPU 持续高负载阈值：", field: cpuWarnField, unit: "% CPU")
        addRow(label: "CPU 超标持续时长：", field: cpuDurField, unit: "分钟")
        addRow(label: "整机 SSD Swap 告警阈值：", field: swapWarnField, unit: "GB")
        addRow(label: "同一应用提醒冷却间隔：", field: cooldownField, unit: "分钟")
        addRow(label: "后台采样检测间隔：", field: pollField, unit: "秒")

        y -= 6
        let checkboxes = [groupAppCheckbox, soundCheckbox, autostartCheckbox]
        for cb in checkboxes {
            cb.frame = NSRect(x: 28, y: y, width: 420, height: 20)
            cb.font = NSFont.systemFont(ofSize: 12.5)
            root.addSubview(cb)
            y -= 24
        }

        y -= 8
        let wlLabel = NSTextField(labelWithString: "免打扰白名单（每行一个应用名，仅展示状态、不弹窗提醒）：")
        wlLabel.frame = NSRect(x: 28, y: y, width: 420, height: 18)
        wlLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        root.addSubview(wlLabel)

        let scrollView = NSScrollView(frame: NSRect(x: 28, y: 56, width: 414, height: y - 64))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        whitelistView.frame = NSRect(x: 0, y: 0, width: 410, height: max(60, y - 64))
        whitelistView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        whitelistView.isRichText = false
        scrollView.documentView = whitelistView
        root.addSubview(scrollView)

        let resetBtn = NSButton(title: "恢复默认", target: self, action: #selector(handleReset))
        resetBtn.bezelStyle = .rounded
        resetBtn.frame = NSRect(x: 28, y: 16, width: 96, height: 28)
        root.addSubview(resetBtn)

        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(handleCancel))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.frame = NSRect(x: 266, y: 16, width: 76, height: 28)
        root.addSubview(cancelBtn)

        let saveBtn = NSButton(title: "保存并生效", target: self, action: #selector(handleSave))
        saveBtn.bezelStyle = .rounded
        saveBtn.keyEquivalent = "\r"
        saveBtn.frame = NSRect(x: 348, y: 16, width: 96, height: 28)
        root.addSubview(saveBtn)

        window.contentView = root
    }

    private func populateFields() {
        memWarnField.stringValue = String(format: "%.1f", config.memoryAlertGB)
        memSevereField.stringValue = String(format: "%.1f", config.memorySevereGB)
        memDurField.stringValue = String(format: "%.1f", Double(config.memorySustainedSeconds) / 60.0)
        cpuWarnField.stringValue = String(format: "%.0f", config.cpuAlertPercent)
        cpuDurField.stringValue = String(format: "%.1f", Double(config.cpuSustainedSeconds) / 60.0)
        swapWarnField.stringValue = String(format: "%.1f", config.swapAlertGB)
        cooldownField.stringValue = "\(config.cooldownMinutes)"
        pollField.stringValue = String(format: "%.0f", config.pollIntervalSeconds)

        groupAppCheckbox.state = config.groupByApplication ? .on : .off
        soundCheckbox.state = config.playSoundOnAlert ? .on : .off
        autostartCheckbox.state = LaunchAgentManager.isEnabled() ? .on : .off
        whitelistView.string = config.whitelist.joined(separator: "\n")
    }

    @objc private func handleReset() {
        config = AppConfig()
        populateFields()
    }

    @objc private func handleCancel() {
        window?.close()
    }

    @objc private func handleSave() {
        var updated = config
        if let v = Double(memWarnField.stringValue) {
            updated.memoryAlertGB = min(64.0, max(0.5, v))
        }
        if let v = Double(memSevereField.stringValue) {
            updated.memorySevereGB = min(128.0, max(updated.memoryAlertGB + 0.5, v))
        }
        if let v = Double(memDurField.stringValue) {
            updated.memorySustainedSeconds = max(10, Int(v * 60.0))
        }
        if let v = Double(cpuWarnField.stringValue) {
            updated.cpuAlertPercent = min(1600.0, max(30.0, v))
        }
        if let v = Double(cpuDurField.stringValue) {
            updated.cpuSustainedSeconds = max(10, Int(v * 60.0))
        }
        if let v = Double(swapWarnField.stringValue) {
            updated.swapAlertGB = min(64.0, max(1.0, v))
        }
        if let v = Int(cooldownField.stringValue) {
            updated.cooldownMinutes = max(1, min(1440, v))
        }
        if let v = Double(pollField.stringValue) {
            updated.pollIntervalSeconds = min(120.0, max(3.0, v))
        }

        updated.groupByApplication = (groupAppCheckbox.state == .on)
        updated.playSoundOnAlert = (soundCheckbox.state == .on)

        let lines = whitelistView.string
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        updated.whitelist = Array(NSOrderedSet(array: lines)) as? [String] ?? lines

        LaunchAgentManager.setEnabled(autostartCheckbox.state == .on)

        self.config = updated
        onSave(updated)
        window?.close()
    }
}
