import Foundation

public enum VNDBClient {
    public static let userAgent = "Eki/1.0 (personal iPad galgame library)"

    public static func search(title: String, session: URLSession = .shared) async throws -> [VNDBTitle] {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 1 else { return [] }
        let fields = [
            "title,alttitle,titles.title,titles.lang,image.url,image.thumbnail,released,rating",
            "title,alttitle,image.url,image.thumbnail,released,rating"
        ]
        var lastError: Error = EkiError("VNDB 没有返回结果")
        for field in fields {
            do {
                let results = try await request(title: trimmed, fields: field, session: session)
                return results
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    public static func download(_ url: URL, session: URLSession = .shared) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw EkiError("封面下载失败")
        }
        guard !data.isEmpty else { throw EkiError("封面是空文件") }
        return data
    }

    public static func parse(data: Data) throws -> [VNDBTitle] {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any], let results = root["results"] as? [[String: Any]] else {
            throw EkiError("VNDB 返回了无法识别的数据")
        }
        return results.compactMap(parseTitle)
    }

    private static func request(title: String, fields: String, session: URLSession) async throws -> [VNDBTitle] {
        var request = URLRequest(url: URL(string: "https://api.vndb.org/kana/vn")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "filters": ["search", "=", title],
            "fields": fields,
            "sort": "searchrank",
            "results": 12
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw EkiError("VNDB 搜索失败（\(http.statusCode)）")
        }
        return try parse(data: data)
    }

    private static func parseTitle(_ item: [String: Any]) -> VNDBTitle? {
        guard let id = item["id"] as? String, let title = item["title"] as? String else { return nil }
        var alts: [String] = []
        if let alt = item["alttitle"] as? String, !alt.isEmpty { alts.append(alt) }
        if let titles = item["titles"] as? [[String: Any]] {
            for entry in titles {
                if let value = entry["title"] as? String, !value.isEmpty, value != title, !alts.contains(value) {
                    alts.append(value)
                }
            }
        }
        let image = item["image"] as? [String: Any]
        return VNDBTitle(
            id: id,
            title: title,
            altTitles: alts,
            thumbnailURL: url(image?["thumbnail"]),
            imageURL: url(image?["url"]),
            released: item["released"] as? String,
            rating: item["rating"] as? Double
        )
    }

    private static func url(_ value: Any?) -> URL? {
        guard let text = value as? String else { return nil }
        return URL(string: text)
    }
}
