import AVFoundation
import Observation
import UIKit

@MainActor
@Observable
final class Studio {
    enum Screen { case live, review }

    var screen: Screen = .live
    var a4: Double {
        didSet { UserDefaults.standard.set(a4, forKey: "concertPitch") }
    }
    private(set) var listening = false
    private(set) var starting = false
    private(set) var takeID: UUID?
    private(set) var points: [PitchPoint] = []
    private(set) var now = 0.0
    private(set) var liveDisplayTime = 0.0
    private(set) var activeTone: Int?
    private(set) var current: Recording?
    private(set) var library: [Recording] = []
    private(set) var playing = false
    private(set) var cursor = 0.0
    private(set) var listeningCursor: Double?
    private(set) var pitchCenter = 69.0
    var error: String?
    var permissionDenied = false

    @ObservationIgnored private let audio = AudioCapture()
    @ObservationIgnored private let store = RecordingStore()
    @ObservationIgnored private var currentCapture: UUID?
    @ObservationIgnored private var timelineDisplay: CADisplayLink?
    @ObservationIgnored private var liveClock = LivePitchClock()
    @ObservationIgnored private var pitchBounds = PitchAxis(plotHeight: 420, scale: .standard).centerBounds
    @ObservationIgnored private var draggingChart = false
    @ObservationIgnored private var pendingChartPosition: (axis: ChartScrollAxis, value: Double)?
    @ObservationIgnored private var chartGlide: (axis: ChartScrollAxis, motion: ChartGlide)?
    @ObservationIgnored private var grabbedGlidingChart = false
    @ObservationIgnored private var pendingPoints: [PitchPoint] = []
    @ObservationIgnored private var tonePlayer: AVAudioPlayer?
    @ObservationIgnored private var toneTask: Task<Void, Never>?
    @ObservationIgnored private var releasingTones: [UUID: AVAudioPlayer] = [:]
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var outputPrepared = false

    init() {
        let stored = UserDefaults.standard.double(forKey: "concertPitch")
        a4 = (415...466).contains(stored) ? stored : 440
    }

    var recording: Bool { takeID != nil }
    var timelineCursor: Double? { current == nil ? listeningCursor : cursor }
    var timelineDuration: Double? { current?.details.duration ?? (listeningCursor == nil ? nil : now) }

    var reading: PitchReading? {
        switch screen {
        case .live:
            guard activeTone == nil else { return nil }
            let sample = listening ? points.last : listeningCursor.flatMap { points.sample(at: $0) }
            guard let frequency = sample?.frequency else { return nil }
            return PitchReading(frequency: frequency, a4: a4)
        case .review:
            return current?.details.reading(at: cursor)
        }
    }

    var displayA4: Double {
        switch screen {
        case .live: return a4
        case .review: return current?.details.a4 ?? a4
        }
    }

    func refreshLibrary() {
        do { library = try store.load() }
        catch { self.error = "无法读取录音。\n\(error.localizedDescription)" }
    }

    func toggleListening() {
        if listening {
            if !recording { stopListening(keepTrace: true) }
        } else {
            begin(record: false)
        }
    }

    func toggleRecording() {
        if recording {
            finishRecording()
        } else {
            begin(record: true)
        }
    }

    func clearPausedListening() {
        guard screen == .live, listeningCursor != nil, !starting else { return }
        clearLive()
    }

    private func begin(record: Bool) {
        guard !starting, current == nil else { return }
        if listening {
            if record { startTake() }
            return
        }

        starting = true
        Task { [self] in
            defer { starting = false }
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard allowed else {
                permissionDenied = true
                return
            }
            guard active else { return }
            stopAllTones()
            closePlayer()
            do {
                outputPrepared = false
                let capture = UUID()
                try await audio.start { [weak self] batch, take in
                    Task { @MainActor in
                        guard let self, self.currentCapture == capture, take == self.takeID else { return }
                        self.pendingPoints.append(contentsOf: batch)
                    }
                } failed: { [weak self] message in
                    Task { @MainActor in
                        guard let self, self.currentCapture == capture else { return }
                        self.finishRecording()
                        self.error = "写入录音时出错。\n\(message)"
                    }
                }
                guard active else {
                    audio.stop()
                    return
                }
                currentCapture = capture
                listening = true
                screen = .live
                clearLive()
                startTimelineDisplay()
                if record { startTake() }
            } catch {
                self.error = "无法打开麦克风。\n\(error.localizedDescription)"
            }
        }
    }

    private func startTake() {
        guard let pipeline = audio.pipeline else { return }
        stopAllTones()
        do {
            let folder = try store.makeDraft()
            do {
                takeID = try pipeline.startTake(in: folder)
                clearLive()
            } catch {
                store.removeDraft(folder)
                throw error
            }
        } catch {
            self.error = "无法开始录音。\n\(error.localizedDescription)"
        }
    }

    private func startTimelineDisplay() {
        guard timelineDisplay == nil else { return }
        let display = CADisplayLink(target: TimelineDisplayTarget(studio: self), selector: #selector(TimelineDisplayTarget.tick))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        display.add(to: .main, forMode: .common)
        timelineDisplay = display
    }

    private func stopTimelineDisplayIfIdle() {
        guard !listening, !playing, !draggingChart, chartGlide == nil else { return }
        timelineDisplay?.invalidate()
        timelineDisplay = nil
    }

    fileprivate func updateTimeline(at frame: Double) {
        if listening {
            presentPendingPitch()
            if !points.isEmpty {
                liveClock.advance(to: now, frame: frame)
                if liveClock.time != liveDisplayTime { liveDisplayTime = liveClock.time }
            }
        }
        if playing, let player {
            if player.isPlaying {
                cursor = player.currentTime
            } else {
                cursor = current?.details.duration ?? 0
                pausePlayback()
            }
        }
        if let pendingChartPosition {
            self.pendingChartPosition = nil
            setChartPosition(pendingChartPosition.value, on: pendingChartPosition.axis)
        } else if let chartGlide {
            if let bounds = chartBounds(for: chartGlide.axis) {
                let position = chartGlide.motion.position(at: frame, in: bounds)
                setChartPosition(position.value, on: chartGlide.axis)
                if position.finished { stopChartMotion() }
            } else {
                stopChartMotion()
            }
        }
        stopTimelineDisplayIfIdle()
    }

    private func presentPendingPitch() {
        guard let last = pendingPoints.last else { return }
        points.append(contentsOf: pendingPoints)
        pendingPoints.removeAll(keepingCapacity: true)
        now = last.time
        if let first = points.first, now - first.time > 25 {
            points.removeFirst(points.firstIndex(atOrAfter: now - 25))
        }
    }

    private func clearLive() {
        stopChartMotion()
        pendingPoints.removeAll(keepingCapacity: true)
        points = []
        now = 0
        liveClock = LivePitchClock()
        liveDisplayTime = 0
        listeningCursor = nil
    }

    private func stopListening(keepTrace: Bool) {
        stopAllTones()
        let pipeline = audio.pipeline
        currentCapture = nil
        listening = false
        audio.stop()
        outputPrepared = false
        clearLive()
        if keepTrace, let pipeline {
            points = pipeline.finishListening()
            if let last = points.last {
                now = last.time
                listeningCursor = now
            }
        }
    }

    private func finishRecording() {
        guard recording else { return }
        let item = audio.pipeline?.finishTake(a4: a4)
        takeID = nil
        stopListening(keepTrace: false)
        if let item {
            open(item)
        } else {
            error = CaptureError.empty.localizedDescription
        }
    }

    func setSceneActive(_ active: Bool) {
        self.active = active
        if !active { suspendAudio() }
    }

    func suspendAudio() {
        if recording {
            finishRecording()
        } else if listening {
            stopListening(keepTrace: true)
        }
        stopAllTones()
        stopChartMotion()
        pausePlayback()
        outputPrepared = false
    }

    func open(_ item: Recording) {
        guard !recording, current?.isSaved != false else { return }
        if listening { stopListening(keepTrace: true) }
        stopTone()
        stopChartMotion()
        closePlayer()
        var item = item
        item.details.stabilizeLegacyCurve()
        current = item
        cursor = item.details.duration
        screen = .review
    }

    func leaveReview() {
        stopChartMotion()
        closePlayer()
        stopTone()
        if let item = current, !item.isSaved {
            store.removeDraft(item.folder)
        }
        current = nil
        screen = .live
    }

    func save(title: String) {
        guard let draft = current, !draft.isSaved else { return }
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let wasPlaying = playing
        pausePlayback()
        player = nil
        do {
            current = try store.save(draft, title: cleaned.isEmpty ? draft.details.title : cleaned)
            refreshLibrary()
            if wasPlaying { startPlayback() }
        } catch {
            self.error = "无法保存录音。\n\(error.localizedDescription)"
        }
    }

    func delete(_ item: Recording) {
        do {
            if current?.details.id == item.details.id { closePlayer() }
            try store.delete(item)
            if current?.details.id == item.details.id { leaveReview() }
            refreshLibrary()
        } catch {
            self.error = "无法删除录音。\n\(error.localizedDescription)"
        }
    }

    func scrub(to time: Double) {
        stopChartMotion()
        setTimelinePosition(time)
    }

    private func setTimelinePosition(_ time: Double) {
        guard let item = current else {
            if let listeningCursor {
                let position = min(max(0, time), now)
                if position != listeningCursor { self.listeningCursor = position }
            }
            return
        }
        let position = min(max(0, time), item.details.duration)
        guard cursor != position else { return }
        cursor = position
        if playing { player?.currentTime = cursor }
    }

    func setPitchRange(_ axis: PitchAxis) {
        stopChartMotion()
        pitchBounds = axis.centerBounds
        setChartPosition(pitchCenter, on: .pitch)
    }

    func stepPitchAxis(by notes: Double) {
        stopChartMotion()
        setChartPosition(pitchCenter + notes, on: .pitch)
    }

    func beginChartDrag() {
        let wasGliding = chartGlide != nil
        stopChartMotion()
        grabbedGlidingChart = wasGliding
        draggingChart = true
    }

    func moveChartDrag(on axis: ChartScrollAxis, to value: Double) {
        guard draggingChart else { return }
        if axis == .time, playing { pausePlayback() }
        pendingChartPosition = (axis, value)
        startTimelineDisplay()
    }

    func tapTimeline(at time: Double) {
        guard draggingChart else { return }
        let shouldSeek = !grabbedGlidingChart
        stopChartMotion()
        if shouldSeek { seekTimeline(to: time) }
    }

    func seekTimeline(to time: Double) {
        pausePlayback()
        scrub(to: time)
    }

    func endChartDrag(on axis: ChartScrollAxis, at value: Double, velocity: Double, limit: Double) {
        guard draggingChart else { return }
        if axis == .time, playing { pausePlayback() }
        setChartPosition(value, on: axis)
        stopChartMotion()
        guard velocity != 0, let bounds = chartBounds(for: axis),
              let origin = axis == .pitch ? pitchCenter : timelineCursor else { return }
        let now = CACurrentMediaTime()
        let glide = ChartGlide(origin: origin, velocity: velocity, limit: limit, started: now)
        guard !glide.position(at: now, in: bounds).finished else { return }
        chartGlide = (axis, glide)
        startTimelineDisplay()
    }

    private func chartBounds(for axis: ChartScrollAxis) -> ClosedRange<Double>? {
        switch axis {
        case .pitch: return pitchBounds
        case .time: return timelineDuration.map { 0...$0 }
        }
    }

    private func setChartPosition(_ value: Double, on axis: ChartScrollAxis) {
        switch axis {
        case .time: setTimelinePosition(value)
        case .pitch:
            let center = min(max(pitchBounds.lowerBound, value), pitchBounds.upperBound)
            if center != pitchCenter { pitchCenter = center }
        }
    }

    func stopChartMotion() {
        draggingChart = false
        pendingChartPosition = nil
        chartGlide = nil
        grabbedGlidingChart = false
        stopTimelineDisplayIfIdle()
    }

    func togglePlayback() {
        if playing {
            pausePlayback()
        } else {
            startPlayback()
        }
    }

    private func startPlayback() {
        guard let item = current else { return }
        stopChartMotion()
        stopAllTones()
        do {
            try prepareOutput()
            let audioPlayer = try player ?? AVAudioPlayer(contentsOf: item.audioURL)
            player = audioPlayer
            if cursor >= item.details.duration - 0.05 { cursor = 0 }
            audioPlayer.currentTime = cursor
            guard audioPlayer.play() else { throw CaptureError.playback }
            playing = true
            startTimelineDisplay()
        } catch {
            closePlayer()
            outputPrepared = false
            self.error = "无法播放录音。\n\(error.localizedDescription)"
        }
    }

    func pausePlayback() {
        if playing { player?.pause() }
        playing = false
        stopTimelineDisplayIfIdle()
    }

    private func closePlayer() {
        pausePlayback()
        player = nil
    }

    func playTone(_ midi: Int, tuning: Double, sustained: Bool = false) {
        guard active, !recording, !starting else { return }
        pausePlayback()
        releaseTone(.nextNote)

        do {
            if !listening { try prepareOutput() }
            let tone = try ReferenceTone.player(note: midi, a4: tuning)
            guard tone.prepareToPlay() else { throw CaptureError.playback }
            audio.pipeline?.setReferencePlaying(true)
            tonePlayer = tone
            guard tone.play() else { throw CaptureError.playback }
            let duration = sustained ? tone.duration : min(1.8, tone.duration)
            toneTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                if !Task.isCancelled { self?.stopTone() }
            }
            activeTone = midi
        } catch {
            stopTone()
            outputPrepared = false
            self.error = "无法播放标准音。\n\(error.localizedDescription)"
        }
    }

    private func detachTone() -> AVAudioPlayer? {
        toneTask?.cancel()
        toneTask = nil
        defer {
            tonePlayer = nil
            activeTone = nil
        }
        return tonePlayer
    }

    private func releaseTone(_ release: ReferenceTone.Release) {
        guard let tone = detachTone(), tone.isPlaying else {
            resumePitchAnalysisIfQuiet()
            return
        }
        let id = UUID()
        releasingTones[id] = tone
        Task { [weak self, weak tone] in
            for stage in release.stages {
                guard self?.releasingTones[id] != nil, let tone, tone.isPlaying else { break }
                tone.setVolume(stage.volume, fadeDuration: Double(stage.milliseconds) / 1_000)
                try? await Task.sleep(for: .milliseconds(stage.milliseconds))
            }
            self?.releasingTones.removeValue(forKey: id)?.stop()
            self?.resumePitchAnalysisIfQuiet()
        }
    }

    func stopTone() {
        releaseTone(.keyUp)
    }

    private func stopAllTones() {
        detachTone()?.stop()
        for tone in releasingTones.values { tone.stop() }
        releasingTones.removeAll()
        resumePitchAnalysisIfQuiet()
    }

    private func resumePitchAnalysisIfQuiet() {
        guard tonePlayer == nil, releasingTones.isEmpty else { return }
        audio.pipeline?.setReferencePlaying(false)
    }

    private func prepareOutput() throws {
        guard !outputPrepared else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
        outputPrepared = true
    }
}


@MainActor
private final class TimelineDisplayTarget: NSObject {
    private weak var studio: Studio?

    init(studio: Studio) { self.studio = studio }

    @objc func tick(_ link: CADisplayLink) {
        guard let studio else {
            link.invalidate()
            return
        }
        studio.updateTimeline(at: link.targetTimestamp)
    }
}
