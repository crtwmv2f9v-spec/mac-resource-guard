import Foundation

final class AlertEngine {
    private var memoryOverSince: [String: Date] = [:]
    private var cpuOverSince: [String: Date] = [:]
    private var swapOverSince: Date?

    private var lastNotifiedAt: [String: Date] = [:]
    private var lastNotifiedSeverity: [String: AlertSeverity] = [:]
    private var manualSnoozeUntil: [String: Date] = [:]

    func snooze(groupKey: String, durationSeconds: TimeInterval) {
        manualSnoozeUntil[groupKey] = Date().addingTimeInterval(durationSeconds)
    }

    func clearSnooze(groupKey: String) {
        manualSnoozeUntil.removeValue(forKey: groupKey)
        lastNotifiedAt.removeValue(forKey: "mem:\(groupKey)")
        lastNotifiedAt.removeValue(forKey: "cpu:\(groupKey)")
    }

    func activeSnoozeCount(now: Date = Date()) -> Int {
        manualSnoozeUntil = manualSnoozeUntil.filter { $0.value > now }
        return manualSnoozeUntil.count
    }

    func clearAllSnoozes() {
        manualSnoozeUntil.removeAll()
        lastNotifiedAt.removeAll()
        lastNotifiedSeverity.removeAll()
    }

    func evaluate(snapshot: MonitorSnapshot, config: AppConfig) -> [ResourceAlert] {
        let now = snapshot.summary.timestamp
        let whitelistSet = Set(config.whitelist.map { $0.lowercased() })
        var triggered: [ResourceAlert] = []
        var activeGroupKeys = Set<String>()

        let memWarnBytes = config.memoryAlertBytes
        let memSevereBytes = config.memorySevereBytes
        let memReleaseBytes = UInt64(Double(memWarnBytes) * 0.92)
        let cpuWarnPct = config.cpuAlertPercent
        let cpuReleasePct = cpuWarnPct * 0.85
        let cooldownSec = TimeInterval(max(1, config.cooldownMinutes) * 60)

        for group in snapshot.groups {
            activeGroupKeys.insert(group.groupKey)

            if group.isSystemProtected || whitelistSet.contains(group.displayName.lowercased()) {
                memoryOverSince.removeValue(forKey: group.groupKey)
                cpuOverSince.removeValue(forKey: group.groupKey)
                continue
            }

            let isManuallySnoozed = (manualSnoozeUntil[group.groupKey] ?? .distantPast) > now

            // 1. Memory check
            if group.totalFootprintBytes >= memWarnBytes {
                let firstSeen = memoryOverSince[group.groupKey] ?? now
                if memoryOverSince[group.groupKey] == nil {
                    memoryOverSince[group.groupKey] = now
                }
                let elapsed = Int(now.timeIntervalSince(firstSeen))
                let severity: AlertSeverity = group.totalFootprintBytes >= memSevereBytes ? .critical : .warning
                let alertKey = "mem:\(group.groupKey)"

                if elapsed >= config.memorySustainedSeconds && !isManuallySnoozed {
                    if shouldNotify(alertKey: alertKey, severity: severity, now: now, cooldownSec: cooldownSec) {
                        lastNotifiedAt[alertKey] = now
                        lastNotifiedSeverity[alertKey] = severity

                        let procTag = group.processCount > 1 ? "（含 \(group.processCount) 个进程）" : ""
                        let memStr = ByteFormatter.format(group.totalFootprintBytes)
                        let swapStr = ByteFormatter.format(snapshot.summary.swapUsedBytes)
                        let sevTitle = severity == .critical ? "严重内存飙升" : "内存占用过高"
                        triggered.append(ResourceAlert(
                            kind: .memory,
                            severity: severity,
                            alertKey: alertKey,
                            groupKey: group.groupKey,
                            title: "\(sevTitle)：\(group.displayName)",
                            subtitle: "真实内存足迹 \(memStr)\(procTag) · 已持续 \(ByteFormatter.formatDuration(elapsed))",
                            detail: "整机内存 \(snapshot.summary.usedPercent)% · 压缩 \(ByteFormatter.format(snapshot.summary.compressedBytes)) · Swap \(swapStr)。请确认未保存内容后自行决定是否退出。",
                            targetGroup: group,
                            triggeredAt: now,
                            sustainedSeconds: elapsed
                        ))
                    }
                }
            } else if group.totalFootprintBytes < memReleaseBytes {
                memoryOverSince.removeValue(forKey: group.groupKey)
                lastNotifiedSeverity.removeValue(forKey: "mem:\(group.groupKey)")
            }

            // 2. CPU check
            let effectiveCPU = max(group.totalCPUPercent, group.maxSingleCPUPercent)
            if effectiveCPU >= cpuWarnPct {
                let firstSeen = cpuOverSince[group.groupKey] ?? now
                if cpuOverSince[group.groupKey] == nil {
                    cpuOverSince[group.groupKey] = now
                }
                let elapsed = Int(now.timeIntervalSince(firstSeen))
                let severity: AlertSeverity = effectiveCPU >= (cpuWarnPct * 2.0) ? .critical : .warning
                let alertKey = "cpu:\(group.groupKey)"

                if elapsed >= config.cpuSustainedSeconds && !isManuallySnoozed {
                    if shouldNotify(alertKey: alertKey, severity: severity, now: now, cooldownSec: cooldownSec) {
                        lastNotifiedAt[alertKey] = now
                        lastNotifiedSeverity[alertKey] = severity

                        let procTag = group.processCount > 1 ? "（\(group.processCount) 个进程合计）" : ""
                        let cpuStr = String(format: "%.0f%%", effectiveCPU)
                        let memStr = ByteFormatter.format(group.totalFootprintBytes)
                        triggered.append(ResourceAlert(
                            kind: .cpu,
                            severity: severity,
                            alertKey: alertKey,
                            groupKey: group.groupKey,
                            title: "CPU 持续高负载：\(group.displayName)",
                            subtitle: "CPU \(cpuStr)\(procTag) · 内存 \(memStr) · 已持续 \(ByteFormatter.formatDuration(elapsed))",
                            detail: String(format: "系统 1 分钟负载 %.1f（%d 核）。若为正常计算任务，可点击“忽略 2 小时”；若已卡死，请自行决定是否退出。", snapshot.summary.loadAvg1m, snapshot.summary.cpuCoreCount),
                            targetGroup: group,
                            triggeredAt: now,
                            sustainedSeconds: elapsed
                        ))
                    }
                }
            } else if effectiveCPU < cpuReleasePct {
                cpuOverSince.removeValue(forKey: group.groupKey)
                lastNotifiedSeverity.removeValue(forKey: "cpu:\(group.groupKey)")
            }
        }

        // Cleanup timers for exited groups
        memoryOverSince = memoryOverSince.filter { activeGroupKeys.contains($0.key) }
        cpuOverSince = cpuOverSince.filter { activeGroupKeys.contains($0.key) }

        // 3. System-wide Swap check (only fire if no per-app memory alert just fired)
        let swapBytes = snapshot.summary.swapUsedBytes
        let swapThreshold = config.swapAlertBytes
        if swapBytes >= swapThreshold {
            let firstSeen = swapOverSince ?? now
            if swapOverSince == nil { swapOverSince = now }
            let elapsed = Int(now.timeIntervalSince(firstSeen))
            let swapKey = "sys:swap"
            let snoozed = (manualSnoozeUntil[swapKey] ?? .distantPast) > now

            if elapsed >= config.swapSustainedSeconds && !snoozed && triggered.isEmpty {
                let severity: AlertSeverity = swapBytes >= (swapThreshold + 2 * 1_073_741_824) ? .critical : .warning
                if shouldNotify(alertKey: swapKey, severity: severity, now: now, cooldownSec: cooldownSec) {
                    lastNotifiedAt[swapKey] = now
                    lastNotifiedSeverity[swapKey] = severity

                    let top3 = snapshot.topByMemory
                        .filter { !$0.isSystemProtected }
                        .prefix(3)
                        .map { "\($0.displayName) \(ByteFormatter.format($0.totalFootprintBytes))" }
                        .joined(separator: " / ")
                    let topTarget = snapshot.topByMemory.first { !$0.isSystemProtected }

                    triggered.append(ResourceAlert(
                        kind: .swap,
                        severity: severity,
                        alertKey: swapKey,
                        groupKey: swapKey,
                        title: "系统 SSD Swap 压力过高（\(ByteFormatter.format(swapBytes))）",
                        subtitle: "持续 \(ByteFormatter.formatDuration(elapsed)) · 压缩内存 \(ByteFormatter.format(snapshot.summary.compressedBytes))",
                        detail: "当前前 3 内存大户：\(top3.isEmpty ? "无" : top3)。建议挑出闲置软件手动保存并关闭。",
                        targetGroup: topTarget,
                        triggeredAt: now,
                        sustainedSeconds: elapsed
                    ))
                }
            }
        } else if swapBytes < UInt64(Double(swapThreshold) * 0.85) {
            swapOverSince = nil
            lastNotifiedSeverity.removeValue(forKey: "sys:swap")
        }

        // Sort critical first, then by severity
        return triggered.sorted { $0.severity.rawValue > $1.severity.rawValue }
    }

    private func shouldNotify(
        alertKey: String,
        severity: AlertSeverity,
        now: Date,
        cooldownSec: TimeInterval
    ) -> Bool {
        guard let last = lastNotifiedAt[alertKey] else { return true }
        if now.timeIntervalSince(last) >= cooldownSec {
            return true
        }
        // Allow escalation from warning to critical once during cooldown
        if let prevSev = lastNotifiedSeverity[alertKey], severity.rawValue > prevSev.rawValue {
            return true
        }
        return false
    }
}
