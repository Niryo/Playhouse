import Foundation
import GtkBackend
import PlayhouseCore
import PlayhouseAtoms
import PlayhouseUI
import PlayhouseViews
import SwiftCrossUI

@main
struct PlayhouseLinuxApp: App {
    let backend = GtkBackend(appIdentifier: "com.playhouse.app")
    private let container: PlayhouseModelContainer
    private let updates: LinuxUpdateController

    init() {
        updates = LinuxUpdateController(client: DaemonClient(configuration: .fromEnvironment()))
        do {
            container = try PlayhouseStore.makeContainer(
                dataDirectory: ProcessInfo.processInfo.environment["PLAYHOUSE_DATA_DIRECTORY"]
            )
        } catch {
            fatalError("Couldn't open the Playhouse task store: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup("Playhouse") {
            AtomStack(props: StackProps(align: "leading", fill: "window")) {
                LinuxUpdateStatusBar(updates: updates)
                LinuxBoardView(context: container.mainContext)
            }
            .onAppear(perform: updates.start)
        }
        .defaultSize(width: 1080, height: 720)
    }
}
