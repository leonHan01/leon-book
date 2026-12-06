import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct RichArticleMediaRange: Equatable {
    let statusCode: Int
    let offset: UInt64
    let length: UInt64
    let totalLength: UInt64

    static func resolve(_ header: String?, totalLength: UInt64) -> Self {
        let full = Self(statusCode: 200, offset: 0, length: totalLength, totalLength: totalLength)
        let unsatisfied = Self(statusCode: 416, offset: 0, length: 0, totalLength: totalLength)
        guard let header = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              header.lowercased().hasPrefix("bytes="), !header.contains(",") else { return full }
        let parts = header.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return full }
        func number(_ value: Substring) -> UInt64? {
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return UInt64(value)
        }
        if parts[0].isEmpty {
            guard let suffix = number(parts[1]) else { return full }
            guard suffix > 0, totalLength > 0 else { return unsatisfied }
            let length = min(suffix, totalLength)
            return Self(statusCode: 206, offset: totalLength - length, length: length, totalLength: totalLength)
        }
        guard let start = number(parts[0]) else { return full }
        let requestedEnd: UInt64
        if parts[1].isEmpty { requestedEnd = totalLength > 0 ? totalLength - 1 : 0 }
        else if let end = number(parts[1]) { requestedEnd = end }
        else { return full }
        guard start < totalLength, requestedEnd >= start else { return unsatisfied }
        let end = min(requestedEnd, totalLength - 1)
        return Self(statusCode: 206, offset: start, length: end - start + 1, totalLength: totalLength)
    }

    func response(url: URL, mimeType: String, extraHeaders: [String: String] = [:]) -> HTTPURLResponse {
        var headers = ["Content-Type": mimeType, "Content-Length": String(length), "Accept-Ranges": "bytes"]
        for (name, value) in extraHeaders { headers[name] = value }
        if statusCode == 206 { headers["Content-Range"] = "bytes \(offset)-\(offset + length - 1)/\(totalLength)" }
        else if statusCode == 416 { headers["Content-Range"] = "bytes */\(totalLength)" }
        return HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
    }
}

/// Each request holds one chunk while its consumer delivers it to WebKit. There
/// is no unbounded AsyncStream buffer or detached producer reading ahead.
private actor RichArticleMediaFile {
    let url: URL
    private var handle: FileHandle?
    private var remaining: UInt64 = 0

    init(url: URL) { self.url = url }

    func prepare(rangeHeader: String?) throws -> RichArticleMediaRange {
        try Task.checkCancellation()
        let opened = try FileHandle(forReadingFrom: url)
        handle = opened
        let length = try opened.seekToEnd()
        let range = RichArticleMediaRange.resolve(rangeHeader, totalLength: length)
        remaining = range.length
        if remaining > 0 { try opened.seek(toOffset: range.offset) }
        return range
    }

    func nextChunk() throws -> Data? {
        try Task.checkCancellation()
        guard remaining > 0, let handle else { return nil }
        guard let data = try handle.read(upToCount: Int(min(remaining, UInt64(RichArticleMediaResponse.chunkSize)))),
              !data.isEmpty else { throw URLError(.cannotDecodeRawData) }
        remaining -= UInt64(data.count)
        try Task.checkCancellation()
        return data
    }

    func close() {
        try? handle?.close()
        handle = nil
    }

    deinit { try? handle?.close() }
}

private actor RichArticleMediaStreamGate {
    static let shared = RichArticleMediaStreamGate(limit: 4)
    private let limit: Int
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async throws {
        try Task.checkCancellation()
        if active < limit {
            active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        active = max(0, active - 1)
    }

    private func cancelWaiter(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
        }
    }
}

enum RichArticleMediaResponse {
    static let chunkSize = 256 * 1024

    @MainActor
    static func send(
        fileURL: URL, request: URLRequest,
        extraHeaders: [String: String] = [:],
        onResponse: (URLResponse) -> Void,
        onData: (Data) -> Void
    ) async throws {
        try Task.checkCancellation()
        guard let responseURL = request.url else { throw URLError(.badURL) }
        let rangeHeader = request.value(forHTTPHeaderField: "Range")
        let requestedPixels = URLComponents(url: responseURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "maxPixelSize" })?.value.flatMap(Int.init)
        var effectiveURL = fileURL
        var overrideMimeType: String?
        if let requestedPixels, requestedPixels > 0 {
            if let thumbnailURL = try await RichArticleMediaThumbnail.shared.thumbnailFile(
                from: fileURL, maxPixelSize: requestedPixels
            ) {
                effectiveURL = thumbnailURL
                overrideMimeType = "image/png"
            } else if let png = try await RichArticleMediaThumbnail.shared.png(
                from: fileURL, maxPixelSize: requestedPixels
            ) {
                let range = RichArticleMediaRange.resolve(rangeHeader, totalLength: UInt64(png.count))
                try Task.checkCancellation()
                onResponse(range.response(url: responseURL, mimeType: "image/png", extraHeaders: extraHeaders))
                if request.httpMethod != "HEAD" {
                    var offset = Int(range.offset), remaining = Int(range.length)
                    while remaining > 0 {
                        try Task.checkCancellation()
                        let count = min(chunkSize, remaining)
                        onData(png.subdata(in: offset..<(offset + count)))
                        offset += count; remaining -= count
                        await Task.yield()
                    }
                }
                try Task.checkCancellation()
                return
            }
        }

        try await RichArticleMediaStreamGate.shared.acquire()
        let file = RichArticleMediaFile(url: effectiveURL)
        do {
            let range = try await file.prepare(rangeHeader: rangeHeader)
            try Task.checkCancellation()
            let mime = overrideMimeType
                ?? UTType(filenameExtension: effectiveURL.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
            onResponse(range.response(url: responseURL, mimeType: mime, extraHeaders: extraHeaders))
            if request.httpMethod != "HEAD" {
                while let chunk = try await file.nextChunk() {
                    try Task.checkCancellation()
                    onData(chunk)
                }
            }
            try Task.checkCancellation()
            await file.close()
            await RichArticleMediaStreamGate.shared.release()
        } catch {
            await file.close()
            await RichArticleMediaStreamGate.shared.release()
            throw error
        }
    }
}

/// Reuses the native disk thumbnail cache directly so rich articles stream
/// pre-encoded PNG thumbnails without decoding into CGImage and re-encoding PNG.
actor RichArticleMediaThumbnail {
    static let shared = RichArticleMediaThumbnail()
    private static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "bmp", "tif", "tiff"
    ]
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private let generationGate = RichArticleMediaStreamGate(limit: 2)

    func thumbnailFile(from url: URL, maxPixelSize requestedSize: Int) async throws -> URL? {
        try Task.checkCancellation()
        let size = min(max(1, requestedSize), 2400)
        // GIF, SVG, PDF and unfamiliar formats retain their original behavior.
        // ImageIO's frame count also protects animated PNG/WebP and multipage TIFF.
        guard Self.supportedExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(url.standardizedFileURL.path)|\(fileSize)|\(modified)|\(size)"
        if let existing = await NativeImagePipeline.shared.cachedThumbnailURL(from: url, maxPixelSize: size) {
            return existing
        }
        guard shouldDownsample(url, maxPixelSize: size) else { return nil }
        if let existingTask = inFlight[key] {
            let result = await existingTask.value
            try Task.checkCancellation()
            return result
        }
        let gate = generationGate
        let task = Task.detached(priority: .utility) { () -> URL? in
            do { try await gate.acquire() } catch { return nil }
            defer { Task { await gate.release() } }
            return await NativeImagePipeline.shared.ensureThumbnailFile(from: url, maxPixelSize: size)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        try Task.checkCancellation()
        return result
    }

    func png(from url: URL, maxPixelSize requestedSize: Int) async throws -> Data? {
        if let fileURL = try await thumbnailFile(from: url, maxPixelSize: requestedSize) {
            try Task.checkCancellation()
            return try? Data(contentsOf: fileURL)
        }
        try Task.checkCancellation()
        let size = min(max(1, requestedSize), 2400)
        guard Self.supportedExtensions.contains(url.pathExtension.lowercased()),
              shouldDownsample(url, maxPixelSize: size) else { return nil }
        let result = await NativeImagePipeline.shared.image(from: url, mode: .thumbnail(maxPixelSize: size))
        try Task.checkCancellation()
        guard let image = result.image,
              let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]) else { return nil }
        return data
    }

    private func shouldDownsample(_ url: URL, maxPixelSize size: Int) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) > size else { return false }
        return true
    }
}
