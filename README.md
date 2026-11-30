# MacResourceGuard

轻量级 macOS Apple Silicon 原生菜单栏内存与 CPU 异常监控提醒工具（Swift + AppKit，零第三方依赖）。

## 核心特性
- **真实内存足迹检测**：直接调用 macOS `libproc` (`proc_pid_rusage` / `ri_phys_footprint`)，可捕获被系统压入压缩内存与 SSD Swap 的大户（如 CorelDRAW、Zotero、Chrome 集群）。
- **只提醒，永不自动强杀**：所有关闭动作均由用户在右上角非抢焦点浮动提醒卡片或菜单栏手动触发，提供「切换去保存」「安全退出 (⌘Q)」「强制关闭（二次确认）」「忽略 2 小时」「加入免打扰白名单」。
- **防误报机制**：默认内存 ≥ 4.0 GB 持续 2 分钟、CPU ≥ 150% 持续 3 分钟、Swap ≥ 5.0 GB 持续 2 分钟才触发提醒，同一项默认冷却 30 分钟。

## 配置文件与路径
- 安装位置：`~/Applications/MacResourceGuard.app`
- 配置文件：`~/Library/Application Support/MacResourceGuard/config.json`
- 开机自启：`~/Library/LaunchAgents/com.local.macresourceguard.plist`

## 重新编译与安装
```bash
bash ./build.sh
```

## 完全卸载
```bash
pkill -x MacResourceGuard || true
rm -f ~/Library/LaunchAgents/com.local.macresourceguard.plist
rm -rf ~/Applications/MacResourceGuard.app ~/Library/Application\ Support/MacResourceGuard
```
