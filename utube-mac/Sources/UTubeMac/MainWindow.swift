import AppKit
import QuartzCore

// MARK: - Custom Interactive Views

class ClickableView: NSView {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var normalColor: NSColor = .clear { didSet { updateBg() } }
    var hoverColor: NSColor = Theme.hover { didSet { updateBg() } }
    private var hovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let ta = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        hovered = true; updateBg(); onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false; updateBg(); onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let dbl = onDoubleClick {
            dbl()
        } else {
            onClick?()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateBg() {
        layer?.backgroundColor = (hovered ? hoverColor : normalColor).cgColor
    }
}

final class PillButton: NSButton {
    var active: Bool = false { didSet { refreshStyle() } }
    var activeBg: NSColor = Theme.rust
    var activeFg: NSColor = Theme.deep
    var inactiveBg: NSColor = Theme.pillBg
    var inactiveFg: NSColor = Theme.text

    init(title: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        font = .systemFont(ofSize: 12.5, weight: .semibold)
        translatesAutoresizingMaskIntoConstraints = false
        refreshStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func refreshStyle() {
        layer?.backgroundColor = (active ? activeBg : inactiveBg).cgColor
        contentTintColor = active ? activeFg : inactiveFg
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .foregroundColor: active ? activeFg : inactiveFg,
                .font: font ?? NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            ]
        )
    }
}

final class CircleIconButton: NSButton {
    var active: Bool = false { didSet { refreshStyle() } }
    var activeTint: NSColor = Theme.rust
    var normalTint: NSColor = Theme.subText
    private var hovered = false

    init(symbol: String, pointSize: CGFloat, diameter: CGFloat = 34, target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = diameter / 2
        image = sfIcon(symbol, size: pointSize)
        imagePosition = .imageOnly
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
        let ta = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
        refreshStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { hovered = true; refreshStyle() }
    override func mouseExited(with event: NSEvent) { hovered = false; refreshStyle() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func refreshStyle() {
        layer?.backgroundColor = hovered ? NSColor(white: 1, alpha: 0.10).cgColor : NSColor.clear.cgColor
        contentTintColor = active ? activeTint : (hovered ? Theme.text : normalTint)
    }
}

final class PlayCircleButton: NSButton {
    var playing: Bool = false { didSet { refreshIcon() } }
    private let diameter: CGFloat

    init(diameter: CGFloat, target: AnyObject?, action: Selector?) {
        self.diameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = diameter / 2
        layer?.backgroundColor = Theme.rust.cgColor
        contentTintColor = Theme.deep
        imagePosition = .imageOnly
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
        refreshIcon()
    }

    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    private func refreshIcon() {
        image = sfIcon(playing ? "pause.fill" : "play.fill", size: diameter * 0.42, weight: .bold)
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class GradientHeaderView: NSView {
    private let grad = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        grad.startPoint = CGPoint(x: 0.5, y: 1.0)
        grad.endPoint = CGPoint(x: 0.5, y: 0.0)
        layer?.addSublayer(grad)
        setTint(ArtCache.defaultTint)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grad.frame = bounds
        CATransaction.commit()
    }

    func setTint(_ color: NSColor) {
        grad.colors = [color.cgColor, Theme.panel.cgColor]
    }
}

/// Captures keyboard shortcuts when watching video (Space, F, Left/Right, Esc).
final class TheaterOverlayView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

// MARK: - Main Window Controller

final class MainWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let controller: AppController

    // Panels
    private let rootView = NSView()
    private let sidebarPanel = NSView()
    private let centerPanel = NSView()
    private let rightPanel = NSView()
    private var rightPanelWidth: NSLayoutConstraint!
    private let bottomBar = NSView()

    // Sidebar controls
    private var navHomeBtn: NSButton!
    private var navTopBtn: NSButton!
    private var navSettingsBtn: NSButton!
    private let sidebarEmptyLabel = NSTextField(wrappingLabelWithString: "Dán link playlist hoặc kênh YouTube vào ô phía trên để thêm vào đây.")
    private let playlistTable = NSTableView()

    // Center header & search
    private let centerGradient = GradientHeaderView()
    private let searchField = NSTextField()
    private let statusLabel = NSTextField(labelWithString: "")
    private var undoBtn: PillButton!
    private let contentHost = NSView()

    // Home view
    private let homeScroll = NSScrollView()
    private let homeStack = NSStackView()

    // Track list view (Top / List / Search)
    private let listContainer = NSView()
    private let listCover = ArtView(size: 148)
    private let listKindLabel = NSTextField(labelWithString: "")
    private let listHeadingLabel = NSTextField(labelWithString: "")
    private let listSummaryLabel = NSTextField(labelWithString: "")
    private var listPlayBtn: PlayCircleButton!
    private var listShuffleBtn: CircleIconButton!
    private let listEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private let trackTable = NSTableView()

    // Settings view
    private let settingsScroll = NSScrollView()
    private var qualityChips: [UInt32: PillButton] = [:]
    private var presetChips: [(String, [Int32], PillButton)] = []
    private let bassSlider = FlatSlider()
    private let midSlider = FlatSlider()
    private let trebleSlider = FlatSlider()
    private let bassValLabel = NSTextField(labelWithString: "0 dB")
    private let midValLabel = NSTextField(labelWithString: "0 dB")
    private let trebleValLabel = NSTextField(labelWithString: "0 dB")
    private let levelSwitch = NSSwitch()
    private let wavySwitch = NSSwitch()

    // Right panel ("Đang phát")
    private let rightGradient = GradientHeaderView()
    private var rightWatchBtn: PillButton!
    private let rightCover = ArtView(size: 244)
    private let rightTitle = NSTextField(wrappingLabelWithString: "")
    private let rightArtist = NSTextField(labelWithString: "")
    private let queueTable = NSTableView()

    // Bottom playback bar
    private let barCover = ArtView(size: 52)
    private let barTitle = NSTextField(labelWithString: "Chưa phát bài nào")
    private let barArtist = NSTextField(labelWithString: "⌃⌥P phát/dừng, ⌃⌥←/→ chuyển bài, ⌃⌥↑/↓ âm lượng")
    private var barShuffleBtn: CircleIconButton!
    private var barPrevBtn: CircleIconButton!
    private var barPlayBtn: PlayCircleButton!
    private var barNextBtn: CircleIconButton!
    private var barMixBtn: PillButton!
    private let posLabel = NSTextField(labelWithString: "")
    private let lenLabel = NSTextField(labelWithString: "")
    private let wavyBar = WavyProgressBar()
    private var barUndoBtn: CircleIconButton!
    private var barRemoveBtn: CircleIconButton!
    private var barWatchBtn: CircleIconButton!
    private let volIcon = NSImageView()
    private let volSlider = FlatSlider()

    // Video theater overlay
    private let theaterOverlay = TheaterOverlayView()
    private let theaterTopBar = NSView()
    private let theaterTitle = NSTextField(labelWithString: "")
    private let theaterClickArea = ClickableView()
    let videoStageView = VideoStageView()
    private let videoNoteLabel = NSTextField(wrappingLabelWithString: "")
    private var theaterConstraints: [NSLayoutConstraint] = []

    // First-run setup overlay
    private let setupOverlay = NSView()
    private let setupStatusLabel = NSTextField(wrappingLabelWithString: "")
    private var setupRetryBtn: PillButton!

    // Cached view models
    private var displayedTracks: [Track] = []
    private var displayedQueue: [Track] = []
    private var isScrubbing = false

    private func configureTruncating(_ f: NSTextField) {
        f.lineBreakMode = .byTruncatingTail
        f.maximumNumberOfLines = 1
        f.cell?.truncatesLastVisibleLine = true
        f.cell?.usesSingleLineMode = true
        f.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    private func configureWrapping(_ f: NSTextField) {
        f.lineBreakMode = .byWordWrapping
        f.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        f.setContentHuggingPriority(.defaultHigh, for: .vertical)
    }

    private func configureScroll(_ s: NSScrollView) {
        s.drawsBackground = false
        s.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        s.setContentCompressionResistancePriority(.init(1), for: .vertical)
    }

    init(controller: AppController) {
        self.controller = controller
        let vis = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let initW = min(1160, max(780, vis.width - 80))
        let initH = min(720, max(500, vis.height - 80))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: initW, height: initH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "UTube Mac"
        win.minSize = NSSize(width: 780, height: 500)
        win.backgroundColor = Theme.bg
        win.appearance = NSAppearance(named: .darkAqua)
        win.titlebarAppearsTransparent = true
        super.init(window: win)
        win.delegate = self

        controller.ui = self
        controller.video.attach(to: videoStageView)
        buildUI()
        updateAll()
        updateSetup()
        win.setContentSize(NSSize(width: initW, height: initH))
        win.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Window Delegate

    func windowDidResize(_ notification: Notification) {
        updateRightPanelVisibility()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateWindowLiveliness()
        if let w = window, !w.occlusionState.contains(.visible) {
            Store.trimMemory()
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        updateWindowLiveliness()
        Store.trimMemory()
    }

    func windowWillClose(_ notification: Notification) {
        controller.finishBeforeQuit()
        NSApp.terminate(nil)
    }

    func updateWindowLiveliness() {
        guard let w = window else { return }
        let visible = w.occlusionState.contains(.visible) && !w.isMiniaturized
        wavyBar.isLively = visible && !controller.isFullscreen
    }

    // MARK: - UI Construction

    private func buildUI() {
        guard let content = window?.contentView else { return }
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = Theme.bg.cgColor
        rootView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(rootView)

        NSLayoutConstraint.activate([
            rootView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            rootView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            rootView.topAnchor.constraint(equalTo: content.topAnchor),
            rootView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        for p in [sidebarPanel, centerPanel, rightPanel] {
            p.wantsLayer = true
            p.layer?.backgroundColor = Theme.panel.cgColor
            p.layer?.cornerRadius = 12
            p.layer?.masksToBounds = true
            p.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(p)
        }

        bottomBar.wantsLayer = true
        bottomBar.layer?.backgroundColor = Theme.bg.cgColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(bottomBar)

        rightPanelWidth = rightPanel.widthAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 8),
            bottomBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -8),
            bottomBar.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -6),
            bottomBar.heightAnchor.constraint(equalToConstant: 74),

            sidebarPanel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 8),
            sidebarPanel.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 8),
            sidebarPanel.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -8),
            sidebarPanel.widthAnchor.constraint(equalToConstant: 256),

            rightPanel.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -8),
            rightPanel.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 8),
            rightPanel.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -8),
            rightPanelWidth,

            centerPanel.leadingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor, constant: 8),
            centerPanel.trailingAnchor.constraint(equalTo: rightPanel.leadingAnchor, constant: -8),
            centerPanel.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 8),
            centerPanel.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -8),
        ])

        buildSidebar()
        buildCenterPanel()
        buildRightPanel()
        buildBottomBar()
        buildTheaterOverlay()
        buildSetupOverlay()
    }

    private func makeNavButton(symbol: String, title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: "  \(title)", target: self, action: action)
        btn.image = sfIcon(symbol, size: 15, weight: .semibold)
        btn.imagePosition = .imageLeading
        btn.alignment = .left
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        btn.font = .systemFont(ofSize: 13.5, weight: .semibold)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        return btn
    }

    private func buildSidebar() {
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 10
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        let logoView = NSImageView(image: LogoRenderer.makeImage(size: 56))
        logoView.imageScaling = .scaleProportionallyUpOrDown
        logoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logoView.widthAnchor.constraint(equalToConstant: 28),
            logoView.heightAnchor.constraint(equalToConstant: 28),
        ])
        let appTitle = NSTextField(labelWithString: "UTube Mac")
        appTitle.font = .systemFont(ofSize: 18, weight: .heavy)
        appTitle.textColor = Theme.text
        header.addArrangedSubview(logoView)
        header.addArrangedSubview(appTitle)

        navHomeBtn = makeNavButton(symbol: "house.fill", title: "Trang chủ", action: #selector(onNavHome))
        navTopBtn = makeNavButton(symbol: "star.fill", title: "Nghe nhiều", action: #selector(onNavTop))
        navSettingsBtn = makeNavButton(symbol: "gearshape.fill", title: "Cài đặt", action: #selector(onNavSettings))

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = Theme.raised.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let libRow = NSView()
        libRow.translatesAutoresizingMaskIntoConstraints = false
        let libLabel = NSTextField(labelWithString: "Thư viện")
        libLabel.font = .systemFont(ofSize: 14, weight: .bold)
        libLabel.textColor = Theme.text
        libLabel.translatesAutoresizingMaskIntoConstraints = false
        let syncBtn = CircleIconButton(symbol: "arrow.triangle.2.circlepath", pointSize: 13, diameter: 28, target: self, action: #selector(onSyncAll))
        syncBtn.toolTip = "Đồng bộ tất cả"
        libRow.addSubview(libLabel)
        libRow.addSubview(syncBtn)
        NSLayoutConstraint.activate([
            libRow.heightAnchor.constraint(equalToConstant: 32),
            libLabel.leadingAnchor.constraint(equalTo: libRow.leadingAnchor, constant: 6),
            libLabel.centerYAnchor.constraint(equalTo: libRow.centerYAnchor),
            syncBtn.trailingAnchor.constraint(equalTo: libRow.trailingAnchor),
            syncBtn.centerYAnchor.constraint(equalTo: libRow.centerYAnchor),
        ])

        sidebarEmptyLabel.font = .systemFont(ofSize: 12.5)
        sidebarEmptyLabel.textColor = Theme.muted
        sidebarEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        configureWrapping(sidebarEmptyLabel)

        let plScroll = NSScrollView()
        configureScroll(plScroll)
        plScroll.hasVerticalScroller = true
        plScroll.autohidesScrollers = true
        plScroll.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pl"))
        col.resizingMask = .autoresizingMask
        playlistTable.addTableColumn(col)
        playlistTable.headerView = nil
        playlistTable.backgroundColor = .clear
        playlistTable.selectionHighlightStyle = .none
        playlistTable.intercellSpacing = NSSize(width: 0, height: 4)
        playlistTable.rowHeight = 56
        playlistTable.dataSource = self
        playlistTable.delegate = self
        playlistTable.target = self
        playlistTable.action = #selector(onPlaylistClick)
        plScroll.documentView = playlistTable

        for v in [header, navHomeBtn!, navTopBtn!, navSettingsBtn!, divider, libRow, sidebarEmptyLabel, plScroll] {
            sidebarPanel.addSubview(v)
        }

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: sidebarPanel.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: sidebarPanel.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor, constant: -12),

            navHomeBtn.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            navHomeBtn.leadingAnchor.constraint(equalTo: sidebarPanel.leadingAnchor, constant: 10),
            navHomeBtn.trailingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor, constant: -10),

            navTopBtn.topAnchor.constraint(equalTo: navHomeBtn.bottomAnchor, constant: 4),
            navTopBtn.leadingAnchor.constraint(equalTo: navHomeBtn.leadingAnchor),
            navTopBtn.trailingAnchor.constraint(equalTo: navHomeBtn.trailingAnchor),

            navSettingsBtn.topAnchor.constraint(equalTo: navTopBtn.bottomAnchor, constant: 4),
            navSettingsBtn.leadingAnchor.constraint(equalTo: navHomeBtn.leadingAnchor),
            navSettingsBtn.trailingAnchor.constraint(equalTo: navHomeBtn.trailingAnchor),

            divider.topAnchor.constraint(equalTo: navSettingsBtn.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: sidebarPanel.leadingAnchor, constant: 12),
            divider.trailingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor, constant: -12),

            libRow.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 8),
            libRow.leadingAnchor.constraint(equalTo: sidebarPanel.leadingAnchor, constant: 10),
            libRow.trailingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor, constant: -10),

            sidebarEmptyLabel.topAnchor.constraint(equalTo: libRow.bottomAnchor, constant: 8),
            sidebarEmptyLabel.leadingAnchor.constraint(equalTo: sidebarPanel.leadingAnchor, constant: 16),
            sidebarEmptyLabel.trailingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor, constant: -16),

            plScroll.topAnchor.constraint(equalTo: libRow.bottomAnchor, constant: 6),
            plScroll.leadingAnchor.constraint(equalTo: sidebarPanel.leadingAnchor, constant: 8),
            plScroll.trailingAnchor.constraint(equalTo: sidebarPanel.trailingAnchor, constant: -8),
            plScroll.bottomAnchor.constraint(equalTo: sidebarPanel.bottomAnchor, constant: -8),
        ])
    }

    private func buildCenterPanel() {
        centerGradient.translatesAutoresizingMaskIntoConstraints = false
        centerPanel.addSubview(centerGradient)

        // Search pill bar
        let searchBox = NSView()
        searchBox.wantsLayer = true
        searchBox.layer?.backgroundColor = NSColor(srgbRed: 0x0d/255.0, green: 0x0b/255.0, blue: 0x0c/255.0, alpha: 0.78).cgColor
        searchBox.layer?.cornerRadius = 20
        searchBox.layer?.borderWidth = 1
        searchBox.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        searchBox.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = NSImageView(image: sfIcon("magnifyingglass", size: 14) ?? NSImage())
        searchIcon.contentTintColor = Theme.muted
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderAttributedString = NSAttributedString(
            string: "Tìm nhạc, video, hoặc dán link YouTube",
            attributes: [.foregroundColor: Theme.muted, .font: NSFont.systemFont(ofSize: 13.5)]
        )
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.textColor = Theme.text
        searchField.font = .systemFont(ofSize: 13.5)
        searchField.usesSingleLineMode = true
        searchField.lineBreakMode = .byTruncatingTail
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let pasteBtn = CircleIconButton(symbol: "doc.on.clipboard", pointSize: 14, diameter: 30, target: self, action: #selector(onPasteSubmit))
        pasteBtn.toolTip = "Dán link và mở"

        searchBox.addSubview(searchIcon)
        searchBox.addSubview(searchField)
        searchBox.addSubview(pasteBtn)

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = Theme.text
        configureTruncating(statusLabel)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        undoBtn = PillButton(title: "Hoàn tác", target: self, action: #selector(onUndo))
        undoBtn.inactiveBg = NSColor(white: 1, alpha: 0.14)
        undoBtn.inactiveFg = Theme.rust
        undoBtn.refreshStyle()
        undoBtn.isHidden = true

        contentHost.translatesAutoresizingMaskIntoConstraints = false

        for v in [searchBox, statusLabel, undoBtn!, contentHost] {
            centerPanel.addSubview(v)
        }

        NSLayoutConstraint.activate([
            centerGradient.leadingAnchor.constraint(equalTo: centerPanel.leadingAnchor),
            centerGradient.trailingAnchor.constraint(equalTo: centerPanel.trailingAnchor),
            centerGradient.topAnchor.constraint(equalTo: centerPanel.topAnchor),
            centerGradient.heightAnchor.constraint(equalToConstant: 280),

            searchBox.topAnchor.constraint(equalTo: centerPanel.topAnchor, constant: 14),
            searchBox.leadingAnchor.constraint(equalTo: centerPanel.leadingAnchor, constant: 16),
            searchBox.heightAnchor.constraint(equalToConstant: 40),
            searchBox.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            searchBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),

            searchIcon.leadingAnchor.constraint(equalTo: searchBox.leadingAnchor, constant: 14),
            searchIcon.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 16),

            pasteBtn.trailingAnchor.constraint(equalTo: searchBox.trailingAnchor, constant: -6),
            pasteBtn.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: pasteBtn.leadingAnchor, constant: -6),
            searchField.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor),

            undoBtn.trailingAnchor.constraint(equalTo: centerPanel.trailingAnchor, constant: -16),
            undoBtn.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor),
            undoBtn.widthAnchor.constraint(equalToConstant: 82),
            undoBtn.heightAnchor.constraint(equalToConstant: 28),

            statusLabel.leadingAnchor.constraint(equalTo: searchBox.trailingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: undoBtn.leadingAnchor, constant: -8),
            statusLabel.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor),

            contentHost.topAnchor.constraint(equalTo: searchBox.bottomAnchor, constant: 8),
            contentHost.leadingAnchor.constraint(equalTo: centerPanel.leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: centerPanel.trailingAnchor),
            contentHost.bottomAnchor.constraint(equalTo: centerPanel.bottomAnchor),
        ])

        buildHomeView()
        buildListView()
        buildSettingsView()
    }

    private func buildHomeView() {
        configureScroll(homeScroll)
        homeScroll.hasVerticalScroller = true
        homeScroll.autohidesScrollers = true
        homeScroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        homeStack.orientation = .vertical
        homeStack.alignment = .leading
        homeStack.spacing = 18
        homeStack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 24, right: 20)
        homeStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(homeStack)
        homeScroll.documentView = doc

        contentHost.addSubview(homeScroll)
        NSLayoutConstraint.activate([
            homeScroll.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            homeScroll.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            homeScroll.topAnchor.constraint(equalTo: contentHost.topAnchor),
            homeScroll.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: homeScroll.contentView.widthAnchor),
            homeStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            homeStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            homeStack.topAnchor.constraint(equalTo: doc.topAnchor),
            homeStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    private func buildListView() {
        listContainer.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(listContainer)

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        listCover.translatesAutoresizingMaskIntoConstraints = false

        listKindLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        listKindLabel.textColor = Theme.text
        configureTruncating(listKindLabel)
        listHeadingLabel.font = .systemFont(ofSize: 30, weight: .heavy)
        listHeadingLabel.textColor = Theme.text
        configureTruncating(listHeadingLabel)
        listSummaryLabel.font = .systemFont(ofSize: 13)
        listSummaryLabel.textColor = Theme.subText
        configureTruncating(listSummaryLabel)

        listPlayBtn = PlayCircleButton(diameter: 42, target: self, action: #selector(onPlayAll))
        listShuffleBtn = CircleIconButton(symbol: "shuffle", pointSize: 16, diameter: 36, target: self, action: #selector(onToggleShuffle))
        listShuffleBtn.toolTip = "Trộn bài"

        let btnRow = NSStackView(views: [listPlayBtn, listShuffleBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 10
        btnRow.alignment = .centerY

        let metaStack = NSStackView(views: [listKindLabel, listHeadingLabel, listSummaryLabel, btnRow])
        metaStack.orientation = .vertical
        metaStack.alignment = .leading
        metaStack.spacing = 6
        metaStack.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(listCover)
        header.addSubview(metaStack)

        listEmptyLabel.font = .systemFont(ofSize: 13.5)
        listEmptyLabel.textColor = Theme.muted
        listEmptyLabel.alignment = .center
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        configureWrapping(listEmptyLabel)

        let scroll = NSScrollView()
        configureScroll(scroll)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("track"))
        col.resizingMask = .autoresizingMask
        trackTable.addTableColumn(col)
        trackTable.headerView = nil
        trackTable.backgroundColor = .clear
        trackTable.selectionHighlightStyle = .none
        trackTable.intercellSpacing = NSSize(width: 0, height: 2)
        trackTable.rowHeight = 54
        trackTable.dataSource = self
        trackTable.delegate = self
        trackTable.target = self
        trackTable.action = #selector(onTrackClick)
        scroll.documentView = trackTable

        listContainer.addSubview(header)
        listContainer.addSubview(scroll)
        listContainer.addSubview(listEmptyLabel)

        NSLayoutConstraint.activate([
            listContainer.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            listContainer.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            listContainer.topAnchor.constraint(equalTo: contentHost.topAnchor),
            listContainer.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),

            header.topAnchor.constraint(equalTo: listContainer.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor, constant: -20),
            header.heightAnchor.constraint(equalToConstant: 162),

            listCover.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            listCover.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            metaStack.leadingAnchor.constraint(equalTo: listCover.trailingAnchor, constant: 18),
            metaStack.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            metaStack.bottomAnchor.constraint(equalTo: listCover.bottomAnchor),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor, constant: -8),

            listEmptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            listEmptyLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 40),
            listEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -48),
        ])
    }

    private func makeSettingsGroup(title: String, views: [NSView]) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = Theme.cardBg.cgColor
        box.layer?.cornerRadius = 12
        box.translatesAutoresizingMaskIntoConstraints = false

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 16, weight: .bold)
        heading.textColor = Theme.text

        let stack = NSStackView(views: [heading] + views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    private func makeBandRow(label: String, slider: FlatSlider, valLabel: NSTextField, index: Int) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let titleLbl = NSTextField(labelWithString: label)
        titleLbl.font = .systemFont(ofSize: 13)
        titleLbl.textColor = Theme.text
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        slider.minValue = -12; slider.maxValue = 12; slider.centered = true
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.onChange = { [weak self] v, done in
            guard let self = self else { return }
            self.controller.lib.tone[index] = Int32(v.rounded())
            self.controller.applySettings()
            self.updateSettingsUI()
            if done { self.controller.save() }
        }

        valLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        valLabel.textColor = Theme.muted
        valLabel.alignment = .right
        valLabel.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(titleLbl); row.addSubview(slider); row.addSubview(valLabel)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 28),
            titleLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            titleLbl.widthAnchor.constraint(equalToConstant: 50),
            titleLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            valLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            valLabel.widthAnchor.constraint(equalToConstant: 48),
            valLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: titleLbl.trailingAnchor, constant: 12),
            slider.trailingAnchor.constraint(equalTo: valLabel.leadingAnchor, constant: -12),
            slider.heightAnchor.constraint(equalToConstant: 24),
            slider.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    private func makeSwitchRow(title: String, note: String, sw: NSSwitch, action: Selector) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13.5, weight: .semibold)
        t.textColor = Theme.text
        configureTruncating(t)
        let n = NSTextField(wrappingLabelWithString: note)
        n.font = .systemFont(ofSize: 12)
        n.textColor = Theme.muted
        configureWrapping(n)
        let textStack = NSStackView(views: [t, n])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        sw.target = self; sw.action = action
        sw.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(textStack); row.addSubview(sw)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            textStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 4),
            textStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -4),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: sw.leadingAnchor, constant: -16),
            sw.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            sw.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    private func buildSettingsView() {
        configureScroll(settingsScroll)
        settingsScroll.hasVerticalScroller = true
        settingsScroll.autohidesScrollers = true
        settingsScroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 24, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let bigTitle = NSTextField(labelWithString: "Cài đặt")
        bigTitle.font = .systemFont(ofSize: 30, weight: .heavy)
        bigTitle.textColor = Theme.text
        stack.addArrangedSubview(bigTitle)

        // Video Quality group
        let qNote = NSTextField(wrappingLabelWithString: "Độ phân giải video tối đa. Mức thấp nhẹ máy và tốn ít mạng hơn, áp dụng từ lần mở hình tiếp theo.")
        qNote.font = .systemFont(ofSize: 12); qNote.textColor = Theme.muted
        configureWrapping(qNote)
        let qRow = NSStackView()
        qRow.orientation = .horizontal; qRow.spacing = 8
        for q: UInt32 in [360, 480, 720, 1080] {
            let chip = PillButton(title: "\(q)p", target: self, action: #selector(onQualityChip(_:)))
            chip.tag = Int(q)
            NSLayoutConstraint.activate([chip.widthAnchor.constraint(equalToConstant: 68), chip.heightAnchor.constraint(equalToConstant: 32)])
            qualityChips[q] = chip
            qRow.addArrangedSubview(chip)
        }
        let imgGroup = makeSettingsGroup(title: "Hình ảnh", views: [qNote, qRow])

        // Audio EQ + Leveling group
        let aNote = NSTextField(wrappingLabelWithString: "App luôn lấy luồng AAC tốt nhất YouTube cho nghe không cần đăng nhập (~130 kbps). Chỉnh âm sắc bên dưới có tác dụng ngay.")
        aNote.font = .systemFont(ofSize: 12); aNote.textColor = Theme.muted
        configureWrapping(aNote)
        let pRow = NSStackView()
        pRow.orientation = .horizontal; pRow.spacing = 8
        let presets: [(String, [Int32])] = [
            ("Gốc", [0, 0, 0]),
            ("Bass mạnh", [7, 0, 1]),
            ("Rõ giọng", [-3, 4, 1]),
            ("Sáng", [0, 0, 5]),
            ("Dịu", [-2, 0, -5]),
        ]
        for (i, (name, vals)) in presets.enumerated() {
            let chip = PillButton(title: name, target: self, action: #selector(onPresetChip(_:)))
            chip.tag = i
            NSLayoutConstraint.activate([chip.widthAnchor.constraint(greaterThanOrEqualToConstant: 78), chip.heightAnchor.constraint(equalToConstant: 32)])
            presetChips.append((name, vals, chip))
            pRow.addArrangedSubview(chip)
        }
        let bassRow = makeBandRow(label: "Trầm", slider: bassSlider, valLabel: bassValLabel, index: 0)
        let midRow = makeBandRow(label: "Giữa", slider: midSlider, valLabel: midValLabel, index: 1)
        let trebleRow = makeBandRow(label: "Cao", slider: trebleSlider, valLabel: trebleValLabel, index: 2)
        let levelRow = makeSwitchRow(title: "Cân bằng âm lượng", note: "Bài quá to được hạ xuống, bài quá nhỏ được nâng lên", sw: levelSwitch, action: #selector(onLevelSwitch))
        let audioGroup = makeSettingsGroup(title: "Âm thanh", views: [aNote, pRow, bassRow, midRow, trebleRow, levelRow])

        // Interface group
        let wavyRow = makeSwitchRow(title: "Thanh thời gian gợn sóng", note: "Vẽ bằng GPU CoreAnimation, tự nghỉ khi thu nhỏ cửa sổ", sw: wavySwitch, action: #selector(onWavySwitch))
        let uiGroup = makeSettingsGroup(title: "Giao diện", views: [wavyRow])

        for g in [imgGroup, audioGroup, uiGroup] {
            stack.addArrangedSubview(g)
            g.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        for r in [bassRow, midRow, trebleRow, levelRow] {
            r.widthAnchor.constraint(equalTo: audioGroup.widthAnchor, constant: -36).isActive = true
        }
        wavyRow.widthAnchor.constraint(equalTo: uiGroup.widthAnchor, constant: -36).isActive = true

        doc.addSubview(stack)
        settingsScroll.documentView = doc
        contentHost.addSubview(settingsScroll)
        NSLayoutConstraint.activate([
            settingsScroll.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            settingsScroll.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            settingsScroll.topAnchor.constraint(equalTo: contentHost.topAnchor),
            settingsScroll.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: settingsScroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    private func buildRightPanel() {
        let contentBox = NSView()
        contentBox.translatesAutoresizingMaskIntoConstraints = false
        rightPanel.addSubview(contentBox)
        NSLayoutConstraint.activate([
            contentBox.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor),
            contentBox.topAnchor.constraint(equalTo: rightPanel.topAnchor),
            contentBox.bottomAnchor.constraint(equalTo: rightPanel.bottomAnchor),
            contentBox.widthAnchor.constraint(equalToConstant: 280),
        ])

        rightGradient.translatesAutoresizingMaskIntoConstraints = false
        contentBox.addSubview(rightGradient)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        let lbl = NSTextField(labelWithString: "Đang phát")
        lbl.font = .systemFont(ofSize: 14, weight: .bold)
        lbl.textColor = Theme.text
        lbl.translatesAutoresizingMaskIntoConstraints = false

        rightWatchBtn = PillButton(title: "Xem video", target: self, action: #selector(onToggleWatch))
        rightWatchBtn.inactiveBg = NSColor(white: 1, alpha: 0.14)
        rightWatchBtn.refreshStyle()
        topRow.addSubview(lbl); topRow.addSubview(rightWatchBtn)

        rightCover.translatesAutoresizingMaskIntoConstraints = false
        rightTitle.font = .systemFont(ofSize: 17, weight: .bold)
        rightTitle.textColor = Theme.text
        rightTitle.maximumNumberOfLines = 2
        rightTitle.lineBreakMode = .byTruncatingTail
        configureWrapping(rightTitle)
        rightTitle.translatesAutoresizingMaskIntoConstraints = false

        rightArtist.font = .systemFont(ofSize: 13)
        rightArtist.textColor = Theme.subText
        configureTruncating(rightArtist)
        rightArtist.translatesAutoresizingMaskIntoConstraints = false

        let upNextLbl = NSTextField(labelWithString: "Tiếp theo")
        upNextLbl.font = .systemFont(ofSize: 14, weight: .bold)
        upNextLbl.textColor = Theme.text
        upNextLbl.translatesAutoresizingMaskIntoConstraints = false

        let qScroll = NSScrollView()
        configureScroll(qScroll)
        qScroll.hasVerticalScroller = true
        qScroll.autohidesScrollers = true
        qScroll.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("queue"))
        col.resizingMask = .autoresizingMask
        queueTable.addTableColumn(col)
        queueTable.headerView = nil
        queueTable.backgroundColor = .clear
        queueTable.selectionHighlightStyle = .none
        queueTable.intercellSpacing = NSSize(width: 0, height: 2)
        queueTable.rowHeight = 50
        queueTable.dataSource = self
        queueTable.delegate = self
        queueTable.target = self
        queueTable.action = #selector(onQueueClick)
        qScroll.documentView = queueTable

        for v in [topRow, rightCover, rightTitle, rightArtist, upNextLbl, qScroll] {
            contentBox.addSubview(v)
        }

        NSLayoutConstraint.activate([
            rightGradient.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor),
            rightGradient.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor),
            rightGradient.topAnchor.constraint(equalTo: contentBox.topAnchor),
            rightGradient.heightAnchor.constraint(equalToConstant: 360),

            topRow.topAnchor.constraint(equalTo: contentBox.topAnchor, constant: 14),
            topRow.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor, constant: 16),
            topRow.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor, constant: -16),
            topRow.heightAnchor.constraint(equalToConstant: 28),
            lbl.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            lbl.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            rightWatchBtn.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            rightWatchBtn.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            rightWatchBtn.widthAnchor.constraint(equalToConstant: 96),
            rightWatchBtn.heightAnchor.constraint(equalToConstant: 28),

            rightCover.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 12),
            rightCover.centerXAnchor.constraint(equalTo: contentBox.centerXAnchor),

            rightTitle.topAnchor.constraint(equalTo: rightCover.bottomAnchor, constant: 12),
            rightTitle.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor, constant: 16),
            rightTitle.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor, constant: -16),

            rightArtist.topAnchor.constraint(equalTo: rightTitle.bottomAnchor, constant: 4),
            rightArtist.leadingAnchor.constraint(equalTo: rightTitle.leadingAnchor),
            rightArtist.trailingAnchor.constraint(equalTo: rightTitle.trailingAnchor),

            upNextLbl.topAnchor.constraint(equalTo: rightArtist.bottomAnchor, constant: 14),
            upNextLbl.leadingAnchor.constraint(equalTo: rightTitle.leadingAnchor),

            qScroll.topAnchor.constraint(equalTo: upNextLbl.bottomAnchor, constant: 6),
            qScroll.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor, constant: 10),
            qScroll.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor, constant: -10),
            qScroll.bottomAnchor.constraint(equalTo: contentBox.bottomAnchor, constant: -10),
        ])
    }

    private func buildBottomBar() {
        // Left: now playing info
        barCover.translatesAutoresizingMaskIntoConstraints = false
        barTitle.font = .systemFont(ofSize: 13.5, weight: .semibold)
        barTitle.textColor = Theme.text
        configureTruncating(barTitle)
        barArtist.font = .systemFont(ofSize: 11.5)
        barArtist.textColor = Theme.muted
        configureTruncating(barArtist)

        let infoStack = NSStackView(views: [barTitle, barArtist])
        infoStack.orientation = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 2
        infoStack.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        infoStack.translatesAutoresizingMaskIntoConstraints = false

        let leftBox = NSView()
        leftBox.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        leftBox.translatesAutoresizingMaskIntoConstraints = false
        leftBox.addSubview(barCover); leftBox.addSubview(infoStack)

        // Center: controls + wavy bar
        barShuffleBtn = CircleIconButton(symbol: "shuffle", pointSize: 14, diameter: 32, target: self, action: #selector(onToggleShuffle))
        barShuffleBtn.toolTip = "Trộn bài"
        barPrevBtn = CircleIconButton(symbol: "backward.end.fill", pointSize: 15, diameter: 32, target: self, action: #selector(onPrev))
        barPlayBtn = PlayCircleButton(diameter: 38, target: self, action: #selector(onTogglePlay))
        barNextBtn = CircleIconButton(symbol: "forward.end.fill", pointSize: 15, diameter: 32, target: self, action: #selector(onNext))
        barMixBtn = PillButton(title: "Mix 6s", target: self, action: #selector(onCycleMix))
        NSLayoutConstraint.activate([barMixBtn.widthAnchor.constraint(equalToConstant: 62), barMixBtn.heightAnchor.constraint(equalToConstant: 24)])

        let ctrlRow = NSStackView(views: [barShuffleBtn, barPrevBtn, barPlayBtn, barNextBtn, barMixBtn])
        ctrlRow.orientation = .horizontal
        ctrlRow.spacing = 12
        ctrlRow.alignment = .centerY
        ctrlRow.translatesAutoresizingMaskIntoConstraints = false

        posLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        posLabel.textColor = Theme.muted
        posLabel.alignment = .right
        posLabel.translatesAutoresizingMaskIntoConstraints = false

        lenLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        lenLabel.textColor = Theme.muted
        lenLabel.alignment = .left
        lenLabel.translatesAutoresizingMaskIntoConstraints = false

        wavyBar.translatesAutoresizingMaskIntoConstraints = false
        wavyBar.onScrub = { [weak self] f in
            guard let self = self, let t = self.controller.currentTrack else { return }
            self.isScrubbing = true
            self.posLabel.textColor = Theme.text
            self.posLabel.stringValue = formatDuration(UInt32(f * Float(t.secs)))
        }
        wavyBar.onSeek = { [weak self] f in
            guard let self = self, let t = self.controller.currentTrack else { return }
            self.isScrubbing = false
            self.posLabel.textColor = Theme.muted
            self.controller.seek(to: f * Float(t.secs))
        }

        let centerBox = NSView()
        centerBox.translatesAutoresizingMaskIntoConstraints = false
        centerBox.addSubview(ctrlRow)
        centerBox.addSubview(posLabel)
        centerBox.addSubview(wavyBar)
        centerBox.addSubview(lenLabel)

        // Right: undo, remove, video, volume
        barUndoBtn = CircleIconButton(symbol: "arrow.uturn.backward", pointSize: 14, diameter: 30, target: self, action: #selector(onUndo))
        barUndoBtn.toolTip = "Hoàn tác"
        barRemoveBtn = CircleIconButton(symbol: "trash", pointSize: 14, diameter: 30, target: self, action: #selector(onRemoveCurrent))
        barRemoveBtn.toolTip = "Gỡ bài đang phát"
        barWatchBtn = CircleIconButton(symbol: "play.rectangle.fill", pointSize: 15, diameter: 32, target: self, action: #selector(onToggleWatch))
        barWatchBtn.toolTip = "Xem video"

        volIcon.image = sfIcon("speaker.wave.2.fill", size: 14)
        volIcon.contentTintColor = Theme.muted
        volIcon.translatesAutoresizingMaskIntoConstraints = false

        volSlider.minValue = 0; volSlider.maxValue = 100; volSlider.centered = false
        volSlider.value = CGFloat(controller.lib.volume)
        volSlider.translatesAutoresizingMaskIntoConstraints = false
        volSlider.onChange = { [weak self] v, done in
            self?.controller.setVolume(Float(v))
            if done { self?.controller.save() }
        }

        let rightBox = NSStackView(views: [barUndoBtn, barRemoveBtn, barWatchBtn, volIcon, volSlider])
        rightBox.orientation = .horizontal
        rightBox.spacing = 8
        rightBox.alignment = .centerY
        rightBox.translatesAutoresizingMaskIntoConstraints = false

        bottomBar.addSubview(leftBox)
        bottomBar.addSubview(centerBox)
        bottomBar.addSubview(rightBox)

        NSLayoutConstraint.activate([
            leftBox.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 6),
            leftBox.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            leftBox.widthAnchor.constraint(equalTo: bottomBar.widthAnchor, multiplier: 0.27),
            leftBox.heightAnchor.constraint(equalToConstant: 56),
            barCover.leadingAnchor.constraint(equalTo: leftBox.leadingAnchor),
            barCover.centerYAnchor.constraint(equalTo: leftBox.centerYAnchor),
            infoStack.leadingAnchor.constraint(equalTo: barCover.trailingAnchor, constant: 10),
            infoStack.trailingAnchor.constraint(equalTo: leftBox.trailingAnchor),
            infoStack.centerYAnchor.constraint(equalTo: leftBox.centerYAnchor),

            rightBox.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -8),
            rightBox.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            volIcon.widthAnchor.constraint(equalToConstant: 18),
            volSlider.widthAnchor.constraint(equalToConstant: 112),
            volSlider.heightAnchor.constraint(equalToConstant: 20),

            centerBox.leadingAnchor.constraint(equalTo: leftBox.trailingAnchor, constant: 12),
            centerBox.trailingAnchor.constraint(equalTo: rightBox.leadingAnchor, constant: -12),
            centerBox.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            centerBox.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),

            ctrlRow.topAnchor.constraint(equalTo: centerBox.topAnchor, constant: 4),
            ctrlRow.centerXAnchor.constraint(equalTo: centerBox.centerXAnchor),

            posLabel.leadingAnchor.constraint(equalTo: centerBox.leadingAnchor),
            posLabel.bottomAnchor.constraint(equalTo: centerBox.bottomAnchor, constant: -6),
            posLabel.widthAnchor.constraint(equalToConstant: 48),

            lenLabel.trailingAnchor.constraint(equalTo: centerBox.trailingAnchor),
            lenLabel.bottomAnchor.constraint(equalTo: centerBox.bottomAnchor, constant: -6),
            lenLabel.widthAnchor.constraint(equalToConstant: 48),

            wavyBar.leadingAnchor.constraint(equalTo: posLabel.trailingAnchor, constant: 8),
            wavyBar.trailingAnchor.constraint(equalTo: lenLabel.leadingAnchor, constant: -8),
            wavyBar.centerYAnchor.constraint(equalTo: posLabel.centerYAnchor),
            wavyBar.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    private func buildTheaterOverlay() {
        theaterOverlay.wantsLayer = true
        theaterOverlay.layer?.backgroundColor = NSColor.black.cgColor
        theaterOverlay.layer?.cornerRadius = 12
        theaterOverlay.layer?.masksToBounds = true
        theaterOverlay.isHidden = true
        theaterOverlay.translatesAutoresizingMaskIntoConstraints = false
        theaterOverlay.onKey = { [weak self] ev in
            guard let self = self else { return false }
            switch ev.keyCode {
            case 53: // Esc
                if self.controller.isFullscreen { self.controller.setFullscreen(false) }
                else { self.controller.unwatch() }
                return true
            case 49: // Space
                self.controller.togglePlayPause(); return true
            case 3: // F
                self.controller.setFullscreen(!self.controller.isFullscreen); return true
            case 123: // Left
                self.controller.nudge(delta: -10); return true
            case 124: // Right
                self.controller.nudge(delta: 10); return true
            default:
                return false
            }
        }

        theaterTopBar.translatesAutoresizingMaskIntoConstraints = false
        theaterTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        theaterTitle.textColor = Theme.text
        configureTruncating(theaterTitle)
        theaterTitle.translatesAutoresizingMaskIntoConstraints = false

        let fullBtn = CircleIconButton(symbol: "arrow.up.left.and.arrow.down.right", pointSize: 13, diameter: 32, target: self, action: #selector(onToggleFullscreen))
        fullBtn.toolTip = "Toàn màn hình (F)"
        let closeBtn = CircleIconButton(symbol: "xmark", pointSize: 13, diameter: 32, target: self, action: #selector(onToggleWatch))
        closeBtn.toolTip = "Đóng hình (Esc)"

        theaterTopBar.addSubview(theaterTitle)
        theaterTopBar.addSubview(fullBtn)
        theaterTopBar.addSubview(closeBtn)

        theaterClickArea.normalColor = .black
        theaterClickArea.hoverColor = .black
        theaterClickArea.translatesAutoresizingMaskIntoConstraints = false
        theaterClickArea.onClick = { [weak self] in self?.controller.togglePlayPause() }
        theaterClickArea.onDoubleClick = { [weak self] in
            guard let self = self else { return }
            self.controller.setFullscreen(!self.controller.isFullscreen)
        }

        videoStageView.translatesAutoresizingMaskIntoConstraints = false
        videoNoteLabel.font = .systemFont(ofSize: 14)
        videoNoteLabel.textColor = Theme.muted
        videoNoteLabel.alignment = .center
        videoNoteLabel.translatesAutoresizingMaskIntoConstraints = false

        theaterClickArea.addSubview(videoStageView)
        theaterClickArea.addSubview(videoNoteLabel)

        theaterOverlay.addSubview(theaterTopBar)
        theaterOverlay.addSubview(theaterClickArea)
        rootView.addSubview(theaterOverlay)

        NSLayoutConstraint.activate([
            theaterTopBar.topAnchor.constraint(equalTo: theaterOverlay.topAnchor),
            theaterTopBar.leadingAnchor.constraint(equalTo: theaterOverlay.leadingAnchor),
            theaterTopBar.trailingAnchor.constraint(equalTo: theaterOverlay.trailingAnchor),
            theaterTopBar.heightAnchor.constraint(equalToConstant: 44),

            closeBtn.trailingAnchor.constraint(equalTo: theaterTopBar.trailingAnchor, constant: -8),
            closeBtn.centerYAnchor.constraint(equalTo: theaterTopBar.centerYAnchor),
            fullBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -4),
            fullBtn.centerYAnchor.constraint(equalTo: theaterTopBar.centerYAnchor),
            theaterTitle.leadingAnchor.constraint(equalTo: theaterTopBar.leadingAnchor, constant: 16),
            theaterTitle.trailingAnchor.constraint(lessThanOrEqualTo: fullBtn.leadingAnchor, constant: -8),
            theaterTitle.centerYAnchor.constraint(equalTo: theaterTopBar.centerYAnchor),

            theaterClickArea.topAnchor.constraint(equalTo: theaterTopBar.bottomAnchor),
            theaterClickArea.leadingAnchor.constraint(equalTo: theaterOverlay.leadingAnchor),
            theaterClickArea.trailingAnchor.constraint(equalTo: theaterOverlay.trailingAnchor),
            theaterClickArea.bottomAnchor.constraint(equalTo: theaterOverlay.bottomAnchor),

            videoStageView.leadingAnchor.constraint(equalTo: theaterClickArea.leadingAnchor),
            videoStageView.trailingAnchor.constraint(equalTo: theaterClickArea.trailingAnchor),
            videoStageView.topAnchor.constraint(equalTo: theaterClickArea.topAnchor),
            videoStageView.bottomAnchor.constraint(equalTo: theaterClickArea.bottomAnchor),

            videoNoteLabel.centerXAnchor.constraint(equalTo: theaterClickArea.centerXAnchor),
            videoNoteLabel.centerYAnchor.constraint(equalTo: theaterClickArea.centerYAnchor),
            videoNoteLabel.widthAnchor.constraint(lessThanOrEqualTo: theaterClickArea.widthAnchor, constant: -60),
        ])

        pinTheater(fullscreen: false)
    }

    private func pinTheater(fullscreen: Bool) {
        NSLayoutConstraint.deactivate(theaterConstraints)
        theaterOverlay.layer?.cornerRadius = fullscreen ? 0 : 12
        theaterTopBar.isHidden = fullscreen
        if fullscreen {
            theaterConstraints = [
                theaterOverlay.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
                theaterOverlay.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
                theaterOverlay.topAnchor.constraint(equalTo: rootView.topAnchor),
                theaterOverlay.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            ]
        } else {
            theaterConstraints = [
                theaterOverlay.leadingAnchor.constraint(equalTo: centerPanel.leadingAnchor),
                theaterOverlay.trailingAnchor.constraint(equalTo: centerPanel.trailingAnchor),
                theaterOverlay.topAnchor.constraint(equalTo: centerPanel.topAnchor),
                theaterOverlay.bottomAnchor.constraint(equalTo: centerPanel.bottomAnchor),
            ]
        }
        NSLayoutConstraint.activate(theaterConstraints)
    }

    private func buildSetupOverlay() {
        setupOverlay.wantsLayer = true
        setupOverlay.layer?.backgroundColor = NSColor(srgbRed: 0x0d/255.0, green: 0x0b/255.0, blue: 0x0c/255.0, alpha: 0.94).cgColor
        setupOverlay.isHidden = true
        setupOverlay.translatesAutoresizingMaskIntoConstraints = false

        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = Theme.panel.cgColor
        card.layer?.cornerRadius = 14
        card.translatesAutoresizingMaskIntoConstraints = false

        let logo = NSImageView(image: LogoRenderer.makeImage(size: 112))
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: 56), logo.heightAnchor.constraint(equalToConstant: 56)])

        let heading = NSTextField(labelWithString: "Thiết lập lần đầu")
        heading.font = .systemFont(ofSize: 20, weight: .bold)
        heading.textColor = Theme.text

        setupStatusLabel.font = .systemFont(ofSize: 13.5)
        setupStatusLabel.textColor = Theme.muted
        setupStatusLabel.alignment = .center

        setupRetryBtn = PillButton(title: "Thử lại", target: self, action: #selector(onRetrySetup))
        setupRetryBtn.active = true
        NSLayoutConstraint.activate([setupRetryBtn.widthAnchor.constraint(equalToConstant: 120), setupRetryBtn.heightAnchor.constraint(equalToConstant: 36)])

        let stack = NSStackView(views: [logo, heading, setupStatusLabel, setupRetryBtn])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        setupOverlay.addSubview(card)
        rootView.addSubview(setupOverlay)

        NSLayoutConstraint.activate([
            setupOverlay.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            setupOverlay.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            setupOverlay.topAnchor.constraint(equalTo: rootView.topAnchor),
            setupOverlay.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            card.centerXAnchor.constraint(equalTo: setupOverlay.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: setupOverlay.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 440),
            card.heightAnchor.constraint(equalToConstant: 260),

            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),
        ])
    }

    // MARK: - UI State Updates

    func updateAll() {
        updateSidebar()
        updateCenterContent()
        updateQueueAndNowPlaying()
        updatePlaybackBar()
        updateStatus()
        updateSettingsUI()
        updateVideoOverlay()
    }

    private func styleNav(_ btn: NSButton, selected: Bool) {
        btn.layer?.backgroundColor = selected ? Theme.raised.cgColor : NSColor.clear.cgColor
        btn.contentTintColor = selected ? Theme.rust : Theme.muted
        btn.attributedTitle = NSAttributedString(
            string: btn.title,
            attributes: [
                .foregroundColor: selected ? Theme.text : Theme.muted,
                .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
            ]
        )
    }

    func updateSidebar() {
        styleNav(navHomeBtn, selected: controller.view == .home)
        styleNav(navTopBtn, selected: controller.view == .top)
        styleNav(navSettingsBtn, selected: controller.view == .settings)
        sidebarEmptyLabel.isHidden = !controller.lib.playlists.isEmpty
        playlistTable.reloadData()
    }

    func updateCenterContent() {
        homeScroll.isHidden = (controller.view != .home)
        settingsScroll.isHidden = (controller.view != .settings)
        listContainer.isHidden = (controller.view == .home || controller.view == .settings)

        switch controller.view {
        case .home:
            rebuildHomeContent()
            if let cur = controller.currentTrack {
                centerGradient.setTint(ArtCache.shared.tint(for: cur.id))
            } else {
                centerGradient.setTint(ArtCache.defaultTint)
            }
        case .settings:
            centerGradient.setTint(ArtCache.defaultTint)
            updateSettingsUI()
        case .top, .list, .search:
            displayedTracks = controller.visibleTracks()
            let (kind, head, empty): (String, String, String)
            switch controller.view {
            case .top:
                (kind, head, empty) = ("Dành cho bạn", "Nghe nhiều", "Các bài bạn nghe trên 30 giây sẽ hiện ở đây, bài nghe nhiều nhất đứng đầu.")
            case .list(let u):
                let pl = controller.lib.playlists.first(where: { $0.url == u })
                let k = u.hasSuffix("/videos") ? "Kênh" : "Playlist"
                let e = controller.wrongLists[u] ?? ((pl?.synced ?? 0) == 0 ? "Đang nạp danh sách bài…" : "Playlist này không có bài nào phát được.")
                (kind, head, empty) = (k, pl?.title ?? "Playlist", e)
            case .search(let h, _):
                (kind, head, empty) = ("Tìm kiếm", h, "Không tìm thấy bài nào.")
            default:
                (kind, head, empty) = ("", "", "")
            }
            listKindLabel.stringValue = kind
            listHeadingLabel.stringValue = head
            listEmptyLabel.stringValue = empty
            listEmptyLabel.isHidden = !displayedTracks.isEmpty

            let mins = displayedTracks.reduce(UInt64(0)) { $0 + UInt64($1.secs) } / 60
            let durStr = mins >= 60 ? "\(mins / 60) giờ \(mins % 60) phút" : "\(mins) phút"
            listSummaryLabel.stringValue = displayedTracks.isEmpty ? "" : "\(displayedTracks.count) bài, \(durStr)"

            listShuffleBtn.active = controller.lib.shuffle
            listCover.setCover(displayedTracks.first?.id ?? "") { [weak self] tint in
                self?.centerGradient.setTint(tint)
            }
            trackTable.reloadData()
        }
    }

    private func rebuildHomeContent() {
        homeStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let greet = NSTextField(labelWithString: controller.greeting())
        greet.font = .systemFont(ofSize: 30, weight: .heavy)
        greet.textColor = Theme.text
        homeStack.addArrangedSubview(greet)

        let top = Array(controller.lib.mostPlayed().prefix(8))
        if !top.isEmpty {
            homeStack.addArrangedSubview(makeSectionHeading("Nghe lại"))
            let grid = makeCardWrapRow(cards: top.enumerated().map { idx, t in
                makeMediaCard(coverID: t.id, title: t.title, sub: t.artist, onHover: { [weak self] in
                    self?.controller.hintTrack(t.id)
                }, onClick: { [weak self] in
                    guard let self = self else { return }
                    self.controller.start(queue: self.controller.lib.mostPlayed(), index: idx, source: nil)
                })
            })
            homeStack.addArrangedSubview(grid)
            grid.widthAnchor.constraint(equalTo: homeStack.widthAnchor, constant: -40).isActive = true
        }

        if !controller.lib.playlists.isEmpty {
            homeStack.addArrangedSubview(makeSectionHeading("Thư viện của bạn"))
            let playlists = Array(controller.lib.playlists.prefix(12))
            let grid = makeCardWrapRow(cards: playlists.enumerated().map { idx, pl in
                let sub = (pl.synced == 0 && controller.loadingLists.contains(pl.url)) ? "Đang nạp…"
                    : (controller.wrongLists[pl.url] != nil && pl.tracks.isEmpty) ? "Không nạp được"
                    : (pl.synced == 0 ? "Bấm để nạp" : "\(pl.tracks.count) bài")
                return makeMediaCard(coverID: pl.tracks.first?.id ?? "", title: pl.title, sub: sub, onHover: {}, onClick: { [weak self] in
                    self?.controller.pickNavigation(.list(pl.url))
                })
            })
            homeStack.addArrangedSubview(grid)
            grid.widthAnchor.constraint(equalTo: homeStack.widthAnchor, constant: -40).isActive = true
        }

        homeStack.addArrangedSubview(makeSectionHeading("Khám phá"))
        let genres: [(String, String, NSColor, NSColor)] = [
            ("Nhạc trẻ Việt", "nhạc trẻ việt hay nhất", NSColor(srgbRed: 0xd9/255, green: 0x46/255, blue: 0x6f/255, alpha: 1), NSColor(srgbRed: 0x7a/255, green: 0x23/255, blue: 0x50/255, alpha: 1)),
            ("Lofi thư giãn", "lofi chill mix", NSColor(srgbRed: 0x4c/255, green: 0x6f/255, blue: 0xd8/255, alpha: 1), NSColor(srgbRed: 0x26/255, green: 0x3a/255, blue: 0x86/255, alpha: 1)),
            ("Rap Việt", "rap việt hay nhất", NSColor(srgbRed: 0xd6/255, green: 0x7a/255, blue: 0x2c/255, alpha: 1), NSColor(srgbRed: 0x7c/255, green: 0x3a/255, blue: 0x16/255, alpha: 1)),
            ("EDM chơi game", "gaming music mix edm", NSColor(srgbRed: 0x14/255, green: 0x99/255, blue: 0x7f/255, alpha: 1), NSColor(srgbRed: 0x0b/255, green: 0x4d/255, blue: 0x4d/255, alpha: 1)),
            ("Podcast Việt", "podcast tiếng việt", NSColor(srgbRed: 0x8a/255, green: 0x4f/255, blue: 0xd0/255, alpha: 1), NSColor(srgbRed: 0x44/255, green: 0x26/255, blue: 0x7a/255, alpha: 1)),
            ("Acoustic", "acoustic cover nhẹ nhàng", NSColor(srgbRed: 0x4f/255, green: 0x8f/255, blue: 0x3d/255, alpha: 1), NSColor(srgbRed: 0x26/255, green: 0x50/255, blue: 0x1f/255, alpha: 1)),
        ]
        let grid = NSGridView(numberOfColumns: 2, rows: 3)
        grid.rowSpacing = 12; grid.columnSpacing = 12
        grid.translatesAutoresizingMaskIntoConstraints = false
        for (i, (name, q, c1, c2)) in genres.enumerated() {
            let card = makeGenreCard(name: name, a: c1, b: c2) { [weak self] in self?.controller.submit(q) }
            grid.cell(atColumnIndex: i % 2, rowIndex: i / 2).contentView = card
        }
        homeStack.addArrangedSubview(grid)
        grid.widthAnchor.constraint(equalTo: homeStack.widthAnchor, constant: -40).isActive = true
    }

    private func makeSectionHeading(_ title: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 20, weight: .bold)
        lbl.textColor = Theme.text
        return lbl
    }

    private func makeCardWrapRow(cards: [NSView]) -> NSView {
        let scroll = NSScrollView()
        configureScroll(scroll)
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let cardW: CGFloat = 156
        let cardH: CGFloat = 204
        let gap: CGFloat = 12
        let totalW = max(cardW, CGFloat(cards.count) * (cardW + gap) - gap)
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: totalW, height: cardH))
        doc.translatesAutoresizingMaskIntoConstraints = true
        for (i, card) in cards.enumerated() {
            card.translatesAutoresizingMaskIntoConstraints = true
            card.frame = NSRect(x: CGFloat(i) * (cardW + gap), y: 0, width: cardW, height: cardH)
            doc.addSubview(card)
        }
        scroll.documentView = doc
        scroll.heightAnchor.constraint(equalToConstant: 214).isActive = true
        return scroll
    }

    private func makeMediaCard(coverID: String, title: String, sub: String, onHover: @escaping () -> Void, onClick: @escaping () -> Void) -> NSView {
        let card = ClickableView(frame: NSRect(x: 0, y: 0, width: 156, height: 204))
        card.normalColor = Theme.cardBg
        card.hoverColor = Theme.raised
        card.layer?.cornerRadius = 10
        card.onClick = onClick
        card.onHoverChanged = { if $0 { onHover() } }

        let art = ArtView(size: 132)
        art.setCover(coverID)
        art.translatesAutoresizingMaskIntoConstraints = false

        let tLbl = NSTextField(labelWithString: title)
        tLbl.font = .systemFont(ofSize: 13, weight: .semibold)
        tLbl.textColor = Theme.text
        configureTruncating(tLbl)
        tLbl.translatesAutoresizingMaskIntoConstraints = false

        let sLbl = NSTextField(labelWithString: sub)
        sLbl.font = .systemFont(ofSize: 11.5)
        sLbl.textColor = Theme.muted
        configureTruncating(sLbl)
        sLbl.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(art); card.addSubview(tLbl); card.addSubview(sLbl)
        NSLayoutConstraint.activate([
            art.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            art.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            tLbl.topAnchor.constraint(equalTo: art.bottomAnchor, constant: 10),
            tLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            tLbl.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            sLbl.topAnchor.constraint(equalTo: tLbl.bottomAnchor, constant: 3),
            sLbl.leadingAnchor.constraint(equalTo: tLbl.leadingAnchor),
            sLbl.trailingAnchor.constraint(equalTo: tLbl.trailingAnchor),
        ])
        return card
    }

    private func makeGenreCard(name: String, a: NSColor, b: NSColor, onClick: @escaping () -> Void) -> NSView {
        final class GradCard: ClickableView {
            let g = CAGradientLayer()
            override func layout() { super.layout(); g.frame = bounds }
        }
        let card = GradCard()
        card.normalColor = .clear; card.hoverColor = .clear
        card.layer?.cornerRadius = 10
        card.layer?.masksToBounds = true
        card.g.colors = [a.cgColor, b.cgColor]
        card.g.startPoint = CGPoint(x: 0, y: 1)
        card.g.endPoint = CGPoint(x: 1, y: 0)
        card.layer?.insertSublayer(card.g, at: 0)
        card.onClick = onClick
        card.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: name)
        lbl.font = .systemFont(ofSize: 16.5, weight: .bold)
        lbl.textColor = .white
        lbl.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: sfIcon("music.note", size: 28, weight: .bold) ?? NSImage())
        icon.contentTintColor = NSColor(white: 1, alpha: 0.30)
        icon.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(lbl); card.addSubview(icon)
        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 78),
            lbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            lbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            icon.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            icon.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        return card
    }

    func updateQueueAndNowPlaying() {
        displayedQueue = controller.upNextTracks()
        queueTable.reloadData()
        updateRightPanelVisibility()

        if let t = controller.currentTrack {
            rightTitle.stringValue = t.title
            rightArtist.stringValue = t.artist
            rightCover.setCover(t.id) { [weak self] tint in
                self?.rightGradient.setTint(tint)
                if self?.controller.view == .home { self?.centerGradient.setTint(tint) }
            }
            barCover.setCover(t.id)
            barTitle.stringValue = t.title
            barArtist.stringValue = t.artist
            lenLabel.stringValue = t.secs > 0 ? formatDuration(t.secs) : ""
        } else {
            barCover.setCover("")
            barTitle.stringValue = "Chưa phát bài nào"
            barArtist.stringValue = "⌃⌥P phát/dừng, ⌃⌥←/→ chuyển bài, ⌃⌥↑/↓ âm lượng"
            posLabel.stringValue = ""
            lenLabel.stringValue = ""
        }
        trackTable.reloadData()
    }

    private func updateRightPanelVisibility() {
        let winW = window?.frame.width ?? 1200
        let show = winW > 1000 && controller.currentTrack != nil
        rightPanel.isHidden = !show
        rightPanelWidth.constant = show ? 280 : 0
    }

    func updatePlaybackBar() {
        let hasTrack = controller.currentTrack != nil
        barPlayBtn.playing = controller.playing
        barShuffleBtn.active = controller.lib.shuffle
        listShuffleBtn.active = controller.lib.shuffle
        barMixBtn.title = controller.lib.mix > 0 ? "Mix \(Int(controller.lib.mix))s" : "Mix tắt"
        barMixBtn.inactiveFg = controller.lib.mix > 0 ? Theme.rust : Theme.muted
        barMixBtn.refreshStyle()

        barRemoveBtn.isHidden = !hasTrack
        barWatchBtn.isHidden = !hasTrack
        barWatchBtn.active = controller.watching
        barUndoBtn.isHidden = !(controller.canUndo && controller.watching)
        rightWatchBtn.title = controller.watching ? "Tắt hình" : "Xem video"
        rightWatchBtn.refreshStyle()

        wavyBar.hasTrack = hasTrack
        wavyBar.isPlaying = controller.playing
        wavyBar.isWavy = controller.lib.wavy
        updateProgressOnly()
        updateVolumeControl()
    }

    func updateProgressOnly() {
        guard !isScrubbing else { return }
        if let t = controller.currentTrack {
            let p = controller.pos
            posLabel.stringValue = formatDuration(UInt32(max(0, p)))
            wavyBar.progress = t.secs > 0 ? CGFloat(p / Float(t.secs)) : 0
        } else {
            posLabel.stringValue = ""
            wavyBar.progress = 0
        }
    }

    func updateVolumeControl() {
        volSlider.value = CGFloat(controller.lib.volume)
        volIcon.image = sfIcon(controller.lib.volume <= 0.1 ? "speaker.slash.fill" : "speaker.wave.2.fill", size: 14)
    }

    func updateStatus() {
        statusLabel.stringValue = controller.statusText
        undoBtn.isHidden = !controller.canUndo
        barUndoBtn.isHidden = !(controller.canUndo && controller.watching)
    }

    func updateSettingsUI() {
        for (q, chip) in qualityChips { chip.active = (controller.lib.height == q) }
        for (_, vals, chip) in presetChips { chip.active = (controller.lib.tone == vals) }
        bassSlider.value = CGFloat(controller.lib.tone[0])
        midSlider.value = CGFloat(controller.lib.tone[1])
        trebleSlider.value = CGFloat(controller.lib.tone[2])
        func fmt(_ v: Int32) -> String { "\(v > 0 ? "+" : "")\(v) dB" }
        bassValLabel.stringValue = fmt(controller.lib.tone[0])
        midValLabel.stringValue = fmt(controller.lib.tone[1])
        trebleValLabel.stringValue = fmt(controller.lib.tone[2])
        levelSwitch.state = controller.lib.level ? .on : .off
        wavySwitch.state = controller.lib.wavy ? .on : .off
    }

    func updateVideoOverlay() {
        theaterOverlay.isHidden = !controller.watching
        theaterTitle.stringValue = controller.currentTrack?.title ?? ""
        videoNoteLabel.stringValue = controller.videoNote
        videoNoteLabel.isHidden = controller.videoNote.isEmpty
        barWatchBtn.active = controller.watching
        rightWatchBtn.title = controller.watching ? "Tắt hình" : "Xem video"
        rightWatchBtn.refreshStyle()
        barUndoBtn.isHidden = !(controller.canUndo && controller.watching)
        if controller.watching {
            window?.makeFirstResponder(theaterOverlay)
        }
    }

    func applyVideoFullscreen(_ on: Bool) {
        pinTheater(fullscreen: on)
        if let w = window {
            let isNativeFS = w.styleMask.contains(.fullScreen)
            if on != isNativeFS { w.toggleFullScreen(nil) }
        }
        updateWindowLiveliness()
    }

    func updateSetup() {
        setupOverlay.isHidden = controller.setupText.isEmpty
        setupStatusLabel.stringValue = controller.setupText
        setupStatusLabel.textColor = controller.setupFailed ? Theme.rust : Theme.muted
        setupRetryBtn.isHidden = !controller.setupFailed
    }

    // MARK: - NSTextFieldDelegate (Search Enter)

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let q = searchField.stringValue
            searchField.stringValue = ""
            controller.submit(q)
            return true
        }
        return false
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === playlistTable { return controller.lib.playlists.count }
        if tableView === trackTable { return displayedTracks.count }
        if tableView === queueTable { return displayedQueue.count }
        return 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === playlistTable {
            return makePlaylistRow(index: row)
        } else if tableView === trackTable {
            return makeTrackRow(index: row)
        } else if tableView === queueTable {
            return makeQueueRow(index: row)
        }
        return nil
    }

    private func makePlaylistRow(index: Int) -> NSView {
        let pl = controller.lib.playlists[index]
        let selected = (controller.shownListURL == pl.url)
        let row = ClickableView()
        row.normalColor = selected ? Theme.raised : .clear
        row.hoverColor = selected ? Theme.raised : NSColor(white: 1, alpha: 0.05)
        row.layer?.cornerRadius = 8
        row.onClick = { [weak self] in self?.controller.pickNavigation(.list(pl.url)) }

        let art = ArtView(size: 40)
        art.setCover(pl.tracks.first?.id ?? "")
        art.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: pl.title)
        titleLbl.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLbl.textColor = selected ? Theme.rust : Theme.text
        configureTruncating(titleLbl)

        let sub = (pl.synced == 0 && controller.loadingLists.contains(pl.url)) ? "Đang nạp…"
            : (controller.wrongLists[pl.url] != nil && pl.tracks.isEmpty) ? "Không nạp được"
            : (pl.synced == 0 ? "Bấm để nạp" : "\(pl.tracks.count) bài")
        let subLbl = NSTextField(labelWithString: sub)
        subLbl.font = .systemFont(ofSize: 11.5)
        subLbl.textColor = Theme.muted
        configureTruncating(subLbl)

        let textStack = NSStackView(views: [titleLbl, subLbl])
        textStack.orientation = .vertical; textStack.alignment = .leading; textStack.spacing = 2
        textStack.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(art); row.addSubview(textStack)
        var constraints = [
            art.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
            art.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ]
        if selected {
            let rmBtn = CircleIconButton(symbol: "trash", pointSize: 12, diameter: 26, target: self, action: #selector(onRemovePlaylist(_:)))
            rmBtn.tag = index
            rmBtn.toolTip = "Bỏ khỏi thư viện"
            row.addSubview(rmBtn)
            constraints += [
                rmBtn.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -6),
                rmBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: rmBtn.leadingAnchor, constant: -6),
            ]
        } else {
            constraints.append(textStack.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -8))
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    private func makeTrackRow(index: Int) -> NSView {
        let t = displayedTracks[index]
        let isCurrent = controller.currentTrack?.id == t.id
        let row = ClickableView()
        row.normalColor = isCurrent ? NSColor(white: 1, alpha: 0.05) : .clear
        row.hoverColor = NSColor(white: 1, alpha: 0.09)
        row.layer?.cornerRadius = 8
        row.onClick = { [weak self] in
            guard let self = self else { return }
            self.controller.start(queue: self.displayedTracks, index: index, source: self.controller.shownListURL)
        }
        row.onHoverChanged = { [weak self] inside in
            if inside { self?.controller.hintTrack(t.id) }
        }

        let numLbl = NSTextField(labelWithString: isCurrent ? "▶" : "\(index + 1)")
        numLbl.font = .monospacedDigitSystemFont(ofSize: 12, weight: isCurrent ? .bold : .regular)
        numLbl.textColor = isCurrent ? Theme.rust : Theme.muted
        numLbl.alignment = .center
        numLbl.translatesAutoresizingMaskIntoConstraints = false

        let art = ArtView(size: 40)
        art.setCover(t.id)
        art.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: t.title)
        titleLbl.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLbl.textColor = isCurrent ? Theme.rust : Theme.text
        configureTruncating(titleLbl)

        let artistLbl = NSTextField(labelWithString: t.artist)
        artistLbl.font = .systemFont(ofSize: 11.5)
        artistLbl.textColor = Theme.muted
        configureTruncating(artistLbl)

        let textStack = NSStackView(views: [titleLbl, artistLbl])
        textStack.orientation = .vertical; textStack.alignment = .leading; textStack.spacing = 2
        textStack.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let timeLbl = NSTextField(labelWithString: t.secs > 0 ? formatDuration(t.secs) : "")
        timeLbl.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLbl.textColor = Theme.muted
        timeLbl.alignment = .right
        timeLbl.translatesAutoresizingMaskIntoConstraints = false

        let canRemove: Bool
        if case .search = controller.view { canRemove = false } else { canRemove = true }

        row.addSubview(numLbl); row.addSubview(art); row.addSubview(textStack); row.addSubview(timeLbl)
        var c = [
            numLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 6),
            numLbl.widthAnchor.constraint(equalToConstant: 28),
            numLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            art.leadingAnchor.constraint(equalTo: numLbl.trailingAnchor, constant: 6),
            art.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            timeLbl.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12),
            timeLbl.widthAnchor.constraint(equalToConstant: 46),
            timeLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ]
        if canRemove {
            let rmBtn = CircleIconButton(symbol: "trash", pointSize: 12, diameter: 26, target: self, action: #selector(onRemoveTrack(_:)))
            rmBtn.tag = index
            rmBtn.toolTip = "Gỡ bài khỏi danh sách"
            row.addSubview(rmBtn)
            c += [
                rmBtn.trailingAnchor.constraint(equalTo: timeLbl.leadingAnchor, constant: -6),
                rmBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: rmBtn.leadingAnchor, constant: -8),
            ]
        } else {
            c.append(textStack.trailingAnchor.constraint(lessThanOrEqualTo: timeLbl.leadingAnchor, constant: -8))
        }
        NSLayoutConstraint.activate(c)
        return row
    }

    private func makeQueueRow(index: Int) -> NSView {
        let t = displayedQueue[index]
        let row = ClickableView()
        row.normalColor = .clear
        row.hoverColor = NSColor(white: 1, alpha: 0.08)
        row.layer?.cornerRadius = 8
        row.onClick = { [weak self] in self?.controller.playQueueItem(offset: index) }
        row.onHoverChanged = { [weak self] inside in if inside { self?.controller.hintTrack(t.id) } }

        let art = ArtView(size: 38)
        art.setCover(t.id)
        art.translatesAutoresizingMaskIntoConstraints = false

        let tLbl = NSTextField(labelWithString: t.title)
        tLbl.font = .systemFont(ofSize: 12.5, weight: .medium)
        tLbl.textColor = Theme.text
        configureTruncating(tLbl)

        let aLbl = NSTextField(labelWithString: t.artist)
        aLbl.font = .systemFont(ofSize: 11)
        aLbl.textColor = Theme.muted
        configureTruncating(aLbl)

        let stack = NSStackView(views: [tLbl, aLbl])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 1
        stack.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(art); row.addSubview(stack)
        NSLayoutConstraint.activate([
            art.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 6),
            art.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    // MARK: - Actions

    @objc private func onNavHome() { controller.pickNavigation(.home) }
    @objc private func onNavTop() { controller.pickNavigation(.top) }
    @objc private func onNavSettings() { controller.pickNavigation(.settings) }
    @objc private func onSyncAll() { controller.syncAll() }
    @objc private func onUndo() { controller.undoRemove() }
    @objc private func onTogglePlay() { controller.togglePlayPause() }
    @objc private func onNext() { controller.nextTrack() }
    @objc private func onPrev() { controller.prevTrack() }
    @objc private func onToggleShuffle() { controller.toggleShuffle() }
    @objc private func onCycleMix() { controller.cycleMix() }
    @objc private func onToggleWatch() { controller.toggleWatch() }
    @objc private func onToggleFullscreen() { controller.setFullscreen(!controller.isFullscreen) }
    @objc private func onRemoveCurrent() { controller.removeCurrentTrack() }
    @objc private func onRetrySetup() { controller.startFirstRunSetupIfNeeded() }

    @objc private func onPasteSubmit() {
        if let str = NSPasteboard.general.string(forType: .string) {
            controller.submit(str)
        }
    }

    @objc private func onPlayAll() {
        let q = controller.visibleTracks()
        guard !q.isEmpty else { return }
        let idx = controller.lib.shuffle ? Int.random(in: 0..<q.count) : 0
        controller.start(queue: q, index: idx, source: controller.shownListURL)
    }

    @objc private func onPlaylistClick() {
        let r = playlistTable.clickedRow
        if controller.lib.playlists.indices.contains(r) {
            controller.pickNavigation(.list(controller.lib.playlists[r].url))
        }
    }

    @objc private func onTrackClick() {
        let r = trackTable.clickedRow
        if displayedTracks.indices.contains(r) {
            controller.start(queue: displayedTracks, index: r, source: controller.shownListURL)
        }
    }

    @objc private func onQueueClick() {
        let r = queueTable.clickedRow
        if displayedQueue.indices.contains(r) {
            controller.playQueueItem(offset: r)
        }
    }

    @objc private func onRemovePlaylist(_ sender: NSButton) {
        controller.removePlaylist(at: sender.tag)
    }

    @objc private func onRemoveTrack(_ sender: NSButton) {
        let idx = sender.tag
        if displayedTracks.indices.contains(idx) {
            controller.removeTrack(at: idx, id: displayedTracks[idx].id)
        }
    }

    @objc private func onQualityChip(_ sender: NSButton) {
        controller.lib.height = UInt32(max(144, min(1080, sender.tag)))
        controller.applySettings()
        controller.save()
        updateSettingsUI()
    }

    @objc private func onPresetChip(_ sender: NSButton) {
        guard presetChips.indices.contains(sender.tag) else { return }
        controller.lib.tone = presetChips[sender.tag].1
        controller.applySettings()
        controller.save()
        updateSettingsUI()
    }

    @objc private func onLevelSwitch() {
        controller.lib.level = (levelSwitch.state == .on)
        controller.applySettings()
        controller.save()
    }

    @objc private func onWavySwitch() {
        controller.lib.wavy = (wavySwitch.state == .on)
        controller.save()
        updatePlaybackBar()
    }
}
