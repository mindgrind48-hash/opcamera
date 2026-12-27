import Foundation
import CoreImage

public struct AGLUTMetadata: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var category: String
    public var dimension: Int
    public var fileName: String
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, category: String = "Imported", dimension: Int, fileName: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.category = category
        self.dimension = dimension
        self.fileName = fileName
        self.createdAt = createdAt
    }
}

public struct AGParsedCubeLUT: Sendable {
    public let title: String?
    public let dimension: Int
    public let domainMin: (Double, Double, Double)
    public let domainMax: (Double, Double, Double)
    /// Packed RGBA float cube data ordered R-fastest, G, then B (Core Image convention).
    public let cubeData: Data
}

public enum AGLUTError: LocalizedError {
    case invalidFormat(String)
    case unsupportedDimension(Int)
    case mismatchedSampleCount(expected: Int, actual: Int)
    case fileNotFound

    public var errorDescription: String? {
        switch self {
        case .invalidFormat(let m): return "Invalid .cube LUT: \(m)"
        case .unsupportedDimension(let d): return "Unsupported 3D LUT size \(d) (expected 2...65)."
        case .mismatchedSampleCount(let e, let a): return "Expected \(e) RGB entries, found \(a)."
        case .fileNotFound: return "LUT file not found in library."
        }
    }
}

public final class AGLUTEngine: @unchecked Sendable {
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let libraryURL: URL
    private let indexURL: URL
    private var memoryCache: [UUID: AGParsedCubeLUT] = [:]
    private let lock = NSLock()

    public init(directory: URL? = nil) {
        let root = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AGLUTLibrary", isDirectory: true)
        self.libraryURL = root
        self.indexURL = root.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: .cube Parser

    /// Parses an Adobe/Resolve-standard `.cube` 3D LUT text file into Core Image RGBA float cube data.
    public static func parseCubeText(_ text: String) throws -> AGParsedCubeLUT {
        var title: String?
        var dimension: Int?
        var domainMin = (0.0, 0.0, 0.0)
        var domainMax = (1.0, 1.0, 1.0)
        var rgbEntries: [Float] = []
        rgbEntries.reserveCapacity(33 * 33 * 33 * 4)

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let stripped: Substring
            if let hash = rawLine.firstIndex(of: "#") {
                stripped = rawLine[..<hash]
            } else {
                stripped = rawLine
            }
            let line = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let upper = first.uppercased()

            if upper == "TITLE" {
                let rest = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                title = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                continue
            }
            if upper == "LUT_3D_SIZE" {
                guard parts.count >= 2, let n = Int(parts[1]) else {
                    throw AGLUTError.invalidFormat("Invalid LUT_3D_SIZE line.")
                }
                guard (2...65).contains(n) else {
                    throw AGLUTError.unsupportedDimension(n)
                }
                dimension = n
                continue
            }
            if upper == "LUT_1D_SIZE" {
                throw AGLUTError.invalidFormat("Only 3D .cube LUTs are currently supported.")
            }
            if upper == "DOMAIN_MIN", parts.count >= 4,
               let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) {
                domainMin = (x, y, z)
                continue
            }
            if upper == "DOMAIN_MAX", parts.count >= 4,
               let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) {
                domainMax = (x, y, z)
                continue
            }
            if parts.count == 3,
               let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                rgbEntries.append(AGMath.clamp(r, min: 0.0, max: 1.0))
                rgbEntries.append(AGMath.clamp(g, min: 0.0, max: 1.0))
                rgbEntries.append(AGMath.clamp(b, min: 0.0, max: 1.0))
                rgbEntries.append(1.0)
            }
        }

        guard let dim = dimension else {
            throw AGLUTError.invalidFormat("Missing LUT_3D_SIZE header.")
        }
        let expected = dim * dim * dim
        let actual = rgbEntries.count / 4
        guard actual == expected else {
            throw AGLUTError.mismatchedSampleCount(expected: expected, actual: actual)
        }

        let data = rgbEntries.withUnsafeBufferPointer { Data(buffer: $0) }
        return AGParsedCubeLUT(
            title: title,
            dimension: dim,
            domainMin: domainMin,
            domainMax: domainMax,
            cubeData: data
        )
    }

    // MARK: Library CRUD

    public func loadLibrary() -> [AGLUTMetadata] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([AGLUTMetadata].self, from: data) else {
            return []
        }
        return list.sorted { $0.createdAt > $1.createdAt }
    }

    public func importCube(from url: URL, category: String = "Imported") throws -> AGLUTMetadata {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let text = try String(contentsOf: url, encoding: .utf8)
        return try importCube(text: text, suggestedName: url.deletingPathExtension().lastPathComponent, category: category)
    }

    public func importCube(text: String, suggestedName: String, category: String = "Imported") throws -> AGLUTMetadata {
        let parsed = try Self.parseCubeText(text)
        let id = UUID()
        let fileName = "\(id.uuidString).cube"
        let dest = libraryURL.appendingPathComponent(fileName)
        try text.write(to: dest, atomically: true, encoding: .utf8)

        let displayName = (parsed.title?.isEmpty == false ? parsed.title! : suggestedName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = AGLUTMetadata(
            id: id,
            name: displayName.isEmpty ? "Custom LUT" : displayName,
            category: category,
            dimension: parsed.dimension,
            fileName: fileName
        )

        var list = loadLibrary()
        list.insert(meta, at: 0)
        try saveIndex(list)

        lock.lock()
        memoryCache[id] = parsed
        lock.unlock()
        return meta
    }

    public func renameLUT(id: UUID, newName: String) throws {
        var list = loadLibrary()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        try saveIndex(list)
    }

    public func updateCategory(id: UUID, category: String) throws {
        var list = loadLibrary()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].category = category
        try saveIndex(list)
    }

    public func deleteLUT(id: UUID) throws {
        var list = loadLibrary()
        if let meta = list.first(where: { $0.id == id }) {
            let fileURL = libraryURL.appendingPathComponent(meta.fileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        list.removeAll { $0.id == id }
        try saveIndex(list)
        lock.lock()
        memoryCache.removeValue(forKey: id)
        lock.unlock()
    }

    private func saveIndex(_ list: [AGLUTMetadata]) throws {
        let data = try JSONEncoder().encode(list)
        try data.write(to: indexURL, options: .atomic)
    }

    public func parsedLUT(for id: UUID) -> AGParsedCubeLUT? {
        lock.lock()
        if let cached = memoryCache[id] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let meta = loadLibrary().first(where: { $0.id == id }) else { return nil }
        let fileURL = libraryURL.appendingPathComponent(meta.fileName)
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8),
              let parsed = try? Self.parseCubeText(text) else { return nil }

        lock.lock()
        memoryCache[id] = parsed
        lock.unlock()
        return parsed
    }

    // MARK: Application & Stacking

    /// Applies one or more stacked 3D LUTs. When `isFinalCapture` is true, LUTs marked `previewOnly` are skipped!
    public func applyLUTStack(_ input: CIImage, applications: [AGLUTApplication], isFinalCapture: Bool) -> CIImage {
        var image = input
        for app in applications {
            if isFinalCapture && app.previewOnly { continue }
            guard app.intensity > 0.005, let parsed = parsedLUT(for: app.lutID) else { continue }
            image = Self.apply(parsed: parsed, to: image, intensity: app.intensity, colorSpace: srgb)
        }
        return image
    }

    public static func apply(parsed: AGParsedCubeLUT, to input: CIImage, intensity: Double, colorSpace: CGColorSpace) -> CIImage {
        let t = AGMath.clamp(intensity, min: 0.0, max: 1.0)
        guard t > 0.005, let cube = CIFilter(name: "CIColorCubeWithColorSpace") else { return input }
        cube.setValue(input, forKey: kCIInputImageKey)
        cube.setValue(parsed.dimension, forKey: "inputCubeDimension")
        cube.setValue(parsed.cubeData, forKey: "inputCubeData")
        cube.setValue(colorSpace, forKey: "inputColorSpace")
        guard let graded = cube.outputImage else { return input }
        if t >= 0.995 { return graded }
        guard let alphaMat = CIFilter(name: "CIColorMatrix") else { return graded }
        alphaMat.setValue(graded, forKey: kCIInputImageKey)
        alphaMat.setValue(CIVector(x: CGFloat(t), y: 0, z: 0, w: 0), forKey: "inputRVector")
        alphaMat.setValue(CIVector(x: 0, y: CGFloat(t), z: 0, w: 0), forKey: "inputGVector")
        alphaMat.setValue(CIVector(x: 0, y: 0, z: CGFloat(t), w: 0), forKey: "inputBVector")
        alphaMat.setValue(CIVector(x: 0, y: 0, z: 0, w: CGFloat(t)), forKey: "inputAVector")
        guard let blended = alphaMat.outputImage,
              let comp = CIFilter(name: "CISourceOverCompositing") else { return graded }
        comp.setValue(blended, forKey: kCIInputImageKey)
        comp.setValue(input, forKey: kCIInputBackgroundImageKey)
        return comp.outputImage ?? graded
    }
}
