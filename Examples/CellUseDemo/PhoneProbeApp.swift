import PhoneProbeCore
import SwiftUI
import UIKit

@main
struct PhoneProbeApp: App {
    init() {
        SessionActivity.clearPreviousSessions()
        ContinuedWork.shared.prepareConfiguration()
        CommandActions.shared.install()
        SkydiveShortcuts.updateAppShortcutParameters()
    }
    var body: some Scene {
        WindowGroup { GlideHome() }
    }
}
