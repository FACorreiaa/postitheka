import CoreTransferable
import PhotosUI
import PostithekaKit
import SwiftUI
import UniformTypeIdentifiers

/// A picked file, copied to a folder of the app's own so it can be uploaded
/// after the picker has gone.
nonisolated struct ImportedMedia: Sendable {
    let file: URL
    let contentType: String
    let size: Int64
    /// Length and shown size of a video, read from the file (VID-001).
    var video: VideoFacts?
}

nonisolated enum MediaImport {
    /// Photos come out as JPEG: the library's HEIC is not something most
    /// platforms accept. Videos come as they are; the composer converts them (IOS-004).
    static func load(_ item: PhotosPickerItem) async throws -> ImportedMedia? {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { return nil }
            return await video(movie.url)
        }
        guard let data = try await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data)
        else { return nil }
        return try photo(image)
    }

    /// A file the share extension left (IOS-005), already in `folder`, made into the same as if it
    /// had been picked. A picture iOS cannot read goes up as it is, for the stamps to judge.
    @concurrent static func load(shared file: URL) async -> ImportedMedia {
        let type = UTType(filenameExtension: file.pathExtension)
        if type?.conforms(to: .movie) == true { return await video(file) }
        guard let image = UIImage(contentsOfFile: file.path), let photo = try? photo(image) else {
            return ImportedMedia(file: file, contentType: type?.preferredMIMEType ?? "application/octet-stream", size: fileSize(file))
        }
        try? FileManager.default.removeItem(at: file)
        return photo
    }

    private static func video(_ file: URL) async -> ImportedMedia {
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "video/mp4"
        return ImportedMedia(file: file, contentType: type, size: fileSize(file), video: await VideoFacts.read(from: file))
    }

    private static func photo(_ image: UIImage) throws -> ImportedMedia? {
        guard let jpeg = image.jpegData(compressionQuality: 0.9) else { return nil }
        let url = newURL(extension: "jpg")
        try jpeg.write(to: url)
        return ImportedMedia(file: url, contentType: "image/jpeg", size: Int64(jpeg.count))
    }

    /// Not the temporary directory: iOS may empty that while the app is in the background and
    /// an upload is still reading from it.
    private static let folder = URL.applicationSupportDirectory.appending(path: "Attachments", directoryHint: .isDirectory)

    /// Empties the folder. Only at launch: a draft lives in memory, so its files outlive it.
    static func clear() {
        try? FileManager.default.removeItem(at: folder)
    }

    static func newURL(extension ext: String) -> URL {
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var kept = folder, values = URLResourceValues()
            values.isExcludedFromBackup = true // copies of what is in the photo library
            try? kept.setResourceValues(values)
        }
        return folder.appending(path: UUID().uuidString).appendingPathExtension(ext)
    }

    static func fileSize(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    }
}

nonisolated private struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let url = MediaImport.newURL(extension: received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: url)
            return Self(url: url)
        }
    }
}
