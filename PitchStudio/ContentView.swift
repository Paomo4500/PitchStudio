import AVFoundation
import SwiftUI
import UIKit

struct ContentView: View {
    @State private var studio = Studio()
    @State private var modal: Modal?
    @State private var span = 6.0
    @State private var pitchScale: PitchAxis.Scale = .standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSave = false
    @State private var showDiscard = false
    @State private var recordingTitle = ""
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private enum Modal: String, Identifiable {
        case library, tuning
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 13) {
                header
                    .id(studio.screen == .review)
                    .transition(.opacity)
                PitchMeter(reading: studio.reading, status: meterStatus, statusColor: meterTint, idleText: meterIdleText)
                chartPanel(height: min(530, max(145, proxy.size.height - (studio.screen == .review ? 391 : 365))))
                if let recording = studio.current {
                    reviewControls(recording)
                        .transition(transportTransition)
                } else {
                    liveControls
                        .transition(transportTransition)
                }
            }
            .animation(reduceMotion ? nil : StudioMotion.layout, value: studio.screen == .review)
            .frame(maxWidth: 520)
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.lavender)
        .sheet(item: $modal) { sheet in
            switch sheet {
            case .library: LibrarySheet(studio: studio)
            case .tuning: TuningSheet(studio: studio)
            }
        }
        .alert("保存录音", isPresented: $showSave) {
            TextField("录音名称", text: $recordingTitle)
            Button("取消", role: .cancel) {}
            Button("保存") { studio.save(title: recordingTitle) }
        }
        .confirmationDialog("这段录音尚未保存", isPresented: $showDiscard, titleVisibility: .visible) {
            Button("保存录音") { promptToSave() }
            Button("放弃录音", role: .destructive) { studio.leaveReview() }
            Button("继续回看", role: .cancel) {}
        }
        .alert("需要麦克风权限", isPresented: $studio.permissionDenied) {
            Button("打开设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("在设置中允许「音准」访问麦克风，即可监听和录音。")
        }
        .alert("音频提示", isPresented: Binding(get: { studio.error != nil }, set: { if !$0 { studio.error = nil } })) {
            Button("好") { studio.error = nil }
        } message: {
            Text(studio.error ?? "")
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { studio.setSceneActive(true) }
            else { studio.stopChartMotion() }
            if phase == .inactive, studio.activeTone != nil { studio.stopTone() }
            if phase == .background { studio.setSceneActive(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                studio.suspendAudio()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                (reason == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue && studio.listening) {
                studio.suspendAudio()
            }
        }
    }

    private var transportTransition: AnyTransition {
        reduceMotion ? .identity : .opacity.combined(with: .offset(y: 8))
    }

    private var header: some View {
        HStack(spacing: 11) {
            if studio.screen == .review {
                Button {
                    if studio.current?.isSaved == false { showDiscard = true }
                    else { studio.leaveReview() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(PressFeedback())
                .accessibilityLabel("返回调音")
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(Theme.lavender)
                    .frame(width: 45, height: 45)
                    .background(Theme.lavender.opacity(0.13), in: RoundedRectangle(cornerRadius: 15))
                    .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.lavender.opacity(0.18)) }
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(studio.screen == .review ? "录音回看" : "音准")
                    .font(.system(size: 27, weight: .semibold))
                    .tracking(-0.75)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let item = studio.current {
                    Text(item.details.title)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if studio.screen == .review {
                StatusPill(title: studio.current?.isSaved == true ? "已保存" : "未保存",
                           tint: studio.current?.isSaved == true ? Theme.mint : Theme.secondary)
            } else {
                Button { modal = .tuning } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                        Text(String(format: "A4 %.0f Hz", studio.a4))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 44)
                    .background(Theme.surface, in: Capsule())
                    .overlay { Capsule().strokeBorder(Theme.border) }
                }
                .buttonStyle(PressFeedback())
                .disabled(studio.recording)
                .accessibilityLabel("基准音高")
                .accessibilityValue(String(format: "%.0f 赫兹", studio.a4))
            }
        }
        .frame(height: 52)
    }

    private var meterStatus: String {
        switch studio.screen {
        case .review: return studio.playing ? "回放中" : "录音取样"
        case .live:
            if studio.recording { return "录音中" }
            if studio.activeTone != nil { return "播放标准音" }
            if studio.listeningCursor != nil { return "监听已暂停" }
            return studio.listening ? "监听中" : "监听已关闭"
        }
    }

    private var meterTint: Color {
        if studio.recording { return Theme.red }
        if studio.listening || studio.playing { return Theme.mint }
        return Theme.secondary
    }

    private var meterIdleText: String {
        if studio.timelineCursor != nil { return "此处未检测到音高" }
        if studio.activeTone != nil { return "标准音结束后继续检测" }
        return studio.listening ? "等待单一音高" : "开启麦克风后检测"
    }

    private func chartPanel(height: CGFloat) -> some View {
        let item = studio.current
        let availableSpans = [2.0, 6, 12, 24]
        let chartPoints = item?.details.points ?? studio.points
        let axis = PitchChart.axis(height: height, scale: pitchScale)
        let center = axis.bounded(studio.pitchCenter)
        let toneTuning = item?.details.a4 ?? studio.a4
        let liveTime = studio.liveDisplayTime
        let cursor = studio.timelineCursor
        let focus = chartPoints.sample(at: cursor ?? liveTime)
        let focusTime = focus?.time ?? cursor ?? liveTime
        let focusNote = focus?.frequency.map { PitchReading(frequency: $0, a4: toneTuning).midi }

        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.lavender)
                VStack(alignment: .leading, spacing: 2) {
                    Text("音高轨迹")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    if !studio.recording {
                        Text(studio.activeTone.map { "标准音 \(PitchReading.name($0))" } ?? "按住音名试听")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(studio.activeTone == nil ? Theme.secondary : Theme.lavender)
                            .accessibilityIdentifier("referenceStatus")
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                pitchScaleMenu(height: height, axis: axis, center: center)
                if let cursor {
                    Text(timestamp(cursor, precise: true))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.lavender)
                        .accessibilityIdentifier("reviewTime")
                } else if studio.recording {
                    Text(timestamp(studio.now))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.red)
                }
                Menu {
                    ForEach(availableSpans, id: \.self) { duration in
                        Button {
                            withAnimation(reduceMotion ? nil : StudioMotion.layout) { span = duration }
                        } label: {
                            if duration == span { Label("\(Int(duration)) 秒", systemImage: "checkmark") }
                            else { Text("\(Int(duration)) 秒") }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(Int(span)) 秒")
                            .contentTransition(.numericText(value: span))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 9)
                    .frame(height: 32)
                    .background(Theme.inset, in: Capsule())
                }
                .accessibilityLabel("轨迹时间范围")
                .accessibilityValue("\(Int(span)) 秒")
            }
            .frame(height: 39)
            .padding(.horizontal, 3)

            ZStack {
                RoundedRectangle(cornerRadius: 15)
                    .fill(Theme.inset)
                    .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.border) }
                PitchChart(points: chartPoints,
                           center: center,
                           visibleNoteCount: Double(axis.rowCount),
                           a4: studio.displayA4,
                           end: liveTime,
                           capturing: studio.listening || studio.recording,
                           span: span,
                           targetSpan: span,
                           cursor: cursor,
                           duration: studio.timelineDuration,
                           onDrag: handleChartDrag,
                           activeNote: studio.activeTone,
                           focusNote: studio.activeTone == nil || cursor != nil ? focusNote : nil,
                           focusTime: focusTime,
                           keysEnabled: !studio.recording && !studio.starting,
                           pressNote: { studio.playTone($0, tuning: toneTuning, sustained: true) },
                           releaseNote: { studio.stopTone() },
                           previewNote: { studio.playTone($0, tuning: toneTuning) })
                if chartPoints.isEmpty, studio.listening {
                    Text("唱一个音或演奏一个音")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Theme.surface, in: Capsule())
                        .overlay { Capsule().strokeBorder(Theme.border) }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : StudioMotion.fade, value: chartPoints.isEmpty)
            .frame(height: height)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .modifier(Panel())
        .onChange(of: axis.halfRange, initial: true) { _, _ in studio.setPitchRange(axis) }
    }

    private func handleChartDrag(_ gesture: PitchChart.ChartGesture) {
        switch gesture {
        case .began: studio.beginChartDrag()
        case .moved(let axis, let value): studio.moveChartDrag(on: axis, to: value)
        case .ended(let axis, let value, let velocity, let limit):
            studio.endChartDrag(on: axis, at: value, velocity: velocity, limit: limit)
        case .tapped(let time): studio.tapTimeline(at: time)
        case .seek(let time): studio.seekTimeline(to: time)
        case .cancelled: studio.stopChartMotion()
        }
    }

    private func pitchScaleMenu(height: Double, axis: PitchAxis, center: Double) -> some View {
        let rows = axis.visibleRows(center: center)
        return Menu {
            ForEach(PitchAxis.Scale.allCases, id: \.self) { scale in
                let count = PitchChart.axis(height: height, scale: scale).rowCount
                let title = "\(scale.rawValue) · \(count) 音"
                Button {
                    let nextAxis = PitchChart.axis(height: height, scale: scale)
                    withAnimation(reduceMotion ? nil : StudioMotion.layout) {
                        pitchScale = scale
                        studio.setPitchRange(nextAxis)
                    }
                } label: {
                    if scale == pitchScale { Label(title, systemImage: "checkmark") }
                    else { Text(title) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.up.and.down").font(.system(size: 10, weight: .semibold))
                Text("\(axis.rowCount)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .contentTransition(.numericText(value: Double(axis.rowCount)))
            }
            .foregroundStyle(Theme.lavender)
            .padding(.horizontal, 7)
            .frame(height: 34)
            .background(Theme.inset, in: Capsule())
        }
        .accessibilityLabel("纵轴音域")
        .accessibilityValue("\(pitchScale.rawValue) · \(axis.rowCount) 音 · \(PitchReading.name(rows.lowerBound)) 至 \(PitchReading.name(rows.upperBound))")
        .accessibilityIdentifier("pitchAxisZoom")
        .accessibilityAction(named: Text("显示更高音域")) { studio.stepPitchAxis(by: 1) }
        .accessibilityAction(named: Text("显示更低音域")) { studio.stepPitchAxis(by: -1) }
    }

    private var liveControls: some View {
        HStack(spacing: 9) {
            Button { studio.toggleListening() } label: {
                Label(studio.listening ? "暂停监听" : "开始监听", systemImage: studio.listening ? "mic.slash" : "mic.fill")
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : StudioMotion.fade, value: studio.listening)
            }
            .buttonStyle(TransportStyle(foreground: studio.listening ? Theme.text : Theme.background,
                                        background: studio.listening ? Theme.surface : Theme.lavender,
                                        bordered: studio.listening, height: 51))
            .disabled(studio.starting || studio.recording)
            .opacity(studio.recording ? 0.55 : 1)
            .accessibilityIdentifier("listenButton")

            Button { studio.toggleRecording() } label: {
                Label(studio.recording ? "结束录音" : "录音",
                      systemImage: studio.recording ? "stop.fill" : "record.circle")
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : StudioMotion.fade, value: studio.recording)
            }
            .buttonStyle(TransportStyle(foreground: studio.recording ? Theme.background : Theme.red,
                                        background: studio.recording ? Theme.red : Theme.surface,
                                        bordered: !studio.recording, height: 51))
            .disabled(studio.starting)
            .accessibilityIdentifier("recordButton")

            if studio.listeningCursor != nil {
                Button { studio.clearPausedListening() } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .medium))
                }
                .buttonStyle(TransportStyle(foreground: Theme.red, background: Theme.surface,
                                            bordered: true, height: 51))
                .frame(width: 51)
                .disabled(studio.starting)
                .accessibilityLabel("清空这段监听")
                .accessibilityIdentifier("clearListeningButton")
                .transition(transportTransition)
            }

            Button { modal = .library } label: {
                Image(systemName: "tray")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.lavender)
                    .frame(width: 51, height: 51)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border) }
            }
            .buttonStyle(PressFeedback())
            .disabled(studio.recording)
            .opacity(studio.recording ? 0.55 : 1)
            .accessibilityLabel("录音库")
            .accessibilityIdentifier("libraryButton")
        }
        .animation(reduceMotion ? nil : StudioMotion.layout, value: studio.listeningCursor != nil)
    }

    private func reviewControls(_ item: Recording) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Text(timestamp(studio.cursor))
                Slider(value: Binding(get: { studio.cursor }, set: { studio.scrub(to: $0) }),
                       in: 0...max(0.001, item.details.duration),
                       onEditingChanged: { if $0 { studio.pausePlayback() } })
                    .accessibilityLabel("录音进度")
                Text(timestamp(item.details.duration))
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 4)

            HStack(spacing: 9) {
                Button {
                    studio.pausePlayback()
                    studio.scrub(to: 0)
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 45, height: 48)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border) }
                }
                .buttonStyle(PressFeedback())
                .accessibilityLabel("回到开头")

                Button { studio.togglePlayback() } label: {
                    Label(studio.playing ? "暂停" : "播放录音", systemImage: studio.playing ? "pause.fill" : "play.fill")
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : StudioMotion.fade, value: studio.playing)
                }
                .buttonStyle(TransportStyle(foreground: Theme.text, background: Theme.surface, bordered: true))
                .accessibilityIdentifier("playRecordingButton")

                if item.isSaved {
                    Button { modal = .library } label: { Label("录音库", systemImage: "tray") }
                        .buttonStyle(TransportStyle(foreground: Theme.lavender, background: Theme.surface, bordered: true))
                        .accessibilityIdentifier("libraryButton")
                } else {
                    Button { promptToSave() } label: { Label("保存", systemImage: "arrow.down.to.line") }
                        .buttonStyle(TransportStyle(foreground: Theme.background, background: Theme.lavender))
                        .accessibilityIdentifier("saveRecordingButton")
                }
            }
            .animation(reduceMotion ? nil : StudioMotion.fade, value: item.isSaved)
        }
    }

    private func promptToSave() {
        recordingTitle = studio.current?.details.title ?? ""
        showSave = true
    }
}
