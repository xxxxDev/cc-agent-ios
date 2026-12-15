import Foundation

/// Upload in parts, the PWA's protocol (src/js/uploadParts.js; server attachments.js):
/// start, PUT each part at its offset in order, resync on 409, wait on 429.
struct UploadedFile: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String?
    let size: Int?
}

struct Uploader: Sendable {
    let client: APIClient
    /// `conversations/<id>/uploads` or `host-uploads` (no leading slash: under /api).
    let base: String

    static let MB = 1024 * 1024

    /// The part size the PWA uses: at most ~40 parts, never under 8 MB, never above the server's.
    static func partSize(fileSize: Int, serverChunk: Int) -> Int {
        let wanted = max(8 * MB, Int((Double(fileSize) / 40.0 / Double(MB)).rounded(.up)) * MB)
        return max(1, min(serverChunk, wanted))
    }

    private struct Start: Decodable { let uploadId: String; let chunkBytes: Int?; let received: Int? }
    private struct Part: Decodable { let received: Int?; let done: Bool?; let id: String?; let name: String?; let size: Int? }

    func upload(file url: URL, name: String, progress: @Sendable (Double) -> Void = { _ in }) async throws -> UploadedFile {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { throw APIError(status: 0, message: L.t("檔案是空的", "The file is empty"), code: "EMPTY", retryAfter: nil, body: nil) }
        let start: Start = try await client.call("POST", base, json: ["name": name, "size": size])
        let part = Uploader.partSize(fileSize: size, serverChunk: start.chunkBytes ?? 90 * Uploader.MB)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var offset = start.received ?? 0
        var tries = 0, slows = 0
        do {
            while true {
                try Task.checkCancellation()
                try handle.seek(toOffset: UInt64(offset))
                let chunk = try handle.read(upToCount: part) ?? Data()
                var req = client.makeRequest("PUT", "\(base)/\(start.uploadId)", query: ["offset": String(offset)], body: chunk, contentType: "application/octet-stream")
                req.timeoutInterval = 300
                do {
                    let (d, _) = try await client.send(req, retries: 0)
                    let r: Part = try client.decode(d)
                    tries = 0
                    if r.done == true || r.id != nil, let id = r.id {
                        progress(1)
                        return UploadedFile(id: id, name: r.name ?? name, size: r.size ?? size)
                    }
                    offset = r.received ?? offset + chunk.count
                    progress(Double(offset) / Double(size))
                    if offset >= size {
                        // Finished but the reply did not say so: ask.
                        let s: Part = try await client.get("\(base)/\(start.uploadId)")
                        if let id = s.id { return UploadedFile(id: id, name: s.name ?? name, size: s.size ?? size) }
                    }
                } catch let e as APIError {
                    if e.status == 409, let b = e.body, let obj = try? JSONSerialization.jsonObject(with: b) as? [String: Any], let rec = obj["received"] as? Int {
                        offset = rec; continue
                    }
                    if e.status == 429, slows < 10 {
                        slows += 1
                        try await Task.sleep(for: .seconds(min(300, max(1, e.retryAfter ?? 30))))
                        continue
                    }
                    let retriable = e.status == 0 || (e.status >= 500 && e.status != 507)
                    if retriable, tries < 6 {
                        tries += 1
                        try await Task.sleep(for: .seconds(min(16, pow(2, Double(tries - 1)))))
                        // Ask where the server is before resending.
                        if let s: Part = try? await client.get("\(base)/\(start.uploadId)") {
                            if let id = s.id, s.done == true { return UploadedFile(id: id, name: s.name ?? name, size: s.size ?? size) }
                            offset = s.received ?? offset
                        }
                        continue
                    }
                    throw e
                }
            }
        } catch {
            _ = try? await client.send(client.makeRequest("DELETE", "\(base)/\(start.uploadId)"), retries: 0)
            throw error
        }
    }
}
