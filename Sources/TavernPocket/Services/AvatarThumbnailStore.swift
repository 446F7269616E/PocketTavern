import Foundation
import ImageIO
import CryptoKit
import UniformTypeIdentifiers

/// Stores small, decoded-size image payloads; original card PNGs stay untouched.
actor AvatarThumbnailStore {
    static let shared = AvatarThumbnailStore()
    private let cache = NSCache<NSString, NSData>()

    private init() {
        cache.totalCostLimit = 12 * 1_024 * 1_024
        cache.countLimit = 160
    }

    func clear() { cache.removeAllObjects() }

    func thumbnail(data: Data, pixelSize: Int) -> Data? {
        let size = max(32, min(512, pixelSize))
        let key = (SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + ":\(size)") as NSString
        if let cached = cache.object(forKey: key) { return cached as Data }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let result = output as Data
        cache.setObject(result as NSData, forKey: key, cost: image.bytesPerRow * image.height)
        return result
    }
}
