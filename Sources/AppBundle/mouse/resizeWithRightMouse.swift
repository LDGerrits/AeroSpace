import AppKit
import Common

// Cmd+Ctrl and right-drag resizes the tiled window under the cursor, like Hyprland's Super + right-drag.
// Dragging right or down makes the window wider or taller. Only a plain Cmd+Ctrl press counts, so
// Caps (Cmd+Ctrl+Opt+Shift) and every other right click still reach the app.

@MainActor private var rightDragWindow: Window? = nil
@MainActor private var rightDragLast: CGPoint = .zero
@MainActor private var rightDragTap: CFMachPort? = nil

private let rightDragModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

@MainActor func initResizeWithRightMouse() {
    let mask: CGEventMask = (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.rightMouseDragged.rawValue) | (1 << CGEventType.rightMouseUp.rawValue)
    let callback: CGEventTapCallBack = { _, type, event, _ in
        let consumed = MainActor.assumeIsolated { onRightMouse(type, event) }
        return consumed ? nil : Unmanaged.passUnretained(event)
    }
    guard let tap = unsafe CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: nil) else {
        return
    }
    rightDragTap = tap
    let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
}

/// Returns true when the event is ours and must not reach the app
@MainActor private func onRightMouse(_ type: CGEventType, _ event: CGEvent) -> Bool {
    switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = rightDragTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .rightMouseDown:
            guard event.flags.intersection(rightDragModifiers) == [.maskCommand, .maskControl],
                  TrayMenuModel.shared.isEnabled
            else { return false }
            let location = event.location
            let workspace = location.monitorApproximation.activeWorkspace
            guard let window = location.findWindowRecursively(in: workspace.rootTilingContainer, virtual: false, fullscreenCoversAll: false)
            else { return false }
            rightDragWindow = window
            rightDragLast = location
            return true
        case .rightMouseDragged:
            guard let window = rightDragWindow else { return false }
            let location = event.location
            let dx = location.x - rightDragLast.x, dy = location.y - rightDragLast.y
            rightDragLast = location
            guard let token: RunSessionGuard = .isServerEnabled else { return true }
            Task.startUnstructured { @MainActor in
                _ = try await runLightSession(.rightMouseResize, token) {
                    window.resizeTiled(.h, by: dx)
                    window.resizeTiled(.v, by: dy)
                }
            }
            return true
        case .rightMouseUp:
            guard rightDragWindow != nil else { return false }
            rightDragWindow = nil
            return true
        default:
            return false
    }
}

extension Window {
    /// Same weight change as `resize width|height`
    @MainActor fileprivate func resizeTiled(_ orientation: Orientation, by diff: CGFloat) {
        guard abs(diff) >= 1 else { return }
        let node = parentsWithSelf
            .filter { ($0.parent as? TilingContainer)?.layout == .tiles }
            .first(where: { ($0.parent as? TilingContainer)?.orientation == orientation })
        guard let node, let parent = node.parent as? TilingContainer,
              let childDiff = diff.div(parent.children.count - 1)
        else { return }
        for child in parent.children where child != node {
            child.setWeight(orientation, child.getWeight(orientation) - childDiff)
        }
        node.setWeight(orientation, node.getWeight(orientation) + diff)
    }
}
