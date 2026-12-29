import AVFoundation
import Foundation
import UIKit

@MainActor
final class BackgroundKeepAliveService: ObservableObject {
    @Published var isRunning: Bool = false {
        didSet { onStateChanged?() }
    }
    @Published var lastError: String? {
        didSet { onStateChanged?() }
    }
    var onStateChanged: (() -> Void)?

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var silentBuffer: AVAudioPCMBuffer?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var engineConfigObserver: NSObjectProtocol?

    func start() {
        guard !isRunning else { return }
        if audioEngine != nil || interruptionObserver != nil || routeChangeObserver != nil || engineConfigObserver != nil { stop() }
        lastError = nil

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let engine = AVAudioEngine()
            let node = AVAudioPlayerNode()
            engine.attach(node)

            guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100) else {
                lastError = "تعذر تهيئة مخزن الصوت الصامت."
                return
            }
            buffer.frameLength = 44100
            if let channelData = buffer.floatChannelData?[0] {
                for i in 0..<Int(buffer.frameLength) {
                    channelData[i] = 0.0
                }
            }

            engine.connect(node, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.0
            try engine.start()
            node.scheduleBuffer(buffer, at: nil, options: .loops)
            node.play()

            audioEngine = engine
            playerNode = node
            silentBuffer = buffer
            isRunning = true

            if interruptionObserver == nil {
                interruptionObserver = NotificationCenter.default.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: session,
                    queue: .main
                ) { [weak self] notification in
                    let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    if typeValue == AVAudioSession.InterruptionType.began.rawValue {
                        Task { @MainActor in self?.playerNode?.pause() }
                    } else if typeValue == AVAudioSession.InterruptionType.ended.rawValue {
                        Task { @MainActor in self?.resumeEngineIfNeeded() }
                    }
                }
            }

            if routeChangeObserver == nil {
                routeChangeObserver = NotificationCenter.default.addObserver(
                    forName: AVAudioSession.routeChangeNotification,
                    object: session,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.resumeEngineIfNeeded() }
                }
            }

            if engineConfigObserver == nil {
                engineConfigObserver = NotificationCenter.default.addObserver(
                    forName: .AVAudioEngineConfigurationChange,
                    object: engine,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.resumeEngineIfNeeded() }
                }
            }
        } catch {
            stop()
            lastError = "تعذر تفعيل وضع الخلفية: \(error.localizedDescription)"
            isRunning = false
        }
    }

    private var activeTempTasks: [UUID: UIBackgroundTaskIdentifier] = [:]

    private func resumeEngineIfNeeded() {
        guard isRunning, let engine = audioEngine, let node = playerNode else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            if !engine.isRunning {
                try engine.start()
            }
            if !node.isPlaying, let buf = silentBuffer {
                node.scheduleBuffer(buf, at: nil, options: .loops)
                node.play()
            }
            lastError = nil
        } catch {
            lastError = "تعذر استئناف وضع الخلفية: \(error.localizedDescription)"
        }
    }

    func stop() {
        playerNode?.stop()
        audioEngine?.stop()
        playerNode = nil
        audioEngine = nil
        silentBuffer = nil
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            routeChangeObserver = nil
        }
        if let observer = engineConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            engineConfigObserver = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        isRunning = false
    }

    func beginTemporaryTask(name: String) -> UIBackgroundTaskIdentifier {
        let token = UUID()
        let identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in
                self?.endTemporaryTask(token: token)
            }
        }
        if identifier != .invalid {
            activeTempTasks[token] = identifier
        }
        return identifier
    }

    private func endTemporaryTask(token: UUID) {
        guard let identifier = activeTempTasks.removeValue(forKey: token), identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }

    func endTemporaryTask(_ identifier: UIBackgroundTaskIdentifier) {
        guard identifier != .invalid,
              let token = activeTempTasks.first(where: { $0.value == identifier })?.key else { return }
        activeTempTasks.removeValue(forKey: token)
        UIApplication.shared.endBackgroundTask(identifier)
    }
}
