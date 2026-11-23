import Accelerate
import Foundation

/// Failures raised while decoding a cursor store.
public enum HPCursorError: Error, Equatable {
    case badSize
    case shortData
}

/// A decoded cursor: premultiplied BGRA pixels ready for a bgra8 texture, plus the hotspot.
public struct HPCursorImage: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var hotspotX: Int
    public var hotspotY: Int
    public var bgra: [UInt8]
}

/// What a cursor rectangle did to the cache.
public enum HPCursorUpdate: Equatable, Sendable {
    case shape(HPCursorImage)
    case miss(cacheId: UInt32)
}

/// Decoder for the 1104 cursor store payload.
public enum HPCursorDecoder {
    /// Inflates `compressed` into w·h·4 BGRA plus a w·h alpha plane and returns premultiplied BGRA.
    public static func decode(width: Int, height: Int, hotspotX: Int, hotspotY: Int, compressed: [UInt8]) throws -> HPCursorImage {
        guard width > 0, height > 0, width <= 4096, height <= 4096 else { throw HPCursorError.badSize }
        let pixelBytes = width * height * 4
        let planeBytes = width * height
        let inflated = try HPZlib.inflate(compressed)
        guard inflated.count >= pixelBytes + planeBytes else { throw HPCursorError.shortData }

        var pixels = Array(inflated[0..<pixelBytes])
        var alpha = Array(inflated[pixelBytes..<pixelBytes + planeBytes])
        var output = [UInt8](repeating: 0, count: pixelBytes)
        pixels.withUnsafeMutableBytes { pixelPointer in
            alpha.withUnsafeMutableBytes { alphaPointer in
                output.withUnsafeMutableBytes { outputPointer in
                    var source = vImage_Buffer(data: pixelPointer.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                    var plane = vImage_Buffer(data: alphaPointer.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                    var destination = vImage_Buffer(data: outputPointer.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                    vImageOverwriteChannels_ARGB8888(&plane, &source, &source, 0x1, vImage_Flags(kvImageNoFlags))
                    vImagePremultiplyData_RGBA8888(&source, &destination, vImage_Flags(kvImageNoFlags))
                }
            }
        }
        return HPCursorImage(width: width, height: height, hotspotX: hotspotX, hotspotY: hotspotY, bgra: output)
    }
}

/// Cursor shapes keyed by host cache id, capped at 64 entries with least-recently-used eviction.
public struct HPCursorCache: Sendable {
    public static let capacity = 64

    private var images: [UInt32: HPCursorImage] = [:]
    private var order: [UInt32] = []

    public init() {}

    /// The number of stored shapes.
    public var count: Int { images.count }

    /// Looks up a stored shape without changing its recency.
    public func image(for cacheId: UInt32) -> HPCursorImage? {
        images[cacheId]
    }

    /// Stores `image` under `cacheId`, evicting the least recently used entry when full.
    public mutating func store(_ image: HPCursorImage, for cacheId: UInt32) {
        if images[cacheId] != nil { order.removeAll { $0 == cacheId } }
        images[cacheId] = image
        order.append(cacheId)
        while order.count > Self.capacity {
            images[order.removeFirst()] = nil
        }
    }

    /// Applies a cursor rectangle: a store decodes and caches, a select (compressedLen 0) reuses the cached shape.
    public mutating func apply(_ rectangle: HPCursorRectangle) throws -> HPCursorUpdate {
        if rectangle.compressed.isEmpty {
            guard let cached = images[rectangle.cacheId] else { return .miss(cacheId: rectangle.cacheId) }
            order.removeAll { $0 == rectangle.cacheId }
            order.append(rectangle.cacheId)
            return .shape(cached)
        }
        let image = try HPCursorDecoder.decode(
            width: rectangle.width, height: rectangle.height,
            hotspotX: rectangle.hotspotX, hotspotY: rectangle.hotspotY, compressed: rectangle.compressed
        )
        store(image, for: rectangle.cacheId)
        return .shape(image)
    }
}
