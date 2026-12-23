import SwiftUI
import UIKit

@main
struct PhoneProbeApp: App {
    init() {
        SessionActivity.clearPreviousSessions()
        #if !SKYTYPE_COMPAT
        ContinuedWork.shared.prepareConfiguration()
        #endif
        CommandActions.shared.install()
        SkydiveShortcuts.updateAppShortcutParameters()
    }
    var body: some Scene {
        WindowGroup { GlideHome() }
    }
}
