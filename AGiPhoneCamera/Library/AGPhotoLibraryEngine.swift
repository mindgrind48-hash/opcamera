import Foundation
import Photos
import UIKit
import ImageIO
import Combine

public struct AGVaultItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public var fileName: String           // Processed image file (or DNG); versioned on edit for crash safety
    public let originalFileName: String   // Untouched original preserved for non-destructive edits!
    public let rawFileName: String?       // Optional paired Bayer/ProRAW DNG
    public let livePhotoMovieFileName: String? // Optional paired Live Photo QuickTime movie inside vault
    public let isRAW: Bool
    public let isLivePhoto: Bool
    public let groupID: UUID?             // Burst / bracket grouping
    public let groupLabel: String?
    public var rating: Int                // 0...5 stars
    public var isFavorite: Bool
    public var tags: [String]
    public var lensLabel: String
    public var iso: Double?
    public var shutterSeconds: Double?
    public var fNumber: Double?
    public var focalLengthMM: Double?
    public var whiteBalanceKelvin: Double?
    public var processingMode: AGProcessingMode
    public var recipe: AGRenderConfiguration
    public var photoKitLocalIdentifier: String?
}

/// Manages PhotoKit saving and the non-destructive local vault.
/// A vault item is not published until every required local file and the index are persisted.
@MainActor
public final class AGPhotoLibraryEngine: ObservableObject {
    @Published public private(set) var items: [AGVaultItem] = []
    @Published public private(set) var photoAuthorizationStatus: PHAuthorizationStatus = .notDetermined
    @Published public private(set) var latestThumbnail: UIImage? = nil
    @Published public private(set) var lastSaveError: String? = nil
    @Published public private(set) var pendingOrphanCleanupCount: Int = 0

    public let vaultDirectory: URL
    private let indexURL: URL
    private let orphanQueueURL: URL
    private var orphanCleanupNames: [String] = []

    public init(directory: URL? = nil) {
        let root = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AGVault", isDirectory: true)
        self.vaultDirectory = root
        self.indexURL = root.appendingPathComponent("vault_index.json")
        self.orphanQueueURL = root.appendingPathComponent("orphan_cleanup.json")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        loadOrphanQueue()
        retryOrphanCleanup()
        loadIndex()
    }

    public func requestPhotoLibraryPermission() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        photoAuthorizationStatus = status
    }

    /// Persists all required local resources first. If any required write or index update fails,
    /// every file created for this capture is removed and no library item is published.
    /// PhotoKit is attempted only after the local vault transaction has committed.
    public func saveCapture(
        renderedData: Data,
        originalData: Data,
        rawData: Data?,
        format: AGCaptureFormat,
        livePhotoMovieURL: URL?,
        lensLabel: String,
        metadata: AGRAWMetadataSummary?,
        recipe: AGRenderConfiguration,
        groupID: UUID? = nil,
        groupLabel: String? = nil,
        saveToSystemPhotos: Bool = true
    ) async throws -> AGVaultItem {
        guard !renderedData.isEmpty, !originalData.isEmpty else {
            let err = Self.vaultError("The rendered or original image data is empty.")
            lastSaveError = err.localizedDescription
            throw err
        }

        // Always delete temporary capture `.mov` files once PhotoKit & vault copy finish.
        defer {
            if let livePhotoMovieURL, Self.isInsideTemporaryDirectory(livePhotoMovieURL) {
                try? FileManager.default.removeItem(at: livePhotoMovieURL)
            }
        }

        let id = UUID()
        let renderedExtension = format.isRAW
            ? (renderedData == rawData ? "dng" : "heic")
            : format.fileExtension
        let fileName = "\(id.uuidString).\(renderedExtension)"
        let originalExtension = (rawData != nil && rawData == originalData) ? "dng" : renderedExtension
        let originalFileName = "\(id.uuidString)_orig.\(originalExtension)"
        let rawFileName: String? = rawData == nil ? nil : "\(id.uuidString).dng"
        let sidecarFileName = "\(id.uuidString).agrecipe.json"

        // Use a path-keyed payload map so identical rendered/RAW paths are written once.
        var payloads: [String: Data] = [
            fileName: renderedData,
            originalFileName: originalData
        ]
        if let rawData, let rawFileName {
            if let existing = payloads[rawFileName], existing != rawData {
                let err = Self.vaultError("The rendered and RAW resources resolve to the same vault filename but contain different data.")
                lastSaveError = err.localizedDescription
                throw err
            }
            payloads[rawFileName] = rawData
        }

        let encodedRecipe: Data
        do {
            encodedRecipe = try JSONEncoder().encode(recipe)
        } catch {
            let err = Self.vaultError("Could not encode the edit recipe: \(error.localizedDescription)")
            lastSaveError = err.localizedDescription
            throw err
        }
        payloads[sidecarFileName] = encodedRecipe

        var createdURLs: [URL] = []
        var persistedMovieFileName: String? = nil
        var persistedMovieURL: URL? = nil
        do {
            try FileManager.default.createDirectory(
                at: vaultDirectory,
                withIntermediateDirectories: true
            )
            for (name, data) in payloads {
                let destination = vaultDirectory.appendingPathComponent(name, isDirectory: false)
                try data.write(to: destination, options: .atomic)
                createdURLs.append(destination)
            }
            if let livePhotoMovieURL, FileManager.default.fileExists(atPath: livePhotoMovieURL.path) {
                let movieName = "\(id.uuidString).mov"
                let movieDest = vaultDirectory.appendingPathComponent(movieName, isDirectory: false)
                if FileManager.default.fileExists(atPath: movieDest.path) {
                    try FileManager.default.removeItem(at: movieDest)
                }
                try FileManager.default.copyItem(at: livePhotoMovieURL, to: movieDest)
                createdURLs.append(movieDest)
                persistedMovieFileName = movieName
                persistedMovieURL = movieDest
            }
        } catch {
            Self.removeFiles(createdURLs)
            let err = Self.vaultError("Could not persist the capture in the local vault: \(error.localizedDescription)")
            lastSaveError = err.localizedDescription
            AGLogger.library.error("Failed persisting vault capture \(fileName): \(error.localizedDescription)")
            throw err
        }

        let item = AGVaultItem(
            id: id,
            createdAt: Date(),
            fileName: fileName,
            originalFileName: originalFileName,
            rawFileName: rawFileName,
            livePhotoMovieFileName: persistedMovieFileName,
            isRAW: rawData != nil || format.isRAW,
            isLivePhoto: persistedMovieFileName != nil,
            groupID: groupID,
            groupLabel: groupLabel,
            rating: 0,
            isFavorite: false,
            tags: [recipe.processingMode.rawValue, recipe.style.look.shortName],
            lensLabel: lensLabel,
            iso: metadata?.iso,
            shutterSeconds: metadata?.shutterSeconds,
            fNumber: metadata?.fNumber,
            focalLengthMM: metadata?.focalLengthMM,
            whiteBalanceKelvin: recipe.grading.temperatureKelvin,
            processingMode: recipe.processingMode,
            recipe: recipe,
            photoKitLocalIdentifier: nil
        )

        let previousItems = items
        items.insert(item, at: 0)
        do {
            try persistIndexStrict()
        } catch {
            items = previousItems
            Self.removeFiles(createdURLs)
            let err = Self.vaultError("The capture files were written, but the vault index could not be committed: \(error.localizedDescription)")
            lastSaveError = err.localizedDescription
            AGLogger.library.error("Failed committing vault index for \(fileName): \(error.localizedDescription)")
            throw err
        }
        lastSaveError = nil

        // PhotoKit failure does not invalidate a safely committed local vault capture.
        // Callers needing guaranteed Photos export must inspect `returnedItem.photoKitLocalIdentifier`.
        if saveToSystemPhotos {
            let localIdentifier = await saveToPhotos(
                primaryData: renderedData,
                rawData: rawData,
                livePhotoMovieURL: persistedMovieURL ?? livePhotoMovieURL
            )
            if let localIdentifier,
               let index = items.firstIndex(where: { $0.id == id }) {
                items[index].photoKitLocalIdentifier = localIdentifier
                do {
                    try persistIndexStrict()
                } catch {
                    // Keep `photoKitLocalIdentifier` in memory because the asset IS in Apple Photos.
                    // Clearing it would cause callers to falsely report Photos export failure.
                    let msg = "Saved to Photos and OPcamera vault, but could not persist Photos link in the index: \(error.localizedDescription)"
                    lastSaveError = msg
                    AGLogger.library.error("\(msg) (\(fileName))")
                }
            }
        }

        guard let committedItem = items.first(where: { $0.id == id }) else {
            Self.removeFiles(createdURLs)
            let err = Self.vaultError("The vault item disappeared immediately after its index commit.")
            lastSaveError = err.localizedDescription
            throw err
        }
        latestThumbnail = Self.downsampleThumbnail(from: renderedData, maxPixelSize: 220)
            ?? loadThumbnail(for: committedItem, maxDimension: 220)
        return committedItem
    }

    public func saveVideoToPhotos(url: URL) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                if let error {
                    AGLogger.library.error("PhotoKit video save failed: \(error.localizedDescription)")
                }
                continuation.resume(returning: success)
            }
        }
    }

    public func saveImageDataToPhotos(_ data: Data) async -> Bool {
        (await saveToPhotos(primaryData: data, rawData: nil, livePhotoMovieURL: nil)) != nil
    }

    public func urlForRendered(_ item: AGVaultItem) -> URL {
        vaultDirectory.appendingPathComponent(item.fileName)
    }

    public func urlForOriginal(_ item: AGVaultItem) -> URL {
        vaultDirectory.appendingPathComponent(item.originalFileName)
    }

    public func urlForRAW(_ item: AGVaultItem) -> URL? {
        item.rawFileName.map { vaultDirectory.appendingPathComponent($0) }
    }

    public func urlForLivePhotoMovie(_ item: AGVaultItem) -> URL? {
        item.livePhotoMovieFileName.map { vaultDirectory.appendingPathComponent($0) }
    }

    public static func downsampleThumbnail(from data: Data, maxPixelSize: Int = 220) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    public func loadThumbnail(for item: AGVaultItem, maxDimension: CGFloat = 420) -> UIImage? {
        let url = urlForRendered(item)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(64, maxDimension.rounded()))
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    @discardableResult
    public func updateRating(id: UUID, rating: Int) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        let previous = items[index].rating
        items[index].rating = AGMath.clamp(rating, min: 0, max: 5)
        do {
            try persistIndexStrict()
            lastSaveError = nil
            return true
        } catch {
            items[index].rating = previous
            lastSaveError = "Could not save rating: \(error.localizedDescription)"
            AGLogger.library.error("Failed persisting rating for \(id): \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    public func toggleFavorite(id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        let previous = items[index].isFavorite
        items[index].isFavorite.toggle()
        do {
            try persistIndexStrict()
            lastSaveError = nil
            return true
        } catch {
            items[index].isFavorite = previous
            lastSaveError = "Could not save favorite status: \(error.localizedDescription)"
            AGLogger.library.error("Failed persisting favorite for \(id): \(error.localizedDescription)")
            return false
        }
    }

    /// Crash-safe versioned edit transaction: when updating rendered image bytes, writes to a new
    /// unique filename, commits `vault_index.json` pointing to it FIRST (leaving the previous image
    /// untouched if the process terminates mid-edit), and removes the superseded file afterward.
    @discardableResult
    public func updateRecipe(id: UUID, recipe: AGRenderConfiguration, updatedRenderedData: Data?) throws -> AGVaultItem {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            let err = Self.vaultError("The vault item could not be found.")
            lastSaveError = err.localizedDescription
            throw err
        }
        if let updatedRenderedData, updatedRenderedData.isEmpty {
            let err = Self.vaultError("The updated image data is empty.")
            lastSaveError = err.localizedDescription
            throw err
        }

        let sidecarData: Data
        do {
            sidecarData = try JSONEncoder().encode(recipe)
        } catch {
            let err = Self.vaultError("Could not encode updated recipe: \(error.localizedDescription)")
            lastSaveError = err.localizedDescription
            throw err
        }

        let previousItem = items[index]
        let oldRenderedURL = urlForRendered(previousItem)
        let sidecarURL = vaultDirectory.appendingPathComponent("\(id.uuidString).agrecipe.json")
        let fm = FileManager.default

        let sidecarExisted = fm.fileExists(atPath: sidecarURL.path)
        var previousSidecarData: Data?
        if sidecarExisted {
            do {
                previousSidecarData = try Data(contentsOf: sidecarURL)
            } catch {
                let err = Self.vaultError("Could not back up existing edit recipe before editing: \(error.localizedDescription)")
                lastSaveError = err.localizedDescription
                throw err
            }
        }

        let ext = oldRenderedURL.pathExtension.isEmpty ? "heic" : oldRenderedURL.pathExtension
        let newFileName: String = updatedRenderedData == nil
            ? previousItem.fileName
            : "\(id.uuidString)_v\(UUID().uuidString.prefix(8)).\(ext)"
        let newRenderedURL = vaultDirectory.appendingPathComponent(newFileName, isDirectory: false)

        func rollbackPending(wroteNewImage: Bool, wroteSidecar: Bool) {
            if wroteNewImage {
                try? fm.removeItem(at: newRenderedURL)
            }
            if wroteSidecar {
                if sidecarExisted, let previousSidecarData {
                    do {
                        try previousSidecarData.write(to: sidecarURL, options: .atomic)
                    } catch {
                        AGLogger.library.error("CRITICAL: Failed rolling back recipe sidecar \(sidecarURL.lastPathComponent): \(error.localizedDescription)")
                    }
                } else {
                    try? fm.removeItem(at: sidecarURL)
                }
            }
        }

        var wroteNewImage = false
        var wroteSidecar = false
        do {
            if let updatedRenderedData {
                try updatedRenderedData.write(to: newRenderedURL, options: .atomic)
                wroteNewImage = true
            }
            try sidecarData.write(to: sidecarURL, options: .atomic)
            wroteSidecar = true
        } catch {
            rollbackPending(wroteNewImage: wroteNewImage, wroteSidecar: wroteSidecar)
            let err = Self.vaultError("Could not write edited files to vault: \(error.localizedDescription)")
            lastSaveError = err.localizedDescription
            AGLogger.library.error("Failed updating vault edit files for \(id): \(error.localizedDescription)")
            throw err
        }

        items[index].fileName = newFileName
        items[index].recipe = recipe
        do {
            try persistIndexStrict()
        } catch {
            items[index] = previousItem
            rollbackPending(wroteNewImage: wroteNewImage, wroteSidecar: wroteSidecar)
            let err = Self.vaultError("Could not commit updated edit to vault index: \(error.localizedDescription)")
            lastSaveError = err.localizedDescription
            AGLogger.library.error("Failed committing updated recipe index for \(id): \(error.localizedDescription)")
            throw err
        }

        lastSaveError = nil
        if wroteNewImage && newFileName != previousItem.fileName {
            removeOrQueueOrphans([previousItem.fileName])
        }
        return items[index]
    }

    /// Index-first transactional deletion: removes the item from `vault_index.json` BEFORE deleting
    /// files on disk so a failed index write can never leave dangling entries referencing deleted photos.
    /// Any leftover file whose removal fails is queued in `orphan_cleanup.json` for retry.
    public func deleteItem(id: UUID) throws {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let previousItems = items
        items.removeAll { $0.id == id }
        do {
            try persistIndexStrict()
        } catch {
            items = previousItems
            let err = Self.vaultError("Could not update vault index before deleting photo: \(error.localizedDescription)")
            lastSaveError = err.localizedDescription
            AGLogger.library.error("Aborted vault delete for \(id): \(error.localizedDescription)")
            throw err
        }
        lastSaveError = nil

        var names: [String] = [
            item.fileName,
            item.originalFileName,
            "\(id.uuidString).agrecipe.json"
        ]
        if let rawName = item.rawFileName { names.append(rawName) }
        if let movieName = item.livePhotoMovieFileName { names.append(movieName) }
        removeOrQueueOrphans(names)
    }

    /// Retries removal of any previously queued orphan files from edits or deletions.
    public func retryOrphanCleanup() {
        guard !orphanCleanupNames.isEmpty else { return }
        let fm = FileManager.default
        var remaining: [String] = []
        for name in orphanCleanupNames {
            let url = vaultDirectory.appendingPathComponent(name, isDirectory: false)
            guard fm.fileExists(atPath: url.path) else { continue }
            do {
                try fm.removeItem(at: url)
            } catch {
                remaining.append(name)
                AGLogger.library.error("Orphan retry failed for \(name): \(error.localizedDescription)")
            }
        }
        orphanCleanupNames = remaining
        pendingOrphanCleanupCount = remaining.count
        persistOrphanQueue()
    }

    public func filteredItems(searchText: String, favoritesOnly: Bool, rawOnly: Bool, minRating: Int) -> [AGVaultItem] {
        items.filter { item in
            if favoritesOnly && !item.isFavorite { return false }
            if rawOnly && !item.isRAW { return false }
            if item.rating < minRating { return false }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !query.isEmpty {
                let haystack = ([item.lensLabel, item.processingMode.rawValue, item.recipe.style.look.rawValue] + item.tags)
                    .joined(separator: " ").lowercased()
                if !haystack.contains(query) { return false }
            }
            return true
        }
    }

    private func saveToPhotos(primaryData: Data, rawData: Data?, livePhotoMovieURL: URL?) async -> String? {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return nil }
        var placeholderIdentifier: String?
        let success: Bool = await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                if let rawData, rawData != primaryData {
                    let rawOptions = PHAssetResourceCreationOptions()
                    rawOptions.shouldMoveFile = false
                    request.addResource(with: .photo, data: rawData, options: rawOptions)
                    request.addResource(with: .alternatePhoto, data: primaryData, options: nil)
                } else {
                    request.addResource(with: .photo, data: primaryData, options: nil)
                }
                if let movieURL = livePhotoMovieURL {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    request.addResource(with: .pairedVideo, fileURL: movieURL, options: options)
                }
                placeholderIdentifier = request.placeholderForCreatedAsset?.localIdentifier
            }) { success, error in
                if let error { AGLogger.library.error("PhotoKit save failed: \(error.localizedDescription)") }
                continuation.resume(returning: success)
            }
        }
        return success ? placeholderIdentifier : nil
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([AGVaultItem].self, from: data) else {
            items = []
            return
        }
        items = decoded.sorted { $0.createdAt > $1.createdAt }
        if let firstItem = items.first {
            latestThumbnail = loadThumbnail(for: firstItem, maxDimension: 180)
        }
    }

    private func persistIndexStrict() throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: indexURL, options: .atomic)
    }

    private func removeOrQueueOrphans(_ names: [String]) {
        let fm = FileManager.default
        var newlyFailed: [String] = []
        for name in names {
            let url = vaultDirectory.appendingPathComponent(name, isDirectory: false)
            guard fm.fileExists(atPath: url.path) else { continue }
            do {
                try fm.removeItem(at: url)
            } catch {
                newlyFailed.append(name)
                AGLogger.library.error("Vault index updated, but leftover file removal failed for \(name): \(error.localizedDescription)")
            }
        }
        if !newlyFailed.isEmpty {
            let combined = Set(orphanCleanupNames).union(newlyFailed)
            orphanCleanupNames = Array(combined).sorted()
            pendingOrphanCleanupCount = orphanCleanupNames.count
            persistOrphanQueue()
            lastSaveError = "Saved library change, but \(newlyFailed.count) leftover file(s) queued for cleanup."
        }
    }

    private func loadOrphanQueue() {
        guard let data = try? Data(contentsOf: orphanQueueURL),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            orphanCleanupNames = []
            pendingOrphanCleanupCount = 0
            return
        }
        orphanCleanupNames = decoded
        pendingOrphanCleanupCount = decoded.count
    }

    private func persistOrphanQueue() {
        if orphanCleanupNames.isEmpty {
            try? FileManager.default.removeItem(at: orphanQueueURL)
            return
        }
        if let data = try? JSONEncoder().encode(orphanCleanupNames) {
            try? data.write(to: orphanQueueURL, options: .atomic)
        }
    }

    private static func isInsideTemporaryDirectory(_ url: URL) -> Bool {
        var tempPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        if !tempPath.hasSuffix("/") { tempPath += "/" }
        let targetPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        return targetPath.hasPrefix(tempPath)
    }

    private static func removeFiles(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func vaultError(_ message: String) -> NSError {
        NSError(
            domain: "com.mindgrind.igcam.vault",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
