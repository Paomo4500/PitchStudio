import Foundation

struct RecordingDetails: Codable, Identifiable {
    let id: UUID
    var title: String
    let date: Date
    let duration: Double
    let a4: Double
    var points: [PitchPoint]
    var pitchFilterVersion: Int? = nil

    mutating func stabilizeLegacyCurve() {
        guard pitchFilterVersion == nil else { return }
        points = PitchStabilizer.stabilized(points)
        pitchFilterVersion = PitchStabilizer.version
    }

    func reading(at time: Double) -> PitchReading? {
        points.sample(at: time)?.frequency.map { PitchReading(frequency: $0, a4: a4) }
    }
}

extension RandomAccessCollection where Element == PitchPoint, Index == Int {
    func sample(at time: Double) -> PitchPoint? {
        let index = firstIndex(atOrAfter: time)
        let closest: PitchPoint?
        if index == startIndex {
            closest = first
        } else if index == endIndex {
            closest = last
        } else {
            let previous = self[index - 1]
            let next = self[index]
            closest = time - previous.time < next.time - time ? previous : next
        }
        guard let closest, abs(closest.time - time) <= 0.12 else { return nil }
        return closest
    }

    func firstIndex(atOrAfter time: Double) -> Int {
        var lower = startIndex
        var upper = endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if self[middle].time < time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }
}

struct Recording {
    var details: RecordingDetails
    let folder: URL
    var isSaved: Bool

    var audioURL: URL { folder.appendingPathComponent("audio.caf") }
}

struct RecordingStore {
    private let fileManager = FileManager.default
    let root: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("PitchStudio/Recordings", isDirectory: true)
    }

    func makeDraft() throws -> URL {
        let folder = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    func removeDraft(_ folder: URL) {
        try? fileManager.removeItem(at: folder)
    }

    func load() throws -> [Recording] {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let folders = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("pitch.json")),
                  let details = try? JSONDecoder().decode(RecordingDetails.self, from: data),
                  fileManager.fileExists(atPath: folder.appendingPathComponent("audio.caf").path)
            else { return nil }
            return Recording(details: details, folder: folder, isSaved: true)
        }.sorted { $0.details.date > $1.details.date }
    }

    func save(_ draft: Recording, title: String) throws -> Recording {
        var details = draft.details
        details.title = title
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = draft.folder.appendingPathComponent("pitch.json")
        try JSONEncoder().encode(details).write(to: manifest, options: .atomic)
        let destination = root.appendingPathComponent(details.id.uuidString, isDirectory: true)
        try fileManager.moveItem(at: draft.folder, to: destination)
        return Recording(details: details, folder: destination, isSaved: true)
    }

    func delete(_ item: Recording) throws {
        try fileManager.removeItem(at: item.folder)
    }
}

func timestamp(_ seconds: Double, precise: Bool = false) -> String {
    let centiseconds = max(0, Int((seconds * 100 + 0.0001).rounded(.down)))
    let minutes = centiseconds / 6000
    let remainder = centiseconds / 100 % 60
    if precise {
        return String(format: "%02d:%02d.%02d", minutes, remainder, centiseconds % 100)
    }
    return String(format: "%02d:%02d", minutes, remainder)
}
