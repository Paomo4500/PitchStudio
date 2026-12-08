import SwiftUI
import UIKit

struct PitchChart: View, Animatable {
    enum ChartGesture {
        case began
        case moved(ChartScrollAxis, Double)
        case ended(ChartScrollAxis, Double, velocity: Double, limit: Double)
        case tapped(Double)
        case seek(Double)
        case cancelled
    }

    private struct Drag {
        let time: Double?
        let pitch: Double
        var axis: ChartScrollAxis?

        func direction(for translation: CGSize) -> ChartScrollAxis? {
            if let axis { return axis }
            let x = abs(translation.width)
            let y = abs(translation.height)
            guard max(x, y) > 4 else { return nil }
            return x > y ? (time == nil ? nil : .time) : .pitch
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let points: [PitchPoint]
    var center: Double
    var visibleNoteCount: Double
    let a4: Double
    var end: Double
    let capturing: Bool
    var span: Double
    let targetSpan: Double
    var cursor: Double?
    var duration: Double?
    let onDrag: (ChartGesture) -> Void
    let activeNote: Int?
    let focusNote: Int?
    let focusTime: Double
    let keysEnabled: Bool
    let pressNote: (Int) -> Void
    let releaseNote: () -> Void
    let previewNote: (Int) -> Void

    @State private var drag: Drag?
    @GestureState private var touchingChart = false
    @State private var heldNote: Int?

    private let gutter: Double = 54
    private let trailing: Double = 11
    private static let top: Double = 8
    private static let bottom: Double = 25
    private static let scrubGain = 0.96

    static func axis(height: Double, scale: PitchAxis.Scale) -> PitchAxis {
        PitchAxis(plotHeight: max(1, height - top - bottom), scale: scale)
    }

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(center, AnimatablePair(visibleNoteCount, span)) }
        set {
            center = newValue.first
            visibleNoteCount = newValue.second.first
            span = newValue.second.second
        }
    }

    private var visibleStart: Double { (cursor ?? end) - span / 2 }

    var body: some View {
        GeometryReader { proxy in
            let plotWidth = max(1, proxy.size.width - gutter - trailing)
            let plotHeight = max(1, proxy.size.height - Self.top - Self.bottom)
            let halfRange = (visibleNoteCount - 1) / 2
            let lowest = Double(PitchAxis.notes.lowerBound)
            let highest = Double(PitchAxis.notes.upperBound)
            let middle = min(max(center, lowest + halfRange), highest - halfRange)
            let lower = max(PitchAxis.notes.lowerBound, Int(floor(middle - halfRange)))
            let upper = min(PitchAxis.notes.upperBound, Int(ceil(middle + halfRange)))
            let rows = lower...upper
            let rowHeight = plotHeight / visibleNoteCount
            let plot = CGRect(x: gutter, y: Self.top, width: plotWidth, height: plotHeight)

            PitchGrid(plot: plot, rows: rows, middle: middle, rowHeight: rowHeight, activeNote: activeNote)
                .equatable()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            Canvas { context, _ in
                let start = visibleStart
                let stop = start + span
                let pointsPerSecond = plot.width / span

                func x(_ time: Double) -> Double { plot.minX + (time - start) * pointsPerSecond }
                func y(_ pitch: Double) -> Double { plot.midY + (middle - pitch) * rowHeight }

                let tick = targetSpan <= 2 ? 0.5 : (targetSpan <= 6 ? 1 : (targetSpan <= 12 ? 2 : 4))
                let axisSteps = Int((span / tick).rounded(.up)) + 1
                let firstTick = max(0, ceil(start / tick) * tick)
                for index in 0...axisSteps {
                    let currentTick = firstTick + Double(index) * tick
                    guard currentTick < stop - 0.02, currentTick <= (duration ?? .infinity) else { break }
                    let tickX = x(currentTick)
                    var grid = Path()
                    grid.move(to: CGPoint(x: tickX, y: plot.minY))
                    grid.addLine(to: CGPoint(x: tickX, y: plot.maxY))
                    context.stroke(grid, with: .color(Theme.pitchGridLine.opacity(0.8)), lineWidth: 1)
                    if currentTick - start < tick * 0.74, currentTick != 0 { continue }
                    let label = Text(axisLabel(currentTick, fractional: tick < 1))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.tertiary)
                    context.draw(label, at: CGPoint(x: tickX + 2, y: plot.maxY + 13), anchor: .leading)
                }

                var graph = context
                graph.clip(to: Path(plot))
                let lower = points.firstIndex(atOrAfter: start - 0.14)
                let upper = points.firstIndex(atOrAfter: stop + 0.14)
                var path = Path()
                var prior: (time: Double, position: Double)?
                var lastPosition: CGPoint?
                var lastTime: Double?
                var cursorPosition: CGPoint?
                var region: (note: Int, start: Double, end: Double)?
                let sampleGap = 0.15
                let latestTime = min(stop, duration ?? end)

                func drawRegion() {
                    guard let region, rows.contains(region.note) else { return }
                    let from = max(start, region.start)
                    let to = min(latestTime, region.end)
                    guard from < to else { return }
                    let inset = min(2, rowHeight * 0.10)
                    let rect = CGRect(x: x(from), y: y(Double(region.note)) - rowHeight / 2 + inset,
                                      width: x(to) - x(from), height: rowHeight - inset * 2)
                    let cell = Path(roundedRect: rect, cornerRadius: min(4, rowHeight / 5))
                    let focused = region.note == focusNote && (region.start...region.end).contains(focusTime)
                    graph.fill(cell, with: .color(Theme.lavender.opacity(focused ? 0.37 : 0.21)))
                    if focused {
                        graph.stroke(cell, with: .color(Theme.lavender.opacity(0.52)), lineWidth: 0.8)
                    }
                }

                for index in lower..<upper {
                    let point = points[index]
                    guard let frequency = point.frequency else {
                        drawRegion()
                        region = nil
                        prior = nil
                        continue
                    }
                    let position = PitchReading.position(for: frequency, a4: a4)
                    let note = Int(position.rounded())
                    let coordinate = CGPoint(x: x(point.time), y: y(position))

                    // Adjacent samples share a boundary halfway between their timestamps.
                    let previous = index > points.startIndex ? points[index - 1].time : point.time - 0.02
                    let next = index + 1 < points.endIndex ? points[index + 1].time : point.time + 0.02
                    let from = point.time - previous < sampleGap ? (previous + point.time) / 2 : point.time - 0.01
                    let to = next - point.time < sampleGap ? (point.time + next) / 2 : point.time + 0.01
                    if let current = region, current.note == note, from <= current.end {
                        region?.end = to
                    } else {
                        drawRegion()
                        region = (note, from, to)
                    }

                    if let prior, point.time - prior.time < sampleGap,
                       abs(position - prior.position) < 1.65 {
                        path.addLine(to: coordinate)
                    } else {
                        path.move(to: coordinate)
                        path.addLine(to: CGPoint(x: coordinate.x + 0.25, y: coordinate.y))
                    }
                    prior = (point.time, position)
                    if plot.contains(coordinate), !capturing || point.time <= end {
                        lastPosition = coordinate
                        lastTime = point.time
                        if cursor != nil, point.time == focusTime {
                            cursorPosition = coordinate
                        }
                    }
                }
                drawRegion()

                if capturing {
                    var currentTimeLine = Path()
                    currentTimeLine.move(to: CGPoint(x: plot.midX, y: plot.minY))
                    currentTimeLine.addLine(to: CGPoint(x: plot.midX, y: plot.maxY))
                    graph.stroke(currentTimeLine, with: .color(Theme.lavender.opacity(0.35)), lineWidth: 1)
                }
                var trace = graph
                if capturing {
                    trace.clip(to: Path(CGRect(x: plot.minX, y: plot.minY, width: plot.width / 2 + 0.5, height: plot.height)))
                }
                trace.stroke(path, with: .color(Theme.lavender),
                             style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))

                if cursor != nil {
                    let cursorX = plot.midX
                    var playhead = Path()
                    playhead.move(to: CGPoint(x: cursorX, y: plot.minY))
                    playhead.addLine(to: CGPoint(x: cursorX, y: plot.maxY))
                    graph.stroke(playhead, with: .color(Theme.text.opacity(0.85)), lineWidth: 1)
                    let topMarker = CGRect(x: cursorX - 3, y: plot.minY, width: 6, height: 5)
                    graph.fill(Path(roundedRect: topMarker, cornerRadius: 1.5), with: .color(Theme.text))
                    if let cursorPosition {
                        let marker = CGRect(x: cursorPosition.x - 2, y: cursorPosition.y - 2, width: 4, height: 4)
                        graph.fill(Path(ellipseIn: marker), with: .color(Theme.text))
                    }
                } else if let lastPosition, let lastTime, end - lastTime < 0.12 {
                    let dot = CGRect(x: lastPosition.x - 2, y: lastPosition.y - 2, width: 4, height: 4)
                    context.fill(Path(ellipseIn: dot), with: .color(Theme.lavender))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            Rectangle().fill(.clear)
                .contentShape(Rectangle())
                .highPriorityGesture(chartDrag(plotWidth: plotWidth, rowHeight: rowHeight))
                .frame(width: plotWidth, height: plotHeight)
                .position(x: plot.midX, y: plot.midY)
                .accessibilityLabel("音高轨迹")
                .accessibilityValue(cursor.map { timestamp($0, precise: true) } ?? "")
                .accessibilityAdjustableAction { direction in
                    guard let cursor, direction == .increment || direction == .decrement else { return }
                    onDrag(.seek(cursor + (direction == .increment ? 0.25 : -0.25)))
                }
                .accessibilityIdentifier("pitchTimeline")
                .accessibilityHidden(cursor == nil)

            noteKeys(rows: rows, middle: middle, rowHeight: rowHeight, height: plotHeight)
                .frame(width: gutter - 8, height: plotHeight)
                .position(x: gutter / 2, y: Self.top + plotHeight / 2)
        }
        .onChange(of: touchingChart) { _, touching in
            if !touching, drag != nil {
                drag = nil
                onDrag(.cancelled)
            }
        }
        .onChange(of: keysEnabled) { _, enabled in
            if !enabled { finishPlayingKey() }
        }
        .onDisappear { finishPlayingKey() }
    }

    private func noteKeys(rows: ClosedRange<Int>, middle: Double, rowHeight: Double, height: Double) -> some View {
        ZStack {
            ForEach(rows.reversed(), id: \.self) { note in
                let sounding = note == activeNote
                let focused = note == focusNote && activeNote == nil
                let accidental = Self.isAccidental(note)
                let y = height / 2 + (middle - Double(note)) * rowHeight
                let keyColor = sounding || (focused && !accidental) ? Theme.selectedKey :
                    accidental ? Theme.accidentalKey : Theme.naturalKey
                let labelColor = sounding || !accidental ? Theme.inset : focused ? Theme.lavender : Theme.text
                Text(PitchReading.name(note))
                    .font(.system(size: min(11, rowHeight * 0.66), weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(labelColor)
                    .frame(width: gutter - 8, height: rowHeight)
                    .background {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(keyColor)
                            .overlay {
                                if focused && accidental {
                                    RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.lavender, lineWidth: 1)
                                }
                            }
                            .padding(.vertical, 1)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: sounding)
                    }
                    .position(x: (gutter - 8) / 2, y: y)
                    .accessibilityAddTraits(keysEnabled ? .isButton : [])
                    .accessibilityIdentifier("referenceKey-\(note)")
                    .accessibilityValue(focused ? "当前音高" : "")
                    .accessibilityHidden(y < 0 || y > height)
                    .accessibilityAction {
                        if keysEnabled { previewNote(note) }
                    }
            }
        }
        .frame(width: gutter - 8, height: height)
        .clipped()
        .opacity(keysEnabled ? 1 : 0.65)
        .overlay {
            if keysEnabled {
                ChartContact { location in
                    guard let location, (0...(gutter - 8)).contains(location.x), (0..<height).contains(location.y) else {
                        finishPlayingKey()
                        return
                    }
                    let note = Int((middle + (height / 2 - location.y) / rowHeight).rounded())
                    guard PitchAxis.notes.contains(note), note != heldNote else { return }
                    heldNote = note
                    pressNote(note)
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func finishPlayingKey() {
        guard heldNote != nil else { return }
        heldNote = nil
        releaseNote()
    }

    private func axisLabel(_ time: Double, fractional: Bool) -> String {
        if time >= 60 {
            let label = timestamp(time, precise: fractional)
            return fractional ? String(label.dropLast()) : label
        }
        return time.formatted(.number.precision(.fractionLength(fractional ? 1 : 0))) + "秒"
    }

    private func chartDrag(plotWidth: Double, rowHeight: Double) -> some Gesture {
        let timePerPoint = -span * Self.scrubGain / plotWidth
        let pitchPerPoint = 1 / rowHeight
        return DragGesture(minimumDistance: 0)
            .updating($touchingChart) { _, touching, _ in touching = true }
            .onChanged { value in
                if drag == nil {
                    drag = Drag(time: cursor, pitch: center)
                    onDrag(.began)
                }
                guard var current = drag, let axis = current.direction(for: value.translation) else { return }
                if current.axis == nil {
                    current.axis = axis
                    drag = current
                }
                let position = dragPosition(current, on: axis, translation: value.translation,
                                            timePerPoint: timePerPoint, pitchPerPoint: pitchPerPoint)
                onDrag(.moved(axis, position))
            }
            .onEnded { value in
                defer { drag = nil }
                guard let drag else { return }
                if let axis = drag.direction(for: value.translation) {
                    let position = dragPosition(drag, on: axis, translation: value.translation,
                                                timePerPoint: timePerPoint, pitchPerPoint: pitchPerPoint)
                    let pointsPerSecond = releaseVelocity(value, on: axis)
                    let velocity = pointsPerSecond * (axis == .time ? timePerPoint : pitchPerPoint)
                    let limit = 0.72 * (axis == .time ? span : visibleNoteCount)
                    onDrag(.ended(axis, position, velocity: velocity, limit: limit))
                } else if let time = drag.time, abs(value.translation.width) <= 4, abs(value.translation.height) <= 4 {
                    let offset = min(max(0, value.location.x), plotWidth) / plotWidth - 0.5
                    onDrag(.tapped(time + span * offset))
                } else {
                    onDrag(.cancelled)
                }
            }
    }

    private func dragPosition(_ drag: Drag, on axis: ChartScrollAxis, translation: CGSize,
                              timePerPoint: Double, pitchPerPoint: Double) -> Double {
        let distance = axis == .time ? translation.width : translation.height
        let travel = max(0, abs(distance) - 4) * (distance < 0 ? -1 : 1)
        switch axis {
        case .time: return (drag.time ?? 0) + travel * timePerPoint
        case .pitch: return drag.pitch + travel * pitchPerPoint
        }
    }

    private func releaseVelocity(_ value: DragGesture.Value, on axis: ChartScrollAxis) -> Double {
        let dx = value.predictedEndTranslation.width - value.translation.width
        let dy = value.predictedEndTranslation.height - value.translation.height
        let projection = axis == .time ? dx : dy
        let cross = axis == .time ? dy : dx
        guard !reduceMotion, abs(projection) >= abs(cross), abs(projection) >= 12 else { return 0 }
        return projection * 4
    }

    fileprivate static func isAccidental(_ note: Int) -> Bool {
        [1, 3, 6, 8, 10].contains(note % 12)
    }
}

private struct PitchGrid: View, Equatable {
    let plot: CGRect
    let rows: ClosedRange<Int>
    let middle: Double
    let rowHeight: Double
    let activeNote: Int?

    var body: some View {
        Canvas { context, _ in
            var grid = context
            grid.clip(to: Path(plot))
            for note in rows {
                let rowY = plot.midY + (middle - Double(note)) * rowHeight
                let band = CGRect(x: plot.minX, y: rowY - rowHeight / 2, width: plot.width, height: rowHeight)
                let row = Path(band)
                let accidental = PitchChart.isAccidental(note)
                grid.fill(row, with: .color(accidental ? Theme.accidentalPitchRow : Theme.naturalPitchRow))
                if note == activeNote || note == Int(middle.rounded()) {
                    grid.fill(row, with: .color(Theme.lavender.opacity(note == activeNote ? 0.13 : 0.045)))
                }

                if !accidental && !PitchChart.isAccidental(note - 1) {
                    var boundary = Path()
                    boundary.move(to: CGPoint(x: plot.minX, y: band.maxY))
                    boundary.addLine(to: CGPoint(x: plot.maxX, y: band.maxY))
                    grid.stroke(boundary, with: .color(Theme.inset), lineWidth: 0.7)
                }

                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: rowY))
                line.addLine(to: CGPoint(x: plot.maxX, y: rowY))
                grid.stroke(line, with: .color(Theme.pitchGridLine.opacity(0.68)), lineWidth: 1)
            }
        }
    }
}


struct ChartContact: UIViewRepresentable {
    let update: (CGPoint?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(update: update) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let gesture = ChartTouchRecognizer(target: context.coordinator, action: #selector(Coordinator.handle(_:)))
        view.addGestureRecognizer(gesture)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.update = update
    }

    final class Coordinator: NSObject {
        var update: (CGPoint?) -> Void

        init(update: @escaping (CGPoint?) -> Void) {
            self.update = update
        }

        @objc fileprivate func handle(_ gesture: ChartTouchRecognizer) {
            switch gesture.state {
            case .began, .changed: update(gesture.point)
            case .ended, .cancelled, .failed: update(nil)
            default: break
            }
        }
    }
}

// Recognize on touch-down, before the enclosing scroll view can delay the touch.
private final class ChartTouchRecognizer: UIGestureRecognizer {
    private var touch: UITouch?
    private(set) var point: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, let first = touches.first else { return }
        touch = first
        point = first.location(in: view)
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        point = touch.location(in: view)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch, touches.contains(touch) { state = .ended }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch, touches.contains(touch) { state = .cancelled }
    }

    override func reset() {
        touch = nil
        point = nil
        super.reset()
    }
}
