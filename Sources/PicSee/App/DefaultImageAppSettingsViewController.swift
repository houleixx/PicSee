import AppKit

/// Native file-association form embedded in the unified settings window.
@MainActor
final class DefaultImageAppSettingsViewController: NSViewController {
    private static let formatRowHeight: CGFloat = 33
    private static let formatColumnCount = 3
    private static let formatColumnWidth: CGFloat = 203
    private static let extensionSpacing: CGFloat = 6
    private static let optionLeadingInset: CGFloat = 15
    private static let contentInset: CGFloat = 24
    private static let selectionDefaultsKey = "PicSee.DefaultImageAppSelectedFormats"

    private let handler: DefaultImageAppHandling
    private let defaults: UserDefaults
    private var checkboxes: [(format: DefaultImageFormat, button: NSButton)] = []
    private var submittedStates: [String: NSControl.StateValue] = [:]
    private var hasEdits = false
    private(set) var applyTask: Task<Void, Never>?
    private var deselectedFormatIDs: Set<String> = []
    private var primaryLabels: [NSTextField] = []
    private var secondaryLabels: [NSTextField] = []
    private weak var contentBackgroundLayer: CALayer?
    private var cardLayers: [CALayer] = []
    private let successTip = SuccessTipPresenter()
    private let selectionHint = NSTextField(labelWithString: "")

    init(handler: DefaultImageAppHandling, defaults: UserDefaults = .standard) {
        self.handler = handler
        self.defaults = defaults
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = buildContentView()
        LanguageSettings.bind(self) { controller in
            controller.applyTheme(ViewerTheme.current())
        }
    }

    func setPageActive(_ isActive: Bool) {
        if isActive && view.isHidden && !hasEdits { refreshAssociations() }
        view.isHidden = !isActive
        if !isActive { successTip.dismiss() }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refreshAssociations()
    }

    private func refreshAssociations() {
        guard applyTask == nil else { return }
        hasEdits = false
        deselectedFormatIDs.removeAll()
        let states = checkboxes.map { AssociationState($0.format.contentTypes.map(handler.defaultApp)) }
        // The old saved selection only indicates that the user has applied settings before.
        let suggestAll = defaults.object(forKey: Self.selectionDefaultsKey) == nil && states.allSatisfy { $0 == .none }
        for (checkbox, state) in zip(checkboxes, states) {
            update(checkbox.button, to: suggestAll ? .all : state)
        }
    }

    private func update(_ button: NSButton, to state: AssociationState) {
        button.allowsMixedState = state == .partial
        switch state {
        case .all: button.state = .on
        case .partial: button.state = .mixed
        case .none: button.state = .off
        }
    }

    private func buildContentView() -> NSView {
        let contentView = NSView()
        contentView.wantsLayer = true
        contentBackgroundLayer = contentView.layer

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        let header = buildHeaderView()
        let settingsCard = buildSettingsCard()
        let footer = buildFooterView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(footer)

        stack.addArrangedSubview(header)
        stack.setCustomSpacing(20, after: header)
        stack.addArrangedSubview(settingsCard)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.contentInset),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Self.contentInset),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            settingsCard.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            footer.topAnchor.constraint(greaterThanOrEqualTo: stack.bottomAnchor, constant: 12),
            footer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Self.contentInset)
        ])

        return contentView
    }

    private func buildHeaderView() -> NSView {
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 16

        let icon = NSImageView()
        icon.image = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            .flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 8

        let title = NSTextField(labelWithString: L10n.text("默认图片打开方式"))
        LanguageSettings.bind(title) { $0.stringValue = L10n.text("默认图片打开方式") }
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        primaryLabels.append(title)

        let subtitle = wrappingLabel(L10n.text("应用时，勾选的格式改用 PicSee，本次取消勾选且默认用 PicSee 的格式改用“预览”。"))
        LanguageSettings.bind(subtitle) { $0.stringValue = L10n.text("应用时，勾选的格式改用 PicSee，本次取消勾选且默认用 PicSee 的格式改用“预览”。") }
        secondaryLabels.append(subtitle)

        textStack.addArrangedSubview(title)
        textStack.addArrangedSubview(subtitle)
        header.addArrangedSubview(icon)
        header.addArrangedSubview(textStack)

        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 48),
            icon.heightAnchor.constraint(equalToConstant: 48),
            subtitle.widthAnchor.constraint(equalTo: textStack.widthAnchor)
        ])

        return header
    }

    private func buildSettingsCard() -> NSView {
        let cardContent = NSStackView()
        cardContent.orientation = .vertical
        cardContent.alignment = .width
        cardContent.spacing = 12

        let header = buildCardHeaderView()
        cardContent.addArrangedSubview(header)
        let grid = buildFormatGridView()
        cardContent.addArrangedSubview(grid)
        cardContent.setCustomSpacing(8, after: grid)
        cardContent.addArrangedSubview(buildSelectionActionsView())

        return insetCard(cardContent, horizontal: 18, vertical: 18)
    }

    private func buildCardHeaderView() -> NSView {
        let row = NSView()

        let sectionTitle = NSTextField(labelWithString: L10n.text("支持的图片格式"))
        LanguageSettings.bind(sectionTitle) { $0.stringValue = L10n.text("支持的图片格式") }
        sectionTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        primaryLabels.append(sectionTitle)
        sectionTitle.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(sectionTitle)

        NSLayoutConstraint.activate([
            sectionTitle.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            sectionTitle.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
            sectionTitle.topAnchor.constraint(equalTo: row.topAnchor),
            sectionTitle.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])

        return row
    }

    private func buildFormatGridView() -> NSView {
        let grid = NSGridView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.xPlacement = .fill
        grid.yPlacement = .fill
        grid.rowSpacing = 2
        grid.columnSpacing = 12

        let rows = stride(
            from: 0,
            to: DefaultImageAppSettings.formats.count,
            by: Self.formatColumnCount
        ).map { index in
            (0..<Self.formatColumnCount).map {
                formatCell(at: index + $0)
            }
        }

        for row in rows {
            grid.addRow(with: row)
        }

        for columnIndex in 0..<grid.numberOfColumns {
            grid.column(at: columnIndex).xPlacement = .fill
            grid.column(at: columnIndex).width = Self.formatColumnWidth
        }

        for rowIndex in 0..<grid.numberOfRows {
            grid.row(at: rowIndex).height = Self.formatRowHeight
        }

        let gridHeight = (Self.formatRowHeight * CGFloat(grid.numberOfRows)) + (grid.rowSpacing * CGFloat(max(grid.numberOfRows - 1, 0)))
        let gridWidth = (Self.formatColumnWidth * CGFloat(grid.numberOfColumns)) + (grid.columnSpacing * CGFloat(max(grid.numberOfColumns - 1, 0)))
        grid.widthAnchor.constraint(equalToConstant: gridWidth).isActive = true
        grid.heightAnchor.constraint(equalToConstant: gridHeight).isActive = true

        let container = NSView()
        container.addSubview(grid)

        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            grid.topAnchor.constraint(equalTo: container.topAnchor),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    private func formatCell(at index: Int) -> NSView {
        guard index < DefaultImageAppSettings.formats.count else {
            return NSView()
        }

        let format = DefaultImageAppSettings.formats[index]
        let button = NSButton(
            checkboxWithTitle: "\(format.label)  \(dottedExtensions(displayExtensions(for: format)))",
            target: self,
            action: #selector(formatSelectionChanged(_:))
        )
        button.controlSize = .small
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.lineBreakMode = .byTruncatingTail
        button.toolTip = "\(format.label): \(dottedExtensions(format.extensions))"
        checkboxes.append((format, button))

        return button
    }

    private func displayExtensions(for format: DefaultImageFormat) -> String {
        let limit: Int
        switch format.contentType {
        case "public.camera-raw-image", "public.pbm": limit = 3
        case "public.jpeg-2000": limit = 2
        default: return format.extensions
        }
        let summary = format.extensions.components(separatedBy: ", ").prefix(limit).joined(separator: ", ")
        return L10n.text("%1$@ 等", summary)
    }

    private func buildSelectionActionsView() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10

        let selectAllButton = NSButton(title: L10n.text("全选"), target: self, action: #selector(selectAllFormats(_:)))
        LanguageSettings.bind(selectAllButton) { $0.title = L10n.text("全选") }
        selectAllButton.bezelStyle = .rounded

        let clearButton = NSButton(title: L10n.text("清除"), target: self, action: #selector(clearSelectedFormats(_:)))
        LanguageSettings.bind(clearButton) { $0.title = L10n.text("清除") }
        clearButton.bezelStyle = .rounded

        row.addArrangedSubview(selectAllButton)
        row.addArrangedSubview(clearButton)
        row.addArrangedSubview(flexibleSpacer())
        return row
    }

    private func buildFooterView() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12

        selectionHint.font = .systemFont(ofSize: 12)
        selectionHint.isHidden = true
        selectionHint.lineBreakMode = .byTruncatingTail
        selectionHint.maximumNumberOfLines = 1
        LanguageSettings.bind(selectionHint) { $0.stringValue = L10n.text("请至少勾选或取消勾选一种图片格式。") }
        secondaryLabels.append(selectionHint)

        let applyButton = NSButton(
            title: L10n.text("设为默认"),
            target: self,
            action: #selector(applySelectedFormats(_:))
        )
        LanguageSettings.bind(applyButton) { $0.title = L10n.text("设为默认") }
        applyButton.bezelStyle = .rounded
        applyButton.keyEquivalent = "\r"
        applyButton.setAccessibilityIdentifier("set-default-image-formats")
        applyButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addArrangedSubview(applyButton)
        row.setCustomSpacing(16, after: applyButton)
        row.addArrangedSubview(buildTipView())
        row.addArrangedSubview(flexibleSpacer())
        row.addArrangedSubview(selectionHint)
        return row
    }

    private func dottedExtensions(_ extensions: String) -> String {
        extensions
            .split(separator: ",")
            .map { "." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: ", ")
    }

    private func buildTipView() -> NSView {
        let label = wrappingLabel(DefaultImageAppSettings.fallbackInstructions)
        LanguageSettings.bind(label) { $0.stringValue = DefaultImageAppSettings.fallbackInstructions }
        label.font = .systemFont(ofSize: 11)
        label.alignment = .left
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        secondaryLabels.append(label)
        return label
    }

    private func insetCard(_ content: NSView, horizontal: CGFloat, vertical: CGFloat) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 0.5
        if let layer = card.layer {
            cardLayers.append(layer)
        }

        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: horizontal),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -horizontal),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: vertical),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -vertical)
        ])

        return card
    }

    private func cardBackgroundColor(for appearance: NSAppearance) -> NSColor {
        var backgroundColor: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            backgroundColor = NSColor.windowBackgroundColor.blended(
                withFraction: 0.035,
                of: .labelColor
            ) ?? .windowBackgroundColor
        }
        return backgroundColor ?? .windowBackgroundColor
    }

    private func cgColor(for color: NSColor, appearance: NSAppearance, alpha: CGFloat? = nil) -> CGColor {
        var resolvedColor: CGColor?
        appearance.performAsCurrentDrawingAppearance {
            // Adding alpha resolves semantic colors immediately, so do it
            // inside the target appearance rather than the system appearance.
            resolvedColor = (alpha.map { color.withAlphaComponent($0) } ?? color).cgColor
        }
        return resolvedColor ?? color.cgColor
    }

    private func indentedView(_ content: NSView) -> NSView {
        let wrapper = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(content)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Self.optionLeadingInset),
            content.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            content.topAnchor.constraint(equalTo: wrapper.topAnchor),
            content.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])

        return wrapper
    }

    private func wrappingLabel(_ string: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        return label
    }

    private func flexibleSpacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return spacer
    }

    func applyTheme(_ theme: ViewerTheme) {
        view.appearance = theme.appearance
        let appearance = view.effectiveAppearance

        contentBackgroundLayer?.backgroundColor = cgColor(for: SettingsWindowSurface.color(for: appearance), appearance: appearance)
        let cardBackground = cgColor(for: cardBackgroundColor(for: appearance), appearance: appearance)
        let cardBorder = cgColor(for: .labelColor, appearance: appearance, alpha: 0.10)
        for layer in cardLayers {
            layer.backgroundColor = cardBackground
            layer.borderColor = cardBorder
        }

        let primaryColor = NSColor.labelColor
        let secondaryColor = NSColor.secondaryLabelColor

        primaryLabels.forEach { $0.textColor = primaryColor }
        secondaryLabels.forEach { $0.textColor = secondaryColor }
        let extensionFont = NSFont.systemFont(ofSize: 12)
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: extensionFont]).width
        for checkbox in checkboxes {
            let title = NSMutableAttributedString(
                string: checkbox.format.label,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: primaryColor
                ]
            )
            // Use a measured six-point gap while keeping the whole label clickable.
            title.append(NSAttributedString(
                string: " ",
                attributes: [
                    .font: extensionFont,
                    .kern: Self.extensionSpacing - spaceWidth
                ]
            ))
            title.append(NSAttributedString(
                string: dottedExtensions(displayExtensions(for: checkbox.format)),
                attributes: [
                    .font: extensionFont,
                    .foregroundColor: secondaryColor
                ]
            ))
            checkbox.button.attributedTitle = title
        }
    }

    @objc private func formatSelectionChanged(_ sender: NSButton) {
        guard let format = checkboxes.first(where: { $0.button === sender })?.format else { return }
        // AppKit toggles the checkbox before sending its action.
        if let submitted = submittedStates[format.id] {
            sender.state = submitted
            return
        }
        hasEdits = true
        sender.allowsMixedState = false
        if sender.state == .on {
            deselectedFormatIDs.remove(format.id)
        } else {
            deselectedFormatIDs.insert(format.id)
        }
    }

    @objc private func selectAllFormats(_ sender: Any?) {
        guard applyTask == nil else { return }
        hasEdits = true
        for checkbox in checkboxes {
            update(checkbox.button, to: .all)
        }
        deselectedFormatIDs.removeAll()
    }

    @objc private func clearSelectedFormats(_ sender: Any?) {
        guard applyTask == nil else { return }
        hasEdits = true
        for checkbox in checkboxes where checkbox.button.state != .off {
            update(checkbox.button, to: .none)
            deselectedFormatIDs.insert(checkbox.format.id)
        }
    }

    @objc private func applySelectedFormats(_ sender: Any?) {
        guard applyTask == nil else { return }
        successTip.dismiss()
        let selected = checkboxes.filter { $0.button.state == .on }
        let deselected = checkboxes.filter {
            $0.button.state == .off && deselectedFormatIDs.contains($0.format.id)
        }

        let hasFormatsToApply = !selected.isEmpty || !deselected.isEmpty
        selectionHint.isHidden = hasFormatsToApply
        guard hasFormatsToApply else {
            NSSound.beep()
            return
        }

        // Keep the form visually stable while the system updates associations.
        submittedStates = Dictionary(uniqueKeysWithValues: checkboxes.map { ($0.format.id, $0.button.state) })
        applyTask = Task {
            defer {
                submittedStates.removeAll()
                applyTask = nil
            }
            let result = await DefaultImageAppSettings.apply(
                selected.map(\.format), deselected: deselected.map(\.format), using: handler
            )
            finishApplying(result)
        }
    }

    private func finishApplying(_ result: DefaultImageAppApplyResult) {
        for checkbox in checkboxes {
            if let state = result.states[checkbox.format.id] {
                update(checkbox.button, to: state)
            }
        }
        hasEdits = false
        deselectedFormatIDs.removeAll()
        defaults.set(checkboxes.filter { $0.button.state == .on }.map(\.format.id), forKey: Self.selectionDefaultsKey)
        if !result.failures.isEmpty {
            Self.makeFailureAlert(for: result).runPicSeeModal()
        } else if let window = view.window, SuccessTipPresenter.canPresent(in: window) {
            successTip.show(message: result.statusMessage, in: window)
        }
    }

    static func makeFailureAlert(for result: DefaultImageAppApplyResult) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = result.completed.isEmpty ? L10n.text("设置默认打开方式失败") : L10n.text("部分格式设置失败")
        let fallback = { L10n.text("\n\n可在 Finder 的“显示简介”→“打开方式”中选择所需应用，并点“全部更改…”。") }
        alert.informativeText = result.statusMessage + "\n\n" + result.failureDetails + fallback()
        alert.addButton(withTitle: L10n.text("好"))
        LanguageSettings.bind(alert) {
            $0.messageText = result.completed.isEmpty ? L10n.text("设置默认打开方式失败") : L10n.text("部分格式设置失败")
            $0.informativeText = result.statusMessage + "\n\n" + result.failureDetails + fallback()
            $0.buttons.first?.title = L10n.text("好")
        }
        return alert
    }
}
