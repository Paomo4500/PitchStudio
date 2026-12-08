import Foundation
import Accelerate

struct PitchReading: Equatable {
    let frequency: Double
    let midi: Int
    let cents: Double

    init(frequency: Double, a4: Double) {
        self.frequency = frequency
        let position = Self.position(for: frequency, a4: a4)
        midi = Int(position.rounded())
        cents = (position - Double(midi)) * 100
    }

    static let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    static func name(_ midi: Int) -> String {
        names[(midi % 12 + 12) % 12] + String(Int(floor(Double(midi) / 12)) - 1)
    }

    static func frequency(_ midi: Int, a4: Double) -> Double {
        a4 * pow(2, Double(midi - 69) / 12)
    }

    static func position(for frequency: Double, a4: Double) -> Double {
        69 + 12 * log2(frequency / a4)
    }

    var name: String { Self.name(midi) }
    var position: Double { Double(midi) + cents / 100 }
    var displayCents: String {
        abs(cents) < 0.05 ? "0.0" : String(format: "%+.1f", cents).replacingOccurrences(of: "-", with: "−")
    }

    var alignment: String {
        if abs(cents) <= 5 { return "准确" }
        return cents < 0 ? "偏低" : "偏高"
    }
}

struct PitchAxis {
    enum Scale: String, CaseIterable {
        case detail = "精细"
        case standard = "标准"
        case wide = "宽广"
    }

    static let notes = 21...108
    let halfRange: Int

    init(plotHeight: Double, scale: Scale) {
        switch scale {
        case .detail: halfRange = 4
        case .standard: halfRange = min(10, max(5, (Int(plotHeight / 20) - 1) / 2))
        case .wide: halfRange = min(12, max(6, (Int(plotHeight / 13) - 1) / 2))
        }
    }

    var rowCount: Int { halfRange * 2 + 1 }
    var centerBounds: ClosedRange<Double> {
        Double(Self.notes.lowerBound + halfRange)...Double(Self.notes.upperBound - halfRange)
    }

    func bounded(_ center: Double) -> Double {
        min(max(center, centerBounds.lowerBound), centerBounds.upperBound)
    }

    func visibleRows(center: Double) -> ClosedRange<Int> {
        let lower = max(Self.notes.lowerBound, Int(floor(center)) - halfRange)
        let upper = min(Self.notes.upperBound, Int(ceil(center)) + halfRange)
        return lower...upper
    }
}

struct PitchPoint: Codable, Equatable {
    let time: Double
    let frequency: Double?
}

struct LivePitchClock {
    private(set) var time = 0.0
    private var previousFrame: Double?

    mutating func advance(to latest: Double, frame: Double) {
        // A short display buffer absorbs capture batches and pitch confirmation.
        let target = max(0, latest - 0.038)
        defer { previousFrame = frame }
        guard let previousFrame else {
            time = target
            return
        }
        let elapsed = max(0, frame - previousFrame)
        let predicted = time + elapsed
        let correction = (target - predicted) * min(1, elapsed / 0.15)
        time = max(time, min(latest, predicted + correction))
    }
}

enum ChartScrollAxis {
    case time, pitch
}

struct ChartGlide {
    let origin: Double
    let distance: Double
    let started: Double
    let duration: Double

    init(origin: Double, velocity: Double, limit: Double, started: Double) {
        let travel = min(abs(velocity) * 0.16, limit)
        self.origin = origin
        distance = velocity < 0 ? -travel : travel
        self.started = started
        duration = min(0.55, max(0.18, 3 * travel / abs(velocity)))
    }

    func position(at frame: Double, in bounds: ClosedRange<Double>) -> (value: Double, finished: Bool) {
        let progress = min(1, max(0, (frame - started) / duration))
        let remaining = 1 - progress
        let projected = origin + distance * (1 - remaining * remaining * remaining)
        let value = min(max(bounds.lowerBound, projected), bounds.upperBound)
        let reachedEdge = distance < 0 ? value <= bounds.lowerBound : value >= bounds.upperBound
        return (value, progress >= 1 || reachedEdge)
    }
}

struct PitchStabilizer {
    static let version = 1

    private var anchor: PitchPoint?
    private var pending: [PitchPoint] = []
    private var candidateStart: Int?

    mutating func append(_ point: PitchPoint, into result: inout [PitchPoint]) {
        if let prior = pending.last ?? anchor, point.time - prior.time > 0.055 {
            flush(into: &result)
            anchor = nil
        }

        guard let frequency = point.frequency else {
            candidateStart = nil
            if let anchor {
                pending.append(point)
                if point.time - anchor.time >= 0.025 {
                    flush(into: &result)
                    self.anchor = nil
                }
            } else {
                flush(into: &result)
                result.append(point)
            }
            return
        }

        if let anchor, let last = anchor.frequency, centsBetween(last, frequency) <= 78 {
            if point.time - anchor.time <= 0.095 {
                // Both ends agree. Bridge just the affected estimates in log-frequency space.
                let distance = point.time - anchor.time
                let change = log2(frequency / last)
                for sample in pending {
                    let fraction = distance > 0 ? (sample.time - anchor.time) / distance : 0
                    result.append(PitchPoint(time: sample.time, frequency: last * exp2(change * fraction)))
                }
                clearPending()
            } else {
                flush(into: &result)
            }
            result.append(point)
            self.anchor = point
            return
        }

        if let first = pending.first, point.time - first.time > 0.085 {
            flush(into: &result)
            anchor = nil
        }

        let first = candidateStart.flatMap { pending[$0].frequency }
        if first.map({ centsBetween($0, frequency) > 85 }) ?? true {
            candidateStart = pending.count
        }
        pending.append(point)
        guard let start = candidateStart else { return }
        let jump = anchor?.frequency.map { centsBetween($0, frequency) }
        let confirmation = jump.map { $0 >= 700 ? 0.052 : 0.024 } ?? 0.009
        guard point.time - pending[start].time >= confirmation else { return }

        result.append(contentsOf: pending[..<start].map { PitchPoint(time: $0.time, frequency: nil) })
        result.append(contentsOf: pending[start...])
        anchor = point
        clearPending()
    }

    mutating func flush(into result: inout [PitchPoint]) {
        result.append(contentsOf: pending.map { PitchPoint(time: $0.time, frequency: nil) })
        clearPending()
    }

    static func stabilized(_ points: [PitchPoint]) -> [PitchPoint] {
        var filter = Self()
        var result: [PitchPoint] = []
        result.reserveCapacity(points.count)
        for point in points { filter.append(point, into: &result) }
        filter.flush(into: &result)
        return result
    }

    private mutating func clearPending() {
        pending.removeAll(keepingCapacity: true)
        candidateStart = nil
    }

    private func centsBetween(_ first: Double, _ second: Double) -> Double {
        abs(log2(second / first)) * 1200
    }
}

struct PitchDetector {
    private let sampleRate: Double
    private let windowCount: Int
    private let minimumLag: Int
    private let maximumLag: Int
    private var lowPass: LowPass
    private var secondPass: LowPass
    private var frame: [Float] = []

    init(inputRate: Double) {
        sampleRate = inputRate
        lowPass = LowPass(rate: inputRate)
        secondPass = LowPass(rate: inputRate)
        windowCount = Int(sampleRate * 0.064)
        minimumLag = max(2, Int(sampleRate / 2_280))
        maximumLag = Int(sampleRate / 49) + 1
        frame.reserveCapacity(windowCount + maximumLag + 1)
    }

    var warmup: Double { Double(windowCount + maximumLag + 1) / sampleRate }

    mutating func reset() {
        frame.removeAll(keepingCapacity: true)
        lowPass.reset()
        secondPass.reset()
    }

    mutating func append(_ samples: some Collection<Float>) {
        for sample in samples {
            frame.append(secondPass.filter(lowPass.filter(sample)))
        }
        let keep = windowCount + maximumLag + 1
        if frame.count > keep {
            frame.removeFirst(frame.count - keep)
        }
    }

    mutating func estimate() -> Double? {
        guard frame.count == windowCount + maximumLag + 1 else { return nil }

        var rms: Float = 0
        frame.withUnsafeBufferPointer { source in
            vDSP_rmsqv(source.baseAddress!.advanced(by: maximumLag), 1, &rms, vDSP_Length(windowCount))
        }
        guard rms > 0.0009 else { return nil }

        let comparisonLength = vDSP_Length(windowCount)
        return frame.withUnsafeBufferPointer { source in
            let signal = source.baseAddress!
            var cumulative: Float = 0
            var previous: Float = 1
            var foundCandidate = false
            var tentative: (lag: Int, error: Float)?
            var descending = false
            for lag in 1...maximumLag {
                var squaredDistance: Float = 0
                vDSP_distancesq(signal, 1, signal.advanced(by: lag), 1, &squaredDistance, comparisonLength)
                cumulative += squaredDistance
                let normalized = cumulative > 0.000001 ? squaredDistance * Float(lag) / cumulative : 1
                if foundCandidate && normalized >= previous {
                    let candidate = lag - 1
                    let power = 2 * Double(rms * rms) * Double(windowCount)
                    let fundamental = fundamentalLag(signal, candidate: candidate, power: power)
                    return refinedFrequency(signal, lag: fundamental)
                }
                if lag > minimumLag, descending, normalized >= previous, previous < 0.20,
                   previous < (tentative?.error ?? .infinity) * 0.8 {
                    tentative = (lag - 1, previous)
                }
                if lag >= minimumLag, normalized < 0.13, normalized <= previous {
                    foundCandidate = true
                }
                descending = normalized < previous
                previous = normalized
            }
            // Accept noisier input only when the waveform also repeats across a second period.
            if let tentative, tentative.lag * 2 < maximumLag {
                let power = 2 * Double(rms * rms) * Double(windowCount)
                let period = fittedLag(signal, lag: tentative.lag, length: windowCount, centered: true)
                let twice = Int((2 * period).rounded())
                if twice < maximumLag, repetitionError(signal, lag: twice, power: power) < 0.21 {
                    let fundamental = fundamentalLag(signal, candidate: tentative.lag, power: power)
                    return refinedFrequency(signal, lag: fundamental)
                }
            }
            return nil
        }
    }

    private func fundamentalLag(_ signal: UnsafePointer<Float>, candidate: Int, power: Double) -> Int {
        // Interpolation error can look like missing harmonics for very short periods.
        guard candidate >= 18 else { return candidate }
        let shortError = repetitionError(signal, lag: candidate, power: power)
        guard shortError > 0.009 else { return candidate }

        // A strong harmonic can create an early minimum. Prefer a multiple only
        // when it accounts for part of the waveform the short period misses.
        let period = fittedLag(signal, lag: candidate, length: windowCount, centered: true)
        var bestLag = candidate
        var bestError = shortError
        // If a single cycle of the third harmonic fell below the search range,
        // the first candidate may cover two cycles of it.
        let multiples = period / 2 < Double(minimumLag) ? [1.5, 2.0, 3.0] : [2.0, 3.0]
        for multiple in multiples {
            let lag = Int((period * multiple).rounded())
            guard lag < maximumLag else { break }
            let error = repetitionError(signal, lag: lag, power: power)
            if error < shortError * 0.50 && error + 0.0025 < bestError {
                bestLag = lag
                bestError = error
            }
        }
        return bestLag
    }

    private func repetitionError(_ signal: UnsafePointer<Float>, lag: Int, power: Double) -> Double {
        let start = (maximumLag - lag) / 2
        let first = signal.advanced(by: start)
        let length = vDSP_Length(windowCount)
        func distance(_ offset: Int) -> Double {
            var value: Float = 0
            vDSP_distancesq(first, 1, first.advanced(by: lag + offset), 1, &value, length)
            return Double(value)
        }

        let left = distance(-1)
        let center = distance(0)
        let right = distance(1)
        let curvature = left + right - 2 * center
        guard curvature > 0 else { return center / power }
        let offset = min(1, max(-1, (left - right) / (2 * curvature)))
        return max(0, center + offset * ((right - left) + offset * curvature) / 2) / power
    }

    private func refinedFrequency(_ signal: UnsafePointer<Float>, lag: Int) -> Double? {
        let coarsePeriod = fittedLag(signal, lag: lag, length: windowCount, centered: false)
        // Comparing several cycles gives a longer baseline for the same pitch estimate.
        let cycleLimit = min(Double(maximumLag - 3), sampleRate * 0.012)
        let cycles = min(8, max(1, Int(cycleLimit / coarsePeriod)))
        let expectedLag = coarsePeriod * Double(cycles)
        let localLag = Int(expectedLag.rounded())
        let stablePeriod = fittedLag(signal, lag: localLag, length: windowCount, centered: true) / Double(cycles)
        let steadyLength = min(windowCount, max(Int(sampleRate * 0.040), Int(coarsePeriod * 3)))
        let steadyLocal = fittedLag(signal, lag: localLag, length: steadyLength, centered: true) / Double(cycles)
        let agreement = abs(log2(steadyLocal / stablePeriod)) * 1200
        let steadyWeight = max(0, 1 - agreement / 4)
        let blend = steadyLocal + (stablePeriod - steadyLocal) * steadyWeight
        let baseline = abs(log2(blend / coarsePeriod)) * 1200 < 25 ? blend : coarsePeriod

        // Track pitch at the frame midpoint over fewer cycles when it is changing.
        let trackingCycles = min(3, max(1, Int(sampleRate * 0.006 / stablePeriod)))
        let trackingLag = stablePeriod * Double(trackingCycles)
        let length = min(windowCount, max(Int(sampleRate * 0.024), Int(stablePeriod * 1.8)))
        let movingPeriod = trackingPeriod(signal, around: trackingLag, length: length) / Double(trackingCycles)
        let change = abs(log2(movingPeriod / baseline)) * 1200
        // Small disagreements are typical of noise in the shorter window.
        let trackingWeight = change <= 40 ? min(1, max(0, (change - 1.8) / 2.4)) : 0
        let period = baseline + (movingPeriod - baseline) * trackingWeight
        let frequency = sampleRate / period
        return (49...2_230).contains(frequency) ? frequency : nil
    }

    private func trackingPeriod(_ signal: UnsafePointer<Float>, around expected: Double, length: Int) -> Double {
        let center = Int(expected.rounded())
        let radius = max(2, Int((expected * 0.025).rounded(.up)))
        let lower = max(2, center - radius)
        let upper = min(maximumLag - 1, center + radius)
        var minimum = Float.infinity
        var bestLag = center
        for lag in lower...upper {
            let start = (windowCount + maximumLag - length - lag) / 2
            let reference = signal.advanced(by: start)
            var distance: Float = 0
            vDSP_distancesq(reference, 1, reference.advanced(by: lag), 1, &distance, vDSP_Length(length))
            if distance < minimum {
                minimum = distance
                bestLag = lag
            }
        }
        // A minimum on the search edge cannot be refined confidently.
        guard bestLag > lower, bestLag < upper else { return expected }
        return fittedLag(signal, lag: bestLag, length: length, centered: true)
    }

    private func fittedLag(_ signal: UnsafePointer<Float>, lag: Int, length: Int, centered: Bool) -> Double {
        // Center the comparison so its timestamp agrees with the middle of the input frame.
        let start = centered ? max(0, (windowCount + maximumLag - length - lag) / 2) : 0
        let window = signal.advanced(by: start)
        func distance(_ offset: Int) -> Double {
            var value: Float = 0
            vDSP_distancesq(window, 1, window.advanced(by: lag + offset), 1, &value, vDSP_Length(length))
            return Double(value)
        }

        let left = distance(-1)
        let center = distance(0)
        let right = distance(1)
        let curvature = left + right - 2 * center
        guard curvature > 0 else { return Double(lag) }
        var fraction = min(1, max(-1, (left - right) / (2 * curvature)))

        if lag >= 2 && start + lag + 2 + length <= frame.count {
            let farLeft = distance(-2)
            let farRight = distance(2)
            let slope = (farLeft - 8 * left + 8 * right - farRight) / 12
            let second = (16 * left + 16 * right - farLeft - farRight - 30 * center) / 12
            let third = (farRight - farLeft + 2 * left - 2 * right) / 2
            let fourth = farLeft + farRight - 4 * (left + right) + 6 * center
            for _ in 0..<3 {
                let x = fraction
                let derivative = slope + x * (second + x * (third / 2 + x * fourth / 6))
                let change = second + x * (third + x * fourth / 2)
                guard change > 0 else { break }
                fraction = min(1, max(-1, x - derivative / change))
            }
        }
        return Double(lag) + fraction
    }
}

private struct LowPass {
    private let b0: Float
    private let b1: Float
    private let a1: Float
    private let a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    init(rate: Double) {
        let cutoff = min(3_800, rate * 0.33)
        let angle = 2 * Double.pi * cutoff / rate
        let cosine = cos(angle)
        let alpha = sin(angle) / sqrt(2)
        b0 = Float((1 - cosine) / (2 * (1 + alpha)))
        b1 = 2 * b0
        a1 = Float(-2 * cosine / (1 + alpha))
        a2 = Float((1 - alpha) / (1 + alpha))
    }

    mutating func filter(_ input: Float) -> Float {
        let output = b0 * input + z1
        z1 = b1 * input - a1 * output + z2
        z2 = b0 * input - a2 * output
        return output
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }
}
