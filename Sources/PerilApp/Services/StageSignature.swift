import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum StageSignature {
    final class Artwork {
        let image: CGImage?
        lazy var dataURL: String? = image.flatMap { image in
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return "data:image/png;base64," + (data as Data).base64EncodedString()
        }

        init(image: CGImage?) {
            self.image = image
        }
    }

    @MainActor private static let cache: NSCache<NSString, Artwork> = {
        let cache = NSCache<NSString, Artwork>()
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    @MainActor static func artwork(for dataURL: String?) -> Artwork? {
        let prefix = "data:image/png;base64,"
        guard let dataURL, dataURL.hasPrefix(prefix), dataURL.utf8.count < 2_000_000 else { return nil }
        if let artwork = cache.object(forKey: dataURL as NSString) { return artwork }
        guard let data = Data(base64Encoded: String(dataURL.dropFirst(prefix.count))),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...2048).contains(width), (1...2048).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let artwork = Artwork(image: trimCanvas(image))
        cache.setObject(artwork, forKey: dataURL as NSString, cost: width * height * 4 + dataURL.utf8.count)
        return artwork
    }

    private static func trimCanvas(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        let stride = width * 4
        guard let pixels = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                     | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = pixels.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        pixels.draw(image, in: canvas)
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width where bytes[y * stride + x * 4 + 3] > 8 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let ink = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        let padding = max(2, (max(ink.width, ink.height) * 0.03).rounded(.up))
        return pixels.makeImage()?.cropping(to: ink.insetBy(dx: -padding, dy: -padding).intersection(canvas))
    }
}
