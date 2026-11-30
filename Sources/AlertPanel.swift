import Foundation
import AppKit

protocol AlertCardDelegate: AnyObject {
    func alertCardDidRequestActivate(_ alert: ResourceAlert)
    func alertCardDidRequestGracefulQuit(_ alert: ResourceAlert)
    func alertCardDidRequestSnooze(_ alert: ResourceAlert, seconds: TimeInterval)
    func alertCardDidDismiss(_ alert: ResourceAlert)
}

final class AlertPanelManager {
    weak var delegate: AlertCardDelegate?

    private var activeCards: [AlertCardController] = []
    private let maxVisibleCards = 2
    private let cardWidth: CGFloat = 390
    private let cardHeight: CGFloat = 158
    private let cardGap: CGFloat = 12
    private let edgeMargin: CGFloat = 16

    func present(alert: ResourceAlert, playSound: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            // Replace existing card for the same groupKey if already visible
            if let idx = self.activeCards.firstIndex(where: { $0.alert.groupKey == alert.groupKey }) {
                let existing = self.activeCards.remove(at: idx)
                existing.closeImmediately()
            }

            while self.activeCards.count >= self.maxVisibleCards {
                let oldest = self.activeCards.removeFirst()
                oldest.closeImmediately()
            }

            let controller = AlertCardController(
                alert: alert,
                size: NSSize(width: self.cardWidth, height: self.cardHeight),
                onClose: { [weak self] closed in
                    self?.remove(controller: closed)
                }
            )
            controller.delegate = self.delegate
            self.activeCards.append(controller)
            self.layoutCards(animated: true)
            controller.show()

            if playSound {
                let soundName: NSSound.Name = alert.severity == .critical ? "Sosumi" : "Glass"
                NSSound(named: soundName)?.play()
            }
        }
    }

    func dismissAll() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let cards = self.activeCards
            self.activeCards.removeAll()
            cards.forEach { $0.closeImmediately() }
        }
    }

    private func remove(controller: AlertCardController) {
        activeCards.removeAll { $0 === controller }
        layoutCards(animated: true)
    }

    private func layoutCards(animated: Bool) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame

        for (index, card) in activeCards.enumerated() {
            let x = visible.maxX - cardWidth - edgeMargin
            let y = visible.maxY - cardHeight - edgeMargin - CGFloat(index) * (cardHeight + cardGap)
            let frame = NSRect(x: x, y: y, width: cardWidth, height: cardHeight)
            card.setFrame(frame, animated: animated)
        }
    }
}

private final class AlertCardController {
    let alert: ResourceAlert
    weak var delegate: AlertCardDelegate?

    private let panel: NSPanel
    private let onClose: (AlertCardController) -> Void
    private var autoDismissTimer: Timer?
    private var isClosed = false

    init(alert: ResourceAlert, size: NSSize, onClose: @escaping (AlertCardController) -> Void) {
        self.alert = alert
        self.onClose = onClose

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = true
        self.panel = panel

        buildUI(size: size)
    }

    private func buildUI(size: NSSize) {
        let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = 14
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        root.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        let accentColor: NSColor = alert.severity == .critical
            ? NSColor.systemRed
            : NSColor.systemOrange

        let stripe = NSView(frame: NSRect(x: 0, y: 0, width: 5, height: size.height))
        stripe.wantsLayer = true
        stripe.layer?.backgroundColor = accentColor.cgColor
        root.addSubview(stripe)

        // Header icon
        let iconName: String
        switch alert.kind {
        case .memory: iconName = "memorychip.fill"
        case .cpu: iconName = "flame.fill"
        case .swap: iconName = "externaldrive.fill.badge.exclamationmark"
        }
        let iconView = NSImageView(frame: NSRect(x: 16, y: size.height - 38, width: 22, height: 22))
        if let img = NSImage(systemSymbolName: iconName, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            iconView.image = img.withSymbolConfiguration(cfg)
            iconView.contentTintColor = accentColor
        }
        root.addSubview(iconView)

        // Title
        let titleField = NSTextField(labelWithString: alert.title)
        titleField.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.frame = NSRect(x: 44, y: size.height - 36, width: size.width - 80, height: 20)
        root.addSubview(titleField)

        // Close X button
        let closeBtn = NSButton(frame: NSRect(x: size.width - 32, y: size.height - 36, width: 22, height: 22))
        closeBtn.isBordered = false
        closeBtn.title = ""
        if let xImg = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "关闭") {
            closeBtn.image = xImg
            closeBtn.contentTintColor = .secondaryLabelColor
        }
        closeBtn.target = self
        closeBtn.action = #selector(handleDismiss)
        root.addSubview(closeBtn)

        // Subtitle
        let subField = NSTextField(labelWithString: alert.subtitle)
        subField.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        subField.textColor = accentColor
        subField.lineBreakMode = .byTruncatingTail
        subField.frame = NSRect(x: 18, y: size.height - 60, width: size.width - 32, height: 18)
        root.addSubview(subField)

        // Detail
        let detailField = NSTextField(wrappingLabelWithString: alert.detail)
        detailField.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        detailField.textColor = .secondaryLabelColor
        detailField.maximumNumberOfLines = 3
        detailField.frame = NSRect(x: 18, y: 46, width: size.width - 32, height: 48)
        root.addSubview(detailField)

        // Action buttons row
        let buttonStack = NSStackView()
        buttonStack.orientation = .horizontal
        buttonStack.spacing = 8
        buttonStack.alignment = .centerY
        buttonStack.distribution = .fill
        buttonStack.frame = NSRect(x: 16, y: 12, width: size.width - 32, height: 28)

        if let target = alert.targetGroup, !target.isSystemProtected {
            if target.isGUIApp {
                let switchBtn = makeButton(title: "切换去保存", action: #selector(handleActivate))
                buttonStack.addArrangedSubview(switchBtn)

                let quitBtn = makeButton(title: "安全退出 (⌘Q)", action: #selector(handleGracefulQuit), prominent: true)
                buttonStack.addArrangedSubview(quitBtn)
            } else {
                let stopBtn = makeButton(title: "温和停止", action: #selector(handleGracefulQuit), prominent: true)
                buttonStack.addArrangedSubview(stopBtn)
            }
        }

        let snoozeBtn = makeButton(title: "忽略 2 小时", action: #selector(handleSnooze2h))
        buttonStack.addArrangedSubview(snoozeBtn)

        let laterBtn = makeButton(title: "暂不关闭", action: #selector(handleDismiss))
        buttonStack.addArrangedSubview(laterBtn)

        root.addSubview(buttonStack)
        panel.contentView = root
    }

    private func makeButton(title: String, action: Selector, prominent: Bool = false) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.font = NSFont.systemFont(ofSize: 11.5, weight: prominent ? .semibold : .regular)
        if prominent {
            btn.contentTintColor = .systemRed
        }
        return btn
    }

    func setFrame(_ frame: NSRect, animated: Bool) {
        if animated && panel.isVisible {
            panel.animator().setFrame(frame, display: true)
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    func show() {
        panel.alphaValue = 0.0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 1.0
        }
        autoDismissTimer?.invalidate()
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: 45.0, repeats: false) { [weak self] _ in
            self?.closeAnimated()
        }
    }

    func closeImmediately() {
        guard !isClosed else { return }
        isClosed = true
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        panel.orderOut(nil)
    }

    private func closeAnimated() {
        guard !isClosed else { return }
        isClosed = true
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            guard let self = self else { return }
            self.panel.orderOut(nil)
            self.onClose(self)
        })
    }

    @objc private func handleActivate() {
        delegate?.alertCardDidRequestActivate(alert)
        closeAnimated()
    }

    @objc private func handleGracefulQuit() {
        delegate?.alertCardDidRequestGracefulQuit(alert)
        closeAnimated()
    }

    @objc private func handleSnooze2h() {
        delegate?.alertCardDidRequestSnooze(alert, seconds: 2 * 3600)
        closeAnimated()
    }

    @objc private func handleDismiss() {
        delegate?.alertCardDidDismiss(alert)
        closeAnimated()
    }
}
