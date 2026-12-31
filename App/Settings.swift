import SwiftUI

struct Sources:View {
    @EnvironmentObject private var library:Library
    @Binding var importer:Bool
    @State private var secret=""
    @State private var path=""
    @State private var error=""
    @State private var testing=false
    @State private var listing=false
    @State private var folders=[Pan.File]()
    @State private var current="/"
    @State private var confirm=false
    var token:String { secret.isEmpty ? Storage.token:secret.trimmingCharacters(in:.whitespacesAndNewlines) }
    var body:some View {
        Form {
            Section {
                Label(library.connected ? "百度网盘 · 已连接":"百度网盘",systemImage:"cloud.fill")
                    .font(.headline)
                SecureField(library.connected ? "已保存授权，填写可更新":"Access Token",text:$secret)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    TextField("漫画目录，例如 /漫画",text:$path).autocorrectionDisabled()
                    Button("选目录"){current="/";listing=true}.buttonStyle(.borderless).disabled(token.isEmpty)
                }
                Button {
                    testing=true;error=""
                    Task {
                        defer {testing=false}
                        do {try await library.connect(token:token,dir:path);secret=""}
                        catch {self.error=error.localizedDescription}
                    }
                } label:{ HStack{Text(testing ? "正在验证目录":"连接并同步书库");Spacer();if testing {ProgressView()} } }
                    .disabled(token.isEmpty || testing || path.isEmpty)
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                if !library.status.isEmpty { Text(library.status).font(.footnote).foregroundStyle(.secondary) }
                if library.connected {Button("断开百度网盘",role:.destructive){confirm=true}}
            } footer:{Text("使用百度网盘开放平台的 Access Token，不要输入账号密码。令牌保存在本机钥匙串。扫描包含子目录，建议一部漫画用一个文件夹，卷名按数字排序。")}
            Section {
                Button {importer=true} label:{Label("从「文件」导入 PDF",systemImage:"folder.badge.plus")}
            } header:{Text("本地书库")} footer:{Text("导入后会在本机保存一份副本，可离线阅读。")}
        }
        .scrollContentBackground(.hidden)
        .onAppear{path=library.root}
        .confirmationDialog("断开网盘并移除在线目录？离线副本会保留。",isPresented:$confirm,titleVisibility:.visible) {
            Button("断开",role:.destructive){library.disconnect();secret=""}
        }
        .sheet(isPresented:$listing) {
            NavigationStack {
                List {
                    Section(current) {
                        if current != "/" {
                            Button("返回上级"){current=(current as NSString).deletingLastPathComponent}
                        }
                        if testing {ProgressView()}
                        if !error.isEmpty {Text(error).foregroundStyle(.orange)}
                        ForEach(folders,id:\.path){f in
                            Button{current=f.path} label:{Label(f.server_filename,systemImage:"folder")}
                        }
                    }
                }.navigationTitle("选择漫画目录")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction){Button("取消"){listing=false}}
                    ToolbarItem(placement:.confirmationAction){Button("选当前目录"){path=current;listing=false}}
                }
                .task(id:current) {
                    let dir=current
                    testing=true;error="";folders=[]
                    defer {if current==dir {testing=false}}
                    do {
                        let files=try await Pan.list(dir,token:token)
                        if current==dir { folders=files.filter{$0.isdir==1} }
                    } catch {if !Task.isCancelled {self.error=error.localizedDescription}}
                }
            }
        }
    }
}

struct Volumes:View {
    @EnvironmentObject private var library:Library
    @Environment(\.dismiss) private var dismiss
    let group:CollectionSet
    var open:(Volume)->Void
    @State private var removal:Volume?
    var body:some View {
        NavigationStack {
            List {
                HStack(spacing:18) {
                    Jacket(book:group.next).frame(width:90,height:136).clipShape(RoundedRectangle(cornerRadius:5))
                    VStack(alignment:.leading,spacing:12) {
                        Text(group.title).font(.title2.bold())
                        Text("\(group.next.origin.label) · \(group.items.count) 卷").foregroundStyle(.secondary)
                        Button(group.next.opened == nil ? "开始阅读":"继续阅读"){open(group.next)}
                            .buttonStyle(.borderedProminent).tint(.indigo)
                    }
                }.listRowBackground(Color.clear)
                Section("分卷") {
                    ForEach(group.items){ item in
                        HStack {
                            Button { open(item) } label:{
                                HStack {
                                    Jacket(book:item).frame(width:42,height:63).clipShape(RoundedRectangle(cornerRadius:3))
                                    VStack(alignment:.leading,spacing:5) {
                                        Text(item.title).lineLimit(2)
                                        Text(item.done ? "已读完":item.opened==nil ? "未读":"读到第 \(item.page+1) 页").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if library.downloads.contains(item.id) { ProgressView() }
                            else if item.origin == .baidu && !item.hasCopy {
                                Button {Task{await library.download(item)}} label:{Image(systemName:"icloud.and.arrow.down").padding(8)}.buttonStyle(.borderless)
                            } else if item.hasCopy {
                                Button {removal=item} label:{Image(systemName:"checkmark.circle.fill").foregroundStyle(.green).padding(8)}.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("分卷目录").navigationBarTitleDisplayMode(.inline)
            .toolbar{Button("完成"){dismiss()}}
            .confirmationDialog("移除此卷的本机副本？",isPresented:Binding(get:{removal != nil},set:{_ in removal=nil}),titleVisibility:.visible){
                Button("移除",role:.destructive){if let removal {library.remove(removal);dismiss()}}
            }
        }
    }
}

struct Preferences:View {
    @AppStorage("repair") var quality=0
    @AppStorage("rtl") var rtl=true
    @AppStorage("split") var split=true
    @AppStorage("grid") var grid=false
    @AppStorage("samples") var samples=true
    @EnvironmentObject var library:Library
    var body:some View {
        Form {
            Section("默认阅读方式") {
                Toggle("右滑前进 · 从右往左读",isOn:$rtl)
                Toggle("自动识别和裁剪双页",isOn:$split)
                Picker("AI 画质修复",selection:$quality) {
                    Text("关闭").tag(0);Text("自然").tag(1);Text("加强").tag(2)
                }
                Text("修复模型在设备上处理图像，不上传漫画。打开书后可单独调整翻页方向和双页裁剪。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("书库") {
                Toggle("使用封面网格",isOn:$grid)
                Toggle("显示样书",isOn:$samples).onChange(of:samples){_,flag in if flag {library.resetDemo()}}
                Text("样书是原创封面图集，用于预览书脊和翻页。导入自己的 PDF 后，书库将自动改用实际封面。").font(.footnote).foregroundStyle(.secondary)
            }
            Section {Text("墨架 · MochiShelf 1.0").foregroundStyle(.secondary)}
        }.scrollContentBackground(.hidden).tint(.green)
    }
}

struct Statistics:View {
    @EnvironmentObject var library:Library
    @Environment(\.dismiss) var dismiss
    var body:some View {
        let books=library.items.filter{$0.origin != .sample}
        NavigationStack {
            List {
                Section("书库概览") {
                    LabeledContent("全部卷数",value:"\(books.count)")
                    LabeledContent("阅读中",value:"\(books.filter{$0.opened != nil && !$0.done}.count)")
                    LabeledContent("已读完",value:"\(books.filter{$0.done}.count)")
                    LabeledContent("本机可读",value:"\(books.filter{$0.hasCopy}.count)")
                }
                Section("最近阅读") {
                    ForEach(library.reading.filter{$0.origin != .sample}){v in
                        VStack(alignment:.leading){Text(v.series+" · "+v.title);ProgressView(value:v.progress).tint(.green)}
                    }
                }
            }.navigationTitle("阅读统计").toolbar{Button("完成"){dismiss()}}
        }
    }
}
