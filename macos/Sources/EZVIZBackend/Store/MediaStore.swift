import Foundation

struct DownloadError: Error, CustomStringConvertible { let description: String }

/// Lưu ảnh vào `<loại>/<camera>/<YYYY-MM-DD_HH-MM-SS>[_N].jpg` (001 data-model.md §5).
struct MediaStore {
    private static let log = Log("store.media")
    let dataDir: String
    let http: HTTPTransport

    /// Tải URL về file; trả đường dẫn tương đối với thư mục dữ liệu.
    func download(_ url: String, kind: String, camera: String, when: Date) async throws -> String {
        let shown = Redactor.redact(url)
        let reply: HTTPReply
        do { reply = try await http.get(url) } catch {
            Self.log.warning("Tải \(shown) lỗi: \(error)")
            throw DownloadError(description: "Lỗi mạng khi tải \(shown)")
        }
        guard reply.status == 200 else {
            if reply.blockedByProxy {
                throw DownloadError(description: "proxy của mạng đang dùng chặn máy chủ ảnh EZVIZ \(URL(string: url)?.host ?? "") "
                    + "(HTTP 403 từ proxy). Đổi sang mạng khác (wifi nhà, 4G) hoặc nhờ quản trị mạng mở cổng này")
            }
            throw DownloadError(description: "HTTP \(reply.status) khi tải \(shown)")
        }
        guard !reply.body.isEmpty else { throw DownloadError(description: "File rỗng khi tải \(shown)") }
        let folder = "\(dataDir)/\(kind)/\(camera)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let stem = ShopTime.stamp(when)
        var name = stem + ".jpg", n = 1
        while FileManager.default.fileExists(atPath: "\(folder)/\(name)") || FileManager.default.fileExists(atPath: "\(folder)/\(name).part") {
            n += 1
            name = "\(stem)_\(n).jpg"
        }
        try Files.writeAtomic("\(folder)/\(name)", reply.body, temporary: "\(folder)/\(name).part")
        return "\(kind)/\(camera)/\(name)"
    }
}
