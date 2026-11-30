import Foundation
import Darwin
import AppKit

final class SystemMonitor {
    private struct PrevCPUEntry {
        let cpuNanos: UInt64
        let procStartAbsTime: UInt64
        let wallNanos: UInt64
    }

    private var prevCPUByPID: [pid_t: PrevCPUEntry] = [:]
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private let totalRAMBytes: UInt64
    private let cpuCoreCount: Int
    private let selfPID: pid_t = getpid()

    private static let protectedNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow",
        "Dock", "SystemUIServer", "ControlCenter", "NotificationCenter",
        "Finder", "mds", "mds_stores", "mdworker_shared", "cfprefsd",
        "distnoted", "UserEventAgent", "coreaudiod", "bluetoothd",
        "MacResourceGuard"
    ]

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.timebaseNumer = UInt64(max(tb.numer, 1))
        self.timebaseDenom = UInt64(max(tb.denom, 1))

        var memSize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &memSize, &size, nil, 0)
        self.totalRAMBytes = memSize > 0 ? memSize : 16 * 1_073_741_824

        self.cpuCoreCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    func collectSnapshot(groupByApplication: Bool) -> MonitorSnapshot {
        let nowWallNanos = machTimeToNanos(mach_continuous_time())
        let runningApps = NSWorkspace.shared.runningApplications

        var runningByPID: [pid_t: NSRunningApplication] = [:]
        var runningByBundlePath: [String: NSRunningApplication] = [:]
        for app in runningApps {
            runningByPID[app.processIdentifier] = app
            if let path = app.bundleURL?.path {
                if let existing = runningByBundlePath[path] {
                    // Prefer regular foreground app over helper/accessory processes
                    if existing.activationPolicy != .regular && app.activationPolicy == .regular {
                        runningByBundlePath[path] = app
                    }
                } else {
                    runningByBundlePath[path] = app
                }
            }
        }

        let pids = listAllPIDs()
        var alivePIDs = Set<pid_t>()
        var samples: [ProcessSample] = []
        samples.reserveCapacity(pids.count)

        let maxPossibleCPU = Double(cpuCoreCount) * 100.0

        for pid in pids where pid > 0 && pid != selfPID {
            var rusage = rusage_info_v4()
            let kr = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr)
                }
            }
            guard kr == 0 else { continue }

            alivePIDs.insert(pid)

            let cpuNanos = machTimeToNanos(rusage.ri_user_time &+ rusage.ri_system_time)
            let startAbs = rusage.ri_proc_start_abstime
            var cpuPercent = 0.0

            if let prev = prevCPUByPID[pid],
               prev.procStartAbsTime == startAbs,
               cpuNanos >= prev.cpuNanos,
               nowWallNanos > prev.wallNanos {
                let dCPU = Double(cpuNanos - prev.cpuNanos)
                let dWall = Double(nowWallNanos - prev.wallNanos)
                if dWall > 100_000_000.0 {
                    cpuPercent = min(maxPossibleCPU, (dCPU / dWall) * 100.0)
                }
            }
            prevCPUByPID[pid] = PrevCPUEntry(
                cpuNanos: cpuNanos,
                procStartAbsTime: startAbs,
                wallNanos: nowWallNanos
            )

            let footprint = rusage.ri_phys_footprint
            if footprint < 1_048_576 && cpuPercent < 0.5 {
                continue
            }

            let execPath = processPath(for: pid)
            let rawName = processShortName(for: pid, path: execPath)
            let directApp = runningByPID[pid]

            let outerBundleURL = extractOuterAppBundleURL(from: execPath)
            let outerApp = outerBundleURL.flatMap { runningByBundlePath[$0.path] }

            let isGUIApp = (outerApp != nil) || (outerBundleURL != nil) || (directApp != nil)
            let appDisplayName: String
            let groupKey: String
            let bundleId = outerApp?.bundleIdentifier ?? directApp?.bundleIdentifier

            if groupByApplication {
                if let bid = bundleId, bid.hasPrefix("com.apple.WebKit.") {
                    appDisplayName = "Safari / WebKit 网页"
                    groupKey = "app:com.apple.WebKit"
                } else if let bundleURL = outerBundleURL {
                    let cleanName = outerApp?.localizedName
                        ?? bundleURL.deletingPathExtension().lastPathComponent
                    appDisplayName = cleanName
                    groupKey = "app:\(bundleURL.path)"
                } else if let direct = directApp, let locName = direct.localizedName {
                    appDisplayName = locName
                    groupKey = "app:\(direct.bundleIdentifier ?? locName)"
                } else {
                    let normName = normalizeCLIGroupName(rawName)
                    appDisplayName = normName
                    groupKey = "cli:\(normName)"
                }
            } else {
                appDisplayName = outerApp?.localizedName ?? directApp?.localizedName ?? rawName
                groupKey = "pid:\(pid)"
            }

            let isProtected = isSystemProcess(
                rawName: rawName,
                displayName: appDisplayName,
                execPath: execPath,
                bundleId: bundleId
            )

            samples.append(ProcessSample(
                pid: pid,
                name: rawName,
                groupKey: groupKey,
                displayName: appDisplayName,
                executablePath: execPath,
                bundleIdentifier: bundleId,
                appBundleURL: outerBundleURL ?? directApp?.bundleURL,
                footprintBytes: footprint,
                cpuPercent: cpuPercent,
                isGUIApp: isGUIApp,
                isSystemProtected: isProtected
            ))
        }

        // Prune exited PIDs so internal state stays tiny
        prevCPUByPID = prevCPUByPID.filter { alivePIDs.contains($0.key) }

        let groups = aggregate(samples: samples, runningByBundlePath: runningByBundlePath)
        let topByMemory = groups
            .sorted { $0.totalFootprintBytes > $1.totalFootprintBytes }
        let topByCPU = groups
            .sorted { $0.totalCPUPercent > $1.totalCPUPercent }

        let summary = collectSystemMemorySummary()
        return MonitorSnapshot(
            summary: summary,
            groups: groups,
            topByMemory: topByMemory,
            topByCPU: topByCPU
        )
    }

    private func aggregate(
        samples: [ProcessSample],
        runningByBundlePath: [String: NSRunningApplication]
    ) -> [AppUsageGroup] {
        var buckets: [String: [ProcessSample]] = [:]
        for sample in samples {
            buckets[sample.groupKey, default: []].append(sample)
        }

        var result: [AppUsageGroup] = []
        result.reserveCapacity(buckets.count)

        for (key, list) in buckets {
            guard let first = list.first else { continue }
            var totalMem: UInt64 = 0
            var maxMem: UInt64 = 0
            var totalCPU: Double = 0.0
            var maxCPU: Double = 0.0
            var pids: [pid_t] = []
            var anyProtected = false
            var anyGUI = false
            var bundleId: String? = nil
            var bundleURL: URL? = nil

            for item in list {
                totalMem &+= item.footprintBytes
                if item.footprintBytes > maxMem { maxMem = item.footprintBytes }
                totalCPU += item.cpuPercent
                if item.cpuPercent > maxCPU { maxCPU = item.cpuPercent }
                pids.append(item.pid)
                if item.isSystemProtected { anyProtected = true }
                if item.isGUIApp { anyGUI = true }
                if bundleId == nil { bundleId = item.bundleIdentifier }
                if bundleURL == nil { bundleURL = item.appBundleURL }
            }

            let primaryPID: pid_t
            if let bURL = bundleURL, let mainApp = runningByBundlePath[bURL.path] {
                primaryPID = mainApp.processIdentifier
            } else if let heaviest = list.max(by: { $0.footprintBytes < $1.footprintBytes }) {
                primaryPID = heaviest.pid
            } else {
                primaryPID = first.pid
            }

            result.append(AppUsageGroup(
                groupKey: key,
                displayName: first.displayName,
                bundleIdentifier: bundleId,
                appBundleURL: bundleURL,
                pids: pids,
                primaryPID: primaryPID,
                totalFootprintBytes: totalMem,
                maxSingleProcessBytes: maxMem,
                totalCPUPercent: totalCPU,
                maxSingleCPUPercent: maxCPU,
                processCount: list.count,
                isGUIApp: anyGUI,
                isSystemProtected: anyProtected,
                samplePath: first.executablePath
            ))
        }
        return result
    }

    private func collectSystemMemorySummary() -> SystemMemorySummary {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let hostPort = mach_host_self()
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { iptr in
                host_statistics64(hostPort, HOST_VM_INFO64, iptr, &count)
            }
        }
        mach_port_deallocate(mach_task_self_, hostPort)

        let pageSize = UInt64(vm_kernel_page_size)
        var usedRAM: UInt64 = 0
        var compressed: UInt64 = 0
        var wired: UInt64 = 0

        if kr == KERN_SUCCESS {
            let internalPages = UInt64(vmStats.internal_page_count)
            let purgeablePages = UInt64(vmStats.purgeable_count)
            let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
            let wiredPages = UInt64(vmStats.wire_count)
            let compressorPages = UInt64(vmStats.compressor_page_count)

            wired = wiredPages * pageSize
            compressed = compressorPages * pageSize
            usedRAM = (appPages + wiredPages + compressorPages) * pageSize
            if usedRAM > totalRAMBytes {
                usedRAM = totalRAMBytes
            }
        }

        var xsw = xsw_usage()
        var xswSize = MemoryLayout<xsw_usage>.size
        var swapTotal: UInt64 = 0
        var swapUsed: UInt64 = 0
        if sysctlbyname("vm.swapusage", &xsw, &xswSize, nil, 0) == 0 {
            swapTotal = xsw.xsu_total
            swapUsed = xsw.xsu_used
        }

        var loads = [Double](repeating: 0.0, count: 3)
        getloadavg(&loads, 3)

        let usedPct = totalRAMBytes > 0
            ? min(100, Int((Double(usedRAM) / Double(totalRAMBytes)) * 100.0))
            : 0

        return SystemMemorySummary(
            totalRAMBytes: totalRAMBytes,
            usedRAMBytes: usedRAM,
            compressedBytes: compressed,
            wiredBytes: wired,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed,
            usedPercent: usedPct,
            loadAvg1m: loads[0],
            cpuCoreCount: cpuCoreCount,
            timestamp: Date()
        )
    }

    private func listAllPIDs() -> [pid_t] {
        let estimated = proc_listallpids(nil, 0)
        let capacity = max(Int(estimated) * 2, 1024)
        var pids = [pid_t](repeating: 0, count: capacity)
        let bytes = Int32(capacity * MemoryLayout<pid_t>.stride)
        let actualCount = proc_listallpids(&pids, bytes)
        guard actualCount > 0 else { return [] }
        return Array(pids.prefix(Int(actualCount)))
    }

    private func processPath(for pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        if len > 0 {
            return String(cString: buffer)
        }
        return ""
    }

    private func processShortName(for pid: pid_t, path: String) -> String {
        if !path.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        var nameBuf = [CChar](repeating: 0, count: 256)
        proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        let name = String(cString: nameBuf)
        return name.isEmpty ? "PID \(pid)" : name
    }

    private func extractOuterAppBundleURL(from path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        guard let range = path.range(of: ".app/") else {
            if path.hasSuffix(".app") {
                return URL(fileURLWithPath: path)
            }
            return nil
        }
        let bundlePath = String(path[..<range.upperBound].dropLast())
        return URL(fileURLWithPath: bundlePath)
    }

    private func normalizeCLIGroupName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("python3") || lower == "python" {
            return "python3"
        }
        if lower.hasPrefix("node") && (lower == "node" || lower.hasPrefix("node-")) {
            return "node"
        }
        return raw
    }

    private func isSystemProcess(
        rawName: String,
        displayName: String,
        execPath: String,
        bundleId: String?
    ) -> Bool {
        if Self.protectedNames.contains(rawName) || Self.protectedNames.contains(displayName) {
            return true
        }
        if let bid = bundleId, bid == "com.local.macresourceguard" {
            return true
        }
        if execPath.hasPrefix("/System/Library/CoreServices/")
            || execPath.hasPrefix("/usr/libexec/")
            || execPath.hasPrefix("/sbin/")
            || execPath.hasPrefix("/usr/sbin/") {
            return true
        }
        return false
    }

    private func machTimeToNanos(_ ticks: UInt64) -> UInt64 {
        if timebaseNumer == timebaseDenom {
            return ticks
        }
        let (high, low) = ticks.multipliedFullWidth(by: timebaseNumer)
        if high == 0 {
            return low / timebaseDenom
        }
        return UInt64(Double(ticks) * (Double(timebaseNumer) / Double(timebaseDenom)))
    }
}
