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
        let name = try newName(kind: kind, camera: camera, when: when, type: "jpg"), path = "\(dataDir)/\(name)"
        try Files.writeAtomic(path, reply.body, temporary: path + ".part")
        return name
    }

    /// Tên file chưa dùng, tương đối với thư mục dữ liệu; tạo sẵn thư mục.
    func newName(kind: String, camera: String, when: Date, type: String) throws -> String {
        let fm = FileManager.default, folder = "\(kind)/\(camera)", stem = ShopTime.stamp(when)
        try fm.createDirectory(atPath: "\(dataDir)/\(folder)", withIntermediateDirectories: true)
        var name = "\(folder)/\(stem).\(type)", n = 1
        while fm.fileExists(atPath: "\(dataDir)/\(name)") || fm.fileExists(atPath: "\(dataDir)/\(name).part") {
            n += 1
            name = "\(folder)/\(stem)_\(n).\(type)"
        }
        return name
    }
}
