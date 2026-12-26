import Foundation
import IOSurface
import CoreVideo
import ImageIO
import UniformTypeIdentifiers

struct DesktopImageTests {
    static let fm = FileManager.default
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }
    static func check(_ condition: @autoclosure () throws -> Bool, _ label: String, line: Int = #line) throws {
        guard try condition() else { throw Failure("Line \(line) · \(label)") }
    }
    static func reject(_ label: String, _ action: () async throws -> String) async throws {
        do { _ = try await action() } catch { return }
        throw Failure("Accepted invalid input · " + label)
    }
    static func decode(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Failure("Cannot decode \(url.lastPathComponent)")
        }
        return image
    }

    static func run(in scratch: URL) async throws {
        let library = scratch.appendingPathComponent("Library")
        let store = DesktopImageStore(root: library)
        let png = scratch.appendingPathComponent("Pattern.PNG")
        try displaySurface()
        try await copies(store, png, scratch)
        try await snapshots(store, scratch)
        try await safety(store, library, png, scratch)
        try check(try fm.contentsOfDirectory(atPath: library.appendingPathComponent("DesktopImages").path).isEmpty,
                  "Temporary files left behind")
        print("PASS · no temporary or orphaned images in fixture library")
    }

    static func displaySurface() throws {
        let space = CGColorSpace(name: CGColorSpace.itur_709)!
        let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: 37, height: 5, bitsPerComponent: 16,
                                      bytesPerRow: 0, space: space, bitmapInfo: info) else { throw Failure("RGB fixture") }
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 37, height: 5))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 37, height: 1))
        guard let image = context.makeImage(), let surface = PhotoSurface.make(image),
              surface.lock(options: .readOnly, seed: nil) == 0 else { throw Failure("Packed surface unavailable") }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        try check(surface.width == 37 && surface.height == 5 && surface.pixelFormat == kCVPixelFormatType_ARGB2101010LEPacked,
                  "Lost high-depth pixels")
        try check(IOSurfaceCopyValue(surface, kIOSurfaceColorSpace) != nil, "Lost color space")
        try check(surface.baseAddress.load(as: UInt32.self) == 0xfff00000 &&
                  surface.baseAddress.advanced(by: 4 * surface.bytesPerRow + 36 * 4).load(as: UInt32.self) == 0xc00003ff,
                  "Wrong component order, orientation or row stride")
        context.clear(CGRect(x: 0, y: 0, width: 3, height: 3))
        guard let transparent = context.makeImage(), let rgba = PhotoSurface.make(transparent) else { throw Failure("Alpha fixture") }
        try check(rgba.pixelFormat == kCVPixelFormatType_64RGBALE, "Transparent photo flattened")
        print("PASS · single display buffer, 10-bit color, orientation, padded rows and alpha")
    }

    static func copies(_ store: DesktopImageStore, _ png: URL, _ scratch: URL) async throws {
        var pictures = [png]
        let pattern = try decode(png)
        let webp = scratch.appendingPathComponent("Pattern.webp")
        if fm.fileExists(atPath: webp.path) { pictures.append(webp) }
        for ext in ["JPG", "tiff", "heic"] {
            let url = scratch.appendingPathComponent("Pattern." + ext)
            guard let type = UTType(filenameExtension: ext.lowercased()),
                  let dst = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
            else { throw Failure("Cannot create \(ext)") }
            let props: [CFString: Any] = [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Cloud fixture"]
            ]
            CGImageDestinationAddImage(dst, pattern, props as CFDictionary)
            guard CGImageDestinationFinalize(dst) else { throw Failure("Cannot encode \(ext)") }
            pictures.append(url)
        }
        for url in pictures {
            let bytes = try Data(contentsOf: url)
            let name = try await store.copy(from: url)
            guard let stored = store.url(name) else { throw Failure("Not stored · " + url.pathExtension) }
            try check(stored.pathExtension == url.pathExtension, "Changed file extension")
            try check(UUID(uuidString: stored.deletingPathExtension().lastPathComponent) != nil, "Not a UUID")
            try check(try Data(contentsOf: stored) == bytes, "Metadata or image bytes changed")
            let other = try await store.copy(from: url)
            try check(other != name, "Reused name")
            store.remove(name)
            store.remove(name)
            try check(store.url(name) == nil && store.url(other) != nil, "Incorrect deletion")
            store.remove(other)
            try check(try Data(contentsOf: url) == bytes, "Original changed")
        }
        print("PASS · byte-preserving import and isolated removal", pictures.map(\.pathExtension))
    }

    static func snapshots(_ store: DesktopImageStore, _ scratch: URL) async throws {
        let movie = scratch.appendingPathComponent("three.mov")
        let bytes = try Data(contentsOf: movie)
        for (time, channel) in [(-1.0, 0), (0.24, 0), (0.25, 1), (0.49, 1), (0.50, 2), (0.75, 2), (999.0, 2)] {
            let name = try await store.capture(movie: movie, at: time)
            guard let file = store.url(name) else { throw Failure("Missing PNG") }
            let image = try decode(file)
            try check(name.hasSuffix(".png") && image.width == 3840 && image.height == 2160, "Not full-size")
            var pixel = [UInt8](repeating: 0, count: 4)
            guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw Failure("Cannot sample captured frame")
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            try check(pixel[channel] > 180, "Wrong frame at \(time) s · \(pixel)")
            store.remove(name)
        }
        let portrait = try await store.capture(movie: scratch.appendingPathComponent("portrait.mov"), at: 0.75)
        guard let file = store.url(portrait) else { throw Failure("Missing portrait") }
        let vertical = try decode(file)
        try check(vertical.width == 2160 && vertical.height == 3840, "Rotation missing")
        store.remove(portrait)
        try check(try Data(contentsOf: movie) == bytes, "Video changed")
        try await reject("Nonfinite time") { try await store.capture(movie: movie, at: .nan) }
        for isCopy in [true, false] {
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                if isCopy { return try await store.copy(from: scratch.appendingPathComponent("Pattern.PNG")) }
                return try await store.capture(movie: movie, at: 0.5)
            }
            do { _ = try await task.value; throw Failure("Cancellation ignored") }
            catch is CancellationError { }
        }
        print("PASS · exact 4K RGB timestamps, last frame, portrait orientation, cancellation")
    }

    static func safety(_ store: DesktopImageStore, _ library: URL, _ png: URL, _ scratch: URL) async throws {
        let bad = scratch.appendingPathComponent("bad.png")
        try Data("not a PNG".utf8).write(to: bad)
        try await reject("Corrupted image") { try await store.copy(from: bad) }
        let mismatch = scratch.appendingPathComponent("mismatch.jpeg")
        try fm.copyItem(at: png, to: mismatch)
        try await reject("Mismatched extension") { try await store.copy(from: mismatch) }
        let sym = scratch.appendingPathComponent("link.png")
        try fm.createSymbolicLink(at: sym, withDestinationURL: png)
        try await reject("Symlink input") { try await store.copy(from: sym) }
        let linkedMovie = scratch.appendingPathComponent("alias.mov")
        try fm.createSymbolicLink(at: linkedMovie, withDestinationURL: scratch.appendingPathComponent("three.mov"))
        try await reject("Symlink movie") { try await store.capture(movie: linkedMovie, at: 0.0) }

        let images = library.appendingPathComponent("DesktopImages")
        let name = UUID().uuidString + ".png"
        let outside = library.appendingPathComponent(name)
        try fm.copyItem(at: png, to: outside)
        for invalid in ["", name + ".png", "../" + name, outside.path, "x.png", "./" + name, name + "/../" + name] {
            try check(store.url(invalid) == nil, "Invalid name accepted")
            store.remove(invalid)
        }
        let fake = images.appendingPathComponent(name)
        try fm.createSymbolicLink(at: fake, withDestinationURL: outside)
        try check(store.url(name) == nil, "Accepted symlink file")
        store.remove(name)
        try check(fm.fileExists(atPath: fake.path), "Deleted symlink")
        try fm.removeItem(at: fake)
        try fm.linkItem(at: outside, to: fake)
        try check(store.url(name) == nil, "Accepted external hard link")
        store.remove(name)
        try check(fm.fileExists(atPath: fake.path), "Deleted hard link")
        try fm.removeItem(at: fake)

        let unsafe = scratch.appendingPathComponent("Unsafe")
        try fm.createDirectory(at: unsafe, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: unsafe.appendingPathComponent("DesktopImages"), withDestinationURL: library)
        let escaped = DesktopImageStore(root: unsafe)
        try await reject("Directory link") { try await escaped.copy(from: png) }
        try check(escaped.url(name) == nil, "Followed directory link")
        escaped.remove(name)
        try check(try Data(contentsOf: outside) == Data(contentsOf: png), "Escaped store")
        print("PASS · bad images, path traversal, file/directory links and external data protection")
    }
}
