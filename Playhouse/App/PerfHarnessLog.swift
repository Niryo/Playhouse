#if DEBUG
import AppKit
import Foundation

/// The macOS reference for the Linux performance harness (scripts/perf/run-macos-tart.sh): with
/// PLAYHOUSE_PERF_LOG set to a path, the app appends what it did on its main thread there, on
/// the CLOCK_UPTIME_RAW clock NSEvent timestamps use, so the harness can time an input to the
/// frames that followed it. Without it nothing is installed, and release builds don't have it.
///   input <t> <kind>          an event the app dispatched, at the time it happened
///   busy <start> <end>        a main run loop pass that took 2 ms or more; Core Animation
///                             commits the pass's frame at its end
///   popup <t> <menu|popover>  a menu began tracking, or a popover showed
///   window <t> key            a window became key
///   start <t> <pid>           the log opened (at launch); exec <t>: when the process started
enum PerfHarnessLog {
    // Main thread only: the event monitor, the notifications and the run loop observer all run there.
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static var passStart: UInt64 = 0
    nonisolated(unsafe) private static var observer: CFRunLoopObserver?

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000 }

    @MainActor
    static func installIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["PLAYHOUSE_PERF_LOG"], !path.isEmpty, handle == nil else { return }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let opened = FileHandle(forWritingAtPath: path) else { return }
        opened.seekToEndOfFile()
        handle = opened
        write("start \(now()) \(getpid())")
        passStart = now()
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        if sysctl(&name, 4, &info, &size, nil, 0) == 0 {
            let started = info.kp_proc.p_starttime
            let age = Date().timeIntervalSince1970 - (Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
            write("exec \(now() - UInt64(max(0, age) * 1_000_000))")
        }
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { event in
            let kind = switch event.type {
            case .leftMouseDown: "leftMouseDown"
            case .rightMouseDown: "rightMouseDown"
            case .keyDown: "keyDown"
            default: "scrollWheel"
            }
            write("input \(UInt64(event.timestamp * 1_000_000)) \(kind)")
            return event
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in write("popup \(now()) menu") }
        center.addObserver(forName: NSPopover.didShowNotification, object: nil, queue: nil) { _ in write("popup \(now()) popover") }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { _ in write("window \(now()) key") }
        // After every other observer, Core Animation's commit included.
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let created = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { _, activity in
            let time = now()
            if activity == .afterWaiting {
                passStart = time
            } else if passStart > 0 {
                if time - passStart >= 2000 { write("busy \(passStart) \(time)") }
                passStart = 0
            }
        }
        observer = created
        CFRunLoopAddObserver(CFRunLoopGetMain(), created, .commonModes)
    }

    private static func write(_ line: String) {
        handle?.write(Data((line + "\n").utf8))
    }
}
#endif
