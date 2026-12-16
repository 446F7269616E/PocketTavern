import Foundation
import ImageIO
import CoreImage
import UniformTypeIdentifiers

nonisolated struct ChatBackgroundSettings: Codable, Equatable, Sendable {
    var imageID: UUID
    var blur: Double = 8
    var resolvedBlur: Double { blur.isFinite ? min(30, max(0, blur)) : 8 }
}

enum ChatBackgroundError: LocalizedError {
    case invalidImage
    var errorDescription: String? { String(localized: "无法读取所选图片，请选择其他图片。") }
}

/// Receives only data explicitly selected in the system PhotosPicker. ImageIO
/// downsamples off the UI actor and exports pixels without original EXIF/GPS.
actor ChatBackgroundStore {
    static let shared = ChatBackgroundStore()
    private let rendered = NSCache<NSString, NSData>()
    private var isRecovering = false
    private let context = CIContext(options: [.cacheIntermediates: false])
    private init() { rendered.countLimit = 8; rendered.totalCostLimit = 16 * 1_024 * 1_024 }

    func beginRecovery() { isRecovering = true; rendered.removeAllObjects() }
    func endRecovery() { isRecovering = false }

    func importImage(_ data: Data) throws -> UUID {
        guard !isRecovering else { throw CancellationError() }
        try Task.checkCancellation()
        guard data.count <= 48 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1536,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ChatBackgroundError.invalidImage }
        try Task.checkCancellation()
        let encoded = try jpeg(image)
        let id = UUID()
        try Task.checkCancellation()
        let file = try fileURL(id)
        try coordinate(file, writing: true) { url in
            try encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return id
    }

    func imageData(id: UUID, blur: Double) throws -> Data {
        guard !isRecovering else { throw CancellationError() }
        try Task.checkCancellation()
        let radius = blur.isFinite ? min(30, max(0, blur)).rounded() : 8
        let file = try fileURL(id, create: false)
        guard FileManager.default.fileExists(atPath: file.path) else {
            rendered.removeAllObjects()
            throw CocoaError(.fileReadNoSuchFile)
        }
        let values = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = "\(id.uuidString):\(Int(radius)):\(values.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values.fileSize ?? 0)" as NSString
        if let hit = rendered.object(forKey: key) { return hit as Data }
        let original = try coordinate(file, writing: false) { try Data(contentsOf: $0) }
        let result: Data
        if radius == 0 { result = original }
        else {
            guard let source = CIImage(data: original),
                  let filter = CIFilter(name: "CIGaussianBlur") else { throw ChatBackgroundError.invalidImage }
            filter.setValue(source.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(radius * 1.5, forKey: kCIInputRadiusKey)
            guard let output = filter.outputImage?.cropped(to: source.extent),
                  let image = context.createCGImage(output, from: source.extent) else { throw ChatBackgroundError.invalidImage }
            try Task.checkCancellation()
            result = try jpeg(image)
        }
        rendered.setObject(result as NSData, forKey: key, cost: result.count)
        return result
    }

    func remove(_ id: UUID) throws {
        let file = try fileURL(id, create: false)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        rendered.removeAllObjects()
    }

    func clear() throws {
        rendered.removeAllObjects()
        let directory = try directoryURL(create: false)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    func contains(_ id: UUID) throws -> Bool {
        FileManager.default.fileExists(atPath: try fileURL(id, create: false).path)
    }

    private func coordinate<Value>(_ file: URL, writing: Bool, _ body: (URL) throws -> Value) throws -> Value {
        var error: NSError?
        var result: Result<Value, Error>?
        let accessor: (URL) -> Void = { url in result = Result { try body(url) } }
        let coordinator = NSFileCoordinator()
        if writing { coordinator.coordinate(writingItemAt: file, options: .forReplacing, error: &error, byAccessor: accessor) }
        else { coordinator.coordinate(readingItemAt: file, options: [], error: &error, byAccessor: accessor) }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private func jpeg(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { throw ChatBackgroundError.invalidImage }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ChatBackgroundError.invalidImage }
        return output as Data
    }

    private func fileURL(_ id: UUID, create: Bool = true) throws -> URL { try directoryURL(create: create).appendingPathComponent(id.uuidString).appendingPathExtension("jpg") }
    private func directoryURL(create: Bool = true) throws -> URL {
        let legacy = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("TavernPocket", isDirectory: true).appendingPathComponent("Backgrounds", isDirectory: true)
        let directory = try AppResourcePaths.documentsDirectory(create: create).appendingPathComponent("Backgrounds", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacy.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for file in try FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil) {
                let target = directory.appendingPathComponent(file.lastPathComponent)
                if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.moveItem(at: file, to: target) }
            }
            try FileManager.default.removeItem(at: legacy)
        }
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory
    }
}
