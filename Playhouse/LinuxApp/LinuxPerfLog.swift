import CGtkPlayhouse
import Foundation
import SwiftCrossUI

/// The performance harness's event log (`scripts/linux/perf/run.sh`): with PLAYHOUSE_LINUX_PERF
/// set to a path, the app appends each surface's painted frames, the mapping of the widgets
/// named in PLAYHOUSE_LINUX_PERF_WATCH and its own marks there, timestamped on the monotonic
/// clock the harness times its input with. Without it nothing is installed.
enum LinuxPerfLog {
    static let path: String? = ProcessInfo.processInfo.environment["PLAYHOUSE_LINUX_PERF"].flatMap { $0.isEmpty ? nil : $0 }

    @MainActor
    static func install() {
        guard let path else { return }
        playhouse_perf_install(path, ProcessInfo.processInfo.environment["PLAYHOUSE_LINUX_PERF_WATCH"]) { layouts, commits, texts in
            layouts?.pointee = LayoutStats.computed
            commits?.pointee = LayoutStats.commits
            texts?.pointee = LayoutStats.textMeasurements
        }
    }

    @MainActor
    static func mark(_ name: String) {
        guard path != nil else { return }
        playhouse_perf_mark(name)
    }
}
