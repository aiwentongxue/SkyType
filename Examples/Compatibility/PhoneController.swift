import CellUse
import Foundation
import ImageIO
import Observation
import UIKit

struct GlideScreenGeometry: Equatable {
    struct Pixels: Equatable { let width, height: Int }
    let displayedPixels: Pixels

    func command(for event: PhoneInputEvent) -> DeviceSession.Command { .input(event) }
}

struct RemoteDisplayFrame: Sendable {
    struct Metadata { let receivedAt: Date }
    let image: CGImage
    let metadata: Metadata
    var glideGeometry: GlideScreenGeometry? {
        .init(displayedPixels: .init(width: image.width, height: image.height))
    }

    @concurrent static func decode(_ data: Data, size: LocalWDA.Size, started: Date) async throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > width, height <= 8192, width * height <= 18_000_000,
              abs(Double(width) / Double(height) - size.width / size.height) < 0.012,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw LocalWDA.Failure.portrait }
        // Use request time, not decode time. A pre-action screenshot may
        // arrive late, after an input has already changed the screen.
        return Self(image: image, metadata: Metadata(receivedAt: started))
    }
}

@MainActor final class DeviceSession {
    let id = UUID()
    let client = LocalWDA()
    private var origin: (Double, Double, Date)?
    enum Button { case home }
    enum Command { case releaseAllInput, buttonTap(Button), input(PhoneInputEvent) }

    func capture() async throws -> RemoteDisplayFrame {
        guard let size = client.size, UIApplication.shared.isProtectedDataAvailable else { throw LocalWDA.Failure.locked }
        let began = Date()
        let data = try await client.screenshot()
        let frame = try await RemoteDisplayFrame.decode(data, size: size, started: began)
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable,
              GlideControlState.captureIsFresh(began, now: Date()) else { throw LocalWDA.Failure.stale }
        return frame
    }

    func perform(_ action: PhoneAction, valid: @MainActor () -> Bool) async throws {
        switch action {
        case let .tap(x,y): try await client.send(.tap(x,y), valid: valid)
        case let .swipe(x,y,endX,endY,duration): try await client.send(.swipe(x,y,endX,endY,duration), valid: valid)
        case let .typeText(text): try await client.send(.text(text), valid: valid)
        default: throw PhoneInputDelivery.Failure.invalidAction
        }
    }

    func command(_ command: Command, valid: @MainActor () -> Bool = { false }) async throws {
        switch command {
        case .releaseAllInput, .input(.releaseAll): origin = nil
        case .buttonTap(.home): try await client.send(.home, valid: valid)
        case let .input(.touch(x,y,phase)):
            // WDA doesn't provide a persistent contact. Only dispatch a
            // completed drag, never replay a cancelled or partial gesture.
            switch phase {
            case .began: origin = (x,y,Date())
            case .moved: guard origin != nil else { throw LocalWDA.Failure.stale }
            case .ended:
                guard let (a,b,date) = origin else { throw LocalWDA.Failure.stale }
                origin = nil
                try await client.send(.swipe(a,b,x,y,-date.timeIntervalSinceNow), valid: valid)
            }
        case let .input(.tap(x,y)): try await client.send(.tap(x,y), valid: valid)
        case let .input(.character(c)): try await client.send(.text(String(c)), valid: valid)
        }
    }

    func open(_ app: QuickLaunch, valid: @MainActor () -> Bool) async throws -> Bool {
        let bundle: String
        switch app {
        case .clock: bundle = "com.apple.mobiletimer"
        case .spotify: bundle = "com.spotify.client"
        case .maps: bundle = "com.apple.Maps"
        case .installedApp(let name):
            switch name.lowercased() {
            case "calculator", "计算器", "計算機": bundle = "com.apple.calculator"
            case "settings", "设置", "設定": bundle = "com.apple.Preferences"
            default: return false
            }
        }
        try await client.send(.launch(bundle), valid: valid)
        return true
    }
}

/// One owner for the single local XCTest test session. No external routes,
/// Device Hub pairing records or past Wi-Fi permissions are used here.
@MainActor @Observable final class ProbeModel {
    private(set) var session: DeviceSession?
    private(set) var backgrounded = false
    private(set) var closing = false
    private(set) var connecting = false
    private(set) var inputRevision: UInt64 = 0
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored var liveFrameSignal: AsyncStream<Void>.Continuation?
    @ObservationIgnored private(set) var latestFrame: RemoteDisplayFrame?
    @ObservationIgnored private(set) var previousFrameTime = Date.distantPast
    let pairingSummary: String? = "WebDriverAgent · 本机"
    let intentRestoreID: UUID? = nil
    let possibleVPNConflict = false

    var canRestorePhone: Bool { session != nil && !closing }
    var phoneReady: Bool { canRestorePhone && latestFrame != nil }
    var readyToStream: Bool { phoneReady && !backgrounded }
    var inputReady: Bool { phoneReady && UIApplication.shared.isProtectedDataAvailable }

    func sceneChanged(isBackground: Bool, streamingAudio: Bool) {
        backgrounded = isBackground
        if isBackground && !streamingAudio, let id = session?.id {
            Task { if self.session?.id == id { await self.stop() } }
        }
    }

    func restorePhone() async throws {
        guard !closing, !connecting, session == nil else { throw LocalWDA.Failure.busy }
        connecting = true
        defer { connecting = false }
        let device = DeviceSession()
        do {
            try await device.client.connect()
            let first = try await device.capture()
            try Task.checkCancellation()
            guard !backgrounded else { throw LocalWDA.Failure.stale }
            inputRevision &+= 1
            session = device
            latestFrame = first
        } catch {
            await device.client.close()
            throw error
        }
        pump = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(120))
                    guard self?.session?.id == device.id else { return }
                    let frame = try await device.capture()
                    guard let self, session?.id == device.id else { return }
                    previousFrameTime = latestFrame?.metadata.receivedAt ?? .distantPast
                    latestFrame = frame
                    liveFrameSignal?.yield(())
                } catch {
                    if self?.session?.id == device.id { await self?.stop() }
                    return
                }
            }
        }
    }

    func stop() async {
        guard let device = session else { return }
        closing = true
        session = nil
        pump?.cancel()
        pump = nil
        latestFrame = nil
        previousFrameTime = .distantPast
        inputRevision &+= 1
        liveFrameSignal?.yield(())
        await device.client.close()
        closing = false
    }
}
