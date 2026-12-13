import Foundation
import BarTuckNative

/// The assertion object and error come from a private framework, so they cannot
/// be checked for `Sendable`; both are only ever touched on the main actor.
private struct ActivationResult: @unchecked Sendable {
    let assertion: Any?
    let error: Error?
}

/// Owns the macOS 27 assessment-mode assertion that hides menu-bar apps. Unlike
/// an oversized status item, macOS actually honors this allow-list and reflows
/// newly launched apps itself.
@MainActor
final class NativeMenuBarVisibility {
    static let shared = NativeMenuBarVisibility()

    private var assertion: Any?
    private var generation = 0

    var isActive: Bool { assertion != nil }

    var isAvailable: Bool {
        BarTuckNativeMenuBarVisibilityIsAvailable()
    }

    func hide(allowedBundles: [String]) async -> Bool {
        let normalized = Set(allowedBundles.filter { !$0.isEmpty }.sorted())
        generation += 1
        let requestedGeneration = generation

        let systemItems = (0..<64).map(NSNumber.init(value:))
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<ActivationResult, Never>) in
            BarTuckNativeMenuBarVisibilityActivate(systemItems, normalized.sorted()) { assertion, error in
                continuation.resume(returning: ActivationResult(assertion: assertion, error: error))
            }
        }

        guard requestedGeneration == generation else {
            if let assertion = result.assertion {
                BarTuckNativeMenuBarVisibilityInvalidate(assertion)
            }
            return false
        }
        guard let newAssertion = result.assertion, result.error == nil else {
            if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
                MenuBarItemService.debugDump("native-hide", ["failed=\(result.error?.localizedDescription ?? "unknown")"])
            }
            return false
        }

        let previous = assertion
        assertion = newAssertion
        if let previous {
            BarTuckNativeMenuBarVisibilityInvalidate(previous)
        }
        if ProcessInfo.processInfo.environment["BARTUCK_DUMP"] == "1" {
            MenuBarItemService.debugDump("native-hide", ["active=\(normalized.count)"])
        }
        return true
    }

    func show() {
        generation += 1
        releaseAssertion()
    }

    private func releaseAssertion() {
        if let assertion {
            BarTuckNativeMenuBarVisibilityInvalidate(assertion)
        }
        assertion = nil
    }
}
