import AppKit
import SwiftUI
import Combine
import CatCursorCore

/// Coordinates the macOS Menu Bar status item, global overlay window, input/volume monitors,
/// behavioral state machine, audio synthesizer, and Mechanism Inspector window.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings: AppSettings
    private let stateMachine: CatStateMachine
    private let overlayWindow = CatOverlayWindow()
    private let pointerDotWindow = PointerDotWindow()
    private let inputMonitor = InputMonitor()
    private let focusedInputMonitor = FocusedInputMonitor()
    private let volumeMonitor = VolumeMonitor()
    private var soundEngine: SoundEngine?
    private var inspectorController: MechanismInspectorWindowController?
    private var cachedCornerAnchor: CGPoint
    private var trustPollFrameCounter: Int = 0

    public override init() {
        let settings = AppSettings()
        self.settings = settings
        let ppu = CatOverlayWindow.basePixelsPerUnit * settings.sizeScale
        let initialCorner = Self.computeCornerAnchor(pixelsPerUnit: ppu)
        self.cachedCornerAnchor = initialCorner
        let pointer = NSEvent.mouseLocation
        self.stateMachine = CatStateMachine(
            initialPosition: settings.followMode == .cornerRest ? initialCorner : pointer,
            config: CatBehaviorConfig(
                reactToVolume: settings.reactToVolume,
                reactToShake: settings.reactToShake,
                reactToScroll: settings.reactToScroll,
                idleSleepEnabled: settings.idleSleepEnabled,
                avoidTypingInput: settings.avoidTypingInput
            ),
            followMode: settings.followMode,
            pixelsPerUnit: ppu,
            cornerAnchor: initialCorner
        )
        super.init()
    }

    private func getOrCreateInspectorController() -> MechanismInspectorWindowController {
        if let existing = inspectorController {
            return existing
        }
        let controller = MechanismInspectorWindowController(
            settings: settings,
            onPlayCue: { [weak self] cue in
                self?.soundEngine?.play(cue)
            },
            onSandboxVolumeMeow: { [weak self] vol in
                guard let self else { return }
                if !self.settings.isEnabled { self.settings.isEnabled = true }
                self.stateMachine.handleVolumeChange(volume: vol, muted: vol <= 0.01)
            }
        )
        inspectorController = controller
        return controller
    }

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var cadence = RenderCadence()
    private var frameTimer: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var cancellables: Set<AnyCancellable> = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMenuBar()
        bindSettings()
        setupMonitors()
        if CommandLine.arguments.contains("--settings") { showSettings() }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        frameTimer?.invalidate()
        inputMonitor.stop()
        focusedInputMonitor.stop()
        volumeMonitor.stop()
        soundEngine?.stopAll()
        overlayWindow.hide()
        pointerDotWindow.hide()
    }

    // MARK: - Menu Bar Setup

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "CatCursor"
        item.button?.setAccessibilityLabel("CatCursor")
        if let button = item.button {
            button.image = MenuBarIconRenderer.makeMenuBarTemplateIcon(isPaused: !settings.isEnabled)
            button.toolTip = AppStrings(language: settings.language).appName
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        statusItem = item

        popover.behavior = .transient
        popover.animates = true
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func showSettings() {
        popover.performClose(nil)
        let window = settingsWindow ?? NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = AppStrings(language: settings.language).settingsTitle
        let height = min(740, (NSScreen.main?.visibleFrame.height ?? 800) - 80)
        window.contentViewController = NSHostingController(rootView:
            ScrollView { settingsView() }.frame(width: 354, height: height)
        )
        window.setContentSize(NSSize(width: 354, height: height))
        if settingsWindow == nil { window.center() }
        settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func settingsView() -> MenuBarPopoverView {
        _ = inputMonitor.refreshAccessibilityTrustIfNeeded()
        return MenuBarPopoverView(
            settings: settings,
            isAccessibilityTrusted: inputMonitor.isAccessibilityTrusted,
            onTriggerClip: { [weak self] clip in
                guard let self else { return }
                if !self.settings.isEnabled {
                    self.settings.isEnabled = true
                }
                self.stateMachine.triggerManualClip(clip)
            },
            onOpenInspector: { [weak self] in
                self?.popover.performClose(nil)
                self?.getOrCreateInspectorController().show()
            },
            onOpenAccessibility: { [weak self] in
                self?.inputMonitor.openAccessibilitySettings()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            let screen = button.window?.screen ?? NSScreen.main
            settingsView().configurePopover(popover, visibleHeight: screen?.visibleFrame.height ?? 800)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Settings & Monitor Wiring

    private func bindSettings() {
        syncSettingsToSubsystems()

        settings.didChange
            .sink { [weak self] in
                self?.syncSettingsToSubsystems()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                self?.refreshCornerAnchor()
            }
            .store(in: &cancellables)
    }

    private static func computeCornerAnchor(pixelsPerUnit: Double) -> CGPoint {
        let screen = NSScreen.screens.first ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CatStateMachine.cornerAnchor(in: visibleFrame, pixelsPerUnit: pixelsPerUnit)
    }

    private func refreshCornerAnchor() {
        let ppu = CatOverlayWindow.basePixelsPerUnit * settings.sizeScale
        cachedCornerAnchor = Self.computeCornerAnchor(pixelsPerUnit: ppu)
    }

    private func syncSettingsToSubsystems() {
        refreshCornerAnchor()
        // A muted desktop companion needs neither decoded buffers nor a running mixer.
        if settings.soundEnabled && settings.soundVolume > 0.01 && settings.soundPolicy.enabledCategoryCount > 0 {
            if soundEngine == nil { soundEngine = SoundEngine() }
            soundEngine?.coat = settings.coat
            soundEngine?.soundPolicy = settings.soundPolicy
            soundEngine?.masterVolume = Float(settings.soundVolume)
        } else {
            soundEngine?.stopAll()
            soundEngine = nil
        }
        stateMachine.config = CatBehaviorConfig(
            reactToVolume: settings.reactToVolume,
            reactToShake: settings.reactToShake,
            reactToScroll: settings.reactToScroll,
            idleSleepEnabled: settings.idleSleepEnabled,
            avoidTypingInput: settings.avoidTypingInput
        )
        if !settings.isEnabled || !settings.avoidTypingInput {
            focusedInputMonitor.resetSession()
            stateMachine.clearTypingAvoidance()
        }
        statusItem?.button?.image = MenuBarIconRenderer.makeMenuBarTemplateIcon(isPaused: !settings.isEnabled)
        statusItem?.button?.toolTip = AppStrings(language: settings.language).appName
        inspectorController?.updateLanguage(settings.language)
        overlayWindow.setOpacity(settings.opacity)
        settingsWindow?.title = AppStrings(language: settings.language).settingsTitle
        cadence = RenderCadence()
        if settings.isEnabled {
            if frameTimer == nil { startAnimationLoop() }
            overlayWindow.show()
            if !settings.followMode.followsCursor {
                pointerDotWindow.hide()
            }
        } else {
            frameTimer?.invalidate()
            frameTimer = nil
            soundEngine?.syncState(clip: .idle, coat: settings.coat, dt: 1.0 / 60.0, active: false)
            overlayWindow.hide()
            pointerDotWindow.hide()
        }
    }

    private func setupMonitors() {
        inputMonitor.shouldHandleLocalMouseEvent = { [weak self] event in
            guard let self, let win = event.window else { return true }
            if win === self.settingsWindow { return false }
            if let popoverWin = self.popover.contentViewController?.view.window, win === popoverWin {
                return false
            }
            if let statusWin = self.statusItem?.button?.window, win === statusWin {
                return false
            }
            return true
        }
        inputMonitor.onLeftClick = { [weak self] point in
            guard let self, self.settings.isEnabled else { return }
            self.focusedInputMonitor.resetSession()
            self.stateMachine.handleLeftClick(at: point)
        }
        inputMonitor.onLeftDrag = { [weak self] point in
            guard let self, self.settings.isEnabled else { return }
            self.focusedInputMonitor.resetSession()
            self.stateMachine.handleLeftDrag(to: point)
        }
        inputMonitor.onLeftUp = { [weak self] in
            guard let self else { return }
            self.stateMachine.handleLeftUp()
        }
        inputMonitor.onRightClick = { [weak self] in
            guard let self, self.settings.isEnabled else { return }
            self.focusedInputMonitor.resetSession()
            self.stateMachine.handleRightClick()
        }
        inputMonitor.onMiddleClick = { [weak self] in
            guard let self, self.settings.isEnabled else { return }
            self.focusedInputMonitor.resetSession()
            self.stateMachine.handleMiddleClick()
        }
        inputMonitor.onScroll = { [weak self] dx, dy, isPrecise, isMomentum in
            guard let self, self.settings.isEnabled else { return }
            self.focusedInputMonitor.resetSession()
            self.stateMachine.handleScroll(
                deltaX: dx,
                deltaY: dy,
                isPrecise: isPrecise,
                isMomentum: isMomentum
            )
        }
        inputMonitor.onTypingKeyDown = { [weak self] in
            guard let self, self.settings.isEnabled, self.settings.avoidTypingInput else { return }
            self.focusedInputMonitor.notifyTypingKeystroke(pointerLocation: NSEvent.mouseLocation)
        }
        inputMonitor.onEscapeKeyDown = { [weak self] in
            guard let self else { return }
            self.focusedInputMonitor.resetSession()
            self.stateMachine.clearTypingAvoidance()
        }
        inputMonitor.onTogglePauseHotkey = { [weak self] in
            self?.settings.isEnabled.toggle()
        }
        inputMonitor.start()

        focusedInputMonitor.onAvoidanceZone = { [weak self] zone in
            guard let self, self.settings.isEnabled, self.settings.avoidTypingInput else { return }
            self.stateMachine.handleTypingAvoidance(zone)
        }
        focusedInputMonitor.onClearAvoidance = { [weak self] in
            self?.stateMachine.clearTypingAvoidance()
        }
        focusedInputMonitor.start()

        volumeMonitor.onVolumeChange = { [weak self] volume, muted in
            guard let self, self.settings.isEnabled else { return }
            self.stateMachine.handleVolumeChange(volume: volume, muted: muted)
        }
        volumeMonitor.start()
    }

    // MARK: - 60Hz Main Loop (runs across modal/menu tracking via `.common` mode)

    private func startAnimationLoop() {
        lastFrameTimestamp = CACurrentMediaTime()
        let timer = overlayWindow.displayLink(target: self, selector: #selector(stepFrame))
        timer.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        timer.add(to: .main, forMode: .common)
        frameTimer = timer
    }

    @objc private func stepFrame() {
        let now = CACurrentMediaTime()
        let dt = now - lastFrameTimestamp
        lastFrameTimestamp = now

        guard settings.isEnabled else { return }

        // Periodically detect newly granted Accessibility trust so global typing/click monitors activate live.
        if inputMonitor.needsAccessibilityTrustRefresh {
            trustPollFrameCounter += 1
            if trustPollFrameCounter >= 120 {
                trustPollFrameCounter = 0
                _ = inputMonitor.refreshAccessibilityTrustIfNeeded()
            }
        } else if trustPollFrameCounter != 0 {
            trustPollFrameCounter = 0
        }

        let pointer = NSEvent.mouseLocation
        let ppu = CatOverlayWindow.basePixelsPerUnit * settings.sizeScale

        // Safety fallback: if a global leftMouseUp occurred over a secure window, exit drag cleanly
        if stateMachine.isDragging && (NSEvent.pressedMouseButtons & 1) == 0 {
            stateMachine.handleLeftUp()
        }

        stateMachine.updatePointer(
            pointer,
            followMode: settings.followMode,
            pixelsPerUnit: ppu,
            cornerAnchor: cachedCornerAnchor
        )

        let wasAvoidingTyping = stateMachine.isAvoidingTypingInput
        let snapshot = stateMachine.tick(dt: dt)
        if wasAvoidingTyping && !snapshot.isAvoidingTypingInput {
            focusedInputMonitor.resetSession()
        }
        if snapshot.didActivateFollowFromCorner && !settings.followMode.followsCursor {
            settings.activateCursorFollow()
            stateMachine.updatePointer(
                pointer,
                followMode: settings.followMode,
                pixelsPerUnit: ppu,
                cornerAnchor: cachedCornerAnchor
            )
        }
        if let soundEngine {
            soundEngine.syncState(
                clip: snapshot.clip,
                coat: settings.coat,
                dt: dt,
                active: settings.isEnabled
            )
            for cue in snapshot.soundCues {
                // Loops & state-edge audio (`purr`, `roll`, `fall`, `sleep`, `rub`, `drop`) are driven by `syncState`.
                switch cue {
                case .meow, .pawTap, .wakeStretch:
                    soundEngine.play(cue)
                case .purr, .spinDizzy, .rollWhoosh:
                    break
                }
            }
        }

        guard cadence.shouldDraw(clip: snapshot.clip, pointer: pointer) else { return }
        overlayWindow.update(
            snapshot: snapshot,
            settings: settings
        )
        pointerDotWindow.update(
            pointerScreenPos: pointer,
            style: settings.pointerDotStyle,
            enabled: settings.isEnabled && settings.followMode.followsCursor && !snapshot.isAvoidingTypingInput
        )
    }
}
