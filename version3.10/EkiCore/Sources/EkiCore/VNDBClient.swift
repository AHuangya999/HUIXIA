// 向 https://api.vndb.org/kana/vn 用 POST 搜作品，sort=searchrank，最多 12 条，再下载封面字节。
// 封面不写在这里：调用方拿 Data 后交给 LibraryStore.saveCover，落到 storageRoot/Covers/<游戏UUID>.<ext>。
// 字段先带 titles.lang；这一组被拒就退到不含 titles 的字段。去空白后为空的标题不发请求。
import Foundation

public enum VNDBClient { // 无登录的 VNDB Kana API 客户端
    public static let userAgent = "Eki/1.0 (personal iPad galgame library)" // 搜索和下载都放在 User-Agent

    public static func search(title: String, session: URLSession = .shared) async throws -> [VNDBTitle] { // 按标题搜，成功时最多 12 条；空白标题返回 []
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 1 else { return [] } // 空字符串不打 API
        let fields = [
            "title,alttitle,titles.title,titles.lang,image.url,image.thumbnail,released,rating", // 先要别名语言，方便中日文对上
            "title,alttitle,image.url,image.thumbnail,released,rating" // 上一组字段被 API 拒绝时的退路
        ]
        var lastError: Error = EkiError("VNDB 没有返回结果")
        for field in fields {
            do {
                let results = try await request(title: trimmed, fields: field, session: session)
                return results // 第一组成功就不再试第二组
            } catch {
                lastError = error // 记住这次失败；两组都失败才抛
            }
        }
        throw lastError
    }

    public static func download(_ url: URL, session: URLSession = .shared) async throws -> Data { // GET 封面；状态码不在 200..<300 或 body 为空就抛
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw EkiError("封面下载失败") // 非 HTTP，或 4xx/5xx
        }
        guard !data.isEmpty else { throw EkiError("封面是空文件") }
        return data
    }

    public static func parse(data: Data) throws -> [VNDBTitle] { // 解析 {"results":[...]}；缺 id 或 title 的条目丢掉
        let object = try JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any], let results = root["results"] as? [[String: Any]] else {
            throw EkiError("VNDB 返回了无法识别的数据") // 没有 results 数组
        }
        return results.compactMap(parseTitle)
    }

    private static func request(title: String, fields: String, session: URLSession) async throws -> [VNDBTitle] { // POST https://api.vndb.org/kana/vn，filters 为 ["search","=",title]
        var request = URLRequest(url: URL(string: "https://api.vndb.org/kana/vn")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "filters": ["search", "=", title], // Kana 过滤器：搜索字段等于标题
            "fields": fields,
            "sort": "searchrank", // 按搜索相关度，不按发售日
            "results": 12 // 最多 12 条
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw EkiError("VNDB 搜索失败（\(http.statusCode)）") // 带上状态码；外层会换下一组 fields 再试
        }
        return try parse(data: data)
    }

    private static func parseTitle(_ item: [String: Any]) -> VNDBTitle? { // 一条 results 元素；没有字符串 id 或 title 就返回 nil
        guard let id = item["id"] as? String, let title = item["title"] as? String else { return nil }
        var alts: [String] = []
        if let alt = item["alttitle"] as? String, !alt.isEmpty { alts.append(alt) } // 例：CLANNAD 的 alttitle 是 クラナド
        if let titles = item["titles"] as? [[String: Any]] {
            for entry in titles {
                if let value = entry["title"] as? String, !value.isEmpty, value != title, !alts.contains(value) { // 跳过空的、和主标题相同的、已经收过的
                    alts.append(value)
                }
            }
        }
        let image = item["image"] as? [String: Any]
        return VNDBTitle(
            id: id,
            title: title,
            altTitles: alts,
            thumbnailURL: url(image?["thumbnail"]), // 列表小图
            imageURL: url(image?["url"]), // 存进 Covers/ 的大图
            released: item["released"] as? String,
            rating: item["rating"] as? Double
        )
    }

    private static func url(_ value: Any?) -> URL? { // 不是字符串，或字符串不是合法 URL，就返回 nil
        guard let text = value as? String else { return nil }
        return URL(string: text)
    }
}
