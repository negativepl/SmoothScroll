import Cocoa
import SwiftUI
import ServiceManagement

// MARK: - Presets

struct ScrollPreset: Identifiable {
    let id: String
    let name: LocalizedStringKey
    let desc: LocalizedStringKey
    let speed: Double
    let damping: Double

    func matches(speed: Double, damping: Double) -> Bool {
        abs(self.speed - speed) < 0.01 && abs(self.damping - damping) < 0.001
    }
}

let presets = [
    ScrollPreset(id: "silky", name: "Silky", desc: "Ultra-smooth, gentle", speed: 0.3, damping: 0.008),
    ScrollPreset(id: "balanced", name: "Balanced", desc: "Best for most users", speed: 0.6, damping: 0.02),
    ScrollPreset(id: "fast", name: "Fast", desc: "Quick & responsive", speed: 1.2, damping: 0.06),
    ScrollPreset(id: "precise", name: "Precise", desc: "Pixel-perfect control", speed: 0.2, damping: 0.012),
]

// MARK: - Log-scale slider bindings

/// Maps a value in `range` to a 0...1 slider position on a logarithmic scale.
private func logSlider(_ value: Binding<Double>, _ range: ClosedRange<Double>, inverted: Bool = false) -> Binding<Double> {
    let lo = log(range.lowerBound), hi = log(range.upperBound)
    return Binding(
        get: {
            let clamped = min(max(value.wrappedValue, range.lowerBound), range.upperBound)
            let position = (log(clamped) - lo) / (hi - lo)
            return inverted ? 1 - position : position
        },
        set: { value.wrappedValue = exp(lo + (inverted ? 1 - $0 : $0) * (hi - lo)) }
    )
}

private let dampingRange = 0.005...0.20
private let frictionRange = 0.03...0.40

private func multiplier(_ value: Double, digits: Int) -> String {
    value.formatted(.number.precision(.fractionLength(digits))) + "\u{00D7}"
}

// MARK: - Shared rows

/// Pop-up menu with the presets. "Custom" is listed only while the values match no preset.
private struct PresetPicker: View {
    @Binding var speed: Double
    @Binding var damping: Double

    private var current: ScrollPreset? {
        presets.first { $0.matches(speed: speed, damping: damping) }
    }

    var body: some View {
        Picker(selection: Binding(
            get: { current?.id ?? "custom" },
            set: { id in
                guard let preset = presets.first(where: { $0.id == id }) else { return }
                speed = preset.speed
                damping = preset.damping
            }
        )) {
            ForEach(presets) { Text($0.name).tag($0.id) }
            if current == nil {
                Divider()
                Text("Custom").tag("custom")
            }
        } label: {
            Text("Style")
            Text(current?.desc ?? "Your own settings")
        }
    }
}

private struct DistanceSlider: View {
    @Binding var speed: Double

    var body: some View {
        Slider(value: $speed, in: 0.05...3.0) {
            Text("Scroll Distance")
            Text(verbatim: multiplier(speed, digits: 2)).monospacedDigit()
        } minimumValueLabel: {
            Text("Less")
        } maximumValueLabel: {
            Text("More")
        }
    }
}

private struct SmoothnessSlider: View {
    @Binding var damping: Double

    var body: some View {
        Slider(value: logSlider($damping, dampingRange, inverted: true), in: 0...1) {
            Text("Smoothness")
        } minimumValueLabel: {
            Text("Low")
        } maximumValueLabel: {
            Text("High")
        }
    }
}

private extension View {
    /// Rows controlled by a switch dim instead of disappearing, so the window never changes height under the pointer.
    func dependent(on isOn: Bool) -> some View {
        disabled(!isOn).opacity(isOn ? 1 : 0.4)
    }

    /// Grouped settings form that is exactly as tall as its content, so the window can hug it.
    func settingsPane() -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 500)
    }
}

// MARK: - General

struct GeneralPane: View {
    @ObservedObject var manager = SmoothScrollManager.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Toggle("Smooth Scrolling", isOn: $manager.enabled)
                Toggle("Launch at Login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { enable in
                        if enable {
                            try? SMAppService.mainApp.register()
                        } else {
                            try? SMAppService.mainApp.unregister()
                        }
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                ))
            }

            Section {
                Toggle(isOn: $manager.modifierKeysEnabled) {
                    Text("Modifier Keys")
                    Text("Hold a key while scrolling to change what the wheel does.")
                }
                Group {
                    LabeledContent { Text("Scroll horizontally") } label: { Text(verbatim: "\u{21E7} Shift") }
                    LabeledContent { Text("Scroll faster") } label: { Text(verbatim: "\u{2318} Command") }
                    LabeledContent { Text("Scroll slower") } label: { Text(verbatim: "\u{2325} Option") }
                    LabeledContent { Text("Zoom in and out") } label: { Text(verbatim: "\u{2303} Control") }
                }
                .dependent(on: manager.modifierKeysEnabled)
            }
        }
        .settingsPane()
    }
}

// MARK: - Scrolling

struct ScrollingPane: View {
    @ObservedObject var manager = SmoothScrollManager.shared

    private var momentum: Binding<Bool> {
        Binding(get: { !manager.instantStop }, set: { manager.instantStop = !$0 })
    }

    var body: some View {
        Form {
            Section {
                PresetPicker(speed: $manager.speed, damping: $manager.damping)
                DistanceSlider(speed: $manager.speed)
                SmoothnessSlider(damping: $manager.damping)
            }

            Section {
                Toggle(isOn: momentum) {
                    Text("Momentum")
                    Text("Keep gliding after the wheel stops.")
                }
                Group {
                    Slider(value: logSlider($manager.momentumFriction, frictionRange, inverted: true), in: 0...1) {
                        Text("Coast Duration")
                    } minimumValueLabel: {
                        Text("Short")
                    } maximumValueLabel: {
                        Text("Long")
                    }
                }
                .dependent(on: !manager.instantStop)
                Toggle(isOn: $manager.gesturePhasesEnabled) {
                    Text("Bounce at Edges")
                    Text("Stretch the page slightly at its top and bottom, like a trackpad.")
                }
            }

            Section {
                Toggle(isOn: $manager.accelerationEnabled) {
                    Text("Acceleration")
                    Text("Spin the wheel faster to scroll further.")
                }
                Group {
                    Slider(value: Binding(
                        get: { manager.accelerationMax },
                        set: { manager.accelerationMax = ($0 * 10).rounded() / 10 }
                    ), in: 1.0...4.0) {
                        Text("Max Boost")
                        Text(verbatim: multiplier(manager.accelerationMax, digits: 1)).monospacedDigit()
                    } minimumValueLabel: {
                        Text("Subtle")
                    } maximumValueLabel: {
                        Text("Strong")
                    }
                    LabeledContent {
                        Button("Recalibrate") { manager.recalibrateAcceleration() }
                    } label: {
                        Text("Calibration")
                        if manager.accelerationSamples < Settings.accelerationWarmupSamples {
                            Text("Keep scrolling, and spin the wheel fast once.")
                        } else {
                            Text("Matched to your mouse.")
                        }
                    }
                }
                .dependent(on: manager.accelerationEnabled)
            }
        }
        .settingsPane()
    }
}

// MARK: - Apps

struct AppsPane: View {
    @ObservedObject var manager = SmoothScrollManager.shared
    @State var expanded: String?

    private var bundleIds: [String] {
        manager.appProfiles.keys.sorted {
            appName(for: $0).localizedStandardCompare(appName(for: $1)) == .orderedAscending
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(bundleIds, id: \.self) { bundleId in
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded == bundleId },
                        set: { expanded = $0 ? bundleId : nil }
                    )) {
                        // A disclosure group packs its rows tightly; give them the form's usual rhythm
                        Group { editor(for: bundleId) }
                            .padding(.vertical, 6)
                            .padding(.leading, 48)
                    } label: {
                        row(for: bundleId)
                    }
                }
                if bundleIds.isEmpty {
                    Text("No Apps")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            } header: {
                Text("App Settings")
                Text("Apps listed here use their own settings instead of the global ones.")
            } footer: {
                addMenu
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 420)
    }

    private func row(for bundleId: String) -> some View {
        LabeledContent {
            if manager.appProfiles[bundleId]?.excluded == true {
                Text("Off")
            } else {
                Text("On")
            }
        } label: {
            Label {
                Text(verbatim: appName(for: bundleId))
            } icon: {
                Image(nsImage: appIcon(for: bundleId))
                    .resizable()
                    .frame(width: 20, height: 20)
            }
        }
        .contextMenu {
            Button("Remove", role: .destructive) { remove(bundleId) }
        }
    }

    @ViewBuilder
    private func editor(for bundleId: String) -> some View {
        let profile = Binding(
            get: { manager.appProfiles[bundleId] ?? .fromGlobal() },
            // Ignore late writes from a control whose app was just removed
            set: { if manager.appProfiles[bundleId] != nil { manager.appProfiles[bundleId] = $0 } }
        )
        Toggle("Smooth Scrolling", isOn: Binding(
            get: { !profile.wrappedValue.excluded },
            set: { profile.wrappedValue.excluded = !$0 }
        ))
        Group {
            PresetPicker(speed: profile.speed, damping: profile.damping)
            DistanceSlider(speed: profile.speed)
            SmoothnessSlider(damping: profile.damping)
        }
        .dependent(on: !profile.wrappedValue.excluded)
        HStack {
            Spacer()
            Button("Copy Global Settings") { profile.wrappedValue = .fromGlobal() }
                .disabled(profile.wrappedValue.excluded)
            Button("Remove", role: .destructive) { remove(bundleId) }
        }
    }

    private var addMenu: some View {
        HStack {
            Spacer()
            Menu("Add App") {
                let apps = NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular }
                    .filter { $0.bundleIdentifier.map { manager.appProfiles[$0] == nil && $0 != Bundle.main.bundleIdentifier } ?? false }
                    .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }

                if apps.isEmpty {
                    Text("No apps to add")
                } else {
                    ForEach(apps, id: \.processIdentifier) { app in
                        Button(app.localizedName ?? app.bundleIdentifier ?? "?") {
                            guard let id = app.bundleIdentifier else { return }
                            manager.appProfiles[id] = .fromGlobal()
                            expanded = id
                        }
                    }
                }
            }
            .fixedSize()
        }
    }

    private func remove(_ bundleId: String) {
        if expanded == bundleId { expanded = nil }
        manager.appProfiles.removeValue(forKey: bundleId)
    }

    private func appURL(_ bundleId: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
    }

    private func appName(for bundleId: String) -> String {
        appURL(bundleId).map { FileManager.default.displayName(atPath: $0.path) } ?? bundleId
    }

    private func appIcon(for bundleId: String) -> NSImage {
        appURL(bundleId).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
    }
}

// MARK: - Settings window

/// Standard macOS settings window: toolbar tabs, title and height of the current pane.
final class SettingsTabController: NSTabViewController {
    private static let selectedTabKey = "settingsTab"
    private static let paneWidth: CGFloat = 500
    // Estimated up front, then corrected by each pane once it is laid out in the window
    private var paneHeights: [CGFloat] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        tabStyle = .toolbar
        add(GeneralPane(), NSLocalizedString("General", comment: "Settings tab"), "gearshape")
        add(ScrollingPane(), NSLocalizedString("Scrolling", comment: "Settings tab"), "computermouse")
        add(AppsPane(), NSLocalizedString("Apps", comment: "Settings tab"), "app.badge.checkmark")

        let saved = UserDefaults.standard.integer(forKey: Self.selectedTabKey)
        if tabViewItems.indices.contains(saved) { selectedTabViewItemIndex = saved }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        // The first tab is selected while the others are still being added
        if isViewLoaded, view.window != nil {
            UserDefaults.standard.set(selectedTabViewItemIndex, forKey: Self.selectedTabKey)
            fitWindow()
        }
    }

    private func add<Content: View>(_ content: Content, _ title: String, _ symbol: String) {
        let index = paneHeights.count
        paneHeights.append(NSHostingController(rootView: content)
            .sizeThatFits(in: CGSize(width: Self.paneWidth, height: 10_000)).height)

        let controller = NSHostingController(rootView: content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                self?.paneHeights[index] = height
                // Not during the layout pass that reported the height: that corrupts the content frame
                DispatchQueue.main.async { self?.fitWindow() }
            }
            .frame(maxHeight: .infinity, alignment: .top))
        controller.sizingOptions = []
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        addTabViewItem(item)
    }

    private func fitWindow() {
        guard isViewLoaded, let window = view.window, paneHeights.indices.contains(selectedTabViewItemIndex) else { return }
        let titlebar = window.frame.height - window.contentLayoutRect.height
        let height = paneHeights[selectedTabViewItemIndex] + titlebar
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: Self.paneWidth, height: height)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    static func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: SettingsTabController())
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        (window.contentViewController as? SettingsTabController)?.fitWindow()
        window.center()
        return window
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    @State var step = 0
    @State private var selectedPreset = "balanced"
    @State private var accessibilityGranted = AXIsProcessTrusted()
    var onComplete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcomeStep
                case 1: presetStep
                default: permissionStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                if step > 0 {
                    Button("Back") { step -= 1 }
                }
                Spacer()
                if step < 2 {
                    Button("Continue") { step += 1 }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Get Started", action: finish)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!accessibilityGranted)
                }
            }
            .controlSize(.large)
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func makeWindow(step: Int = 0, onComplete: @escaping () -> Void) -> NSWindow {
        let controller = NSHostingController(rootView: OnboardingView(step: step, onComplete: onComplete))
        controller.sizingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.title = NSLocalizedString("Welcome to SmoothScroll", comment: "Onboarding window title")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 500, height: 560))
        window.center()
        return window
    }

    private func header(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.largeTitle.bold())
            Text(subtitle).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func feature(_ symbol: String, _ title: LocalizedStringKey, _ desc: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(desc).foregroundStyle(.secondary)
            }
        }
    }

    private var welcomeStep: some View {
        VStack(spacing: 24) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            header("Welcome to SmoothScroll", "Smooth mouse scrolling for macOS")
            VStack(alignment: .leading, spacing: 18) {
                feature("computermouse", "Fluid Scrolling", "Your mouse wheel moves pages like a trackpad.")
                feature("slider.horizontal.3", "Made to Fit You", "Choose a style and adjust it at any time.")
                feature("app.badge.checkmark", "Settings for Each App", "Change or turn off scrolling app by app.")
            }
        }
        .padding(.horizontal, 40)
    }

    private var presetStep: some View {
        VStack(spacing: 8) {
            header("Choose Your Style", "You can change it later in Settings.")
            Form {
                Picker("Style", selection: $selectedPreset) {
                    ForEach(presets) { preset in
                        VStack(alignment: .leading) {
                            Text(preset.name)
                            Text(preset.desc).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .tag(preset.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
    }

    private var permissionStep: some View {
        VStack(spacing: 24) {
            Image(systemName: accessibilityGranted ? "checkmark.circle.fill" : "accessibility")
                .font(.system(size: 64))
                .foregroundStyle(accessibilityGranted ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                .accessibilityHidden(true)
            if accessibilityGranted {
                header("You're All Set!", "Find SmoothScroll in the menu bar.")
            } else {
                header("Allow Accessibility Access", "SmoothScroll needs it to smooth out your mouse wheel. Turn on SmoothScroll in the list.")
                Button("Open Accessibility Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 40)
        .task {
            while !accessibilityGranted {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                accessibilityGranted = AXIsProcessTrusted()
            }
        }
    }

    private func finish() {
        if let preset = presets.first(where: { $0.id == selectedPreset }) {
            SmoothScrollManager.shared.speed = preset.speed
            SmoothScrollManager.shared.damping = preset.damping
        }
        Settings.hasCompletedOnboarding = true
        onComplete()
    }
}
