import Foundation

/// Visibility is driven by user intent and new attention events, never ordinary activity.
struct WidgetVisibility {
    private(set) var manuallyOpened = false
    private var attention = Set<String>()
    private var dismissed = Set<String>()
    var isExpanded: Bool { manuallyOpened || !attention.subtracting(dismissed).isEmpty }

    mutating func update(attention keys: Set<String>) {
        attention = keys
        dismissed.formIntersection(keys)
    }
    mutating func show() { manuallyOpened = true }
    mutating func toggle() {
        if isExpanded { hide() } else { manuallyOpened = true }
    }
    /// A click somewhere else: put away what you opened, but keep anything still waiting on you.
    /// Typing in your terminal must never hide a cat that is asking for your OK.
    mutating func collapse() { manuallyOpened = false }
    mutating func hide() {
        manuallyOpened = false
        dismissed.formUnion(attention)
    }
}
