import SwiftUI
import PhotosUI
import LocalAuthentication
import ImageIO

enum BookCommand:String {
    case privacy="私密",share="分享",rename="重命名",cover="编辑书封",collection="合集到…"
    case download="下载",hide="从“继续阅读”移除",info="详情",delete="删除",siri="问问 Siri"
    var symbol:String {
        switch self {
        case .privacy:return "lock"
        case .share:return "square.and.arrow.up"
        case .rename:return "character.cursor.ibeam"
        case .cover:return "book.closed"
        case .collection:return "folder.badge.plus"
        case .download:return "arrow.down.circle"
        case .hide:return "minus.circle"
        case .info:return "info.circle"
        case .delete:return "trash"
        case .siri:return "waveform.circle"
        }
    }
}

struct BookRequest:Identifiable {
    let book:Volume
    let command:BookCommand
    var id:String {book.id+command.rawValue}
}

struct BookMenu:View {
    @EnvironmentObject private var library:Library
    let book:Volume
    let perform:(BookCommand)->Void
    var body:some View {
        ControlGroup {
            action(.privacy)
            action(.share)
        }
        Section {
            action(.rename)
            action(.cover)
        }
        Section {
            action(.collection)
            if book.origin == .baidu && !book.hasCopy {
                if library.downloads.contains(book.id) {
                    Button("下载中…"){}.disabled(true)
                } else {action(.download)}
            } else if book.hasCopy {
                Button {} label:{ Label("已在本机",systemImage:"checkmark.circle") }.disabled(true)
            }
        }
        Section {action(.hide)}
        Section {
            action(.info)
            action(.delete).disabled(library.downloads.contains(book.id))
        }
        Section {action(.siri)}
    }
    private func action(_ value:BookCommand)->some View {
        Button(role:value == .delete ? .destructive:nil) {perform(value)} label:{
            Label(value.rawValue,systemImage:value.symbol)
        }
    }
}

struct BookPanel:View {
    @EnvironmentObject private var library:Library
    @Environment(\.dismiss) private var dismiss
    let request:BookRequest
    let showVolumes:()->Void
    @State private var title=""
    @State private var error:String?
    @State private var busy=false
    @State private var confirm=false
    @State private var photo:PhotosPickerItem?
    @State private var number=1
    @State private var preview:UIImage?
    @State private var loading=false
    @AppStorage("siriVolume") private var siriVolume=""
    private var book:Volume {request.book}
    private var cleaned:String {title.trimmingCharacters(in:.whitespacesAndNewlines)}
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing:16) {
                        Jacket(book:book).frame(width:58,height:84).clipShape(RoundedRectangle(cornerRadius:4))
                        VStack(alignment:.leading,spacing:5) {
                            Text(book.title).font(.headline).lineLimit(2)
                            Text(book.series).foregroundStyle(.secondary).lineLimit(2)
                            Text("\(book.origin.label) · 已读 \(Int(book.progress*100))%").font(.caption)
                        }
                    }
                }.listRowBackground(Color.clear)
                content
                if let error {Text(error).foregroundStyle(.red)}
            }.navigationTitle(request.command.rawValue).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) {Button("关闭"){dismiss()}.disabled(busy)}
                }
                .onAppear {
                    number=max(1,book.page+1)
                    title=request.command == .rename ? book.title:""
                }
        }.presentationDetents(request.command == .cover ? [.large]:[.medium,.large])
            .interactiveDismissDisabled(busy).tint(.blue)
    }
    @ViewBuilder private var content:some View {
        switch request.command {
        case .rename:
            Section {
                TextField("卷名",text:$title)
                Button("保存"){library.rename(book,to:cleaned);dismiss()}.disabled(cleaned.isEmpty)
                if book.originalTitle != nil {
                    Button("恢复原名"){library.rename(book,to:"");dismiss()}
                }
            } footer:{Text("只更改墨架中的显示名称，不改动 PDF 文件名。")}
        case .collection:
            Section {
                TextField("输入合集名称",text:$title)
                Button("移入合集"){library.move(book,to:cleaned);dismiss()}.disabled(cleaned.isEmpty)
                if book.originalSeries != nil {
                    Button("恢复原合集"){library.move(book,to:"");dismiss()}
                }
            } footer:{Text("从同一来源选取或新建合集，网盘文件位置保持不变。")}
            Section("已有合集") {
                ForEach(groups,id:\.self){ group in
                    Button(group){library.move(book,to:group);dismiss()}
                }
            }
        case .cover:coverControls
        case .share:
            Section {
                if book.hasCopy {
                    ShareLink(item:book.fileURL,subject:Text(book.title)) {Label("分享 PDF 文件",systemImage:"square.and.arrow.up")}
                } else if book.origin == .baidu {
                    if library.downloads.contains(book.id) {ProgressView("下载中…")}
                    else { Button("先下载本卷 PDF"){Task {await library.download(book)}} }
                }
                ShareLink(item:book.series+" · "+book.title) {Label("仅分享书名",systemImage:"textformat")}
            }
        case .info:
            Section {
                LabeledContent("总页数",value:book.count>0 ? "\(book.count)":"未知")
                LabeledContent("阅读位置",value:"第 \(book.page+1) 页")
                if let date=book.opened {LabeledContent("最近阅读",value:date.formatted())}
                if book.origin != .sample {
                    LabeledContent("文件",value:book.path)
                    if let bytes=fileSize {LabeledContent("文件大小",value:ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file))}
                    LabeledContent("本机可读",value:book.hasCopy ? "是":"否")
                }
                Button("查看分卷目录"){showVolumes();dismiss()}
            }
        case .delete:
            Section {
                Text(book.origin == .baidu ? "删除本机离线副本并从书库隐藏这一卷，不会删除百度网盘中的文件。可从「设置 → 数据与存储」恢复书库记录。":"删除墨架中这一卷的本机副本、封面和书签，原始导入文件不受影响。")
                Button("删除此卷",role:.destructive){confirm=true}
                    .confirmationDialog("确认删除「\(book.title)」？",isPresented:$confirm,titleVisibility:.visible){
                        Button("删除",role:.destructive){
                            do {try library.deleteFromShelf(book);dismiss()} catch {self.error=error.localizedDescription}
                        }
                    }
            }
        case .privacy:
            Section {
                Text("私密漫画不出现在普通书架、继续阅读、搜索和统计中。从书库右上角的「私密书库」通过设备验证后查看或移出。此操作不改变网盘中的文件。")
                Button("验证并移入私密书库"){
                    busy=true
                    Task {
                        defer {busy=false}
                        do {
                            try await verifyDevice()
                            library.edit(book){$0.privateBook=true}
                            dismiss()
                        } catch {self.error=error.localizedDescription}
                    }
                }.disabled(busy)
            }
        case .siri:
            Section {
                Text("对 Siri 说「用墨架继续阅读」。指定这卷后会从它上次的阅读位置打开，否则继续最近阅读的非私密漫画。")
                if siriVolume==book.id {Button("恢复跟随最近阅读"){siriVolume="";dismiss()}}
                else {Button("指定为 Siri 续读的漫画"){siriVolume=book.id;dismiss()}}
            }
        case .download,.hide:EmptyView()
        }
    }
    private var groups:[String] {
        Set(library.items.filter{$0.origin==book.origin && $0.series != book.series}.map(\.series))
            .sorted{$0.localizedStandardCompare($1) == .orderedAscending}
    }
    private var fileSize:Int64? {
        if book.bytes>0 {return book.bytes}
        guard let n=try? book.fileURL.resourceValues(forKeys:[.fileSizeKey]).fileSize else {return nil}
        return Int64(n)
    }
    @ViewBuilder private var coverControls:some View {
        Section("从漫画中选择") {
            HStack {
                Spacer()
                if loading {ProgressView().frame(height:172)}
                else if let preview {Image(uiImage:preview).resizable().scaledToFit().frame(height:172)}
                Spacer()
            }
            Stepper("第 \(number) 页",value:$number,in:1...max(1,book.count))
            if book.count>1 {
                Slider(value:Binding(get:{Double(number)},set:{number=Int($0)}),in:1...Double(book.count),step:1)
            }
            Button("设为书封"){
                guard let preview else {return}
                storeCover(preview)
            }.disabled(busy || loading || preview==nil)
        }.task(id:number) {
            loading=true;preview=nil;error=nil
            do {
                try await Task.sleep(for:.milliseconds(260))
                let frame=try await PDFBook(book).render(number-1,cover:true)
                try Task.checkCancellation()
                preview=frame.image
            } catch {
                if Task.isCancelled {return}
                self.error=error.localizedDescription
            }
            loading=false
        }
        Section {
            PhotosPicker(selection:$photo,matching:.images){Label("从照片选择",systemImage:"photo")}
                .disabled(busy)
                .onChange(of:photo){_,selected in
                    guard let selected else {return}
                    busy=true
                    Task {
                        do {
                            guard let data=try await selected.loadTransferable(type:Data.self) else {throw Issue("未取得图片")}
                            let image=try await Task.detached(priority:.userInitiated){try Self.thumbnail(data)}.value
                            storeCover(image)
                        } catch {busy=false;self.error=error.localizedDescription}
                    }
                }
            if book.jacketID != nil {Button("恢复原书封"){library.setJacket(book,id:nil);dismiss()}.disabled(busy)}
        }
    }
    nonisolated private static func thumbnail(_ data:Data) throws -> UIImage {
        let options=[kCGImageSourceCreateThumbnailFromImageAlways:true,
                     kCGImageSourceCreateThumbnailWithTransform:true,
                     kCGImageSourceThumbnailMaxPixelSize:960] as [CFString:Any]
        guard let source=CGImageSourceCreateWithData(data as CFData,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else {throw Issue("无法读取照片")}
        return UIImage(cgImage:image)
    }
    private func storeCover(_ image:UIImage) {
        busy=true
        Task {
            defer {busy=false}
            do {
                let id=UUID()
                let url=Storage.jackets.appendingPathComponent(id.uuidString+".jpg")
                try await Task.detached {
                    guard let data=image.jpegData(compressionQuality:0.94) else {throw Issue("书封转换失败")}
                    try data.write(to:url,options:.atomic)
                }.value
                library.setJacket(book,id:id)
                dismiss()
            } catch {self.error=error.localizedDescription}
        }
    }
}

private func verifyDevice() async throws {
    let context=LAContext()
    let ok=try await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"验证身份以管理墨架中的私密漫画")
    if !ok {throw Issue("设备验证未通过")}
}

struct PrivateShelf:View {
    @EnvironmentObject private var library:Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var unlocked=false
    @State private var failure:String?
    @State private var attempt=0
    let read:(Volume)->Void
    var body:some View {
        NavigationStack {
            List {
                if unlocked {
                    if library.privateBooks.isEmpty {Text("还没有私密漫画")}
                    ForEach(library.privateBooks){book in
                        HStack {
                            Button {read(book);dismiss()} label:{
                                HStack {
                                    Jacket(book:book).frame(width:44,height:64).bevel(4)
                                    VStack(alignment:.leading) {Text(book.series);Text(book.title).font(.caption)}
                                }
                            }.buttonStyle(.plain)
                            Spacer()
                            Button("移出私密"){library.edit(book){$0.privateBook=nil}}.buttonStyle(.borderless)
                        }
                    }
                } else if let failure {
                    Text(failure)
                    Button("重新验证"){attempt+=1}
                } else {ProgressView("正在验证…")}
            }.navigationTitle("私密书库")
                .toolbar {Button("关闭"){dismiss()}}
        }.task(id:attempt) {
            failure=nil
            do {
                try await verifyDevice()
                if !Task.isCancelled && phase != .background {unlocked=true}
            } catch {failure=error.localizedDescription}
        }.onChange(of:phase){_,p in if p == .background {unlocked=false;dismiss()}}
        .privacyCurtain(phase != .active).tint(.blue)
    }
}
