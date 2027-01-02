import SwiftUI
import Security
import CryptoKit

enum Origin: String, Codable {
    case device, baidu, sample, test
    var label: String {
        switch self {
        case .device: return "本地"
        case .baidu: return "百度网盘"
        case .sample: return "样书"
        case .test: return "测试"
        }
    }
}

struct Volume: Identifiable, Codable, Hashable {
    var id: String
    var series: String
    var title: String
    var origin: Origin
    var path: String
    var fs: Int64 = 0
    var bytes: Int64 = 0
    var page = 0
    var part = 0
    var count = 0
    var opened: Date?
    var done = false
    var rtl: Bool?
    var split: Bool?
    // Optional so catalogs created before 1.5 still decode.
    var originalTitle:String?
    var originalSeries:String?
    var jacketID:UUID?
    var privateBook:Bool?
    var hideHistory:Bool?
    var removed:Bool?
    var isVisible:Bool {privateBook != true && removed != true}
    var jacketKey:String {id+"/"+(jacketID?.uuidString ?? "pdf")}
    var customCover:URL? {jacketID.map{Storage.jackets.appendingPathComponent($0.uuidString+".jpg")}}
    var progress: Double {
        done ? 1 : (count > 0 ? min(0.99, Double(page+1)/Double(count)) : 0)
    }
    var coverURL: URL { Storage.covers.appendingPathComponent(id+".jpg") }
    var fileURL: URL { Storage.books.appendingPathComponent(id+".pdf") }
    var hasCopy: Bool { FileManager.default.fileExists(atPath:fileURL.path) }
    var author: String { origin == .sample ? "墨架编辑部" : "未知作者" }
    static func key(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined()
    }
    static func inferredSeries(_ title: String) -> String {
        let s = title.replacingOccurrences(of: #"(?i)[\s_.-]*(?:vol(?:ume)?[.\s_-]*|第)?[0-9]{1,4}[卷册話话回]?$"#, with: "", options: .regularExpression)
        return s.isEmpty ? title : s
    }
}
struct CollectionSet: Identifiable {
    let id: String
    var title: String { items.first?.series ?? "" }
    var items: [Volume]
    var next: Volume { items.filter { !$0.done && $0.opened != nil }.max(by:{ $0.opened! < $1.opened! }) ?? items.first(where:{!$0.done}) ?? items[0] }
}
enum Storage {
    static let root = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
    static let books = root.appendingPathComponent("Books",isDirectory:true)
    static let covers = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("Jackets",isDirectory:true)
    static let jackets = root.appendingPathComponent("CustomJackets",isDirectory:true)
    static let catalog = root.appendingPathComponent("Library.json")
    static func prepare() {
        for dir in [books,covers,jackets] { try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true) }
    }
    static func saveToken(_ token: String) throws {
        let q = tokenQuery
        if token.isEmpty { SecItemDelete(q as CFDictionary); return }
        let data = Data(token.utf8)
        let status = SecItemUpdate(q as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status == errSecSuccess { return }
        var insert = q
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard status == errSecItemNotFound, SecItemAdd(insert as CFDictionary,nil) == errSecSuccess else {
            throw Issue("无法写入钥匙串，请确认签名支持钥匙串。")
        }
    }
    private static var tokenQuery: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"MochiShelf",kSecAttrAccount as String:"xpan"]
    }
    static var token: String {
        var q=tokenQuery
        q[kSecReturnData as String]=true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess, let bytes=result as? Data else { return "" }
        return String(decoding:bytes,as:UTF8.self)
    }
}
struct Issue: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription=text }
}

enum Pan {
    struct File: Decodable {
        let fs_id: Int64
        let server_filename: String
        let path: String
        let isdir: Int
        let size: Int64?
        let server_mtime: Int64?
    }
    struct Listing: Decodable { let errno: Int; let list: [File]? }
    struct Meta: Decodable {
        struct Link: Decodable { let dlink: String? }
        let errno: Int
        let list: [Link]?
    }
    static func api(_ route:String, params:[String:String],token:String) async throws -> Data {
        guard !token.isEmpty else { throw Issue("请先在来源中填写百度网盘 Access Token。") }
        var url=URLComponents(string:"https://pan.baidu.com/rest/2.0/xpan/"+route)!
        url.queryItems=(params.merging(["access_token":token]) { _,b in b }).map { URLQueryItem(name:$0.key,value:$0.value) }
        url.percentEncodedQuery=url.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let addr=url.url else { throw Issue("无效的网盘路径") }
        var req=URLRequest(url:addr,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:30)
        req.setValue("pan.baidu.com",forHTTPHeaderField:"User-Agent")
        let (data,response)=try await URLSession.shared.data(for:req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Issue("百度网盘接口暂时不可用，请检查网络或授权。") }
        return data
    }
    static func validate(_ code: Int) throws {
        if [-6,110,111].contains(code) { throw Issue("百度网盘授权已失效，请更新 Access Token。") }
        if code != 0 { throw Issue("百度网盘错误 \(code)，请检查目录、授权和访问频率。") }
    }
    static func list(_ dir:String,token:String) async throws -> [File] {
        var all=[File]()
        while true {
            let d=try await api("file",params:["method":"list","dir":dir,"order":"name","start":"\(all.count)","limit":"1000","web":"web"],token:token)
            let response=try JSONDecoder().decode(Listing.self,from:d)
            try validate(response.errno)
            let files=response.list ?? []
            guard files.isEmpty || files.first?.fs_id != all.first?.fs_id else { throw Issue("目录分页重复，请重新扫描。") }
            all+=files
            if files.count < 1000 { return all }
            try Task.checkCancellation()
        }
    }
    static func downloadURL(_ id:Int64,token:String) async throws -> URL {
        let d=try await api("multimedia",params:["method":"filemetas","fsids":"[\(id)]","dlink":"1"],token:token)
        let response=try JSONDecoder().decode(Meta.self,from:d)
        try validate(response.errno)
        guard let link=response.list?.first?.dlink, var u=URLComponents(string:link),
              let host=u.host?.lowercased(), ["baidu.com","baidupcs.com","bdstatic.com"].contains(where:{host == $0 || host.hasSuffix("."+$0)}) else {
            throw Issue("未取得可用的百度直链，请检查应用文件读取权限。")
        }
        u.scheme="https"
        let encoded=token.addingPercentEncoding(withAllowedCharacters:.alphanumerics) ?? ""
        u.percentEncodedQuery=(u.percentEncodedQuery.map{$0+"&"} ?? "")+"access_token="+encoded
        guard let addr=u.url else { throw Issue("网盘直链异常") }
        return addr
    }
}
