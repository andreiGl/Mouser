import AppKit
import MouserCore

@MainActor
private func loadMouseArtwork() -> NSImage {
    guard let url = Bundle.module.url(forResource: "MouserMouseMask", withExtension: "png"),
          let image = NSImage(contentsOf: url) else {
        preconditionFailure("Mouser mouse artwork is missing from the bundled resources")
    }
    return image
}

private func resourceName(for resource: ManagedResource) -> String {
    switch resource {
    case .nativeActivity:
        return "native activity"
    case .sleepPrevention:
        return "sleep prevention"
    case .vpn:
        return "VPN"
    }
}

@MainActor
final class MenuBarView {
    let menu = NSMenu()
    let enableMenuItem: NSMenuItem?
    let disableMenuItem: NSMenuItem?
    let settingsMenuItem: NSMenuItem
    let permissionAccessMenuItem: NSMenuItem
    let quitMenuItem: NSMenuItem
    private let runtimeItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let activityItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let eventAccessItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let sleepItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let vpnItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let vpnCompletionItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let persistenceItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let userActivityCleanupItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let lastActivityItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let activityHelpItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var cleanupItems: [ManagedResource: NSMenuItem] = [:]
    private(set) var renderedPresentation: AppPresentation?
    private(set) var privacySettingsFailureText: String?
    private(set) var startupSettingsFailureText: String?
    private(set) var statusItemImage = NSImage()
    private(set) var statusItemAccessibilityLabel = ""
    private let mouseArtwork = loadMouseArtwork()

    init() {
        enableMenuItem = NSMenuItem(title: "Enable Mouser", action: nil, keyEquivalent: "")
        disableMenuItem = NSMenuItem(title: "Disable Mouser", action: nil, keyEquivalent: "")
        settingsMenuItem = NSMenuItem(title: "Settings...", action: nil, keyEquivalent: "")
        permissionAccessMenuItem = NSMenuItem(title: "Permission Access...", action: nil, keyEquivalent: "")
        quitMenuItem = NSMenuItem(title: "Quit Mouser", action: nil, keyEquivalent: "q")
        quitMenuItem.keyEquivalentModifierMask = .command

        for item in [
            enableMenuItem!, disableMenuItem!, runtimeItem, activityItem, eventAccessItem,
            sleepItem, vpnItem, vpnCompletionItem, persistenceItem, userActivityCleanupItem,
            lastActivityItem, activityHelpItem, settingsMenuItem, permissionAccessMenuItem, quitMenuItem
        ] {
            menu.addItem(item)
        }
        render(
            AppPresentation.make(state: EngineState(), eventAccess: nil, cleanupIssues: [:]),
            isEnabled: false,
            isShutdown: false,
            privacySettingsFailureText: nil
        )
    }

    func render(
        _ presentation: AppPresentation,
        isEnabled: Bool,
        isShutdown: Bool,
        privacySettingsFailureText: String?,
        startupSettingsFailureText: String? = nil
    ) {
        renderedPresentation = presentation
        self.privacySettingsFailureText = privacySettingsFailureText
        self.startupSettingsFailureText = startupSettingsFailureText
        statusItemImage = makeStatusImage(for: presentation)
        statusItemAccessibilityLabel = accessibilityLabel(for: presentation)
        runtimeItem.image = statusItemImage
        enableMenuItem?.state = isEnabled ? .on : .off
        disableMenuItem?.state = isEnabled ? .off : .on
        enableMenuItem?.isEnabled = !isEnabled && !isShutdown
        disableMenuItem?.isEnabled = isEnabled && !isShutdown
        runtimeItem.title = presentation.runtimeText
        activityItem.title = presentation.activityText
        eventAccessItem.title = presentation.eventAccessText
        sleepItem.title = presentation.sleepText
        vpnItem.title = presentation.vpnText
        vpnCompletionItem.title = presentation.vpnCompletionText
        vpnCompletionItem.isHidden = presentation.vpnCompletionText.isEmpty
        persistenceItem.title = presentation.persistenceText
        persistenceItem.isHidden = presentation.persistenceText.isEmpty
        userActivityCleanupItem.title = presentation.userActivityCleanupText
        userActivityCleanupItem.isHidden = presentation.userActivityCleanupText.isEmpty
        lastActivityItem.title = presentation.lastActivityText
        activityHelpItem.title = presentation.activityHelpText
        for (resource, reason) in presentation.cleanupTextByResource {
            let item = cleanupItems[resource] ?? makeCleanupItem(for: resource)
            item.title = "Cleanup \(resourceName(for: resource)): \(reason)"
            cleanupItems[resource] = item
        }
    }

    private func makeStatusImage(for presentation: AppPresentation) -> NSImage {
        let statusColor: NSColor
        switch presentation.statusIndicator {
        case .disabled:
            statusColor = .systemGray
        case .enabled:
            statusColor = .systemGreen
        case .paused:
            statusColor = .systemOrange
        case .error:
            statusColor = .systemRed
        }
        let artwork = mouseArtwork
        return NSImage(size: NSSize(width: 18, height: 18), flipped: false, drawingHandler: { rect in
            artwork.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.white.setFill()
            rect.fill(using: .sourceAtop)
            let radius = 3.0
            statusColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: 10.1 - radius, y: 9.7 - radius, width: radius * 2, height: radius * 2)).fill()
            return true
        })
    }

    private func accessibilityLabel(for presentation: AppPresentation) -> String {
        var values = [
            presentation.runtimeText,
            presentation.activityText,
            presentation.eventAccessText,
            presentation.sleepText,
            presentation.vpnText,
            presentation.lastActivityText,
            presentation.activityHelpText,
            presentation.persistenceText,
            presentation.userActivityCleanupText,
            presentation.vpnCompletionText
        ]
        let cleanupResources: [ManagedResource] = [.nativeActivity, .sleepPrevention, .vpn]
        values.append(contentsOf: cleanupResources.compactMap { resource in
            presentation.cleanupTextByResource[resource].map { reason in
                "Cleanup \(resourceName(for: resource)): \(reason)"
            }
        })
        return values.filter { !$0.isEmpty }.joined(separator: ". ")
    }

    private func makeCleanupItem(for resource: ManagedResource) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        cleanupItems[resource] = item
        if let quitIndex = menu.items.firstIndex(of: quitMenuItem) {
            menu.insertItem(item, at: quitIndex)
        } else {
            menu.addItem(item)
        }
        return item
    }

}

enum PopoverSection {
    case status
    case settings
}

@MainActor
final class MenuPopoverViewController: NSViewController {
    let cardView = NSView()
    let sectionControl = NSSegmentedControl()
    let statusView = NSView()
    let settingsView = NSView()
    let titleLabel = NSTextField(labelWithString: "")
    let versionLabel = NSTextField(labelWithString: "")
    let authorLinkButton = NSButton()
    let canadaFlagLabel = NSTextField(labelWithString: "🇨🇦")
    let statusFooterView = NSStackView()
    let runtimeTextLabel = NSTextField(labelWithString: "")
    let statusImageView = NSImageView()
    let enableSwitch = NSSwitch()
    let quitButton = NSButton()
    let activitySection = NSStackView()
    let scheduleSection = NSStackView()
    let servicesSection = NSStackView()
    let permissionSection = NSStackView()
    let activitySectionLabel = NSTextField(labelWithString: "")
    let scheduleSectionLabel = NSTextField(labelWithString: "")
    let servicesSectionLabel = NSTextField(labelWithString: "")
    let permissionSectionLabel = NSTextField(labelWithString: "")
    let activityTextLabel = NSTextField(labelWithString: "")
    let scheduleTextLabel = NSTextField(labelWithString: "")
    let sleepTextLabel = NSTextField(labelWithString: "")
    let vpnTextLabel = NSTextField(labelWithString: "")
    let vpnCompletionTextLabel = NSTextField(labelWithString: "")
    let eventAccessTextLabel = NSTextField(labelWithString: "")
    let lastActivityTextLabel = NSTextField(labelWithString: "")
    let activityHelpTextLabel = NSTextField(labelWithString: "")
    let persistenceTextLabel = NSTextField(labelWithString: "")
    let userActivityCleanupTextLabel = NSTextField(labelWithString: "")
    let cleanupTextLabel = NSTextField(labelWithString: "")

    let vpnHostField = NSTextField()
    let idleEnabledCheckbox = NSButton()
    let idleThresholdField = NSTextField()
    let dailyPauseEnabledCheckbox = NSButton()
    let dailyStartField = NSTextField()
    let dailyEndField = NSTextField()
    let weekendPauseCheckbox = NSButton()
    let saveButton = NSButton()
    let cancelButton = NSButton()
    let resetButton = NSButton()
    let checkEventAccessButton = NSButton()
    let permissionAccessButton = NSButton()
    let openPrivacySettingsButton = NSButton()
    let statusOpenPrivacySettingsButton = NSButton()
    let startupSettingsButton = NSButton()
    let startupSettingsFailureLabel = NSTextField(labelWithString: "")
    let vpnHostErrorLabel = NSTextField(labelWithString: "")
    let idleErrorLabel = NSTextField(labelWithString: "")
    let dailyPauseErrorLabel = NSTextField(labelWithString: "")
    let persistenceErrorLabel = NSTextField(labelWithString: "")
    let saveStatusLabel = NSTextField(labelWithString: "")
    let eventAccessLabel = NSTextField(labelWithString: "")
    let privacySettingsFailureLabel = NSTextField(labelWithString: "")
    let statusPrivacySettingsFailureLabel = NSTextField(labelWithString: "")
    let vpnHostLabel = NSTextField(labelWithString: "")
    let idleThresholdLabel = NSTextField(labelWithString: "")
    let dailyStartLabel = NSTextField(labelWithString: "")
    let dailyEndLabel = NSTextField(labelWithString: "")

    var selectedSection: PopoverSection = .status
    var onPreferredContentSizeChange: ((NSSize) -> Void)?

    private let appController: MouserAppController
    private let engine: EngineCoordinating
    private let alertPresenter: ValidationAlertPresenting
    private let onRender: @MainActor () -> Void

    init(
        appController: MouserAppController,
        engine: EngineCoordinating,
        alertPresenter: ValidationAlertPresenting,
        onRender: @escaping @MainActor () -> Void
    ) {
        self.appController = appController
        self.engine = engine
        self.alertPresenter = alertPresenter
        self.onRender = onRender
        super.init(nibName: nil, bundle: nil)
        view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 1))
        configureControls()
        configureLayout()
        updateSectionViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MenuPopoverViewController does not support coder initialization")
    }

    private func configureControls() {
        titleLabel.stringValue = "Mouser"
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        versionLabel.stringValue = AppSupportConfiguration.statusVersionText(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        )
        versionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.setAccessibilityLabel(versionLabel.stringValue)
        authorLinkButton.setButtonType(.momentaryPushIn)
        authorLinkButton.title = "Made by Andrei Glotov"
        authorLinkButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        authorLinkButton.isBordered = false
        authorLinkButton.contentTintColor = .linkColor
        authorLinkButton.target = appController
        authorLinkButton.action = #selector(MouserAppController.openAuthorProfile)
        authorLinkButton.setAccessibilityTitle("Made by Andrei Glotov")
        authorLinkButton.setAccessibilityHelp("Open Andrei Glotov's GitHub profile")
        authorLinkButton.toolTip = AppSupportConfiguration.authorProfileURLString
        canadaFlagLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        canadaFlagLabel.setAccessibilityTitle("Canada")
        activitySectionLabel.stringValue = "Activity"
        scheduleSectionLabel.stringValue = "Schedule"
        servicesSectionLabel.stringValue = "Services"
        permissionSectionLabel.stringValue = "Permission"
        for label in [activitySectionLabel, scheduleSectionLabel, servicesSectionLabel, permissionSectionLabel] {
            label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        }

        sectionControl.segmentCount = 2
        sectionControl.setLabel("Status", forSegment: 0)
        sectionControl.setLabel("Settings", forSegment: 1)
        sectionControl.trackingMode = .selectOne
        sectionControl.selectedSegment = 0
        sectionControl.target = self
        sectionControl.action = #selector(sectionDidChange)
        sectionControl.setAccessibilityTitle("Mouser sections")
        sectionControl.setAccessibilityHelp("Select Status or Settings")

        statusImageView.imageScaling = .scaleProportionallyUpOrDown
        statusImageView.setAccessibilityHelp(
            "The mouse icon shows saved intent and native call state. Text gives the same information."
        )
        enableSwitch.target = self
        enableSwitch.action = #selector(enabledSwitchDidChange)
        enableSwitch.setAccessibilityTitle("Enable Mouser")
        enableSwitch.setAccessibilityHelp("Changes saved enabled intent through the existing permission checks")

        configureCheckbox(idleEnabledCheckbox, title: "Use idle threshold", action: #selector(updateOptionalControlState))
        configureCheckbox(dailyPauseEnabledCheckbox, title: "Use daily Slack pause", action: #selector(updateOptionalControlState))
        configureCheckbox(weekendPauseCheckbox, title: "Pause Slack activity on weekends", action: nil)
        configureButton(saveButton, title: "Save", action: #selector(save))
        configureButton(cancelButton, title: "Cancel", action: #selector(cancel))
        configureButton(resetButton, title: "Reset to Current", action: #selector(resetToCurrent))
        configureButton(checkEventAccessButton, title: "Check Event Access", action: #selector(checkEventAccess))
        configureButton(permissionAccessButton, title: "Permission Access...", action: #selector(requestPermissionAccess))
        configureButton(openPrivacySettingsButton, title: "Open Privacy Settings", action: #selector(openPrivacySettings))
        configureButton(
            statusOpenPrivacySettingsButton,
            title: "Open Privacy Settings",
            action: #selector(openPrivacySettings)
        )
        statusOpenPrivacySettingsButton.setAccessibilityHelp("Open System Settings to change event access")
        statusOpenPrivacySettingsButton.isHidden = true
        statusPrivacySettingsFailureLabel.isHidden = true
        configureButton(
            startupSettingsButton,
            title: "Launch at Startup...",
            action: #selector(openStartupSettings)
        )
        startupSettingsButton.setAccessibilityHelp("Open login item settings. You control automatic launch.")
        startupSettingsButton.toolTip = "Open Login Items in System Settings"
        startupSettingsFailureLabel.setAccessibilityHelp("Manual login item settings instructions")
        configureButton(quitButton, title: "Quit Mouser", action: #selector(quit))
        saveButton.keyEquivalent = "\r"
        cancelButton.keyEquivalent = "\u{1b}"
        quitButton.keyEquivalent = "q"
        quitButton.keyEquivalentModifierMask = .command

        vpnHostLabel.stringValue = "VPN host"
        idleThresholdLabel.stringValue = "Idle threshold in seconds"
        dailyStartLabel.stringValue = "Daily pause start (HH:mm)"
        dailyEndLabel.stringValue = "Daily pause end (HH:mm)"
        eventAccessLabel.stringValue = "Event access: not checked"
        for (field, title, help) in [
            (vpnHostField, "VPN host", "Blank means no configured VPN. The host is used for ping without shell evaluation."),
            (idleThresholdField, "Idle threshold in seconds", "Enter a finite number greater than zero."),
            (dailyStartField, "Daily pause start", "Use strict 24-hour HH:mm text. Start is inclusive."),
            (dailyEndField, "Daily pause end", "Use strict 24-hour HH:mm text. End is exclusive. Overnight intervals are allowed.")
        ] {
            field.setAccessibilityTitle(title)
            field.setAccessibilityHelp(help)
            field.toolTip = help
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        }
        for label in [vpnHostErrorLabel, idleErrorLabel, dailyPauseErrorLabel, persistenceErrorLabel] {
            label.textColor = .systemRed
            label.setAccessibilityHelp("Validation or persistence error")
        }
        privacySettingsFailureLabel.setAccessibilityHelp("Manual privacy settings instructions")
        statusPrivacySettingsFailureLabel.setAccessibilityHelp("Manual privacy settings instructions")
        saveStatusLabel.setAccessibilityHelp("Current settings save status")
        eventAccessLabel.setAccessibilityHelp("Current event access status")

        for label in [
            runtimeTextLabel, activityTextLabel, scheduleTextLabel, sleepTextLabel, vpnTextLabel,
            vpnCompletionTextLabel, eventAccessTextLabel, lastActivityTextLabel, activityHelpTextLabel,
            persistenceTextLabel, userActivityCleanupTextLabel, cleanupTextLabel, vpnHostErrorLabel, idleErrorLabel,
            dailyPauseErrorLabel, persistenceErrorLabel, saveStatusLabel, eventAccessLabel,
            privacySettingsFailureLabel, statusPrivacySettingsFailureLabel, startupSettingsFailureLabel
        ] {
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.preferredMaxLayoutWidth = 380
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
    }

    private func configureCheckbox(_ button: NSButton, title: String, action: Selector?) {
        button.setButtonType(.switch)
        button.title = title
        button.target = self
        button.action = action
        button.setAccessibilityTitle(title)
        button.setAccessibilityHelp(title)
    }

    private func configureButton(_ button: NSButton, title: String, action: Selector) {
        button.setButtonType(.momentaryPushIn)
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
        button.setAccessibilityTitle(title)
        button.setAccessibilityHelp(title)
    }

    private func configureLayout() {
        view.addSubview(cardView)
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.widthAnchor.constraint(equalToConstant: 420).isActive = true
        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardView.topAnchor.constraint(equalTo: view.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let cardStack = makeStack(spacing: 12)
        cardStack.alignment = .leading
        cardStack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        cardView.addSubview(cardStack)
        pin(cardStack, to: cardView)
        cardStack.addArrangedSubview(sectionControl)
        cardStack.addArrangedSubview(statusView)
        cardStack.addArrangedSubview(settingsView)

        configureStatusLayout()
        configureSettingsLayout()
    }

    private func configureStatusLayout() {
        let stack = makeStack(spacing: 10)
        statusView.addSubview(stack)
        pin(stack, to: statusView)

        stack.addArrangedSubview(titleLabel)
        let statusRow = NSStackView(views: [statusImageView, runtimeTextLabel])
        statusRow.spacing = 8
        statusImageView.widthAnchor.constraint(equalToConstant: 24).isActive = true
        statusImageView.heightAnchor.constraint(equalToConstant: 24).isActive = true
        stack.addArrangedSubview(statusRow)

        let enabledLabel = NSTextField(labelWithString: "Enable Mouser")
        enabledLabel.setAccessibilityTitle("Enable Mouser")
        let enabledRow = NSStackView(views: [enabledLabel, enableSwitch])
        enabledRow.spacing = 8
        stack.addArrangedSubview(enabledRow)

        configureSection(activitySection, views: [activitySectionLabel, activityTextLabel, lastActivityTextLabel, activityHelpTextLabel])
        configureSection(scheduleSection, views: [scheduleSectionLabel, scheduleTextLabel])
        configureSection(servicesSection, views: [sleepTextLabel, vpnTextLabel, vpnCompletionTextLabel, userActivityCleanupTextLabel, persistenceTextLabel, cleanupTextLabel])
        configureSection(
            permissionSection,
            views: [
                permissionSectionLabel, eventAccessTextLabel,
                statusOpenPrivacySettingsButton, statusPrivacySettingsFailureLabel
            ]
        )
        for section in [activitySection, scheduleSection, servicesSection, permissionSection] {
            stack.addArrangedSubview(section)
        }
        stack.addArrangedSubview(startupSettingsButton)
        stack.addArrangedSubview(startupSettingsFailureLabel)
        stack.addArrangedSubview(quitButton)

        statusFooterView.orientation = .horizontal
        statusFooterView.alignment = .firstBaseline
        statusFooterView.spacing = 8
        statusFooterView.translatesAutoresizingMaskIntoConstraints = false
        statusFooterView.addArrangedSubview(versionLabel)
        statusFooterView.addArrangedSubview(authorLinkButton)
        statusFooterView.addArrangedSubview(canadaFlagLabel)
        stack.addArrangedSubview(statusFooterView)
    }

    private func configureSection(_ section: NSStackView, views: [NSView]) {
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 5
        section.translatesAutoresizingMaskIntoConstraints = false
        for item in views {
            section.addArrangedSubview(item)
        }
    }

    private func configureSettingsLayout() {
        let stack = makeStack(spacing: 8)
        settingsView.addSubview(stack)
        pin(stack, to: settingsView)
        for row in [
            makeRow(label: vpnHostLabel, control: vpnHostField),
            makeRow(label: idleThresholdLabel, control: idleThresholdField),
            makeRow(label: dailyStartLabel, control: dailyStartField),
            makeRow(label: dailyEndLabel, control: dailyEndField)
        ] {
            stack.addArrangedSubview(row)
        }
        for item in [
            idleEnabledCheckbox, dailyPauseEnabledCheckbox, weekendPauseCheckbox,
            vpnHostErrorLabel, idleErrorLabel, dailyPauseErrorLabel,
            checkEventAccessButton, permissionAccessButton, eventAccessLabel,
            openPrivacySettingsButton, privacySettingsFailureLabel,
            saveButton, cancelButton, resetButton, persistenceErrorLabel, saveStatusLabel
        ] {
            stack.addArrangedSubview(item)
        }
    }

    private func makeStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func pin(_ child: NSView, to parent: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }

    private func makeRow(label: NSTextField, control: NSControl) -> NSStackView {
        label.setAccessibilityHelp("Label for \(control.accessibilityTitle() ?? "setting")")
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 12
        return row
    }

    func prepareForPopover() {
        showStatus()
        loadCurrentSettings()
    }

    func render(_ presentation: AppPresentation, statusItemImage: NSImage, isEnabled: Bool) {
        runtimeTextLabel.stringValue = presentation.runtimeText
        enableSwitch.state = isEnabled ? .on : .off
        statusImageView.image = statusItemImage
        statusImageView.setAccessibilityLabel("\(presentation.runtimeText). \(presentation.activityText)")
        activityTextLabel.stringValue = presentation.activityText
        scheduleTextLabel.stringValue = presentation.scheduleText
        statusOpenPrivacySettingsButton.isHidden = !presentation.eventAccessChangeRequired
        let instructions = appController.menuBarView.privacySettingsFailureText ?? ""
        statusPrivacySettingsFailureLabel.stringValue = instructions
        statusPrivacySettingsFailureLabel.isHidden = instructions.isEmpty
        let startupInstructions = appController.menuBarView.startupSettingsFailureText ?? ""
        startupSettingsFailureLabel.stringValue = startupInstructions
        startupSettingsFailureLabel.isHidden = startupInstructions.isEmpty
        sleepTextLabel.stringValue = presentation.sleepText
        vpnTextLabel.stringValue = presentation.vpnText
        vpnCompletionTextLabel.stringValue = presentation.vpnCompletionText
        eventAccessTextLabel.stringValue = presentation.eventAccessText
        lastActivityTextLabel.stringValue = presentation.lastActivityText
        activityHelpTextLabel.stringValue = presentation.activityHelpText
        persistenceTextLabel.stringValue = presentation.persistenceText
        userActivityCleanupTextLabel.stringValue = presentation.userActivityCleanupText
        eventAccessLabel.stringValue = presentation.eventAccessText
        let resources: [ManagedResource] = [.nativeActivity, .sleepPrevention, .vpn]
        cleanupTextLabel.stringValue = resources.compactMap { resource in
            presentation.cleanupTextByResource[resource].map { reason in
                "Cleanup \(resourceName(for: resource)): \(reason)"
            }
        }.joined(separator: "\n")
        updateContentSize()
    }

    @objc private func sectionDidChange() {
        sectionControl.selectedSegment == 1 ? showSettings() : showStatus()
    }

    @objc func showStatus() {
        selectedSection = .status
        updateSectionViews()
    }

    @objc func showSettings() {
        selectedSection = .settings
        updateSectionViews()
    }

    private func updateSectionViews() {
        sectionControl.selectedSegment = selectedSection == .status ? 0 : 1
        statusView.isHidden = true
        settingsView.isHidden = true
        statusView.isHidden = selectedSection != .status
        settingsView.isHidden = selectedSection != .settings
        updateContentSize()
    }

    private func updateContentSize() {
        for label in [
            vpnCompletionTextLabel, persistenceTextLabel, userActivityCleanupTextLabel, cleanupTextLabel,
            vpnHostErrorLabel, idleErrorLabel, dailyPauseErrorLabel, persistenceErrorLabel,
            saveStatusLabel, privacySettingsFailureLabel, statusPrivacySettingsFailureLabel,
            startupSettingsFailureLabel
        ] {
            label.isHidden = label.stringValue.isEmpty
        }
        let sectionView = selectedSection == .status ? statusView : settingsView
        sectionView.layoutSubtreeIfNeeded()
        sectionView.layoutSubtreeIfNeeded()
        let height = sectionControl.fittingSize.height + sectionView.fittingSize.height + 44
        let size = NSSize(width: 420, height: height)
        view.frame.size = size
        preferredContentSize = size
        onPreferredContentSizeChange?(size)
    }

    @objc func updateOptionalControlState() {
        idleThresholdField.isEnabled = idleEnabledCheckbox.state == .on
        dailyStartField.isEnabled = dailyPauseEnabledCheckbox.state == .on
        dailyEndField.isEnabled = dailyPauseEnabledCheckbox.state == .on
    }

    func loadCurrentSettings() {
        let settings = engine.state.settings
        vpnHostField.stringValue = settings.vpnHost ?? ""
        idleEnabledCheckbox.state = settings.nativeIdleThreshold == nil ? .off : .on
        idleThresholdField.stringValue = settings.nativeIdleThreshold.map {
            String(format: "%.17g", $0)
        } ?? ""
        dailyPauseEnabledCheckbox.state = settings.dailySlackPause == nil ? .off : .on
        dailyStartField.stringValue = settings.dailySlackPause.map {
            String(format: "%02d:%02d", $0.start.hour, $0.start.minute)
        } ?? ""
        dailyEndField.stringValue = settings.dailySlackPause.map {
            String(format: "%02d:%02d", $0.end.hour, $0.end.minute)
        } ?? ""
        weekendPauseCheckbox.state = settings.slackOffWeekends ? .on : .off
        clearValidationErrors()
        persistenceErrorLabel.stringValue = ""
        saveStatusLabel.stringValue = ""
        updateOptionalControlState()
        updateContentSize()
    }

    @objc func enabledSwitchDidChange() {
        enableSwitch.state == .on ? appController.enable() : appController.disable()
    }

    @objc func save() {
        guard !engine.state.isShutdown else {
            saveStatusLabel.stringValue = "Settings were not saved because Mouser is shutting down"
            updateContentSize()
            return
        }
        clearValidationErrors()
        let hostText = vpnHostField.stringValue
        let host = hostText.isEmpty ? nil : hostText
        do {
            let settings = try MouserSettings(
                isEnabled: engine.state.settings.isEnabled,
                nativeIdleThreshold: try validatedIdleThreshold(),
                dailySlackPause: try validatedDailyPause(),
                slackOffWeekends: weekendPauseCheckbox.state == .on,
                vpnHost: host
            )
            engine.apply(settings: settings)
            onRender()
            if let error = engine.state.persistenceError {
                persistenceErrorLabel.stringValue = String(describing: error)
                saveStatusLabel.stringValue = "Settings were not saved"
                updateContentSize()
            } else {
                persistenceErrorLabel.stringValue = ""
                saveStatusLabel.stringValue = "Settings saved"
                showStatus()
            }
        } catch let error as SettingsValidationError {
            switch error {
            case .nonPositiveIdleThreshold:
                failValidation(label: idleErrorLabel, message: "nonPositiveIdleThreshold: use a finite value greater than zero")
            case .invalidVPNHost:
                failValidation(label: vpnHostErrorLabel, message: "invalidVPNHost: use one host without spaces, options, URL, or path")
            }
        } catch let error as ScheduleValidationError {
            failValidation(label: dailyPauseErrorLabel, message: "\(error): use strict HH:mm values with different endpoints")
        } catch {
            failValidation(label: vpnHostErrorLabel, message: String(describing: error))
        }
    }

    private func validatedIdleThreshold() throws -> TimeInterval? {
        guard idleEnabledCheckbox.state == .on else {
            return nil
        }
        guard let value = Double(idleThresholdField.stringValue), value.isFinite, value > 0 else {
            throw SettingsValidationError.nonPositiveIdleThreshold
        }
        return value
    }

    private func validatedDailyPause() throws -> DailyPauseInterval? {
        guard dailyPauseEnabledCheckbox.state == .on else {
            return nil
        }
        return try DailyPauseInterval(
            start: LocalTime.parse(dailyStartField.stringValue),
            end: LocalTime.parse(dailyEndField.stringValue)
        )
    }

    private func failValidation(label: NSTextField, message: String) {
        label.stringValue = message
        alertPresenter.present(message: message)
        alertPresenter.notifyAccessibility(message: message)
        updateContentSize()
    }

    private func clearValidationErrors() {
        vpnHostErrorLabel.stringValue = ""
        idleErrorLabel.stringValue = ""
        dailyPauseErrorLabel.stringValue = ""
    }

    @objc func cancel() {
        loadCurrentSettings()
        showStatus()
    }

    @objc func resetToCurrent() {
        loadCurrentSettings()
    }

    @objc func checkEventAccess() {
        appController.checkEventAccess()
        eventAccessLabel.stringValue = appController.menuBarView.renderedPresentation?.eventAccessText
            ?? "Event access: not checked"
    }

    @objc func requestPermissionAccess() {
        appController.requestPermissionAccess()
        eventAccessLabel.stringValue = appController.menuBarView.renderedPresentation?.eventAccessText
            ?? "Event access: not checked"
    }

    @objc func openPrivacySettings() {
        appController.openPrivacySettings()
        let instructions = appController.menuBarView.privacySettingsFailureText ?? ""
        privacySettingsFailureLabel.stringValue = instructions
        statusPrivacySettingsFailureLabel.stringValue = instructions
        statusPrivacySettingsFailureLabel.isHidden = instructions.isEmpty
        updateContentSize()
    }

    @objc func openStartupSettings() {
        appController.openStartupSettings()
        let instructions = appController.menuBarView.startupSettingsFailureText ?? ""
        startupSettingsFailureLabel.stringValue = instructions
        startupSettingsFailureLabel.isHidden = instructions.isEmpty
        updateContentSize()
    }

    @objc func quit() {
        appController.quit()
    }
}
