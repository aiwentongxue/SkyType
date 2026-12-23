@preconcurrency import BackgroundTasks
import Foundation
#if SKYTYPE_COMPAT
import UIKit
#endif

/// A finite, user-started interval of actual screen delivery. iOS owns the
/// progress Live Activity and its cancel button, even without a widget profile.
@MainActor final class SessionProgress {
    #if SKYTYPE_COMPAT
    private var background: UIBackgroundTaskIdentifier = .invalid
    private var continued: AnyObject?
    @available(iOS 26, *)
    private var work: BGContinuedProcessingTask? {
        get { continued as? BGContinuedProcessingTask }
        set { continued = newValue }
    }
    #else
    private var work: BGContinuedProcessingTask?
    #endif
    private var shortcut: Progress?
    private var identifier: String?
    private var began: ContinuousClock.Instant?
    private var deadline: Task<Void, Never>?
    private var subtitle = ""
    private var title = ""
    private var seconds = 0
    private var lastSecond = -1

    func start(minutes: Int, voice: Bool, intentProgress: Progress? = nil, stopped: @escaping @MainActor () -> Void,
               unavailable: @escaping @MainActor () -> Void) {
        guard identifier == nil, let bundle = Bundle.main.bundleIdentifier else { return }
        seconds = min(60, max(1, minutes)) * 60
        title = voice ? "SkyType · 屏幕与麦克风" : "SkyType · 仅共享屏幕"
        subtitle = "等待指令"
        let id = bundle + ".probe." + UUID().uuidString
        identifier = id
        lastSecond = -1
        began = .now
        // Expiration is independent of the scheduler. Even a rejected task
        // must retain its local sharing deadline.
        deadline = Task { [weak self, seconds] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.identifier == id else { return }
            self.finish(success: true)
            stopped()
        }
        // LongRunningIntent already owns a system Live Activity and runtime.
        // Keep the same deadline and use actual frames for progress updates.
        if let intentProgress {
            shortcut = intentProgress
            intentProgress.localizedDescription = title
            intentProgress.localizedAdditionalDescription = subtitle
            intentProgress.totalUnitCount = Int64(seconds + 3)
            intentProgress.completedUnitCount = 3
            return
        }
        #if SKYTYPE_COMPAT
        // Prior to iOS 26 the system only grants a short period to finish
        // text work after leaving the app. Never turn on audio for that.
        guard #available(iOS 26, *) else {
            if !voice {
                background = UIApplication.shared.beginBackgroundTask(withName: "SkyType") { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.identifier == id else { return }
                        self.finish(success: false)
                        stopped()
                    }
                }
                unavailable()
            }
            return
        }
        #endif
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] job in
            MainActor.assumeIsolated {
                guard let self, self.identifier == job.identifier, let task = job as? BGContinuedProcessingTask else {
                    job.setTaskCompleted(success: false)
                    return
                }
                self.work = task
                task.progress.totalUnitCount = Int64(self.seconds)
                task.progress.completedUnitCount = 0
                task.updateTitle(self.title, subtitle: self.subtitle)
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.identifier == id else { return }
                        self.finish(success: false)
                        stopped()
                    }
                }
            }
        }
        guard registered else { unavailable(); return }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
        request.strategy = .fail
        Task { [weak self] in
            do {
                if #available(iOS 27, *) {
                    try await BGTaskScheduler.shared.submitTaskRequest(request)
                } else {
                    try BGTaskScheduler.shared.submit(request)
                }
                guard self?.identifier == id else {
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
                    return
                }
            } catch {
                guard self?.identifier == id else { return }
                unavailable()
            }
        }
    }

    func frame() {
        guard let began else { return }
        let second = Int(began.duration(to: .now).components.seconds)
        guard second > lastSecond else { return }
        lastSecond = second
        let units = Int64(min(second,seconds-1))
        if #available(iOS 26, *) { work?.progress.completedUnitCount = units }
        shortcut?.completedUnitCount = units + 3
    }

    func show(_ text: String) {
        let next = TypedCommand.subtitle(text)
        guard !next.isEmpty, next != subtitle else { return }
        subtitle = next
        shortcut?.localizedAdditionalDescription = next
        if #available(iOS 26, *) { work?.updateTitle(title, subtitle: next) }
    }

    func finish(success: Bool) {
        deadline?.cancel()
        deadline = nil
        let id = identifier
        identifier = nil
        began = nil
        if let shortcut {
            self.shortcut = nil
            shortcut.localizedAdditionalDescription = "屏幕共享已结束"
            return
        }
        #if SKYTYPE_COMPAT
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        guard #available(iOS 26, *) else { return }
        #endif
        if let work {
            self.work = nil
            work.expirationHandler = nil
            work.updateTitle("SkyType", subtitle: "屏幕共享已结束")
            work.setTaskCompleted(success: success)
        } else if let id { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id) }
    }
}
