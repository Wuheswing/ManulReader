import SwiftUI

enum SettingsCategory:String,Hashable {
    case appearance="外观",covers="书封管理",components="书库组件",language="语言"
    case reading="阅读",controls="操控",bookmarks="书签",stats="阅读统计"
    case downloads="下载",storage="数据与存储",privacy="隐私与安全"
    static let groups:[[Self]]=[
        [.appearance,.covers,.components,.language],
        [.reading,.controls,.bookmarks,.stats],
        [.downloads,.storage,.privacy]
    ]
    var badge:(String,Color) {
        switch self {
        case .appearance:return ("circle.lefthalf.filled",.gray)
        case .covers:return ("books.vertical.fill",.brown)
        case .components:return ("square.grid.2x2.fill",.red)
        case .language:return ("character.bubble.fill",.teal)
        case .reading:return ("eyes",.blue)
        case .controls:return ("hand.tap.fill",.indigo)
        case .bookmarks:return ("bookmark.fill",.pink)
        case .stats:return ("chart.bar.fill",.green)
        case .downloads:return ("arrow.down.circle.fill",.indigo)
        case .storage:return ("externaldrive.fill",.green)
        case .privacy:return ("lock.fill",.orange)
        }
    }
}

struct Preferences:View {
    @Binding var category:SettingsCategory
    @Binding var showSidebar:Bool
    @AppStorage("rtl") private var rtl=true
    @AppStorage("split") private var split=true
    @AppStorage("hideSwitcher") private var hideSwitcher=false
    @AppStorage("showHistory") private var history=true
    @AppStorage("theme") private var theme=AppTheme.auto
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        GeometryReader { g in
            let wide=g.size.width>710
            HStack(spacing:0) {
                if wide && showSidebar {
                    sidebar.frame(width:min(375,max(219,g.size.width*0.315)))
                    Divider()
                }
                VStack(spacing:0) {
                    if !wide || !showSidebar {
                        Menu {
                            ForEach(SettingsCategory.groups.indices,id:\.self) { i in
                                Section {
                                    ForEach(SettingsCategory.groups[i],id:\.self) { entry in
                                        Button {category=entry} label:{Label(entry.rawValue,systemImage:entry.badge.0)}
                                    }
                                }
                            }
                        } label:{
                            HStack {
                                Image(systemName:category.badge.0).foregroundStyle(category.badge.1)
                                Text(category.rawValue).font(.headline)
                                Image(systemName:"chevron.down").font(.caption.bold())
                            }.padding(.horizontal,16).frame(height:42).glass()
                        }.buttonStyle(.plain)
                    }
                    if category == .appearance { AppearancePanel() }
                    else { Form {content}.id(category).scrollContentBackground(.hidden) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }
            .animation(reduce ? nil:.easeInOut(duration:0.2),value:showSidebar)
            .animation(reduce ? nil:.easeOut(duration:0.14),value:category)
        }.tint(.blue)
    }
    private var sidebar:some View {
        ScrollView {
            VStack(spacing:32) {
                ForEach(SettingsCategory.groups.indices,id:\.self) { idx in
                    let items=SettingsCategory.groups[idx]
                    VStack(spacing:0) {
                        ForEach(items,id:\.self) { item in
                            Button { category=item } label:{
                                HStack(spacing:12) {
                                    Image(systemName:item.badge.0).foregroundStyle(.white)
                                        .frame(width:30,height:30).background(item.badge.1,in:RoundedRectangle(cornerRadius:9))
                                    Text(item.rawValue).font(.body.bold()).lineLimit(1).minimumScaleFactor(0.8)
                                    Spacer(minLength:0)
                                    if item == .appearance {Image(systemName:theme.icon).foregroundStyle(.secondary)}
                                    if item == .language {Text("简体中文").font(.caption).foregroundStyle(.secondary)}
                                }.padding(.horizontal,18).frame(minHeight:59).contentShape(Rectangle())
                                    .background(Color.primary.opacity(category==item ? 0.16:0))
                            }.buttonStyle(.plain)
                            .accessibilityAddTraits(category==item ? .isSelected:[])
                            if item != items.last { Divider().padding(.leading,60) }
                        }
                    }.panel().clipShape(RoundedRectangle(cornerRadius:24,style:.continuous))
                }
            }.padding(.leading,18).padding(.vertical,12)
        }
    }
    @ViewBuilder private var content:some View {
        switch category {
        case .appearance: EmptyView()
        case .components:Section("书库组件") {ShelfDisplayOptions()}
        case .covers:CoverManager()
        case .language:
            Section("界面"){LabeledContent("显示语言",value:"简体中文")}
            ReadingOptions(rtl:$rtl,split:$split,section:.language)
        case .reading: ReadingOptions(rtl:$rtl,split:$split,section:.reading)
        case .controls: ReadingOptions(rtl:$rtl,split:$split,section:.controls)
        case .stats: ReadingStats()
        case .bookmarks: BookmarkList()
        case .downloads: DownloadList()
        case .storage:
            StorageDetails()
            RemovedBooks()
        case .privacy:
            Section("隐私与安全") {
                Toggle("在多任务预览中隐藏内容",isOn:$hideSwitcher)
                Toggle("在书库显示继续阅读",isOn:$history)
                Text("百度网盘访问令牌保存在本机钥匙串中。可到「来源」断开连接。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct CoverManager:View {
    @EnvironmentObject var library:Library
    @AppStorage("spineFinish") var finish=SpineFinish.cover
    @State private var loading=false
    @State private var status=""
    var body:some View {
        Section("书封管理") {
            Picker("书脊",selection:$finish) {
                ForEach(SpineFinish.allCases,id:\.self){Text($0.rawValue).tag($0)}
            }
            Button(loading ? "停止生成":"补全本地封面"){loading.toggle()}
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            Text("从本机和已下载的 PDF 读取首页，不会下载网盘文件。").font(.footnote).foregroundStyle(.secondary)
        }.task(id:loading) {
            guard loading else {return}
            let all=library.items
            status="正在检查本地文件…"
            let books=await Task.detached(priority:.utility) {
                all.filter{$0.hasCopy && !FileManager.default.fileExists(atPath:$0.coverURL.path)}
            }.value
            var success=0
            for (i,book) in books.enumerated() {
                if Task.isCancelled {return}
                status="正在生成 \(i+1) / \(books.count)"
                if (try? await CoverQueue.shared.image(book)) != nil {success+=1}
            }
            if Task.isCancelled {return}
            status=books.isEmpty ? "本地封面已齐全":"已补全 \(success) 张，失败 \(books.count-success) 张"
            loading=false
        }
    }
}

private struct DownloadList:View {
    @EnvironmentObject var library:Library
    @State private var local=Set<String>()
    var body:some View {
        let books=library.items.filter{$0.origin == .baidu}
        Section("百度网盘 · 离线阅读") {
            if books.isEmpty {Text("在「来源」连接百度网盘并同步漫画。").foregroundStyle(.secondary)}
            ForEach(books) { book in
                HStack {
                    Text(book.series+" · "+book.title).lineLimit(2)
                    Spacer()
                    if library.downloads.contains(book.id) {ProgressView()}
                    else if local.contains(book.id) {Image(systemName:"checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("已离线")}
                    else { Button("下载"){Task {await library.download(book)}}.buttonStyle(.borderless) }
                }
            }
        }.task(id:library.downloads) {
            let ids=await Task.detached(priority:.utility){ Set(books.filter{$0.hasCopy}.map(\.id)) }.value
            if !Task.isCancelled { local=ids }
        }
    }
}

private struct StorageDetails:View {
    @State private var sizes=[String]()
    var body:some View {
        Section("本机存储") {
            if sizes.count==2 {
                LabeledContent("本地与离线 PDF",value:sizes[0])
                LabeledContent("书封缓存",value:sizes[1])
            } else {ProgressView()}
            LabeledContent("墨架",value:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "")
        }.task {
            sizes=await Task.detached(priority:.utility) {
                [Storage.books,Storage.covers].map { folder in
                    let urls=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.fileSizeKey])) ?? []
                    let bytes=urls.reduce(Int64(0)) {total,url in
                        total + Int64((try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)
                    }
                    return ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
                }
            }.value
        }
    }
}

private struct RemovedBooks:View {
    @EnvironmentObject private var library:Library
    var body:some View {
        let hidden=library.removedBooks
        if !hidden.isEmpty {
            Section("已从书库移除的网盘漫画") {
                ForEach(hidden){book in
                    HStack {
                        Text(book.series+" · "+book.title)
                        Spacer()
                        Button("恢复"){library.edit(book){$0.removed=nil}}.buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}
