import SwiftUI
import PDFKit

@MainActor final class Library:ObservableObject {
    @Published var items:[Volume]=[]
    @Published var current:Volume?
    @Published var status=""
    @Published var scanning=false
    @Published var downloads=Set<String>()
    @Published var message:String?
    @Published var filter="全部"
    private var worker:Task<Void,Never>?
    private var generation=UUID()
    var connected:Bool { !Storage.token.isEmpty }
    var root:String { UserDefaults.standard.string(forKey:"directory") ?? "/漫画" }
    var reading:[Volume] { items.filter{$0.opened != nil}.sorted { $0.opened! > $1.opened! } }
    var visible:[Volume] {
        switch filter {
        case "本地":return items.filter{$0.origin == .device}
        case "已离线":return items.filter{$0.hasCopy}
        case "未读":return items.filter{$0.opened==nil}
        case "百度网盘":return items.filter{$0.origin == .baidu}
        default:return items
        }
    }
    func series(_ query:String="",sortedByRecent:Bool=false)->[CollectionSet] {
        let groups=Dictionary(grouping:visible) { $0.origin.rawValue+"|"+$0.series }
        var result=[CollectionSet]()
        for (id,books) in groups where query.isEmpty || books.contains(where:{$0.series.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query)}) {
            let ordered=books.sorted{$0.title.localizedStandardCompare($1.title) == .orderedAscending}
            result.append(CollectionSet(id:id,items:ordered))
        }
        return result.sorted { a,b in
            if sortedByRecent {
                let x=a.items.compactMap(\.opened).max() ?? .distantPast
                let y=b.items.compactMap(\.opened).max() ?? .distantPast
                if x != y { return x>y }
            }
            if a.items[0].origin == .sample && b.items[0].origin == .sample { return a.id < b.id }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
    init() {
        Storage.prepare()
        if let data=try? Data(contentsOf:Storage.catalog), let books=try? JSONDecoder().decode([Volume].self,from:data) { items=books }
        if items.isEmpty { items=Samples.items }
        #if targetEnvironment(simulator)
        if let url=ProcessInfo.processInfo.environment["TEST_PDF"] {
            current=Volume(id:"testing",series:"测试",title:"三页",origin:.test,path:url,bytes:Int64(ProcessInfo.processInfo.environment["TEST_SIZE"] ?? "") ?? 0)
        }
        #endif
    }
    func save() {
        do { try JSONEncoder().encode(items.filter{$0.origin != .sample || items.allSatisfy{$0.origin == .sample}}).write(to:Storage.catalog,options:.atomic) }
        catch { message="书库保存失败，检查设备空间。" }
    }
    func resetDemo() {
        if !items.contains(where:{$0.origin == .sample}) { items += Samples.items }
        filter="全部"
    }
    func open(_ item:Volume) { current=items.first(where:{$0.id==item.id}) ?? item }
    func progress(_ volume:Volume) {
        guard let i=items.firstIndex(where:{$0.id==volume.id}) else { return }
        items[i]=volume
        save()
    }
    func addLocal(_ urls:[URL]) async {
        for url in urls {
            let dest=UUID().uuidString
            let name=url.deletingPathExtension().lastPathComponent
            var v=Volume(id:dest,series:Volume.inferredSeries(name),title:name,origin:.device,path:url.lastPathComponent)
            let target=v.fileURL
            do {
                v.count=try await Task.detached {
                    let scope=url.startAccessingSecurityScopedResource()
                    defer { if scope { url.stopAccessingSecurityScopedResource() } }
                    guard let pdf=CGPDFDocument(url as CFURL),pdf.isUnlocked,pdf.numberOfPages>0 else { throw Issue("无法导入 \(name)，请检查 PDF 是否已加密。") }
                    try FileManager.default.copyItem(at:url,to:target)
                    return pdf.numberOfPages
                }.value
                items.removeAll{$0.origin == .sample}
                items.append(v)
                filter="全部"
                save()
            } catch { message=error.localizedDescription }
        }
    }
    func cancel() {
        worker?.cancel()
        generation=UUID()
        scanning=false
        status="已暂停，已有书籍保留"
    }
    func disconnect() {
        cancel()
        try? Storage.saveToken("")
        for item in items where item.origin == .baidu { try? FileManager.default.removeItem(at:item.coverURL) }
        items.removeAll{$0.origin == .baidu && !$0.hasCopy}
        status="已断开，离线卷保留"
        filter="全部"
        if items.isEmpty { items=Samples.items }
        save()
    }
    func connect(token:String,dir:String) async throws {
        let root="/"+dir.split(separator:"/").joined(separator:"/")
        let secret=token.trimmingCharacters(in:.whitespacesAndNewlines)
        _=try await Pan.list(root,token:secret)
        try Storage.saveToken(secret)
        UserDefaults.standard.set(root,forKey:"directory")
        scan()
    }
    func scan() {
        let secret=Storage.token
        guard !secret.isEmpty else { return }
        cancel()
        let stamp=generation
        let start=root
        scanning=true
        status="正在读取 "+start
        worker=Task {
            var queue=[start], seen=Set([start])
            var n=0,found=0,errors=0
            var old=Dictionary(items.filter{$0.origin == .baidu}.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
            var received=[String:Volume]()
            while n<queue.count {
                guard stamp==generation,!Task.isCancelled else { return }
                let dir=queue[n]
                n+=1
                do {
                    let list=try await Pan.list(dir,token:secret)
                    guard stamp==generation else { return }
                    for entry in list {
                        if entry.isdir==1 {
                            if seen.insert(entry.path).inserted { queue.append(entry.path) }
                            continue
                        }
                        guard entry.server_filename.lowercased().hasSuffix(".pdf") else { continue }
                        let id=Volume.key("bd/\(entry.fs_id)")
                        let name=(entry.server_filename as NSString).deletingPathExtension
                        let series=dir==start ? Volume.inferredSeries(name):(dir as NSString).lastPathComponent
                        var v=old.removeValue(forKey:id) ?? Volume(id:id,series:series,title:name,origin:.baidu,path:entry.path)
                        v.title=name;v.series=series;v.path=entry.path;v.fs=entry.fs_id;v.bytes=entry.size ?? 0
                        received[id]=v
                    }
                    if received.count != found {
                        found=received.count
                        let existing=Set(items.map(\.id))
                        items.removeAll{$0.origin == .sample}
                        items+=received.values.filter{!existing.contains($0.id)}
                    }
                    status="已读 \(n) / \(queue.count) 个目录 · \(found) 卷"
                } catch {
                    guard stamp==generation else { return }
                    errors+=1
                    if dir==start { status=error.localizedDescription;scanning=false;return }
                }
                if n<queue.count { try? await Task.sleep(nanoseconds:280_000_000) }
            }
            guard stamp==generation else { return }
            items=items.compactMap { book in
                guard book.origin == .baidu else { return book }
                guard let fresh=received[book.id] else { return errors==0 && !book.hasCopy ? nil:book }
                var updated=book
                updated.series=fresh.series;updated.path=fresh.path;updated.title=fresh.title;updated.bytes=fresh.bytes
                return updated
            }
            scanning=false
            status="已同步 \(found) 卷"+(errors>0 ? "，\(errors) 个目录失败":"")
            if items.isEmpty { items=Samples.items }
            save()
        }
    }
    func download(_ item:Volume) async {
        guard !downloads.contains(item.id),item.origin == .baidu else { return }
        downloads.insert(item.id)
        defer { downloads.remove(item.id) }
        do {
            let url=try await Pan.downloadURL(item.fs,token:Storage.token)
            let session=URLSession(configuration:.ephemeral,delegate:Transfer(),delegateQueue:nil)
            defer { session.finishTasksAndInvalidate() }
            let (temp,response)=try await session.download(for:Transfer.request(url))
            guard (response as? HTTPURLResponse)?.statusCode==200,let pdf=CGPDFDocument(temp as CFURL),pdf.numberOfPages>0 else { throw Issue("下载的 PDF 无法打开") }
            if !item.hasCopy { try FileManager.default.moveItem(at:temp,to:item.fileURL) }
            status="已下载 "+item.title
        } catch { message=error.localizedDescription }
    }
    func remove(_ v:Volume) {
        if v.hasCopy { try? FileManager.default.removeItem(at:v.fileURL) }
        if v.origin == .device { items.removeAll{$0.id==v.id} }
        objectWillChange.send()
        save()
    }
}

actor CoverQueue {
    static let shared=CoverQueue()
    private var busy=0
    private let memory=NSCache<NSString,UIImage>()
    init(){memory.countLimit=85}
    func image(_ item:Volume) async throws -> UIImage {
        if let cached=memory.object(forKey:item.id as NSString) {return cached}
        while busy>=2 { try await Task.sleep(nanoseconds:120_000_000) }
        try Task.checkCancellation()
        busy+=1
        defer { busy-=1 }
        if let image=UIImage(contentsOfFile:item.coverURL.path) { memory.setObject(image,forKey:item.id as NSString);return image }
        let image:UIImage
        if item.origin == .sample { image=try Samples.page(item,0) }
        else {
            let page=try await PDFBook(item,token:Storage.token).render(0,cover:true)
            image=page.image
            try? image.jpegData(compressionQuality:0.85)?.write(to:item.coverURL,options:.atomic)
        }
        memory.setObject(image,forKey:item.id as NSString)
        return image
    }
}
