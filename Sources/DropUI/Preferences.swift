// Settings, saved in UserDefaults: which corner, show the circle or not,
// how many jobs at once, size targets, where results go.

import Foundation
import Observation
import DropCore

public enum ScreenCorner: String, CaseIterable, Identifiable, Sendable {
    case bottomRight, bottomLeft, topRight, topLeft

    public var id: String { rawValue }
    var isRight: Bool { self == .bottomRight || self == .topRight }
    var isTop: Bool { self == .topRight || self == .topLeft }

    var title: String {
        switch self {
        case .bottomRight: "Bottom right"
        case .bottomLeft: "Bottom left"
        case .topRight: "Top right"
        case .topLeft: "Top left"
        }
    }
}

/// App settings, stored in UserDefaults. Views bind to these directly.
@MainActor @Observable
public final class Preferences {
    public static let shared = Preferences()

    @ObservationIgnored private let defaults = UserDefaults.standard
    /// Called after a setting that affects the orb or the job queue changes.
    @ObservationIgnored public var onChange: (() -> Void)?

    public var corner: ScreenCorner { didSet { save(corner.rawValue, "corner") } }
    public var showOrb: Bool { didSet { save(showOrb, "showOrb") } }
    var stripMetadata: Bool { didSet { save(stripMetadata, "stripMetadata") } }
    public var maxConcurrentJobs: Int { didSet { save(maxConcurrentJobs, "maxConcurrentJobs") } }
    var outputFolderPath: String? { didSet { save(outputFolderPath, "outputFolderPath") } }
    var imageSizeTargets: [Int] { didSet { save(imageSizeTargets, "imageSizeTargets") } }
    var videoSizeTargets: [Int] { didSet { save(videoSizeTargets, "videoSizeTargets") } }
    var imageResizeTargets: [Int] { didSet { save(imageResizeTargets, "imageResizeTargets") } }

    private init() {
        let d = UserDefaults.standard
        let base = CatalogPreferences()
        corner = ScreenCorner(rawValue: d.string(forKey: "corner") ?? "") ?? .bottomRight
        showOrb = d.object(forKey: "showOrb") as? Bool ?? true
        stripMetadata = d.bool(forKey: "stripMetadata")
        maxConcurrentJobs = d.object(forKey: "maxConcurrentJobs") as? Int ?? max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        outputFolderPath = d.string(forKey: "outputFolderPath")
        imageSizeTargets = d.array(forKey: "imageSizeTargets") as? [Int] ?? base.imageSizeTargets
        videoSizeTargets = d.array(forKey: "videoSizeTargets") as? [Int] ?? base.videoSizeTargets
        imageResizeTargets = d.array(forKey: "imageResizeTargets") as? [Int] ?? base.imageResizeTargets
    }

    public var catalogPreferences: CatalogPreferences {
        CatalogPreferences(imageSizeTargets: imageSizeTargets, videoSizeTargets: videoSizeTargets, imageResizeTargets: imageResizeTargets)
    }

    public var conversionOptions: ConversionOptions {
        ConversionOptions(outputDirectory: outputFolderPath.map { URL(fileURLWithPath: $0) }, stripMetadata: stripMetadata)
    }

    private func save(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: key)
        onChange?()
    }
}
