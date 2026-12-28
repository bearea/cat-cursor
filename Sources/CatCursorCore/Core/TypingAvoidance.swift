import Foundation
import CoreGraphics

/// Screen-space typing avoidance region in Cocoa coordinates (origin bottom-left, +Y up).
public struct TypingAvoidanceZone: Equatable, Sendable {
    /// Exclusion rectangle covering either a compact input box or the active caret typing corridor.
    public let exclusionRect: CGRect
    /// Visible frame of the display containing `exclusionRect` (used to keep the cat on-screen).
    public let screenVisibleFrame: CGRect
    /// Anchor point (caret or input center) that the perched cat can glance toward while waiting.
    public let focusPoint: CGPoint

    public init(
        exclusionRect: CGRect,
        screenVisibleFrame: CGRect,
        focusPoint: CGPoint? = nil
    ) {
        let normalized = exclusionRect.standardized
        self.exclusionRect = normalized
        self.screenVisibleFrame = screenVisibleFrame.standardized
        self.focusPoint = focusPoint ?? CGPoint(x: normalized.midX, y: normalized.midY)
    }
}

/// Pure geometric helpers for macOS Accessibility-to-Cocoa conversion, input-box vs editor-corridor
/// exclusion resolution, and IME-aware, hysteresis-stabilized refuge placement.
public enum TypingAvoidanceGeometry {
    /// Visual footprint margins around `CatStateMachine.position` (in points) for a given render scale.
    public struct CatFootprint: Equatable, Sendable {
        public let halfWidth: CGFloat
        public let bottomExtent: CGFloat
        public let topExtent: CGFloat
    }

    /// Converts an Accessibility / Quartz rect (origin top-left of primary display, +Y down)
    /// into Cocoa screen coordinates (origin bottom-left of primary display, +Y up).
    /// Works across arbitrary multi-display layouts when passed `primaryScreenHeight` from `NSScreen.screens[0]`.
    public static func axRectToCocoa(
        _ axRect: CGRect,
        primaryScreenHeight: CGFloat
    ) -> CGRect {
        let r = axRect.standardized
        return CGRect(
            x: r.origin.x,
            y: primaryScreenHeight - r.origin.y - r.size.height,
            width: r.size.width,
            height: r.size.height
        )
    }

    /// Returns the cat's visual footprint half-extents in screen points for `pixelsPerUnit`.
    public static func catFootprint(pixelsPerUnit: Double) -> CatFootprint {
        let ppu = max(16.0, pixelsPerUnit)
        return CatFootprint(
            halfWidth: CGFloat(ppu * 1.15 + 12.0),
            bottomExtent: CGFloat(ppu * 0.95 + 10.0),
            topExtent: CGFloat(ppu * 1.05 + 10.0)
        )
    }

    /// Expands `exclusionRect` into the forbidden region for the cat's body-center coordinate so that
    /// any body center outside this rect keeps ears, paws, tail, sticker outline, and shadow clear of `exclusionRect`.
    public static func forbiddenBodyCenterRect(
        for exclusionRect: CGRect,
        pixelsPerUnit: Double
    ) -> CGRect {
        let r = exclusionRect.standardized
        let fp = catFootprint(pixelsPerUnit: pixelsPerUnit)
        // Cocoa +Y is up:
        // - Cat BELOW box has its ears at `cat.y + topExtent`, so `cat.y <= r.minY - topExtent`.
        // - Cat ABOVE box has its paws/shadow at `cat.y - bottomExtent`, so `cat.y >= r.maxY + bottomExtent`.
        return CGRect(
            x: r.minX - fp.halfWidth,
            y: r.minY - fp.topExtent,
            width: r.width + fp.halfWidth * 2.0,
            height: r.height + fp.topExtent + fp.bottomExtent
        )
    }

    /// Returns the safe screen bounds for the cat's body-center inside `visibleFrame`.
    public static func safeScreenBounds(
        in visibleFrame: CGRect,
        pixelsPerUnit: Double
    ) -> CGRect {
        let frame = visibleFrame.standardized
        let ppu = max(16.0, pixelsPerUnit)
        let marginX = CGFloat(ppu * 1.15 + 16.0)
        let marginBottom = CGFloat(ppu * 1.05 + 12.0)
        let marginTop = CGFloat(ppu * 1.05 + 12.0)

        let minX: CGFloat
        let maxX: CGFloat
        if frame.width <= marginX * 2.0 {
            minX = frame.midX
            maxX = frame.midX
        } else {
            minX = frame.minX + marginX
            maxX = frame.maxX - marginX
        }

        let minY: CGFloat
        let maxY: CGFloat
        if frame.height <= marginBottom + marginTop {
            minY = frame.midY
            maxY = frame.midY
        } else {
            minY = frame.minY + marginBottom
            maxY = frame.maxY - marginTop
        }

        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    /// Resolves the screen-space typing exclusion zone from raw Accessibility element bounds,
    /// caret bounds, and/or fallback pointer coordinates (all in Cocoa coordinates).
    ///
    /// - Compact input boxes (search bars, URL bars, chat inputs, Spotlight) avoid the entire box.
    /// - Large multi-line editors (VS Code, Xcode, Notes, Terminal) avoid an IME-aware corridor around the caret.
    /// - Non-AX fallback builds a conservative local box around the stationary pointer during continuous typing.
    public static func resolveZone(
        elementRect rawElement: CGRect?,
        caretRect rawCaret: CGRect?,
        fallbackPointer: CGPoint?,
        screenVisibleFrame rawScreen: CGRect
    ) -> TypingAvoidanceZone? {
        let screen = rawScreen.standardized
        guard isFiniteRect(screen), screen.width >= 40, screen.height >= 40 else { return nil }
        let screenArea = screen.width * screen.height

        let validElement: CGRect? = {
            guard let r = rawElement?.standardized,
                  isFiniteRect(r),
                  r.width >= 12.0,
                  r.height >= 10.0 else { return nil }
            let clipped = r.intersection(screen)
            guard !clipped.isNull, clipped.width >= 12.0, clipped.height >= 10.0 else { return nil }
            return clipped
        }()

        let validCaret: CGRect? = {
            guard let r = rawCaret?.standardized,
                  isFiniteRect(r),
                  r.height >= 4.0,
                  r.height <= 320.0,
                  r.width >= 0.0,
                  r.width <= 1600.0 else { return nil }
            let normalized = CGRect(
                x: r.origin.x,
                y: r.origin.y,
                width: max(2.0, r.size.width),
                height: r.size.height
            )
            guard screen.insetBy(dx: -80.0, dy: -80.0).intersects(normalized) else { return nil }
            return normalized
        }()

        // 1. Compact input box -> avoid the entire input box (plus caret if nearby)
        if let element = validElement {
            let area = element.width * element.height
            let isCompact = element.width <= 960.0 && element.height <= 260.0 && area <= screenArea * 0.42
            if isCompact {
                var rect = element
                if let caret = validCaret, element.insetBy(dx: -24.0, dy: -24.0).intersects(caret) {
                    rect = rect.union(caret)
                }
                let clipped = rect.intersection(screen)
                let finalRect = clipped.isNull ? rect : clipped
                let focus = validCaret.map { CGPoint(x: $0.midX, y: $0.midY) }
                    ?? CGPoint(x: finalRect.midX, y: finalRect.midY)
                return TypingAvoidanceZone(
                    exclusionRect: finalRect,
                    screenVisibleFrame: screen,
                    focusPoint: focus
                )
            }

            // 2. Large editor / multi-line text area -> prefer IME-aware typing corridor around caret
            if let caret = validCaret {
                let corridor = makeCaretCorridor(around: caret, constrainedTo: element, screen: screen)
                return TypingAvoidanceZone(
                    exclusionRect: corridor,
                    screenVisibleFrame: screen,
                    focusPoint: CGPoint(x: caret.midX, y: caret.midY)
                )
            }

            // 2b. Large text area without caret: if it still leaves ample room outside, avoid the element;
            //     if it fills nearly the entire screen, avoid around the pointer where the user is working.
            let fillsScreen = area >= screenArea * 0.65
                || (element.width >= screen.width * 0.85 && element.height >= screen.height * 0.80)
            if !fillsScreen {
                let focus: CGPoint
                if let ptr = fallbackPointer, element.contains(ptr) {
                    focus = ptr
                } else {
                    focus = CGPoint(x: element.midX, y: element.midY)
                }
                return TypingAvoidanceZone(
                    exclusionRect: element,
                    screenVisibleFrame: screen,
                    focusPoint: focus
                )
            } else if let ptr = fallbackPointer, isFinitePoint(ptr) {
                let corridor = makePointerFallbackCorridor(around: ptr, screen: screen, wide: true)
                return TypingAvoidanceZone(
                    exclusionRect: corridor,
                    screenVisibleFrame: screen,
                    focusPoint: ptr
                )
            } else {
                return TypingAvoidanceZone(
                    exclusionRect: element,
                    screenVisibleFrame: screen,
                    focusPoint: CGPoint(x: element.midX, y: element.midY)
                )
            }
        }

        // 3. Valid caret without element bounds (e.g. WebKit marker range only)
        if let caret = validCaret {
            let corridor = makeCaretCorridor(around: caret, constrainedTo: nil, screen: screen)
            return TypingAvoidanceZone(
                exclusionRect: corridor,
                screenVisibleFrame: screen,
                focusPoint: CGPoint(x: caret.midX, y: caret.midY)
            )
        }

        // 4. Conservative burst-typing pointer fallback when AX cannot read a custom app's input element
        if let ptr = fallbackPointer, isFinitePoint(ptr) {
            let corridor = makePointerFallbackCorridor(around: ptr, screen: screen, wide: false)
            return TypingAvoidanceZone(
                exclusionRect: corridor,
                screenVisibleFrame: screen,
                focusPoint: ptr
            )
        }

        return nil
    }

    /// Computes a safe body-center refuge outside `forbiddenBodyCenterRect`, staying inside `screenVisibleFrame`.
    /// Returns `nil` when both `desiredCenter` and `currentPosition` are already clear of the exclusion zone.
    public static func computeSafeAvoidanceAnchor(
        desiredCenter: CGPoint,
        currentPosition: CGPoint,
        currentAvoidanceAnchor: CGPoint?,
        exclusionRect: CGRect,
        screenVisibleFrame: CGRect,
        pixelsPerUnit: Double
    ) -> CGPoint? {
        let forbidden = forbiddenBodyCenterRect(for: exclusionRect, pixelsPerUnit: pixelsPerUnit)
        let desiredBlocked = forbidden.contains(desiredCenter)
        let currentBlocked = forbidden.contains(currentPosition)
        guard desiredBlocked || currentBlocked else {
            return nil
        }

        let safeScreen = safeScreenBounds(in: screenVisibleFrame, pixelsPerUnit: pixelsPerUnit)
        let safeScreenCheck = safeScreen.insetBy(dx: -0.5, dy: -0.5)

        // Hysteresis: keep existing refuge locked while typing as long as it remains clear & on-screen.
        if let existing = currentAvoidanceAnchor,
           safeScreenCheck.contains(existing),
           !forbidden.contains(existing) {
            return existing
        }

        let ref = currentBlocked ? currentPosition : desiredCenter
        let clampedX = clamp(ref.x, safeScreen.minX, safeScreen.maxX)
        let clampedY = clamp(ref.y, safeScreen.minY, safeScreen.maxY)
        let edgePad: CGFloat = 1.5

        // Prefer Above > Right / Left > Below so the cat avoids Chinese IME candidate bars & URL dropdowns.
        let candidates: [(point: CGPoint, penalty: Double)] = [
            // Direct side projections
            (CGPoint(x: clampedX, y: forbidden.maxY + edgePad), 0.0),          // Above
            (CGPoint(x: forbidden.maxX + edgePad, y: clampedY), 18.0),         // Right
            (CGPoint(x: forbidden.minX - edgePad, y: clampedY), 18.0),         // Left
            (CGPoint(x: clampedX, y: forbidden.minY - edgePad), 96.0),         // Below
            // Outer corners (helpful when direct projection falls outside one screen edge)
            (CGPoint(x: forbidden.maxX + edgePad, y: forbidden.maxY + edgePad), 14.0),  // Top-Right
            (CGPoint(x: forbidden.minX - edgePad, y: forbidden.maxY + edgePad), 14.0),  // Top-Left
            (CGPoint(x: forbidden.maxX + edgePad, y: forbidden.minY - edgePad), 104.0), // Bottom-Right
            (CGPoint(x: forbidden.minX - edgePad, y: forbidden.minY - edgePad), 104.0), // Bottom-Left
            // Screen-edge corners as broader valid refuges
            (CGPoint(x: safeScreen.maxX, y: safeScreen.maxY), 40.0),
            (CGPoint(x: safeScreen.minX, y: safeScreen.maxY), 44.0),
            (CGPoint(x: safeScreen.maxX, y: safeScreen.minY), 64.0),
            (CGPoint(x: safeScreen.minX, y: safeScreen.minY), 72.0)
        ]

        var bestPoint: CGPoint?
        var bestScore = Double.greatestFiniteMagnitude
        for candidate in candidates {
            let pt = candidate.point
            guard safeScreenCheck.contains(pt), !forbidden.contains(pt) else { continue }
            let dist = hypot(Double(pt.x - ref.x), Double(pt.y - ref.y))
            let score = dist + candidate.penalty
            if score < bestScore {
                bestScore = score
                bestPoint = pt
            }
        }

        if let bestPoint {
            let rounded = CGPoint(x: bestPoint.x.rounded(), y: bestPoint.y.rounded())
            if safeScreenCheck.contains(rounded) && !forbidden.contains(rounded) {
                return rounded
            }
            return bestPoint
        }

        // Final fallback if the exclusion rect covers virtually the entire screen:
        // retreat to the safe screen corner farthest from the exclusion center.
        let exclCenter = CGPoint(x: exclusionRect.midX, y: exclusionRect.midY)
        let corners = [
            CGPoint(x: safeScreen.maxX, y: safeScreen.maxY),
            CGPoint(x: safeScreen.maxX, y: safeScreen.minY),
            CGPoint(x: safeScreen.minX, y: safeScreen.maxY),
            CGPoint(x: safeScreen.minX, y: safeScreen.minY)
        ]
        let farthest = corners.max { a, b in
            hypot(Double(a.x - exclCenter.x), Double(a.y - exclCenter.y))
                < hypot(Double(b.x - exclCenter.x), Double(b.y - exclCenter.y))
        } ?? CGPoint(x: safeScreen.maxX, y: safeScreen.minY)

        return CGPoint(x: farthest.x.rounded(), y: farthest.y.rounded())
    }

    /// Computes a gentle watching yaw facing from the cat's refuge toward the active typing focus point.
    public static func watchingYaw(from catPos: CGPoint, toward focusPoint: CGPoint) -> Double {
        let dx = Double(focusPoint.x - catPos.x)
        let dy = Double(focusPoint.y - catPos.y)
        guard hypot(dx, dy) >= 8.0 else {
            return CatStateMachine.canonicalRestYaw
        }
        let raw = atan2(dx, -dy)
        // Avoid turning pure back-of-head toward the viewer when perched directly below a top URL bar
        if abs(raw) > 2.40 {
            return raw >= 0 ? 2.20 : -2.20
        }
        return raw
    }

    // MARK: - Private Helpers

    private static func makeCaretCorridor(
        around caret: CGRect,
        constrainedTo element: CGRect?,
        screen: CGRect
    ) -> CGRect {
        // Horizontal: protect typed text to left (-140pt) and upcoming text/autocomplete to right (+220pt).
        // Vertical (Cocoa +Y up): protect IME candidate window below caret (-68pt) and line above (+36pt).
        var minX = caret.minX - 140.0
        var maxX = caret.maxX + 220.0
        let minY = caret.minY - 68.0
        let maxY = caret.maxY + 36.0

        if let element {
            let elemPad = element.insetBy(dx: -16.0, dy: 0.0)
            minX = max(minX, elemPad.minX)
            maxX = min(maxX, elemPad.maxX)
            if maxX - minX < 80.0 {
                minX = caret.minX - 40.0
                maxX = caret.maxX + 40.0
            }
        }

        let raw = CGRect(x: minX, y: minY, width: max(40.0, maxX - minX), height: max(40.0, maxY - minY))
        let clipped = raw.intersection(screen)
        return clipped.isNull ? raw : clipped
    }

    private static func makePointerFallbackCorridor(
        around ptr: CGPoint,
        screen: CGRect,
        wide: Bool
    ) -> CGRect {
        let left: CGFloat = wide ? 160.0 : 140.0
        let right: CGFloat = wide ? 200.0 : 180.0
        let below: CGFloat = wide ? 76.0 : 72.0
        let above: CGFloat = wide ? 72.0 : 64.0
        let raw = CGRect(
            x: ptr.x - left,
            y: ptr.y - below,
            width: left + right,
            height: below + above
        )
        let clipped = raw.intersection(screen)
        return clipped.isNull ? raw : clipped
    }

    @inline(__always)
    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        min(max(v, lo), hi)
    }

    @inline(__always)
    private static func isFinitePoint(_ p: CGPoint) -> Bool {
        p.x.isFinite && p.y.isFinite
    }

    @inline(__always)
    private static func isFiniteRect(_ r: CGRect) -> Bool {
        !r.isNull && !r.isInfinite
            && r.origin.x.isFinite && r.origin.y.isFinite
            && r.size.width.isFinite && r.size.height.isFinite
    }
}
