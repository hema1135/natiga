import AVFoundation
import Photos
import UIKit

/// Runs both cameras together, composes them, and records the result.
/// Published state and the public methods belong to the main thread.
final class CameraEngine: NSObject, ObservableObject {
    enum State: Equatable {
        case starting, running, unsupported, denied
        case failed(String)
    }

    @Published private(set) var state: State = .starting
    @Published private(set) var recordingSince: Date?
    @Published private(set) var isSaving = false
    @Published var message: String?
    /// Finished videos that could not be added to Photos.
    @Published var unsavedVideos: [URL] = []
    @Published var saveMode = SaveMode(rawValue: UserDefaults.standard.string(forKey: "saveMode") ?? "") ?? .combined {
        didSet { UserDefaults.standard.set(saveMode.rawValue, forKey: "saveMode") }
    }
    @Published private(set) var backZoom: CGFloat = 1
    @Published private(set) var frontZoom: CGFloat = 1
    @Published private(set) var usesUltraWide = false
    @Published private(set) var hasUltraWide = false
    @Published private(set) var isSwitchingLens = false
    static let maxZoom: CGFloat = 5
    @Published var layout = SceneLayout() {
        didSet {
            let layout = layout
            dataQueue.async { self.activeLayout = layout }
        }
    }

    let previewLayer = AVSampleBufferDisplayLayer()

    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let dataQueue = DispatchQueue(label: "camera.data", qos: .userInteractive)
    private var didStart = false

    // Session queue only.
    private var session: AVCaptureMultiCamSession?
    private var backInput: AVCaptureDeviceInput?
    private var frontInput: AVCaptureDeviceInput?
    private let backOutput = AVCaptureVideoDataOutput()
    private let frontOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    // Data queue only.
    private let compositor = FrameCompositor()
    private var activeLayout = SceneLayout()
    private var latestFront: CVPixelBuffer?
    private var latestBack: CVPixelBuffer?
    private var combinedRecorder: MovieRecorder?
    private var backRecorder: MovieRecorder?
    private var frontRecorder: MovieRecorder?
    private var recorders: [MovieRecorder] { [combinedRecorder, backRecorder, frontRecorder].compactMap { $0 } }
    private var audioSettings: [String: Any]?
    private var simulatedFeed: DispatchSourceTimer?

    // MARK: Start

    func start() {
        guard !didStart else { return }
        didStart = true
        #if targetEnvironment(simulator)
        startSimulatedFeed()
        #else
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            state = .unsupported
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { camera in
            guard camera else {
                DispatchQueue.main.async { self.state = .denied }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { microphone in
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in
                    self.sessionQueue.async { self.startSession(withAudio: microphone) }
                }
            }
        }
        #endif
    }

    private struct SetupError: Error { let text: String }

    private func startSession(withAudio: Bool) {
        do {
            let session = try makeSession(withAudio: withAudio)
            self.session = session
            observe(session)
            session.startRunning()
            let ultraWide = Self.canUseUltraWide()
            DispatchQueue.main.async {
                self.state = .running
                self.hasUltraWide = ultraWide
                if !withAudio { self.message = "الميكروفون مقفول، الفيديو هيتسجل من غير صوت." }
            }
        } catch {
            let text = (error as? SetupError)?.text ?? error.localizedDescription
            DispatchQueue.main.async { self.state = .failed(text) }
        }
    }

    private func makeSession(withAudio: Bool) throws -> AVCaptureMultiCamSession {
        let session = AVCaptureMultiCamSession()
        session.beginConfiguration()
        do {
            defer { session.commitConfiguration() }
            backInput = try addCamera(.builtInWideAngleCamera, .back, output: backOutput, to: session)
            frontInput = try addCamera(.builtInWideAngleCamera, .front, output: frontOutput, to: session)
            if withAudio { addMicrophone(to: session) }
        }
        try fitFormats(in: session)
        return session
    }

    /// Two cameras share limited hardware bandwidth: drop to 720p if 1080p doesn't fit.
    private func fitFormats(in session: AVCaptureMultiCamSession) throws {
        for width: Int32 in [1920, 1280] {
            do {
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                for camera in [backInput, frontInput].compactMap({ $0 }) { try setFormat(of: camera, maxWidth: width) }
            }
            if session.hardwareCost <= 1 { return }
        }
        throw SetupError(text: "الجهاز مش قادر يشغل الكاميرتين مع بعض.")
    }

    private static func canUseUltraWide() -> Bool {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera], mediaType: .video, position: .unspecified
        ).supportedMultiCamDeviceSets.contains { set in
            set.contains { $0.position == .back && $0.deviceType == .builtInUltraWideCamera }
                && set.contains { $0.position == .front && $0.deviceType == .builtInWideAngleCamera }
        }
    }

    private func addCamera(_ type: AVCaptureDevice.DeviceType, _ position: AVCaptureDevice.Position,
                           output: AVCaptureVideoDataOutput,
                           to session: AVCaptureMultiCamSession) throws -> AVCaptureDeviceInput {
        let failure = SetupError(text: position == .back ? "الكاميرا الخلفية مش متاحة." : "الكاميرا الأمامية مش متاحة.")
        guard let device = AVCaptureDevice.default(type, for: .video, position: position)
        else { throw failure }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw failure }
        session.addInputWithNoConnections(input)

        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: dataQueue)
        if !session.outputs.contains(output) {
            guard session.canAddOutput(output) else { throw failure }
            session.addOutputWithNoConnections(output)
        }
        guard let port = input.ports(for: .video,
                                     sourceDeviceType: device.deviceType,
                                     sourceDevicePosition: position).first
        else { throw failure }

        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { throw failure }
        session.addConnection(connection)
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        if position == .front, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        return input
    }

    private func addMicrophone(to session: AVCaptureMultiCamSession) {
        guard let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(audioOutput) else { return }
        session.addInputWithNoConnections(input)
        session.addOutputWithNoConnections(audioOutput)
        audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
        let ports = input.ports(for: .audio, sourceDeviceType: device.deviceType, sourceDevicePosition: .unspecified)
        guard let port = ports.first ?? input.ports.first(where: { $0.mediaType == .audio }) else { return }
        let connection = AVCaptureConnection(inputPorts: [port], output: audioOutput)
        guard session.canAddConnection(connection) else { return }
        session.addConnection(connection)
        let settings = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
        dataQueue.async { self.audioSettings = settings }
    }

    private func setFormat(of input: AVCaptureDeviceInput, maxWidth: Int32) throws {
        let device = input.device
        func width(_ f: AVCaptureDevice.Format) -> Int32 { CMVideoFormatDescriptionGetDimensions(f.formatDescription).width }
        let candidates = device.formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return format.isMultiCamSupported
                && CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                && size.width <= maxWidth && size.width * 9 == size.height * 16
                && format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }
        // Largest picture first; binned formats use less bandwidth at the same size.
        guard let best = candidates.max(by: {
            (width($0), $0.isVideoBinned ? 1 : 0) < (width($1), $1.isVideoBinned ? 1 : 0)
        }) else { throw SetupError(text: "مفيش جودة مناسبة لتشغيل الكاميرتين مع بعض.") }

        let frame = CMTime(value: 1, timescale: 30)
        try device.lockForConfiguration()
        device.activeFormat = best
        device.activeVideoMinFrameDuration = frame
        device.activeVideoMaxFrameDuration = frame
        device.unlockForConfiguration()
        input.videoMinFrameDurationOverride = frame
    }

    private func observe(_ session: AVCaptureSession) {
        let center = NotificationCenter.default
        center.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.recordingSince != nil { self.message = "الكاميرا اتوقفت، والتسجيل لحد هنا بيتحفظ." }
            self.stopRecording()
        }
        center.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.stopRecording()
            self.sessionQueue.async {
                if let session = self.session, !session.isRunning { session.startRunning() }
            }
        }
    }

    // MARK: Zoom and lens

    func setZoom(_ value: CGFloat, for position: AVCaptureDevice.Position) {
        let zoom = min(max(value, 1), Self.maxZoom)
        if position == .back { backZoom = zoom } else { frontZoom = zoom }
        sessionQueue.async {
            guard let device = (position == .back ? self.backInput : self.frontInput)?.device,
                  (try? device.lockForConfiguration()) != nil else { return }
            device.videoZoomFactor = min(zoom, device.maxAvailableVideoZoomFactor)
            device.unlockForConfiguration()
        }
    }

    /// Changing the lens rebuilds the back camera's connection, so it is not offered while recording.
    func setUltraWide(_ on: Bool) {
        guard recordingSince == nil, !isSwitchingLens, on != usesUltraWide else { return }
        isSwitchingLens = true
        sessionQueue.async {
            guard let session = self.session else { return }
            var active = on
            var failure: String?
            do {
                try self.replaceBackCamera(with: on ? .builtInUltraWideCamera : .builtInWideAngleCamera, in: session)
            } catch {
                active = false
                failure = "العدسة الواسعة مش متاحة مع الكاميرا الأمامية."
                do {
                    try self.replaceBackCamera(with: .builtInWideAngleCamera, in: session)
                } catch {
                    DispatchQueue.main.async { self.state = .failed("الكاميرا الخلفية وقفت. اقفل التطبيق وافتحه تاني.") }
                }
            }
            if !session.isRunning { session.startRunning() }
            DispatchQueue.main.async {
                self.isSwitchingLens = false
                self.usesUltraWide = active
                // Choosing a capture format resets the zoom on both cameras.
                self.setZoom(1, for: .back)
                self.setZoom(self.frontZoom, for: .front)
                if let failure { self.message = failure }
            }
        }
    }

    private func replaceBackCamera(with type: AVCaptureDevice.DeviceType, in session: AVCaptureMultiCamSession) throws {
        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if let backInput { session.removeInput(backInput) }
            backInput = nil
            backInput = try addCamera(type, .back, output: backOutput, to: session)
        }
        try fitFormats(in: session)
    }

    // MARK: Recording

    func toggleRecording() {
        if recordingSince == nil { startRecording() } else { stopRecording() }
    }

    private func startRecording() {
        guard state == .running, !isSaving, !isSwitchingLens else { return }
        recordingSince = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        let mode = saveMode
        let layout = layout
        dataQueue.async {
            do {
                try self.makeRecorders(mode: mode, layout: layout)
            } catch {
                self.combinedRecorder = nil
                self.backRecorder = nil
                self.frontRecorder = nil
                DispatchQueue.main.async {
                    self.recordingSince = nil
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.message = (error as? SetupError)?.text ?? "التسجيل مبدأش: \(error.localizedDescription)"
                }
            }
        }
    }

    private func makeRecorders(mode: SaveMode, layout: SceneLayout) throws {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let id = UUID().uuidString
        func recorder(_ name: String, _ size: CGSize, turns: Int = 0) throws -> MovieRecorder {
            try MovieRecorder(url: folder.appendingPathComponent("\(name)-\(id).mov"), size: size,
                              turns: turns, audioSettings: audioSettings)
        }
        func size(_ buffer: CVPixelBuffer) -> CGSize {
            CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        }
        guard let back = latestBack, let front = latestFront else {
            throw SetupError(text: "الكاميرتين لسه بيجهزوا، جرّب تاني.")
        }
        if mode != .separate { combinedRecorder = try recorder("Both", compositor.size) }
        if mode != .combined {
            backRecorder = try recorder("Back", size(back), turns: layout.backTurns)
            frontRecorder = try recorder("Front", size(front), turns: layout.frontTurns)
        }
    }

    func stopRecording() {
        guard recordingSince != nil else { return }
        recordingSince = nil
        isSaving = true
        UIApplication.shared.isIdleTimerDisabled = false
        // Keeps the app alive long enough to close the file when it is sent to the background.
        var task = UIBackgroundTaskIdentifier.invalid
        let endTask = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(expirationHandler: endTask)

        let done = { (text: String?, unsaved: [URL]) in
            DispatchQueue.main.async {
                self.isSaving = false
                if let text { self.message = text }
                self.unsavedVideos = unsaved
                endTask()
            }
        }
        dataQueue.async {
            let finishing = self.recorders
            self.combinedRecorder = nil
            self.backRecorder = nil
            self.frontRecorder = nil
            guard !finishing.isEmpty else { return done(nil, []) }

            let group = DispatchGroup()
            var urls: [URL] = []
            for recorder in finishing {
                group.enter()
                recorder.finish { result in
                    self.dataQueue.async {
                        if case .success(let url) = result { urls.append(url) }
                        group.leave()
                    }
                }
            }
            group.notify(queue: self.dataQueue) {
                let missing = finishing.count - urls.count
                guard !urls.isEmpty else { return done("الفيديو متسجلش. اتأكد إن فيه مساحة وجرّب تاني.", []) }
                self.saveToPhotos(urls, missing: missing, done: done)
            }
        }
    }

    private func saveToPhotos(_ urls: [URL], missing: Int, done: @escaping (String?, [URL]) -> Void) {
        PHPhotoLibrary.shared().performChanges {
            for url in urls { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
        } completionHandler: { saved, _ in
            let warning = missing > 0 ? "فيه \(missing) فيديو متسجلش." : nil
            if saved {
                for url in urls { try? FileManager.default.removeItem(at: url) }
                done(warning ?? (urls.count == 1 ? "الفيديو اتحفظ في الصور ✓" : "الفيديوهات اتحفظت في الصور ✓"), [])
            } else {
                done(warning, urls)
            }
        }
    }

    // MARK: Frames (data queue)

    private func handleBack(_ back: CVPixelBuffer, at time: CMTime) {
        latestBack = back
        if let frame = compositor.compose(back: back, front: latestFront, layout: activeLayout) {
            show(frame, at: time)
            combinedRecorder?.appendVideo(frame, at: time)
        }
        backRecorder?.appendVideo(back, at: time)
        if recorders.contains(where: \.hasFailed) { DispatchQueue.main.async { self.stopRecording() } }
    }

    private func handleFront(_ front: CVPixelBuffer, at time: CMTime) {
        latestFront = front
        frontRecorder?.appendVideo(front, at: time)
    }

    private func show(_ frame: CVPixelBuffer, at time: CMTime) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            all.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        if previewLayer.status == .failed || previewLayer.requiresFlushToResumeDecoding { previewLayer.flush() }
        previewLayer.enqueue(sample)
    }

    // MARK: Simulator

    #if targetEnvironment(simulator)
    /// The simulator has no cameras, so plain coloured frames stand in for them.
    private func startSimulatedFeed() {
        func frame(_ color: CIColor) -> CVPixelBuffer? {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1080, 1920, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
            if let buffer { CIContext().render(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 1080, height: 1920)), to: buffer) }
            return buffer
        }
        guard let back = frame(CIColor(red: 0.1, green: 0.35, blue: 0.5)),
              let front = frame(CIColor(red: 0.85, green: 0.5, blue: 0.25)) else { return }
        let timer = DispatchSource.makeTimerSource(queue: dataQueue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            self?.handleFront(front, at: now)
            self?.handleBack(back, at: now)
        }
        timer.resume()
        simulatedFeed = timer
        state = .running
    }
    #endif
}

extension CameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput {
            recorders.forEach { $0.appendAudio(sampleBuffer) }
        } else if let image = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if output === frontOutput {
                handleFront(image, at: time)
            } else {
                // The back camera sets the pace; each frame uses the newest front picture.
                handleBack(image, at: time)
            }
        }
    }
}
