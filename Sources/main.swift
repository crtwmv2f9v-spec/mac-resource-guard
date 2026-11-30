import Foundation
import AppKit

// CLI diagnostic self-test mode: --dump-once
if CommandLine.arguments.contains("--dump-once") {
    let monitor = SystemMonitor()
    _ = monitor.collectSnapshot(groupByApplication: true)
    Thread.sleep(forTimeInterval: 1.0)
    let snap = monitor.collectSnapshot(groupByApplication: true)
    let s = snap.summary
    print("RAM: \(ByteFormatter.format(s.usedRAMBytes)) / \(ByteFormatter.format(s.totalRAMBytes)) (\(s.usedPercent)%) | Compressed: \(ByteFormatter.format(s.compressedBytes)) | Swap: \(ByteFormatter.format(s.swapUsedBytes)) / \(ByteFormatter.format(s.swapTotalBytes)) | Load1m: \(String(format: "%.2f", s.loadAvg1m))")
    print("--- TOP 10 MEMORY ---")
    for g in snap.topByMemory.prefix(10) {
        let prot = g.isSystemProtected ? " [SYS]" : ""
        let gui = g.isGUIApp ? " [APP]" : " [CLI]"
        let memStr = ByteFormatter.format(g.totalFootprintBytes)
        let cpuStr = String(format: "%.1f%%", g.totalCPUPercent)
        print("\(g.displayName) | \(memStr) | CPU \(cpuStr) | procs=\(g.processCount) | pid=\(g.primaryPID)\(gui)\(prot)")
    }
    print("--- TOP 5 CPU ---")
    for g in snap.topByCPU.prefix(5) {
        let memStr = ByteFormatter.format(g.totalFootprintBytes)
        let cpuStr = String(format: "%.1f%%", g.totalCPUPercent)
        print("\(g.displayName) | CPU \(cpuStr) | \(memStr) | procs=\(g.processCount)")
    }
    exit(0)
}

// Prevent duplicate instances from running simultaneously
let bundleId = Bundle.main.bundleIdentifier ?? "com.local.macresourceguard"
let runningOthers = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
    .filter { $0.processIdentifier != getpid() }
if !runningOthers.isEmpty {
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
