import AppKit
import ApplicationServices
import CatCursorCore

/// Asynchronous macOS Accessibility inspector that resolves the focused text input box and/or
/// text insertion caret position whenever the user is typing, without ever blocking the 60Hz render thread.
@MainActor
public final class FocusedInputMonitor {
    public var onAvoidanceZone: ((TypingAvoidanceZone) -> Void)?
    public var onClearAvoidance: (() -> Void)?

    private let probeQueue = DispatchQueue(label: "com.catcursor.focused-input", qos: .userInteractive)
    private let worker = AXFocusedInputWorker()

    private var isStarted = false
    private var workspaceObserver: NSObjectProtocol?
    private var probeGeneration: UInt64 = 0
    private var lastProbeDispatchTime: CFTimeInterval = 0
    private var trailingProbeWorkItem: DispatchWorkItem?
    private var recentTypingTimestamps: [CFTimeInterval] = []
    private var burstPointerAnchor: CGPoint = .zero

    private let minProbeInterval: CFTimeInterval = 0.085
    private let burstWindowSeconds: CFTimeInterval = 1.2
    private let burstKeyThreshold = 3

    public init() {}

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.resetSession()
                self.onClearAvoidance?()
            }
        }
    }

    public func stop() {
        isStarted = false
        resetSession()
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceObserver = nil
        }
    }

    /// Cancels any queued or in-flight AX probe results and clears the continuous-typing burst buffer.
    public func resetSession() {
        probeGeneration &+= 1
        trailingProbeWorkItem?.cancel()
        trailingProbeWorkItem = nil
        recentTypingTimestamps.removeAll(keepingCapacity: true)
    }

    /// Called on every regular typing keystroke from `InputMonitor`.
    public func notifyTypingKeystroke(pointerLocation: CGPoint) {
        guard isStarted, AXIsProcessTrusted() else { return }

        let now = CACurrentMediaTime()
        let pointerDrift = hypot(
            Double(pointerLocation.x - burstPointerAnchor.x),
            Double(pointerLocation.y - burstPointerAnchor.y)
        )
        if recentTypingTimestamps.isEmpty || pointerDrift > 14.0 {
            recentTypingTimestamps.removeAll(keepingCapacity: true)
            burstPointerAnchor = pointerLocation
        }
        recentTypingTimestamps.append(now)
        let cutoff = now - burstWindowSeconds
        while let first = recentTypingTimestamps.first, first < cutoff {
            recentTypingTimestamps.removeFirst()
        }
        let isContinuousBurst = recentTypingTimestamps.count >= burstKeyThreshold

        let elapsed = now - lastProbeDispatchTime
        if elapsed >= minProbeInterval {
            trailingProbeWorkItem?.cancel()
            trailingProbeWorkItem = nil
            lastProbeDispatchTime = now
            dispatchProbe(pointerLocation: pointerLocation, isContinuousBurst: isContinuousBurst)
        } else if trailingProbeWorkItem == nil {
            let delay = max(0.02, minProbeInterval - elapsed)
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.trailingProbeWorkItem = nil
                    self.lastProbeDispatchTime = CACurrentMediaTime()
                    let burst = self.recentTypingTimestamps.count >= self.burstKeyThreshold
                    self.dispatchProbe(pointerLocation: NSEvent.mouseLocation, isContinuousBurst: burst)
                }
            }
            trailingProbeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func dispatchProbe(pointerLocation: CGPoint, isContinuousBurst: Bool) {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let visibleFrames = screens.map(\.visibleFrame)
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let generation = probeGeneration

        let context = AXProbeContext(
            primaryScreenHeight: primaryHeight,
            visibleFrames: visibleFrames,
            pointerLocation: pointerLocation,
            frontmostPID: frontmostPID,
            isContinuousBurst: isContinuousBurst
        )

        let worker = self.worker
        probeQueue.async { [weak self] in
            let outcome = worker.probe(context: context)
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.probeGeneration == generation else { return }
                switch outcome {
                case .avoid(let zone):
                    self.onAvoidanceZone?(zone)
                case .clear:
                    self.onClearAvoidance?()
                case .ignore:
                    break
                }
            }
        }
    }
}

// MARK: - Background AX Worker

private struct AXProbeContext: Sendable {
    let primaryScreenHeight: CGFloat
    let visibleFrames: [CGRect]
    let pointerLocation: CGPoint
    let frontmostPID: pid_t?
    let isContinuousBurst: Bool
}

private enum AXProbeOutcome: Sendable {
    case avoid(TypingAvoidanceZone)
    case clear
    case ignore
}

/// Accessed strictly on `FocusedInputMonitor.probeQueue`.
private final class AXFocusedInputWorker: @unchecked Sendable {
    private static let messagingTimeoutSeconds: Float = 0.15

    private static let editableRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField"
    ]

    private static let editableSubroles: Set<String> = [
        kAXSearchFieldSubrole as String,
        kAXSecureTextFieldSubrole as String
    ]

    private static let genericContainerRoles: Set<String> = [
        kAXWindowRole as String,
        kAXApplicationRole as String,
        kAXGroupRole as String,
        kAXScrollAreaRole as String,
        "AXWebArea"
    ]

    private static let explicitNonTextRoles: Set<String> = [
        kAXButtonRole as String,
        kAXCheckBoxRole as String,
        kAXRadioButtonRole as String,
        kAXPopUpButtonRole as String,
        kAXMenuButtonRole as String,
        kAXMenuItemRole as String,
        kAXMenuRole as String,
        kAXSliderRole as String,
        kAXToolbarRole as String,
        kAXTabGroupRole as String,
        kAXListRole as String,
        kAXOutlineRole as String,
        kAXTableRole as String,
        kAXImageRole as String,
        kAXDisclosureTriangleRole as String,
        kAXIncrementorRole as String,
        "AXLink"
    ]

    private var manualAXAttemptedPIDs: Set<pid_t> = []

    func probe(context: AXProbeContext) -> AXProbeOutcome {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeoutSeconds)

        var focused = copyFocusedElement(systemWide: systemWide, frontmostPID: context.frontmostPID)

        // Lazy-activate Chromium / Electron accessibility tree once per PID when needed.
        if let pid = context.frontmostPID,
           !manualAXAttemptedPIDs.contains(pid),
           shouldTryManualAccessibility(for: focused) {
            if manualAXAttemptedPIDs.count > 128 {
                manualAXAttemptedPIDs.removeAll(keepingCapacity: true)
            }
            manualAXAttemptedPIDs.insert(pid)
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, Self.messagingTimeoutSeconds)
            AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            focused = copyFocusedElement(systemWide: systemWide, frontmostPID: pid) ?? focused
        }

        if let element = focused {
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeoutSeconds)
            let classification = classifyElement(element)
            switch classification {
            case .editableText:
                let axElementRect = resolveElementRect(for: element)
                let axCaretRect = resolveCaretRect(for: element)

                let cocoaElementRect = axElementRect.map {
                    TypingAvoidanceGeometry.axRectToCocoa($0, primaryScreenHeight: context.primaryScreenHeight)
                }
                let cocoaCaretRect = axCaretRect.map {
                    TypingAvoidanceGeometry.axRectToCocoa($0, primaryScreenHeight: context.primaryScreenHeight)
                }

                let anchorPoint: CGPoint
                if let caret = cocoaCaretRect {
                    anchorPoint = CGPoint(x: caret.midX, y: caret.midY)
                } else if let box = cocoaElementRect {
                    anchorPoint = CGPoint(x: box.midX, y: box.midY)
                } else {
                    anchorPoint = context.pointerLocation
                }

                let screenFrame = matchingVisibleFrame(for: anchorPoint, in: context.visibleFrames)
                if let zone = TypingAvoidanceGeometry.resolveZone(
                    elementRect: cocoaElementRect,
                    caretRect: cocoaCaretRect,
                    fallbackPointer: context.pointerLocation,
                    screenVisibleFrame: screenFrame
                ) {
                    return .avoid(zone)
                }
                return .ignore

            case .explicitNonText:
                return .clear

            case .unknown:
                break
            }
        }

        // Conservative fallback for custom non-AX apps (e.g. GPU terminals or Canvas editors)
        // when the user is actively typing a multi-key burst with a stationary mouse cursor.
        if context.isContinuousBurst {
            let screenFrame = matchingVisibleFrame(for: context.pointerLocation, in: context.visibleFrames)
            if let zone = TypingAvoidanceGeometry.resolveZone(
                elementRect: nil,
                caretRect: nil,
                fallbackPointer: context.pointerLocation,
                screenVisibleFrame: screenFrame
            ) {
                return .avoid(zone)
            }
        }

        return .ignore
    }

    // MARK: - Classification

    private enum ElementClassification {
        case editableText
        case explicitNonText
        case unknown
    }

    private func shouldTryManualAccessibility(for element: AXUIElement?) -> Bool {
        guard let element else { return true }
        if classifyElement(element) == .editableText { return false }
        guard let role = copyString(element, kAXRoleAttribute as String) else { return true }
        return Self.genericContainerRoles.contains(role)
    }

    private func classifyElement(_ element: AXUIElement) -> ElementClassification {
        let role = copyString(element, kAXRoleAttribute as String)
        let subrole = copyString(element, kAXSubroleAttribute as String)

        if let role, Self.editableRoles.contains(role) {
            return .editableText
        }
        if let subrole, Self.editableSubroles.contains(subrole) {
            return .editableText
        }
        if let editable = copyBool(element, "AXEditable"), editable {
            return .editableText
        }

        let valueSettable = isAttributeSettable(element, kAXValueAttribute as String)
        let selectedTextSettable = isAttributeSettable(element, kAXSelectedTextAttribute as String)
        let hasTextSelection = copyAttribute(element, kAXSelectedTextRangeAttribute as String) != nil
            || copyAttribute(element, "AXSelectedTextMarkerRange") != nil

        if hasTextSelection && (valueSettable || selectedTextSettable) {
            return .editableText
        }

        if let role, Self.explicitNonTextRoles.contains(role) {
            return .explicitNonText
        }

        // Some rich-text / web editors focus an inner AXStaticText leaf inside an editable container.
        if role == (kAXStaticTextRole as String), let parent = copyAXElement(element, kAXParentAttribute as String) {
            AXUIElementSetMessagingTimeout(parent, Self.messagingTimeoutSeconds)
            let parentRole = copyString(parent, kAXRoleAttribute as String)
            if let parentRole, Self.editableRoles.contains(parentRole) {
                return .editableText
            }
            if let parentEditable = copyBool(parent, "AXEditable"), parentEditable {
                return .editableText
            }
            return .explicitNonText
        }

        return .unknown
    }

    // MARK: - Geometry Extraction

    private func resolveElementRect(for element: AXUIElement) -> CGRect? {
        let directRect = readElementFrame(element)
        let role = copyString(element, kAXRoleAttribute as String)

        // If focused element is an inner text leaf or degenerate tiny node, check up to 2 parents for the actual input container.
        let needsParentLookup = (role == (kAXStaticTextRole as String))
            || directRect == nil
            || ((directRect?.height ?? 0) < 12.0)

        if needsParentLookup {
            var cursor = element
            for _ in 0..<2 {
                guard let parent = copyAXElement(cursor, kAXParentAttribute as String) else { break }
                AXUIElementSetMessagingTimeout(parent, Self.messagingTimeoutSeconds)
                let pRole = copyString(parent, kAXRoleAttribute as String)
                if let pRole, Self.editableRoles.contains(pRole), let pRect = readElementFrame(parent) {
                    return pRect
                }
                cursor = parent
            }
        }

        return directRect
    }

    private func resolveCaretRect(for element: AXUIElement) -> CGRect? {
        // 1. Standard AppKit / Chromium / Electron caret bounds via AXSelectedTextRange -> AXBoundsForRange
        if let rangeVal = copyAXValue(element, kAXSelectedTextRangeAttribute as String),
           let range = extractCFRange(rangeVal) {
            if let direct = boundsForRange(element: element, range: range), isValidCaretBounds(direct) {
                return direct
            }
            // Many apps return an empty rect for length-0 range at end of text; fall back to previous char's trailing edge.
            if range.location > 0 {
                let prevRange = CFRange(location: range.location - 1, length: 1)
                if let prevBounds = boundsForRange(element: element, range: prevRange), isValidCaretBounds(prevBounds) {
                    return CGRect(x: prevBounds.maxX, y: prevBounds.minY, width: 2.0, height: prevBounds.height)
                }
            }
            let firstCharRange = CFRange(location: max(0, range.location), length: 1)
            if let nextBounds = boundsForRange(element: element, range: firstCharRange), isValidCaretBounds(nextBounds) {
                return CGRect(x: nextBounds.minX, y: nextBounds.minY, width: 2.0, height: nextBounds.height)
            }
        }

        // 2. WebKit / Safari / Mail / Notes marker range fallback
        if let markerRange = copyAttribute(element, "AXSelectedTextMarkerRange"),
           let rectVal = copyParameterizedAXValue(element, "AXBoundsForTextMarkerRange", parameter: markerRange),
           let rect = extractRect(rectVal),
           isValidCaretBounds(rect) {
            return rect
        }

        return nil
    }

    private func boundsForRange(element: AXUIElement, range: CFRange) -> CGRect? {
        var mutableRange = range
        guard let param = AXValueCreate(.cfRange, &mutableRange),
              let rectVal = copyParameterizedAXValue(element, kAXBoundsForRangeParameterizedAttribute as String, parameter: param) else {
            return nil
        }
        return extractRect(rectVal)
    }

    private func readElementFrame(_ element: AXUIElement) -> CGRect? {
        guard let posVal = copyAXValue(element, kAXPositionAttribute as String),
              let sizeVal = copyAXValue(element, kAXSizeAttribute as String),
              let origin = extractPoint(posVal),
              let size = extractSize(sizeVal),
              origin.x.isFinite, origin.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width >= 8.0, size.height >= 8.0 else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    private func isValidCaretBounds(_ rect: CGRect) -> Bool {
        let r = rect.standardized
        guard !r.isNull, !r.isInfinite,
              r.origin.x.isFinite, r.origin.y.isFinite,
              r.size.width.isFinite, r.size.height.isFinite else {
            return false
        }
        return r.size.height >= 4.0 && r.size.height <= 320.0 && r.size.width >= 0.0 && r.size.width <= 1600.0
    }

    private func matchingVisibleFrame(for point: CGPoint, in visibleFrames: [CGRect]) -> CGRect {
        if let exact = visibleFrames.first(where: { $0.contains(point) }) {
            return exact
        }
        if let padded = visibleFrames.first(where: { $0.insetBy(dx: -80.0, dy: -80.0).contains(point) }) {
            return padded
        }
        if let nearest = visibleFrames.min(by: { a, b in
            hypot(Double(a.midX - point.x), Double(a.midY - point.y))
                < hypot(Double(b.midX - point.x), Double(b.midY - point.y))
        }) {
            return nearest
        }
        return CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    // MARK: - Low-Level Safe AX Helpers

    private func copyFocusedElement(systemWide: AXUIElement, frontmostPID: pid_t?) -> AXUIElement? {
        if let focused = copyAXElement(systemWide, kAXFocusedUIElementAttribute as String) {
            return focused
        }
        if let pid = frontmostPID {
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, Self.messagingTimeoutSeconds)
            if let focused = copyAXElement(appEl, kAXFocusedUIElementAttribute as String) {
                return focused
            }
        }
        return nil
    }

    private func copyAttribute(_ element: AXUIElement, _ attr: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attr as CFString, &value)
        guard err == .success else { return nil }
        return value
    }

    private func copyAXElement(_ element: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let ref = copyAttribute(element, attr),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return (ref as! AXUIElement)
    }

    private func copyAXValue(_ element: AXUIElement, _ attr: String) -> AXValue? {
        guard let ref = copyAttribute(element, attr),
              CFGetTypeID(ref) == AXValueGetTypeID() else {
            return nil
        }
        return (ref as! AXValue)
    }

    private func copyParameterizedAXValue(
        _ element: AXUIElement,
        _ attr: String,
        parameter: CFTypeRef
    ) -> AXValue? {
        var value: CFTypeRef?
        let err = AXUIElementCopyParameterizedAttributeValue(element, attr as CFString, parameter, &value)
        guard err == .success, let ref = value, CFGetTypeID(ref) == AXValueGetTypeID() else {
            return nil
        }
        return (ref as! AXValue)
    }

    private func copyString(_ element: AXUIElement, _ attr: String) -> String? {
        copyAttribute(element, attr) as? String
    }

    private func copyBool(_ element: AXUIElement, _ attr: String) -> Bool? {
        copyAttribute(element, attr) as? Bool
    }

    private func isAttributeSettable(_ element: AXUIElement, _ attr: String) -> Bool {
        var settable: DarwinBoolean = false
        let err = AXUIElementIsAttributeSettable(element, attr as CFString, &settable)
        return err == .success && settable.boolValue
    }

    private func extractPoint(_ axVal: AXValue) -> CGPoint? {
        guard AXValueGetType(axVal) == .cgPoint else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(axVal, .cgPoint, &pt) ? pt : nil
    }

    private func extractSize(_ axVal: AXValue) -> CGSize? {
        guard AXValueGetType(axVal) == .cgSize else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(axVal, .cgSize, &sz) ? sz : nil
    }

    private func extractRect(_ axVal: AXValue) -> CGRect? {
        guard AXValueGetType(axVal) == .cgRect else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(axVal, .cgRect, &rect) ? rect : nil
    }

    private func extractCFRange(_ axVal: AXValue) -> CFRange? {
        guard AXValueGetType(axVal) == .cfRange else { return nil }
        var range = CFRange(location: 0, length: 0)
        return AXValueGetValue(axVal, .cfRange, &range) ? range : nil
    }
}
