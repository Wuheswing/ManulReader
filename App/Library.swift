import SwiftUI
import PDFKit

@MainActor final class Library:ObservableObject {
    var items:[Volume] {catalog.filter(\.isVisible)}
    var privateBooks:[Volume] {catalog.filter{$0.privateBook==true && $0.removed != true}}
    var removedBooks:[Volume] {catalog.filter{$0.removed==true}}
    private var catalog:[Volume]=[] {
        willSet { if current==nil {objectWillChange.send()} }
        didSet { revision &+= 1 }
    }
    private var deferredProgress:Task<Void,Never>?
    private(set) var revision=0
    private let writer=DispatchQueue(label:"ink.catalog",qos:.utility)
    private var pendingWrite:DispatchWorkItem?
    @Published private(set) var connected=false
    @Published var current:Volume?
    @Published var status=""
    @Published var scanning=false
    @Published var downloads=Set<String>()
    @Published var message:String?
    @Published var filter="全部"
    private var worker:Task<Void,Never>?
    private var generation=UUID()
    var root:String { UserDefaults.standard.string(forKey:"directory") ?? "/漫画" }
    var reading:[Volume] { items.filter{$0.opened != nil}.sorted { $0.opened! > $1.opened! } }
    init() {
        Storage.prepare()
        connected = !Storage.token.isEmpty
        if let data=try? Data(contentsOf:Storage.catalog), let books=try? JSONDecoder().decode([Volume].self,from:data) { catalog=books }
        if catalog.isEmpty { catalog=Samples.items }
        #if targetEnvironment(simulator)
        if let url=ProcessInfo.processInfo.environment["TEST_PDF"] {
            current=Volume(id:"testing",series:"测试",title:"三页",origin:.test,path:url,bytes:Int64(ProcessInfo.processInfo.environment["TEST_SIZE"] ?? "") ?? 0)
        }
        #endif
    }
    func save() {
        deferredProgress?.cancel();deferredProgress=nil
        pendingWrite?.cancel()
        let snapshot=catalog
        let write=DispatchWorkItem { [weak self] in
            do {
                let keepSamples=snapshot.allSatisfy{$0.origin == .sample}
                let data=try JSONEncoder().encode(keepSamples ? snapshot:snapshot.filter{$0.origin != .sample})
                try data.write(to:Storage.catalog,options:.atomic)
            } catch {
                Task { @MainActor in self?.message="书库保存失败，检查设备空间。" }
            }
        }
        pendingWrite=write
        writer.async(execute:write)
    }
    func resetDemo() {
        if !catalog.contains(where:{$0.origin == .sample}) { catalog += Samples.items }
        filter="全部"
    }
    func open(_ item:Volume) { current=catalog.first{$0.id==item.id && $0.isVisible} }
    func openPrivate(_ item:Volume) { current=privateBooks.first{$0.id==item.id} }
    func edit(_ book:Volume,_ change:(inout Volume)->Void) {
        guard let i=catalog.firstIndex(where:{$0.id==book.id}) else {return}
        var updated=catalog[i]
        change(&updated)
        catalog[i]=updated
        save()
    }
    func rename(_ book:Volume,to value:String) {
        edit(book) { volume in
            let original=volume.originalTitle ?? volume.title
            volume.title=value.isEmpty ? original:value
            volume.originalTitle=volume.title==original ? nil:original
        }
    }
    func move(_ book:Volume,to value:String) {
        edit(book) { volume in
            let original=volume.originalSeries ?? volume.series
            volume.series=value.isEmpty ? original:value
            volume.originalSeries=volume.series==original ? nil:original
        }
    }
    func setJacket(_ book:Volume,id:UUID?) {
        guard let existing=catalog.first(where:{$0.id==book.id}) else {return}
        edit(book){$0.jacketID=id}
        if let url=existing.customCover {try? FileManager.default.removeItem(at:url)}
    }
    func deleteFromShelf(_ book:Volume) throws {
        guard !downloads.contains(book.id) else {throw Issue("请等下载完成后再删除")}
        if book.hasCopy {try FileManager.default.removeItem(at:book.fileURL)}
        if book.origin == .baidu {
            // A tombstone keeps the normal automatic scan from undoing deletion.
            edit(book){$0.removed=true}
        } else {
            catalog.removeAll{$0.id==book.id}
            if let url=book.customCover {try? FileManager.default.removeItem(at:url)}
            Bookmarks.shared.removeAll(for:book.id)
            save()
        }
        try? FileManager.default.removeItem(at:book.coverURL)
    }
    func progress(_ volume:Volume) {
        guard let i=catalog.firstIndex(where:{$0.id==volume.id}) else { return }
        var updated=catalog[i]
        updated.page=volume.page
        updated.part=volume.part
        updated.count=volume.count
        updated.done=volume.done
        updated.opened=volume.opened
        updated.hideHistory=nil
        updated.split=volume.split
        updated.rtl=volume.rtl
        catalog[i]=updated
        deferredProgress?.cancel()
        deferredProgress=Task { [weak self] in
            do {try await Task.sleep(for:.milliseconds(450))} catch {return}
            self?.save()
        }
    }
    func flushProgress() {
        if deferredProgress != nil {save()}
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
                catalog.removeAll{$0.origin == .sample}
                catalog.append(v)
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
        connected=false
        for item in catalog where item.origin == .baidu { try? FileManager.default.removeItem(at:item.coverURL) }
        catalog.removeAll{$0.origin == .baidu && !$0.hasCopy}
        status="已断开，离线卷保留"
        filter="全部"
        if catalog.isEmpty { catalog=Samples.items }
        save()
    }
    func connect(token:String,dir:String) async throws {
        let root="/"+dir.split(separator:"/").joined(separator:"/")
        let secret=token.trimmingCharacters(in:.whitespacesAndNewlines)
        _=try await Pan.list(root,token:secret)
        try Storage.saveToken(secret)
        connected=true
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
            var old=Dictionary(catalog.filter{$0.origin == .baidu}.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
            var received=[String:Volume]()
            var additions=[Volume]()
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
                        if received[id] != nil { continue }
                        let prior=old.removeValue(forKey:id)
                        var v=prior ?? Volume(id:id,series:series,title:name,origin:.baidu,path:entry.path)
                        v.title=name;v.series=series;v.path=entry.path;v.fs=entry.fs_id;v.bytes=entry.size ?? 0
                        received[id]=v
                        if prior==nil { additions.append(v) }
                    }
                    found=received.count
                    if !additions.isEmpty && (n==1 || n%6==0 || n==queue.count) {
                        catalog=catalog.filter{$0.origin != .sample}+additions
                        additions.removeAll(keepingCapacity:true)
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
            if !additions.isEmpty { catalog=catalog.filter{$0.origin != .sample}+additions }
            catalog=catalog.compactMap { book in
                guard book.origin == .baidu else { return book }
                guard let fresh=received[book.id] else { return errors==0 && !book.hasCopy && book.privateBook != true && book.removed != true ? nil:book }
                var updated=book
                if book.originalSeries==nil {updated.series=fresh.series} else {updated.originalSeries=fresh.series}
                if book.originalTitle==nil {updated.title=fresh.title} else {updated.originalTitle=fresh.title}
                updated.path=fresh.path;updated.bytes=fresh.bytes
                return updated
            }
            scanning=false
            status="已同步 \(found) 卷"+(errors>0 ? "，\(errors) 个目录失败":"")
            if catalog.isEmpty { catalog=Samples.items }
            save()
        }
    }
    func download(_ item:Volume) async {
        guard !downloads.contains(item.id),item.origin == .baidu,!item.hasCopy else { return }
        downloads.insert(item.id)
        defer { downloads.remove(item.id) }
        do {
            let url=try await Pan.downloadURL(item.fs,token:Storage.token)
            let session=URLSession(configuration:.ephemeral,delegate:Transfer(),delegateQueue:nil)
            defer { session.finishTasksAndInvalidate() }
            let (temp,response)=try await session.download(for:Transfer.request(url))
            guard (response as? HTTPURLResponse)?.statusCode==200,let pdf=CGPDFDocument(temp as CFURL),pdf.numberOfPages>0 else { throw Issue("下载的 PDF 无法打开") }
            if !item.hasCopy { try FileManager.default.moveItem(at:temp,to:item.fileURL) }
            revision &+= 1
            status="已下载 "+item.title
        } catch { message=error.localizedDescription }
    }
    func remove(_ v:Volume) {
        if v.hasCopy { try? FileManager.default.removeItem(at:v.fileURL) }
        if v.origin == .device { catalog.removeAll{$0.id==v.id} }
        revision &+= 1
        objectWillChange.send()
        save()
    }
}

struct ShelfQuery:Equatable {
    let revision:Int
    let filter:String
    let search:String
    let order:ShelfOrder
    let reversed:Bool
    let samples:Bool
}

struct ShelfSnapshot {
    var sets=[CollectionSet]()
    var history=[Volume]()
    static func make(_ books:[Volume],_ query:ShelfQuery) async throws -> Self {
        let job=Task.detached(priority:.userInitiated) {
            var visible=[Volume]()
            var snapshot=ShelfSnapshot()
            for book in books {
                try Task.checkCancellation()
                if !book.isVisible {continue}
                if !query.samples && book.origin == .sample { continue }
                switch query.filter {
                case "本地": if book.origin != .device { continue }
                case "已离线": if !book.hasCopy { continue }
                case "未读": if book.opened != nil { continue }
                case "百度网盘": if book.origin != .baidu { continue }
                default: break
                }
                visible.append(book)
            }
            let groups=Dictionary(grouping:visible) { $0.origin.rawValue+"|"+$0.series }
            var dates=[String:Date]()
            var progress=[String:Double]()
            for (id,group) in groups {
                try Task.checkCancellation()
                if !query.search.isEmpty && !group.contains(where:{$0.series.localizedCaseInsensitiveContains(query.search) || $0.title.localizedCaseInsensitiveContains(query.search)}) { continue }
                let sorted=group.sorted{$0.title.localizedStandardCompare($1.title) == .orderedAscending}
                if query.filter=="合集" && group.count<2 {continue}
                if query.order == .progress {progress[id]=group.reduce(0.0){$0+$1.progress}/Double(group.count)}
                if query.order == .latest { dates[id]=group.compactMap(\.opened).max() }
                snapshot.sets.append(CollectionSet(id:id,items:sorted))
            }
            snapshot.sets.sort { a,b in
                if query.order == .count && a.items.count != b.items.count {return a.items.count>b.items.count}
                if query.order == .progress {
                    let left=progress[a.id] ?? 0,right=progress[b.id] ?? 0
                    if left != right {return left>right}
                }
                let x=dates[a.id] ?? .distantPast,y=dates[b.id] ?? .distantPast
                if x != y { return x>y }
                if a.items[0].origin == .sample && b.items[0].origin == .sample { return a.id<b.id }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
            if query.reversed {snapshot.sets.reverse()}
            let included=Set(snapshot.sets.flatMap{$0.items.map(\.id)})
            snapshot.history=Array(visible.filter{$0.hideHistory != true && $0.opened != nil && included.contains($0.id)}.sorted{$0.opened! > $1.opened!}.prefix(15))
            return snapshot
        }
        return try await withTaskCancellationHandler(operation:{try await job.value},onCancel:{job.cancel()})
    }
}

actor CoverQueue {
    static let shared=CoverQueue()
    private let memory=NSCache<NSString,UIImage>()
    private var active=[String:Task<UIImage,Error>]()
    private var waiters=[CheckedContinuation<Void,Never>]()
    private var slots=2
    init(){memory.totalCostLimit=36*1024*1024}
    private func acquire() async {
        if slots>0 { slots-=1;return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { slots+=1 } else { waiters.removeFirst().resume() }
    }
    func image(_ item:Volume) async throws -> UIImage {
        let key=item.jacketID==nil && item.origin == .sample ? "demo/"+item.path:item.jacketKey
        try Task.checkCancellation()
        if let cached=memory.object(forKey:key as NSString) {return cached}
        if let current=active[key] { return try await current.value }
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        if let cached=memory.object(forKey:key as NSString) {return cached}
        if let current=active[key] { return try await current.value }
        let work=Task.detached(priority:.utility) {
            if let url=item.customCover,let image=UIImage(contentsOfFile:url.path) {return image.preparingForDisplay() ?? image}
            if item.origin == .sample { return try Samples.page(item,0) }
            if let image=UIImage(contentsOfFile:item.coverURL.path) { return image.preparingForDisplay() ?? image }
            let page=try await PDFBook(item).render(0,cover:true)
            try? page.image.jpegData(compressionQuality:0.85)?.write(to:item.coverURL,options:.atomic)
            return page.image
        }
        active[key]=work
        defer { active[key]=nil }
        let image=try await work.value
        let cost=(image.cgImage?.bytesPerRow ?? 0)*(image.cgImage?.height ?? 0)
        memory.setObject(image,forKey:key as NSString,cost:cost)
        return image
    }
}
