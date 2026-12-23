import Cocoa
import SwiftUI

// MARK: - App Scroll Profile

struct AppScrollProfile: Codable, Equatable {
    var speed: Double
    var damping: Double
    var instantStop: Bool
    var momentumFriction: Double
    var excluded: Bool

    static func fromGlobal() -> AppScrollProfile {
        AppScrollProfile(
            speed: Settings.speed,
            damping: Settings.damping,
            instantStop: Settings.instantStop,
            momentumFriction: Settings.momentumFriction,
            excluded: false
        )
    }
}

// MARK: - Settings (UserDefaults)

struct Settings {
    private static let defaults = UserDefaults.standard

    static var speed: Double {
        get { defaults.object(forKey: "speed") as? Double ?? 0.6 }
        set { defaults.set(newValue, forKey: "speed") }
    }

    static var damping: Double {
        get { defaults.object(forKey: "damping") as? Double ?? 0.02 }
        set { defaults.set(newValue, forKey: "damping") }
    }

    static var enabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }

    static var instantStop: Bool {
        get { defaults.object(forKey: "instantStop") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "instantStop") }
    }

    static var momentumFriction: Double {
        get { defaults.object(forKey: "momentumFriction") as? Double ?? 0.15 }
        set { defaults.set(newValue, forKey: "momentumFriction") }
    }

    static var modifierKeysEnabled: Bool {
        get { defaults.object(forKey: "modifierKeysEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "modifierKeysEnabled") }
    }

    static var gesturePhasesEnabled: Bool {
        get { defaults.object(forKey: "gesturePhasesEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "gesturePhasesEnabled") }
    }

    static var accelerationEnabled: Bool {
        get { defaults.object(forKey: "accelerationEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "accelerationEnabled") }
    }

    // Multiplier applied at full wheel speed (1.0 = no acceleration)
    static var accelerationMax: Double {
        get { defaults.object(forKey: "accelerationMax") as? Double ?? 2.5 }
        set { defaults.set(newValue, forKey: "accelerationMax") }
    }

    // Optional manual overrides (wheel input rate, |delta| per second). When unset, thresholds
    // are derived from the fastest spin this mouse has produced (see accelerationPeakRate).
    static var accelerationLow: Double? {
        get { defaults.object(forKey: "accelerationLow") as? Double }
    }
    static var accelerationHigh: Double? {
        get { defaults.object(forKey: "accelerationHigh") as? Double }
    }

    // Auto-calibration: the fastest wheel rate observed so far, and how many events fed it.
    // Any mouse works without tuning: no boost below 10% of its own peak, full boost at 50%.
    static var accelerationPeakRate: Double {
        get { defaults.object(forKey: "accelerationPeakRate") as? Double ?? 0 }
        set { defaults.set(newValue, forKey: "accelerationPeakRate") }
    }
    static var accelerationSamples: Int {
        get { defaults.integer(forKey: "accelerationSamples") }
        set { defaults.set(newValue, forKey: "accelerationSamples") }
    }
    static let accelerationLowFraction: Double = 0.10
    static let accelerationHighFraction: Double = 0.50
    static let accelerationWarmupSamples: Int = 300

    // `defaults write com.local.smoothscroll accelerationDebug -bool true` logs wheel rate + gain
    static var accelerationDebug: Bool {
        get { defaults.bool(forKey: "accelerationDebug") }
    }

    static var appProfiles: [String: AppScrollProfile] {
        get {
            guard let data = defaults.data(forKey: "appProfiles"),
                  let dict = try? JSONDecoder().decode([String: AppScrollProfile].self, from: data)
            else { return [:] }
            return dict
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "appProfiles")
            }
        }
    }

    static var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: "hasCompletedOnboarding") }
        set { defaults.set(newValue, forKey: "hasCompletedOnboarding") }
    }

    static var excludedApps: [String] {
        get { defaults.stringArray(forKey: "excludedApps") ?? [] }
        set { defaults.set(newValue, forKey: "excludedApps") }
    }
}

// MARK: - SmoothScrollManager

class SmoothScrollManager: ObservableObject {
    static let shared = SmoothScrollManager()

    fileprivate var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var timer: DispatchSourceTimer?
    private var displayLink: CADisplayLink?
    private var lastFrameTime: Double = 0

    private enum Gesture { case idle, scrolling, momentumPending, momentum }
    private var gesture: Gesture = .idle
    private var gestureStartTime: Double = 0
    private var activePixels: Double = 0

    // A trackpad finger moves the content a bounded amount before momentum takes over.
    // Keep the "finger" phase short so apps with elastic overscroll (Chrome, Safari)
    // stretch only a little at an edge, then bounce back during momentum.
    private let activePhaseMaxDuration: Double = 0.08
    private let activePhaseMaxPixels: Double = 250

    // Speed limits. Elastic overscroll in Chrome/Safari bounces proportionally to the velocity
    // at the edge, so an unbounded per-frame step turns a hard spin into a half-page bounce.
    // Both are tunable without a rebuild via `defaults write com.local.smoothscroll <key>`.
    private var maxStepPerFrame: Double {
        UserDefaults.standard.object(forKey: "maxStepPerFrame") as? Double ?? 100   // px per 120 Hz frame
    }
    private var maxPendingPixels: Double {
        UserDefaults.standard.object(forKey: "maxPendingPixels") as? Double ?? 6000
    }
    // Once the wheel stops, only this much backlog is allowed to coast out. Anything beyond is
    // dropped, so a hard spin stops shortly after the hand does instead of sailing on.
    private var maxCoastPixels: Double {
        UserDefaults.standard.object(forKey: "maxCoastPixels") as? Double ?? 400
    }

    private var accY: Double = 0
    private var accX: Double = 0
    private var errY: Double = 0
    private var errX: Double = 0
    private var animating = false
    private var lastScrollTime: Double = 0
    // No wheel input for this long = the hand has stopped; the backlog coasts as momentum
    private let wheelIdleTimeout: Double = 0.15

    private var activeDamping: Double = Settings.damping
    private var activeInstantStop: Bool = Settings.instantStop

    // Recent wheel input, used to measure how fast the wheel is spinning
    private var inputHistory: [(time: Double, magnitude: Double)] = []
    private let accelerationWindow: Double = 0.15
    private var activeMomentumFriction: Double = Settings.momentumFriction

    private var zoomAcc: Double = 0
    private var zoomTimer: DispatchSourceTimer?
    private var zoomAnimating = false
    private var lastZoomTime: Double = 0
    private var zoomPhaseActive = false
    private var zoomMouseLocation: CGPoint = .zero

    @Published var enabled: Bool = Settings.enabled { didSet { Settings.enabled = enabled } }
    @Published var speed: Double = Settings.speed { didSet { Settings.speed = speed } }
    @Published var damping: Double = Settings.damping { didSet { Settings.damping = damping } }
    @Published var instantStop: Bool = Settings.instantStop { didSet { Settings.instantStop = instantStop } }
    @Published var momentumFriction: Double = Settings.momentumFriction { didSet { Settings.momentumFriction = momentumFriction } }
    @Published var modifierKeysEnabled: Bool = Settings.modifierKeysEnabled { didSet { Settings.modifierKeysEnabled = modifierKeysEnabled } }
    @Published var gesturePhasesEnabled: Bool = Settings.gesturePhasesEnabled { didSet { Settings.gesturePhasesEnabled = gesturePhasesEnabled } }
    @Published var accelerationEnabled: Bool = Settings.accelerationEnabled { didSet { Settings.accelerationEnabled = accelerationEnabled } }
    @Published var accelerationMax: Double = Settings.accelerationMax { didSet { Settings.accelerationMax = accelerationMax } }
    @Published var accelerationPeakRate: Double = Settings.accelerationPeakRate
    @Published var accelerationSamples: Int = Settings.accelerationSamples
    private var peakRate: Double = Settings.accelerationPeakRate
    private var sampleCount: Int = Settings.accelerationSamples

    func recalibrateAcceleration() {
        peakRate = 0
        sampleCount = 0
        Settings.accelerationPeakRate = 0
        Settings.accelerationSamples = 0
        accelerationPeakRate = 0
        accelerationSamples = 0
    }
    @Published var appProfiles: [String: AppScrollProfile] = Settings.appProfiles {
        didSet { Settings.appProfiles = appProfiles }
    }

    private let fps: Double = 120
    private let scrollMultiplier: Double = 5.0

    init() {
        migrateExcludedAppsIfNeeded()
    }

    private func migrateExcludedAppsIfNeeded() {
        let defaults = UserDefaults.standard
        if let oldExcluded = defaults.stringArray(forKey: "excludedApps"), !oldExcluded.isEmpty {
            var profiles = appProfiles
            for bundleId in oldExcluded {
                if profiles[bundleId] == nil {
                    profiles[bundleId] = AppScrollProfile(
                        speed: speed, damping: damping,
                        instantStop: instantStop, momentumFriction: momentumFriction,
                        excluded: true
                    )
                }
            }
            appProfiles = profiles
            defaults.removeObject(forKey: "excludedApps")
        }
    }

    func start() -> Bool {
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        runLoopSource = src
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        endAnimation()
        if zoomPhaseActive {
            postMagnifyEvent(magnification: 0, phase: 4)
            zoomPhaseActive = false
        }
        zoomTimer?.cancel()
        zoomTimer = nil
        zoomAnimating = false
        zoomAcc = 0
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    fileprivate func handleScroll(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard enabled else { return Unmanaged.passUnretained(event) }

        var effectiveSpeed = speed
        var effectiveDamping = damping
        var effectiveInstantStop = instantStop
        var effectiveMomentumFriction = momentumFriction

        if let bundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           let profile = appProfiles[bundleId] {
            if profile.excluded {
                return Unmanaged.passUnretained(event)
            }
            effectiveSpeed = profile.speed
            effectiveDamping = profile.damping
            effectiveInstantStop = profile.instantStop
            effectiveMomentumFriction = profile.momentumFriction
        }

        let dy = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let dx = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)

        if Settings.accelerationDebug {
            let cont = event.getIntegerValueField(.scrollWheelEventIsContinuous)
            let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let line = String(format: "%.3f in dy=%ld dx=%ld phase=%ld mom=%ld cont=%ld fixed=%.2f\n",
                              CACurrentMediaTime(), dy, dx, phase, momentum, cont, fixed)
            debugLog(line)
        }

        if phase != 0 || momentum != 0 {
            return Unmanaged.passUnretained(event)
        }

        var finalDy = dy
        var finalDx = dx

        if modifierKeysEnabled {
            let flags = event.flags
            // Ctrl+scroll = smooth pinch-to-zoom (magnification gesture)
            if flags.contains(.maskControl) {
                endAnimation()
                if dy != 0 {
                    zoomAcc += Double(dy) * 0.06
                    zoomMouseLocation = event.location
                    lastZoomTime = CACurrentMediaTime()
                    startZoomAnimation()
                }
                return nil
            }
            if flags.contains(.maskShift) {
                // Force horizontal: take whichever axis has value
                if dy != 0 {
                    finalDy = 0
                    finalDx = dy
                }
            }
            if flags.contains(.maskCommand) {
                effectiveSpeed *= 2.0
            }
            if flags.contains(.maskAlternate) {
                effectiveSpeed *= 0.3
            }
        }

        if (Double(finalDy) > 0 && accY < 0) || (Double(finalDy) < 0 && accY > 0) {
            accY = 0; errY = 0
            finishGesture()
        }
        if (Double(finalDx) > 0 && accX < 0) || (Double(finalDx) < 0 && accX > 0) {
            accX = 0; errX = 0
            finishGesture()
        }

        let now = CACurrentMediaTime()

        // A continuous spin keeps coasting through new wheel input: restarting the gesture on
        // every notch would reopen the "finger" phase, and at a page edge every reopened phase
        // stretches the content again. But once the hand has paused, a new notch is a new
        // gesture. Apps latch a momentum phase to the scroller it started on and, after a
        // bounce at an edge, swallow its remaining momentum events; extending that phase would
        // leave the user unable to scroll until it decays.
        if (gesture == .momentum || gesture == .momentumPending) && now - lastScrollTime > wheelIdleTimeout {
            finishGesture()
        }

        let gain = accelerationGain(now: now, magnitude: Double(abs(finalDy) + abs(finalDx)))

        accY += Double(finalDy) * effectiveSpeed * scrollMultiplier * gain
        accX += Double(finalDx) * effectiveSpeed * scrollMultiplier * gain
        accY = min(max(accY, -maxPendingPixels), maxPendingPixels)
        accX = min(max(accX, -maxPendingPixels), maxPendingPixels)
        lastScrollTime = now

        activeDamping = effectiveDamping
        activeInstantStop = effectiveInstantStop
        activeMomentumFriction = effectiveMomentumFriction

        startAnimation()
        return nil
    }

    // Velocity-based acceleration: a slow turn of the wheel moves 1x, a fast spin ramps
    // smoothly up to `accelerationMax`. Rate is measured over a short window so it works
    // the same for notched wheels (few big events) and free-spin/hi-res wheels (many small ones).
    private func accelerationGain(now: Double, magnitude: Double) -> Double {
        inputHistory.append((now, magnitude))
        inputHistory.removeAll { now - $0.time > accelerationWindow }

        let rate = inputHistory.reduce(0.0) { $0 + $1.magnitude } / accelerationWindow

        // Learn this mouse: track its peak rate. Persist occasionally, not on every event.
        sampleCount += 1
        if rate > peakRate {
            let grewNoticeably = rate > peakRate * 1.05
            peakRate = rate
            if grewNoticeably {
                Settings.accelerationPeakRate = peakRate
                DispatchQueue.main.async { self.accelerationPeakRate = self.peakRate }
            }
        }
        if sampleCount % 100 == 0 {
            Settings.accelerationSamples = sampleCount
            DispatchQueue.main.async { self.accelerationSamples = self.sampleCount }
        }

        guard accelerationEnabled, accelerationMax > 1.0 else { return 1.0 }

        let low: Double
        let high: Double
        if let l = Settings.accelerationLow, let h = Settings.accelerationHigh {
            low = l; high = max(h, l + 1)
        } else {
            // Not enough data yet: scroll plainly rather than boost every notch
            guard sampleCount >= Settings.accelerationWarmupSamples, peakRate > 0 else { return 1.0 }
            low = peakRate * Settings.accelerationLowFraction
            high = peakRate * Settings.accelerationHighFraction
        }
        let t = min(max((rate - low) / (high - low), 0), 1)
        let eased = t * t * (3 - 2 * t)   // smoothstep
        let gain = 1.0 + (accelerationMax - 1.0) * eased

        if Settings.accelerationDebug {
            debugLog(String(format: "%.3f accel rate=%.0f gain=%.2f\n", now, rate, gain))
        }
        return gain
    }

    private func debugLog(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SmoothScroll-debug.log")
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); h.closeFile()
        } else {
            try? data.write(to: url)
        }
    }

    private func startAnimation() {
        guard !animating else { return }
        animating = true
        lastFrameTime = 0

        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            // Tick in sync with the refresh of the display under the cursor
            let link = screen.displayLink(target: self, selector: #selector(displayLinkFired(_:)))
            let maxFps = Float(screen.maximumFramesPerSecond)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maxFps), maximum: maxFps, preferred: maxFps)
            link.add(to: .main, forMode: .common)
            displayLink = link
            return
        }

        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1.0 / fps)
        t.setEventHandler { [weak self] in self?.tick(frames: 1) }
        t.resume()
        timer = t
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        let dt = link.targetTimestamp - (lastFrameTime > 0 ? lastFrameTime : link.timestamp)
        lastFrameTime = link.targetTimestamp
        tick(frames: min(dt, 0.05) * fps)
    }

    private func endAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        timer?.cancel()
        timer = nil
        animating = false
        accY = 0; accX = 0
        errY = 0; errX = 0
        finishGesture()
    }

    // `frames` = elapsed time in units of one frame at `fps`, which damping values are tuned for
    private func tick(frames: Double) {
        let idle = CACurrentMediaTime() - lastScrollTime > wheelIdleTimeout

        if idle && activeInstantStop {
            endAnimation()
            return
        }

        if idle {
            accY = min(max(accY, -maxCoastPixels), maxCoastPixels)
            accX = min(max(accX, -maxCoastPixels), maxCoastPixels)
        }

        if gesture == .scrolling {
            let activeFor = CACurrentMediaTime() - gestureStartTime
            if idle || activeFor > activePhaseMaxDuration || activePixels > activePhaseMaxPixels {
                // Lift the "fingers": the rest coasts as momentum
                post(pxY: 0, pxX: 0, scrollPhase: .ended)
                gesture = .momentumPending
            }
        }

        let d = idle ? activeMomentumFriction : max(activeDamping, 0.03)
        let k = 1 - pow(1 - d, frames)

        let limit = maxStepPerFrame * frames
        let stepY = min(max(accY * k, -limit), limit)
        let stepX = min(max(accX * k, -limit), limit)

        accY -= stepY
        accX -= stepX

        postEvent(dy: stepY, dx: stepX)

        // An open gesture stays alive between wheel notches until the wheel goes idle
        if abs(accY) < 0.5 && abs(accX) < 0.5 && (idle || gesture != .scrolling) {
            endAnimation()
        }
    }

    private func postEvent(dy: Double, dx: Double) {
        let adjY = dy + errY
        let adjX = dx + errX
        let pxY = Int32(round(adjY))
        let pxX = Int32(round(adjX))
        errY = adjY - Double(pxY)
        errX = adjX - Double(pxX)

        guard pxY != 0 || pxX != 0 else { return }

        switch gesture {
        case .idle:
            if gesturePhasesEnabled {
                gesture = .scrolling
                gestureStartTime = CACurrentMediaTime()
                activePixels = Double(abs(pxY) + abs(pxX))
                post(pxY: pxY, pxX: pxX, scrollPhase: .began)
            } else {
                post(pxY: pxY, pxX: pxX)
            }
        case .scrolling:
            activePixels += Double(abs(pxY) + abs(pxX))
            post(pxY: pxY, pxX: pxX, scrollPhase: .changed)
        case .momentumPending:
            gesture = .momentum
            post(pxY: pxY, pxX: pxX, momentumPhase: .begin)
        case .momentum:
            post(pxY: pxY, pxX: pxX, momentumPhase: .continuous)
        }
    }

    // Trackpad-style sequence: began → changed… → ended, then momentum begin → continuous… → end
    private func finishGesture() {
        switch gesture {
        case .scrolling: post(pxY: 0, pxX: 0, scrollPhase: .ended)
        case .momentum: post(pxY: 0, pxX: 0, momentumPhase: .end)
        case .idle, .momentumPending: break
        }
        gesture = .idle
    }

    private func post(pxY: Int32, pxX: Int32,
                      scrollPhase: CGScrollPhase? = nil,
                      momentumPhase: CGMomentumScrollPhase = .none) {
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: pxY,
            wheel2: pxX,
            wheel3: 0
        ) else { return }

        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(scrollPhase?.rawValue ?? 0))
        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentumPhase.rawValue))
        ev.post(tap: .cgSessionEventTap)
    }

    // MARK: - Smooth Zoom (Magnification Gesture)

    private func startZoomAnimation() {
        if !zoomPhaseActive {
            postMagnifyEvent(magnification: 0, phase: 1) // kIOHIDEventPhaseBegan
            zoomPhaseActive = true
        }
        guard !zoomAnimating else { return }
        zoomAnimating = true
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1.0 / fps)
        t.setEventHandler { [weak self] in self?.zoomTick() }
        t.resume()
        zoomTimer = t
    }

    private func zoomTick() {
        let step = zoomAcc * 0.15
        zoomAcc -= step

        if abs(step) > 0.000005 {
            postMagnifyEvent(magnification: step, phase: 2) // kIOHIDEventPhaseChanged
        }

        if abs(zoomAcc) < 0.0002 {
            if zoomPhaseActive {
                postMagnifyEvent(magnification: 0, phase: 4) // kIOHIDEventPhaseEnded
                zoomPhaseActive = false
            }
            zoomAcc = 0
            zoomTimer?.cancel()
            zoomTimer = nil
            zoomAnimating = false
        }
    }

    private func postMagnifyEvent(magnification: Double, phase: Int64) {
        guard let event = CGEvent(source: nil) else { return }
        event.type = CGEventType(rawValue: 29)! // NSEventTypeGesture / magnify
        event.location = zoomMouseLocation
        event.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8) // kIOHIDEventTypeZoom
        event.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
        event.setDoubleValueField(CGEventField(rawValue: 113)!, value: magnification)
        event.post(tap: .cghidEventTap)
    }
}

// MARK: - Event Tap Callback

private let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
    let mgr = Unmanaged<SmoothScrollManager>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = mgr.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }

    return mgr.handleScroll(event)
}

// MARK: - AppDelegate

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var statusItem: NSStatusItem!
    private let manager = SmoothScrollManager.shared
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBar()
        setupKeyboardShortcuts()

        if Settings.hasCompletedOnboarding {
            requestAccessibilityAndStart()
        } else {
            // Don't prompt yet — onboarding step 3 will handle it
            if AXIsProcessTrusted() {
                _ = manager.start()
            }
            showOnboarding()
        }
    }

    func requestAccessibilityAndStart() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)

        if trusted {
            _ = manager.start()
        } else {
            Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
                if AXIsProcessTrusted() {
                    timer.invalidate()
                    _ = self.manager.start()
                }
            }
        }
    }

    private func showOnboarding() {
        let window = OnboardingView.makeWindow {
            self.onboardingWindow?.close()
            self.onboardingWindow = nil
            // Start the event tap after onboarding completes
            if AXIsProcessTrusted() {
                _ = self.manager.start()
            } else {
                self.requestAccessibilityAndStart()
            }
        }
        window.level = .floating
        onboardingWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // A menu bar app shows no main menu, but its shortcuts still work in the app's windows
    private func setupKeyboardShortcuts() {
        let windowMenu = NSMenu()
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem())
        mainMenu.addItem(windowItem)
        NSApp.mainMenu = mainMenu
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            if let img = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "SmoothScroll") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "SS"
            }
        }

        let menu = NSMenu()

        let toggleItem = NSMenuItem(title: NSLocalizedString("Smooth Scrolling", comment: "Menu bar item"), action: #selector(toggle(_:)), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.state = manager.enabled ? .on : .off
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: NSLocalizedString("Settings…", comment: "Menu bar item"), action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        if #available(macOS 27.0, *) {
            // macOS adds a gear to settings items on its own
            settingsItem.preferredImageVisibility = .hidden
        }
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: NSLocalizedString("Quit", comment: "Menu bar item"), action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        manager.enabled.toggle()
    }

    // The same switch is in Settings, so refresh the checkmark whenever the menu opens
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggle(_:)) { item.state = manager.enabled ? .on : .off }
        return true
    }

    @objc private func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsTabController.makeWindow() }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quit() {
        manager.stop()
        NSApp.terminate(nil)
    }
}

// MARK: - Main

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
