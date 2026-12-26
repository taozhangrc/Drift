import CoreGraphics
import CoreVideo
import IOSurface

/// Share a single color-tagged surface between the layer and WindowServer.
/// A 4K SDR still uses 4 bytes per pixel, with 10-bit RGB for higher-depth
/// inputs. Never change the saved file or flatten transparent content.
enum PhotoSurface {
    static func make(_ image: CGImage) -> IOSurface? {
        guard !image.bitmapInfo.contains(.floatComponents), image.contentHeadroom <= 1 else { return nil }
        return draw(image, depth: image.bitsPerComponent > 8 ? 10 : 8)
    }

    private static func draw(_ image: CGImage, depth: Int) -> IOSurface? {
        let width = image.width, height = image.height
        guard let color = image.colorSpace, color.model == .rgb,
              let cs = color.copyPropertyList() else { return nil }
        let bpp = depth == 16 ? 8 : 4
        let format = depth == 16 ? kCVPixelFormatType_64RGBALE : depth == 10 ?
                     kCVPixelFormatType_ARGB2101010LEPacked : kCVPixelFormatType_32BGRA
        let props: [IOSurfacePropertyKey: Any] = [
            .width: width, .height: height, .bytesPerElement: bpp, .pixelFormat: format
        ]
        guard let surface = IOSurface(properties: props) else { return nil }
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, cs)
        guard surface.lock(options: [], seed: nil) == 0 else { return nil }
        defer { surface.unlock(options: [], seed: nil) }
        if depth == 10 {
            guard let full = draw(image, depth: 16), full.lock(options: .readOnly, seed: nil) == 0 else { return nil }
            defer { full.unlock(options: .readOnly, seed: nil) }
            // CoreGraphics does not offer a 10-bit drawing context. Draw once
            // in the original color space, then pack using real row strides.
            for y in 0..<height {
                let row = full.baseAddress.advanced(by: y * full.bytesPerRow).assumingMemoryBound(to: UInt16.self)
                let pixels = surface.baseAddress.advanced(by: y * surface.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                for x in 0..<width {
                    guard row[x * 4 + 3] == UInt16.max else { return full }
                    let r = (UInt32(row[x * 4]) * 1023 + 32767) / 65535
                    let g = (UInt32(row[x * 4 + 1]) * 1023 + 32767) / 65535
                    let b = (UInt32(row[x * 4 + 2]) * 1023 + 32767) / 65535
                    pixels[x] = 0xc0000000 | (r << 20) | (g << 10) | b
                }
            }
            return surface
        }
        let flags = depth == 16 ?
            CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue :
            CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: surface.baseAddress, width: width, height: height,
            bitsPerComponent: depth, bytesPerRow: surface.bytesPerRow, space: color, bitmapInfo: flags) else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.flush()
        return surface
    }
}
