import UIKit
import CoreGraphics

final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let done=DispatchSemaphore(value:0)
    private var received=Data()
    private var error: Error?
    private var status=0
    private var expected=""
    private var size=0
    static func request(_ url: URL, range:String?=nil) -> URLRequest {
        var r=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:35)
        r.setValue("pan.baidu.com",forHTTPHeaderField:"User-Agent")
        r.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        r.setValue(range,forHTTPHeaderField:"Range")
        return r
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url=request.url,url.scheme == "https" || url.host == "127.0.0.1" else { completionHandler(nil);return }
        completionHandler(Self.request(url,range:task.originalRequest?.value(forHTTPHeaderField:"Range")))
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping (URLSession.ResponseDisposition)->Void) {
        let http=response as? HTTPURLResponse
        status=http?.statusCode ?? 0
        if status==206, http?.value(forHTTPHeaderField:"Content-Range")?.lowercased()==expected {
            completionHandler(.allow)
        } else if status==200, response.expectedContentLength==size, expected=="bytes 0-\(size-1)/\(size)" {
            completionHandler(.allow)
        } else {
            error=Issue(status==200 ? "该直链不支持按页读取，可在分卷列表下载后再读。" : "分片响应异常（HTTP \(status)），请检查授权或重试。")
            completionHandler(.cancel)
        }
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        if received.count+data.count > size { error=Issue("网盘返回了错误的分片大小");dataTask.cancel();return }
        received.append(data)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError problem:Error?) {
        if error == nil { error=problem }
        done.signal()
    }
    // Called exclusively by PDF provider workers, never the UI thread.
    func read(session:URLSession,url:URL,offset:Int64,count:Int,total:Int64) throws -> Data {
        let segment="\(offset)-\(offset+Int64(count)-1)"
        expected="bytes \(segment)/\(total)"
        size=count
        status=0;error=nil;received=Data()
        let job=session.dataTask(with:Self.request(url,range:"bytes="+segment))
        job.resume()
        guard done.wait(timeout:.now()+45) == .success else {
            job.cancel()
            throw Transfer.Timeout()
        }
        if [401,403,410].contains(status) { throw LinkExpired() }
        if let error { throw error }
        guard received.count==count else { throw Issue("网盘传输中断，请重试。") }
        return received
    }
    struct Timeout:Error {}
    struct LinkExpired:Error {}
}

private final class Address: @unchecked Sendable {
    let semaphore=DispatchSemaphore(value:0)
    var outcome:Result<URL,Error>?
    func resolve(_ id:Int64,token:String) throws -> URL {
        let task=Task.detached { [self] in
            do { self.outcome = .success(try await Pan.downloadURL(id,token:token)) }
            catch { self.outcome = .failure(error) }
            semaphore.signal()
        }
        guard semaphore.wait(timeout:.now()+40) == .success, let result=outcome else {
            task.cancel();throw Issue("获取直链超时")
        }
        return try result.get()
    }
}

private final class RemoteFile {
    let item:Volume
    let token:String
    var url:URL?
    let lock=NSLock()
    private var transfer=Transfer()
    private lazy var session=URLSession(configuration:.ephemeral,delegate:transfer,delegateQueue:nil)
    deinit {session.invalidateAndCancel()}
    let cache=NSCache<NSNumber,NSData>()
    var failure:Error?
    init(_ volume:Volume,token:String) {
        item=volume
        self.token=token
        cache.totalCostLimit=18*1024*1024
        if item.origin == .test { url=URL(string:item.path) }
    }
    func fetch(_ position:Int64) throws -> NSData {
        let key=NSNumber(value:position)
        if let data=cache.object(forKey:key) { return data }
        let size=Int(min(item.bytes-position,768*1024))
        for attempt in 0...1 {
            if url==nil { url=try Address().resolve(item.fs,token:token) }
            guard let url else { throw Issue("直链不可用") }
            do {
                let data=try transfer.read(session:session,url:url,offset:position,count:size,total:item.bytes) as NSData
                cache.setObject(data,forKey:key,cost:size)
                return data
            } catch is Transfer.Timeout {
                session.invalidateAndCancel()
                transfer=Transfer()
                session=URLSession(configuration:.ephemeral,delegate:transfer,delegateQueue:nil)
                throw Issue("读取超时，点重试继续")
            } catch is Transfer.LinkExpired {
                self.url=nil
                if attempt==1 { throw Issue("网盘拒绝访问，请在来源中更新授权。") }
            }
        }
        throw Issue("读取失败")
    }
    func copy(to buffer:UnsafeMutableRawPointer,position:Int64,count:Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard failure==nil, position>=0,position<item.bytes,count>0 else { return 0 }
        let limit=min(count,Int(item.bytes-position))
        var n=0
        do {
            while n<limit {
                let offset=position+Int64(n)
                let skip=Int(offset % (768*1024))
                let block=try fetch(offset-Int64(skip))
                let take=min(block.length-skip,limit-n)
                guard take>0 else { throw Issue("无效的分片偏移") }
                buffer.advanced(by:n).copyMemory(from:block.bytes.advanced(by:skip),byteCount:take)
                n+=take
            }
            return n
        } catch { failure=error;return 0 }
    }
    func provider() throws -> CGDataProvider {
        var callbacks=CGDataProviderDirectCallbacks(version:0,getBytePointer:nil,releaseBytePointer:nil,getBytesAtPosition:{ p,b,o,c in
            guard let p else { return 0 }
            return Unmanaged<RemoteFile>.fromOpaque(p).takeUnretainedValue().copy(to:b,position:o,count:c)
        },releaseInfo:{ p in if let p { Unmanaged<RemoteFile>.fromOpaque(p).release() } })
        let pointer=Unmanaged.passRetained(self)
        guard let source=CGDataProvider(directInfo:pointer.toOpaque(),size:item.bytes,callbacks:&callbacks) else {
            pointer.release();throw Issue("无法启动 PDF 数据源")
        }
        return source
    }
}

struct Rendered {
    var image:UIImage
    var total:Int
    var seam:CGFloat?
    var content:CGRect?=nil
}

final class PDFBook: @unchecked Sendable {
    let item:Volume
    private let queue=DispatchQueue(label:"ink.pdf",qos:.userInitiated)
    // Open on the render queue so SwiftUI view construction never touches disk or Keychain.
    private lazy var stream:RemoteFile? = {
        if item.origin == .test {return RemoteFile(item,token:"")}
        guard item.origin == .baidu,!item.hasCopy else {return nil}
        return RemoteFile(item,token:Storage.token)
    }()
    private var doc:CGPDFDocument?
    // Accessed only on queue. Keep adjacent pages under a bounded memory budget.
    private final class Entry {
        let value:Rendered
        init(_ page:Rendered) { value=page }
    }
    private let cache=NSCache<NSNumber,Entry>()
    private let thumbnails=NSCache<NSNumber,UIImage>()
    func thumbnail(_ index:Int,allowLocal:Bool) async->UIImage? {
        let key=NSNumber(value:index)
        if let thumb=thumbnails.object(forKey:key) {return thumb}
        var source=cache.object(forKey:key)?.value.image
        if source==nil,index==0 { source=UIImage(contentsOfFile:item.coverURL.path) }
        if source==nil,allowLocal,(item.origin == .sample || item.origin == .device || item.hasCopy) {
            do {
                try await Task.sleep(for:.milliseconds(350))
                source=try await render(index,cover:true).image
            } catch {return nil}
        }
        guard !Task.isCancelled,let source,let small=source.preparingThumbnail(of:CGSize(width:82,height:112)) else {return nil}
        thumbnails.setObject(small,forKey:key)
        return small
    }
    private final class Request: @unchecked Sendable {
        private let lock=NSLock()
        private var cancelled=false
        func cancel() { lock.lock(); cancelled=true; lock.unlock() }
        var isCancelled:Bool { lock.lock(); defer { lock.unlock() };return cancelled }
    }
    init(_ item:Volume) {
        self.item=item
        thumbnails.countLimit=48
        cache.countLimit=6
        cache.totalCostLimit=96*1024*1024
    }
    func render(_ index:Int,cover:Bool=false) async throws -> Rendered {
        try Task.checkCancellation()
        let key=NSNumber(value:index)
        if !cover,let hit=cache.object(forKey:key) {return hit.value}
        let request=Request()
        let result:Rendered = try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if request.isCancelled { continuation.resume(throwing:CancellationError());return }
                    if !cover,let hit=cache.object(forKey:key) {
                        continuation.resume(returning:hit.value);return
                    }
                    do {
                        let page=try autoreleasepool { try draw(index,cover,request) }
                        if let failure=stream?.failure { throw failure }
                        if !cover,let image=page.image.cgImage {
                            cache.setObject(Entry(page),forKey:key,cost:image.bytesPerRow*image.height)
                        }
                        continuation.resume(returning:page)
                    } catch {
                        if stream?.failure != nil || !(error is CancellationError) { doc=nil }
                        let issue=stream?.failure ?? error
                        stream?.failure=nil
                        continuation.resume(throwing:issue)
                    }
                }
            }
        },onCancel:{request.cancel()})
        try Task.checkCancellation()
        return result
    }
    private func draw(_ index:Int,_ cover:Bool,_ request:Request) throws -> Rendered {
        if item.origin == .sample {
            let art=try Samples.page(item,index)
            return Rendered(image:art,total:6,seam:art.size.width>art.size.height ? 0.5:nil)
        }
        if doc==nil {
            if let stream {
                guard item.bytes>0 else { throw Issue("未取得文件大小，请刷新目录") }
                doc=CGPDFDocument(try stream.provider())
            } else { doc=CGPDFDocument(item.fileURL as CFURL) }
        }
        guard let pdf=doc,pdf.isUnlocked else { throw Issue("无法打开 PDF，请确认文件完整且没有密码。") }
        guard index>=0,index<pdf.numberOfPages,let page=pdf.page(at:index+1) else { throw Issue("找不到该页，请返回首页") }
        let box=page.getBoxRect(.cropBox)
        let w=page.rotationAngle%180==0 ? box.width : box.height
        let h=page.rotationAngle%180==0 ? box.height : box.width
        guard w>0,h>0,w.isFinite,h.isFinite else { throw Issue("无效的页面尺寸") }
        let spread=w/h>=1.12
        let maxEdge:CGFloat=cover ? 480 : (spread ? 3100 : 2304)
        let size=CGSize(width:max(1,round(w/max(w,h)*maxEdge)),height:max(1,round(h/max(w,h)*maxEdge)))
        let cg=try Self.bitmap(size)
        let rect=CGRect(origin:.zero,size:size)
        cg.setFillColor(red:1,green:1,blue:1,alpha:1)
        cg.fill(rect)
        cg.saveGState()
        // Some providers return a transform that centers a smaller crop box
        // inside the requested bitmap. Normalize the transformed box explicitly.
        let transform=page.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true)
        let mapped=box.applying(transform).standardized
        guard mapped.width>0,mapped.height>0,mapped.width.isFinite,mapped.height.isFinite else {throw Issue("页面变换无效")}
        cg.scaleBy(x:rect.width/mapped.width,y:rect.height/mapped.height)
        cg.translateBy(x:-mapped.minX,y:-mapped.minY)
        cg.concatenate(transform)
        cg.drawPDFPage(page)
        cg.restoreGState()
        if request.isCancelled { throw CancellationError() }
        let seam:CGFloat? = spread ? Self.gutter(cg) : nil
        let crop=cover ? nil:cg.data.map {
            PageGeometry.content($0.assumingMemoryBound(to:UInt8.self),width:cg.width,height:cg.height,strideBytes:cg.bytesPerRow)
        }
        guard let image=cg.makeImage() else { throw Issue("无法绘制页面") }
        return Rendered(image:UIImage(cgImage:image),total:pdf.numberOfPages,seam:seam,content:crop)
    }
    static func bitmap(_ size:CGSize) throws -> CGContext {
        guard let cg=CGContext(data:nil,width:Int(size.width),height:Int(size.height),bitsPerComponent:8,bytesPerRow:Int(size.width)*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw Issue("页面过大，内存不足") }
        return cg
    }
    private static func gutter(_ cg:CGContext) -> CGFloat {
        guard let p=cg.data?.assumingMemoryBound(to:UInt8.self),cg.width>=30 else { return 0.5 }
        let mid=cg.width/2, span=cg.width/24
        var best=Double.infinity, split=mid
        for x in (mid-span)...(mid+span) {
            var cost=0.0
            for y in stride(from:cg.height/12,to:cg.height*11/12,by:7) {
                let i=y*cg.bytesPerRow+4*x
                let v=Double(p[i+1])
                cost+=min(v,255-v)+abs(v-Double(p[i+5]))*0.5
            }
            cost+=Double(abs(x-mid))*Double(cg.height)/90
            if cost<best { best=cost;split=x }
        }
        return CGFloat(split)/CGFloat(cg.width)
    }
}
