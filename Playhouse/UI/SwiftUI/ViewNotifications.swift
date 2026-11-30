#if canImport(SwiftUI) || os(Linux)
#if canImport(SwiftUI)
import SwiftUI
#endif
#if os(Linux)
import Foundation
import SwiftCrossUI
#endif
import PlayhouseCore

extension View {
    /// Runs `action` on the main actor for each `name` notification posted while the view is
    /// shown, without Combine: the view follows the notification center's async sequence.
    package func onNotification(_ name: Notification.Name, perform action: @escaping @MainActor (Notification) -> Void) -> some View {
        task(id: name) {
            #if canImport(SwiftUI)
            for await notification in NotificationCenter.default.notifications(named: name) {
                action(notification)
            }
            #else
            let stream = AsyncStream<Notification> { continuation in
                let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { continuation.yield($0) }
                continuation.onTermination = { _ in NotificationCenter.default.removeObserver(observer) }
            }
            for await notification in stream {
                await MainActor.run { action(notification) }
            }
            #endif
        }
    }
}
#endif
