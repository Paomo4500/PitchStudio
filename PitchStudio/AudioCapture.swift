import AVFoundation
import AudioToolbox

enum CaptureError: LocalizedError {
    case unavailable
    case empty
    case playback

    var errorDescription: String? {
        switch self {
        case .unavailable: return "当前找不到可用的麦克风。"
        case .empty: return "这次还没有录到声音。"
        case .playback: return "音频无法播放。"
        }
    }
}

final class CapturePipeline: @unchecked Sendable {
    typealias Update = @Sendable ([PitchPoint], UUID?) -> Void
    private let queue = DispatchQueue(label: "PitchStudio.audio-analysis", qos: .userInitiated)
    private let format: AVAudioFormat
    private let update: Update
    private let failed: @Sendable (String) -> Void
    private var detector: PitchDetector
    private var stabilizer = PitchStabilizer()
    private var lastAnalysisTime: Double?
    private var inputFrames: Int64 = 0
    private let analysisHop: Int
    private var framesSinceAnalysis = 0
    private var referencePlaying = false
    private var take: Take?
    private var listeningPoints: [PitchPoint] = []

    private struct Take {
        let id: UUID
        let date: Date
        let folder: URL
        var writer: AVAudioFile?
        var frames: Int64 = 0
        var points: [PitchPoint] = []
    }

    init(sampleRate: Double, update: @escaping Update, failed: @escaping @Sendable (String) -> Void) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        detector = PitchDetector(inputRate: sampleRate)
        // Keep the longer hop on high-rate routes where each estimate costs more.
        let analysisInterval = sampleRate <= 48_000 ? 0.004 : 0.005
        analysisHop = max(1, Int((sampleRate * analysisInterval).rounded()))
        self.update = update
        self.failed = failed
    }

    func enqueue(_ samples: [Float]) {
        queue.async { self.process(samples) }
    }

    func setReferencePlaying(_ playing: Bool) {
        queue.sync {
            guard referencePlaying != playing else { return }
            var tail: [PitchPoint] = []
            stabilizer.flush(into: &tail)
            publish(tail)
            stabilizer = PitchStabilizer()
            referencePlaying = playing
            detector.reset()
        }
    }

    func startTake(in folder: URL) throws -> UUID {
        try queue.sync {
            let url = folder.appendingPathComponent("audio.caf")
            let writer = try AVAudioFile(forWriting: url, settings: format.settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            let id = UUID()
            detector.reset()
            stabilizer = PitchStabilizer()
            lastAnalysisTime = nil
            framesSinceAnalysis = 0
            listeningPoints.removeAll()
            take = Take(id: id, date: .now, folder: folder, writer: writer)
            return id
        }
    }

    func finishTake(a4: Double) -> Recording? {
        queue.sync {
            guard var item = take else { return nil }
            stabilizer.flush(into: &item.points)
            stabilizer = PitchStabilizer()
            lastAnalysisTime = nil
            take = nil
            item.writer = nil
            let duration = Double(item.frames) / format.sampleRate
            guard duration > 0 else {
                try? FileManager.default.removeItem(at: item.folder)
                return nil
            }
            let title = "练习 " + item.date.formatted(.dateTime.month().day().hour().minute())
            let details = RecordingDetails(id: item.id, title: title, date: item.date,
                                           duration: duration, a4: a4, points: item.points,
                                           pitchFilterVersion: PitchStabilizer.version)
            return Recording(details: details, folder: item.folder, isSaved: false)
        }
    }

    // Called after the input stops so the review includes the last queued samples.
    func finishListening() -> [PitchPoint] {
        queue.sync {
            stabilizer.flush(into: &listeningPoints)
            return listeningPoints
        }
    }

    private func publish(_ points: [PitchPoint]) {
        guard !points.isEmpty else { return }
        if take != nil { take?.points.append(contentsOf: points) }
        else { listeningPoints.append(contentsOf: points) }
        update(points, take?.id)
    }

    private func process(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let bufferStart = inputFrames
        inputFrames += Int64(samples.count)
        let takeStart = take?.frames ?? 0

        if let writer = take?.writer,
           let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
           let destination = audio.floatChannelData?[0] {
            audio.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                destination.update(from: source.baseAddress!, count: samples.count)
            }
            do {
                try writer.write(from: audio)
                take?.frames += Int64(samples.count)
            } catch {
                take?.writer = nil
                failed(error.localizedDescription)
            }
        }

        var analyzed: [PitchPoint] = []
        var offset = 0
        while offset < samples.count {
            let count = min(samples.count - offset, analysisHop - framesSinceAnalysis)
            let end = offset + count
            if !referencePlaying { detector.append(samples[offset..<end]) }
            framesSinceAnalysis += count
            offset = end
            if framesSinceAnalysis == analysisHop {
                framesSinceAnalysis = 0
                let recordedFrame = min(take?.frames ?? 0, takeStart + Int64(offset))
                if let point = analyzePitch(inputFrame: bufferStart + Int64(offset), recordedFrame: recordedFrame) {
                    stabilizer.append(point, into: &analyzed)
                }
            }
        }
        publish(analyzed)
    }

    private func analyzePitch(inputFrame: Int64, recordedFrame: Int64) -> PitchPoint? {
        let frequency = referencePlaying ? nil : detector.estimate()
        // The estimate belongs to the middle of the analysis window.
        let delay = detector.warmup / 2
        let frame = take == nil ? inputFrame : recordedFrame
        let time = max(0, Double(frame) / format.sampleRate - delay)
        if let lastAnalysisTime, time <= lastAnalysisTime { return nil }
        lastAnalysisTime = time
        return PitchPoint(time: time, frequency: frequency)
    }
}

@MainActor
final class AudioCapture {
    private var engine: AVAudioEngine?
    private var remoteInput: RemoteAudioInput?
    private var hasTap = false
    private(set) var pipeline: CapturePipeline?

    func start(update: @escaping CapturePipeline.Update, failed: @escaping @Sendable (String) -> Void) async throws {
        let session = AVAudioSession.sharedInstance()
        do {
            #if targetEnvironment(simulator)
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            #else
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            try? session.setPreferredIOBufferDuration(0.005)
            #endif
            if #available(iOS 27.0, *) {
                let active = try await session.activate(options: [])
                guard active else { throw CaptureError.unavailable }
            } else {
                try session.setActive(true)
            }

            guard session.isInputAvailable else { throw CaptureError.unavailable }
            #if !targetEnvironment(simulator)
            if let input = try? RemoteAudioInput(sampleRate: session.sampleRate, update: update, failed: failed) {
                remoteInput = input
                pipeline = input.pipeline
                return
            }
            #endif
            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate.isFinite, format.sampleRate >= 8_000, format.channelCount > 0,
                  format.commonFormat == .pcmFormatFloat32 else { throw CaptureError.unavailable }
            let pipeline = CapturePipeline(sampleRate: format.sampleRate, update: update, failed: failed)
            input.installTap(onBus: 0, bufferSize: 256, format: nil) { buffer, _ in
                guard let channel = buffer.floatChannelData?[0] else { return }
                let count = Int(buffer.frameLength)
                let stride = buffer.stride
                if stride == 1 {
                    pipeline.enqueue(Array(UnsafeBufferPointer(start: channel, count: count)))
                } else {
                    pipeline.enqueue((0..<count).map { channel[$0 * stride] })
                }
            }
            hasTap = true
            engine.prepare()
            try engine.start()
            self.pipeline = pipeline
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        remoteInput?.stop()
        remoteInput = nil
        if let engine {
            if hasTap {
                engine.inputNode.removeTap(onBus: 0)
                hasTap = false
            }
            engine.stop()
            self.engine = nil
        }
        pipeline = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

private final class RemoteAudioInput {
    private static let inputBus: AudioUnitElement = 1

    private final class RenderContext {
        let unit: AudioUnit
        let capacity: Int
        let samples: UnsafeMutablePointer<Float>
        let pipeline: CapturePipeline

        init(unit: AudioUnit, capacity: Int, pipeline: CapturePipeline) {
            self.unit = unit
            self.capacity = capacity
            self.pipeline = pipeline
            samples = .allocate(capacity: capacity)
        }

        deinit { samples.deallocate() }
    }

    let pipeline: CapturePipeline
    private var context: RenderContext?

    init(sampleRate: Double, update: @escaping CapturePipeline.Update, failed: @escaping @Sendable (String) -> Void) throws {
        guard sampleRate.isFinite, sampleRate >= 8_000,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw CaptureError.unavailable
        }
        var componentDescription = AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_RemoteIO, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &componentDescription) else { throw CaptureError.unavailable }
        var instance: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &instance))
        guard let unit = instance else { throw CaptureError.unavailable }

        pipeline = CapturePipeline(sampleRate: sampleRate, update: update, failed: failed)
        var initialized = false
        do {
            var enabled: UInt32 = 1
            var disabled: UInt32 = 0
            let flagSize = UInt32(MemoryLayout<UInt32>.size)
            try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input,
                                                Self.inputBus, &enabled, flagSize))
            try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output,
                                                0, &disabled, flagSize))
            var stream = format.streamDescription.pointee
            try Self.check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                                Self.inputBus, &stream, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)))
            var maxFrames: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            try Self.check(AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global,
                                                0, &maxFrames, &size))
            let context = RenderContext(unit: unit, capacity: max(4_096, Int(maxFrames)), pipeline: pipeline)
            self.context = context

            var callback = AURenderCallbackStruct(inputProc: { raw, flags, time, _, frameCount, _ in
                let context = Unmanaged<RenderContext>.fromOpaque(raw).takeUnretainedValue()
                let count = Int(frameCount)
                guard count > 0 else { return noErr }
                guard count <= context.capacity else { return kAudioUnitErr_TooManyFramesToProcess }
                var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1,
                    mDataByteSize: UInt32(count * MemoryLayout<Float>.size), mData: context.samples))
                let status = AudioUnitRender(context.unit, flags, time, 1, frameCount, &buffers)
                if status == noErr {
                    context.pipeline.enqueue(Array(UnsafeBufferPointer(start: context.samples, count: count)))
                }
                return status
            }, inputProcRefCon: Unmanaged.passUnretained(context).toOpaque())
            try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global,
                                                Self.inputBus, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)))
            try Self.check(AudioUnitInitialize(unit))
            initialized = true
            try Self.check(AudioOutputUnitStart(unit))
        } catch {
            if initialized { AudioUnitUninitialize(unit) }
            AudioComponentInstanceDispose(unit)
            context = nil
            throw error
        }
    }

    deinit { stop() }

    func stop() {
        guard let context else { return }
        AudioOutputUnitStop(context.unit)
        AudioUnitUninitialize(context.unit)
        AudioComponentInstanceDispose(context.unit)
        self.context = nil
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

enum ReferenceTone {
    enum Release {
        case keyUp, nextNote

        var stages: [(volume: Float, milliseconds: Int)] {
            switch self {
            case .keyUp: return [(0.24, 110), (0.045, 210), (0, 220)]
            case .nextNote: return [(0.20, 52), (0, 100)]
            }
        }
    }

    static func player(note: Int, a4: Double) throws -> AVAudioPlayer {
        guard let url = Bundle.main.url(forResource: String(note), withExtension: "wav",
                                        subdirectory: "PianoSamples") else {
            throw CaptureError.playback
        }
        if a4 == 440 { return try AVAudioPlayer(contentsOf: url) }

        // Retune the bundled PCM without changing the stereo samples or their attack.
        var data = try Data(contentsOf: url)
        guard data.count >= 44, data[12..<16].elementsEqual("fmt ".utf8),
              (415...466).contains(a4) else { throw CaptureError.playback }
        let (sourceRate, frameSize) = data.withUnsafeBytes { bytes in
            (UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self)),
             UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 32, as: UInt16.self)))
        }
        let rate = UInt32((Double(sourceRate) * a4 / 440).rounded())
        let clock = [rate.littleEndian, (rate * UInt32(frameSize)).littleEndian]
        clock.withUnsafeBytes { data.replaceSubrange(24..<32, with: $0) }
        return try AVAudioPlayer(data: data)
    }
}
