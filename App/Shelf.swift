import SwiftUI
import UniformTypeIdentifiers

@main
struct MochiShelfApp:App {
    @StateObject private var library=Library()
    @UIApplicationDelegateAdaptor(ReaderDelegate.self) var appDelegate
    @AppStorage("theme") private var theme=AppTheme.auto
    @AppStorage("hideSwitcher") private var hideSwitcher=false
    @Environment(\.scenePhase) private var scenePhase
    var body:some Scene {
        WindowGroup {
            Home().environmentObject(library).preferredColorScheme(theme.scheme)
                .privacyCurtain(hideSwitcher && scenePhase != .active)
        }
    }
}

struct Jacket:View {
    let book:Volume

    @State private var cover:UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        GeometryReader { g in
            ZStack {
                Color(hue:Double(book.id.utf8.reduce(0){$0+Int($1)}%100)/100,saturation:0.25,brightness:0.38)
                if let cover {
                    Image(uiImage:cover).resizable().scaledToFill().frame(width:g.size.width,height:g.size.height)
                } else { Image(systemName:"book.closed.fill").foregroundStyle(.white.opacity(0.4)) }
            }.frame(width:g.size.width,height:g.size.height).clipped()
        }
        .task(id:book.jacketKey) {
            cover=nil
            let next=try? await CoverQueue.shared.image(book)
            if !Task.isCancelled { withAnimation(reduce ? nil:.easeOut(duration:0.18)) {cover=next} }
        }
    }
}

// Rasterize each group of spines once. Scrolling only composites one small image
// per series, even with four covers, lettering and highlights.
private actor SpineArt {
    static let shared=SpineArt()
    let cache=NSCache<NSString,UIImage>()
    init(){cache.totalCostLimit=32*1024*1024}
    func artwork(_ books:[Volume],_ key:String,_ width:CGFloat,_ scale:CGFloat,_ index:Int,_ finish:SpineFinish) async throws -> UIImage {
        if let hit=cache.object(forKey:key as NSString) { return hit }
        var images=[UIImage?]()
        for book in books {
            try Task.checkCancellation()
            if finish == .cover {images.append(try? await CoverQueue.shared.image(book))}
        }
        try Task.checkCancellation()
        let height=width*2.16
        let w=width/CGFloat(max(3,books.count))
        let top:[CGFloat]=[1,0.94,0.95,0.95,1,0.84,0.94,0.96,0.95]
        let format=UIGraphicsImageRendererFormat()
        format.scale=scale
        format.preferredRange = .standard
        let size=CGSize(width:width,height:height)
        let result=UIGraphicsImageRenderer(size:size,format:format).image { context in
            let cg=context.cgContext
            let colors=[UIColor.black.withAlphaComponent(0.6),UIColor.white.withAlphaComponent(0.24),UIColor.clear,UIColor.clear,UIColor.black.withAlphaComponent(0.55)]
            let gradient=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors.map(\.cgColor) as CFArray,locations:nil)
            for (i,book) in books.enumerated() {
                let h=height*top[index%9]-CGFloat((i*7+index)%5)*width*0.009
                let x=(width-w*CGFloat(books.count))/2+CGFloat(i)*w
                let rect=CGRect(x:x,y:height-h,width:w,height:h)
                cg.saveGState()
                UIBezierPath(roundedRect:rect,cornerRadius:2).addClip()
                let hue=CGFloat(book.id.utf8.reduce(0){$0+Int($1)}%100)/100
                let base=UIColor(hue:hue,saturation:0.44,brightness:finish == .gold ? 0.24:0.56,alpha:1)
                let gold=UIColor(red:0.96,green:0.81,blue:0.49,alpha:1)
                (finish == .minimal ? UIColor(white:0.96,alpha:1):base).setFill()
                cg.fill(rect)
                if finish == .gold || finish == .minimal {
                    (finish == .gold ? gold:base).setFill()
                    for y in [rect.minY+8,rect.minY+12,rect.maxY-14,rect.maxY-10] {
                        cg.fill(CGRect(x:x,y:y,width:w,height:finish == .gold ? 1.2:2))
                    }
                }
                if finish == .cover,let art=images[i] {
                    let dw=max(w,h*art.size.width/max(1,art.size.height))
                    let dx=(CGFloat(i)-1.5)*(dw-w)*0.19
                    art.draw(in:CGRect(x:rect.midX-dw/2+dx,y:rect.minY,width:dw,height:h))
                }
                if let gradient {
                    cg.drawLinearGradient(gradient,start:CGPoint(x:x,y:0),end:CGPoint(x:x+w,y:0),options:[])
                }
                let name=book.title+"  "+["①","②","③","④"][i%4]
                let style=NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                style.alignment = .center
                let font=UIFont.systemFont(ofSize:min(w*0.55,21),weight:finish == .cover ? .black:.bold)
                cg.translateBy(x:rect.midX,y:rect.minY+h*0.41)
                cg.rotate(by:.pi/2)
                let textBox=CGRect(x:-h*0.315,y:-font.lineHeight/2,width:h*0.63,height:font.lineHeight+1)
                let textColor:UIColor=finish == .gold ? gold:finish == .color ? .white:.black
                var attrs:[NSAttributedString.Key:Any]=[.font:font,.paragraphStyle:style,.foregroundColor:textColor]
                if finish == .cover {attrs[.strokeColor]=UIColor.white;attrs[.strokeWidth] = -8}
                (name as NSString).draw(in:textBox,withAttributes:attrs)
                cg.restoreGState()
            }
        }
        if !images.contains(where:{$0 == nil}) {
            cache.setObject(result,forKey:key as NSString,cost:Int(width*height*scale*scale*4))
        }
        return result
    }
}

struct Spines:View {
    @AppStorage("spineFinish") var finish=SpineFinish.cover
    let books:[Volume]
    let width:CGFloat
    let index:Int
    @Environment(\.displayScale) private var scale
    @State private var art:UIImage?
    var body:some View {
        let key="\(finish.rawValue)-\(width)-\(scale)-\(index%45)-"+books.map{$0.jacketKey+"|"+$0.title}.joined(separator:"/")
        ZStack {
            if let art { Image(uiImage:art).resizable() }
            else { RoundedRectangle(cornerRadius:3).fill(Color(white:0.115)) }
        }
        .task(id:key) {
            let next=try? await SpineArt.shared.artwork(books,key,width,scale,index,finish)
            if !Task.isCancelled { art=next }
        }
    }
}

struct BundleStack:View {
    let set:CollectionSet
    let width:CGFloat
    let index:Int
    @Environment(\.colorScheme) private var scheme
    @AppStorage("bundleFinish") var finish=BundleFinish.band
    @AppStorage("showIndicator") var indicator=true
    private var paper:[Color] {
        if scheme == .dark {return [Color(white:0.115),Color(white:0.21),Color(white:0.125)]}
        return [Color(white:0.8),Color(white:0.98),Color(red:0.96,green:0.95,blue:0.92),Color(white:0.97),Color(white:0.79)]
    }
    var body:some View {
        let h=width*2.16
        let basket=finish == .basket && set.items.count>1
        ZStack(alignment:.bottom) {
            Spines(books:Array(set.items.prefix(4)),width:width,index:index)
                .frame(width:width,height:h)
                .scaleEffect(basket ? 0.84:1,anchor:.bottom)
                .rotationEffect(.degrees(basket ? -3:0),anchor:.bottom)
            if finish != .plain {
                ZStack {
                    LinearGradient(colors:paper,startPoint:.leading,endPoint:.trailing)
                    VStack(spacing:width*0.026) {
                        if basket {Image(systemName:"book").foregroundStyle(.secondary).font(.caption)}
                        else {Rectangle().fill(.primary.opacity(0.2)).frame(width:width*0.62,height:0.6)}
                        Text(set.title)
                            .font(.custom("Songti SC",size:width*0.142).weight(.semibold))
                            .lineLimit(2).minimumScaleFactor(0.58).multilineTextAlignment(.center)
                            .padding(.horizontal,5)
                        Rectangle().fill(.primary.opacity(0.22)).frame(width:width*0.62,height:0.6)
                    }
                }
                .frame(width:width+1,height:width*(basket ? 0.8:0.51))
                .bevel(basket ? width*0.11:2)
                .padding(.bottom,basket ? 0:width*0.036)
            }
            if indicator && set.items.contains(where:{$0.opened != nil && !$0.done}) {
                Circle().fill(.green).frame(width:5,height:5).padding(.bottom,width*0.09)
            }
        }.frame(width:width,height:h)
            .shadow(color:.black.opacity(scheme == .light ? 0.21:0.12),radius:2,x:1,y:2)
    }
}

struct ContinueCard:View {
    let book:Volume
    let width:CGFloat
    let open:()->Void
    let action:(BookCommand)->Void
    @Environment(\.colorScheme) private var theme
    var body:some View {
        let h=width*0.355
        ZStack {
            Jacket(book:book).frame(width:width/6,height:h/6).blur(radius:4).scaleEffect(7)
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(colors:[.white.opacity(0.12),.clear,.black.opacity(0.2)],startPoint:.topLeading,endPoint:.bottomTrailing)
            Color.black.opacity(0.19)
            HStack(spacing:0) {
                Button(action:open) {
                    HStack(spacing:11) {
                        Jacket(book:book).frame(width:h*0.51,height:h*0.78).clipShape(RoundedRectangle(cornerRadius:2))
                        VStack(alignment:.leading,spacing:2) {
                            Text(book.title).font(.system(size:h*0.155,weight:.bold)).lineLimit(1)
                            Text(book.series).foregroundStyle(.white.opacity(0.76)).lineLimit(1)
                            HStack(spacing:4) {
                                if book.done { Image(systemName:"checkmark.circle") }
                                else {
                                    Circle().stroke(.white.opacity(0.36),lineWidth:1.4)
                                        .overlay(Circle().trim(from:0,to:book.progress).stroke(.white,lineWidth:1.4).rotationEffect(.degrees(-90)))
                                        .frame(width:h*0.12,height:h*0.12)
                                }
                                Text(book.done ? "已读完":"已读 \(Int(book.progress*100))%")
                            }.fontWeight(.semibold)
                        }.font(.system(size:h*0.127))
                        Spacer(minLength:0)
                    }.padding(.leading,h*0.09).contentShape(Rectangle())
                }
                Menu {
                    BookMenu(book:book,perform:action)
                } label:{
                    Image(systemName:"ellipsis").font(.headline).frame(width:44,height:h).contentShape(Rectangle())
                }.menuOrder(.fixed).tint(.white).accessibilityLabel("管理 "+book.title).accessibilityIdentifier("recentMenu")
                    .environment(\.colorScheme,theme)
            }
        }
        .frame(width:width,height:h).bevel(14).foregroundStyle(.white).environment(\.colorScheme,.dark)
        .contextMenu { BookMenu(book:book,perform:action) }
    }
}

struct Home:View {
    @EnvironmentObject var library:Library
    @AppStorage("shelfStyle") var shelfStyle=ShelfStyle.initial
    @AppStorage("shelfTint") var shelfTint=ShelfTint.mist
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var tabMotion
    private var move:Animation? {reduce ? nil:.spring(duration:0.32,bounce:0.12)}
    @AppStorage("shelfOrder") var order=ShelfOrder.initial
    @AppStorage("reverseSort") var reversed=false
    @AppStorage("bookScale") var scale=BookScale.medium
    @AppStorage("showHistory") var showHistory=true
    @AppStorage("showShelfTitle") var heading=false
    @AppStorage("finish") var finish=ShelfFinish.standard
    @AppStorage("hideSwitcher") var hideSwitcher=false
    @State private var category=SettingsCategory.appearance
    @State private var settingsSidebar=true
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("samples") var samples=true
    @State var tab=0
    @State var search=false
    @State var query=""
    @State var selected:CollectionSet?
    @State var importer=false
    @State var stats=false
    @State var sidebar=false
    @State var started=false
    @State var pending:Volume?
    @State private var snapshot=ShelfSnapshot()
    @State private var loaded=false
    @State private var request:BookRequest?
    @State private var pendingGroup:CollectionSet?
    @State private var vault=false
    @State private var privateSelection:Volume?
    @ObservedObject private var resume=ResumeRequest.shared
    private func perform(_ command:BookCommand,on book:Volume) {
        switch command {
        case .hide:library.edit(book){$0.hideHistory=true}
        case .download:Task {await library.download(book)}
        default:request=BookRequest(book:book,command:command)
        }
    }
    var shelfQuery:ShelfQuery? {
        guard library.current==nil,tab==0 else { return nil }
        return ShelfQuery(revision:library.revision,filter:library.filter,search:search ? query:"",order:order,reversed:reversed,samples:samples)
    }
    var body:some View {
        GeometryReader { geo in
            let wide=geo.size.width>710
            VStack(spacing:0) {
                toolbar(wide).padding(.horizontal,wide ? 10:8).padding(.vertical,5)
                if tab==0 {
                    if search {
                        TextField("搜索系列、卷名",text:$query).padding(12).background(.thinMaterial,in:Capsule()).padding()
                    }
                    HStack(spacing:0) {
                        if sidebar && wide {
                            List(snapshot.sets) { group in Button(group.title){selected=group}.lineLimit(1) }
                                .listStyle(.plain).frame(width:185)
                        }
                        shelf(width:geo.size.width-(sidebar && wide ? 185:0)).transition(.opacity)
                    }
                } else if tab==1 { Sources(importer:$importer).transition(.opacity) }
                else { Preferences(category:$category,showSidebar:$settingsSidebar).transition(.opacity) }
            }
            .frame(width:geo.size.width,height:geo.size.height,alignment:.top)
            .animation(move,value:tab)
            .animation(move,value:search)
            .animation(move,value:sidebar)
            .animation(move,value:shelfStyle)
            .animation(move,value:shelfTint)
        }
        .tint(.primary).background {
            if tab==2 {Color(uiColor:.systemGroupedBackground).ignoresSafeArea()}
            else {ShelfBackdrop(tint:shelfTint).animation(move,value:shelfTint)}
        }
        .task {
            if !started { started=true;if library.connected {library.scan()} }
        }
        .task(id:shelfQuery) {
            guard let request=shelfQuery else { return }
            do {
                if !request.search.isEmpty { try await Task.sleep(for:.milliseconds(150)) }
                let next=try await ShelfSnapshot.make(library.items,request)
                try Task.checkCancellation()
                snapshot=next
                loaded=true
            } catch { }
        }
        .sheet(item:$selected,onDismiss:{
            if let pending { library.open(pending);self.pending=nil }
        }) { group in
            Volumes(group:group) { item in pending=item;selected=nil }
        }
        .sheet(isPresented:$stats) { Statistics() }
        .sheet(item:$request,onDismiss:{
            if let pendingGroup {selected=pendingGroup;self.pendingGroup=nil}
        }) { item in
            BookPanel(request:item) {
                pendingGroup=snapshot.sets.first{$0.items.contains(where:{$0.id==item.book.id})}
            }
        }
        .sheet(isPresented:$vault,onDismiss:{
            if let privateSelection {library.openPrivate(privateSelection);self.privateSelection=nil}
        }) {
            PrivateShelf {privateSelection=$0}
        }
        .onChange(of:resume.pending,initial:true) {_,pending in
            guard pending else {return}
            resume.pending=false
            guard library.current==nil else {return}
            let pinned=UserDefaults.standard.string(forKey:"siriVolume")
            let valid=library.items.filter{$0.hideHistory != true && (samples || $0.origin != .sample)}
            if let next=valid.first(where:{$0.id==pinned}) ?? valid.filter({$0.opened != nil}).max(by:{$0.opened! < $1.opened!}) {
                library.open(next)
            } else {library.message="没有可继续阅读的漫画"}
        }
        .fileImporter(isPresented:$importer,allowedContentTypes:[.pdf],allowsMultipleSelection:true) { result in
            if case let .success(files)=result { tab=0;Task {await library.addLocal(files)} }
        }
        .fullScreenCover(item:$library.current){item in Reader(item).environmentObject(library).privacyCurtain((hideSwitcher || item.privateBook==true) && scenePhase != .active)}
        .alert("墨架",isPresented:Binding(get:{library.message != nil},set:{_ in library.message=nil})) { Button("知道了"){library.message=nil} } message:{ Text(library.message ?? "") }
    }
    func toolbar(_ wide:Bool)->some View {
        ZStack {
            HStack(spacing:8) {
                if tab==0 {
                    if wide {SourceFilters()}
                    LayoutButton {category = .appearance;tab=2}
                }
                Spacer()
                if tab != 2 {
                Menu {
                    if !wide {
                        Picker("筛选",selection:$library.filter) {
                            ForEach(["全部","百度网盘","合集","本地","已离线","未读"],id:\.self) { name in Text(name).tag(name) }
                        }
                        Divider()
                    }
                    Button {vault=true} label:{Label("私密书库",systemImage:"lock.fill")}
                    Button {stats=true} label:{Label("阅读统计",systemImage:"chart.bar.fill")}
                    Button {tab=2;category = .bookmarks} label:{Label("书签",systemImage:"bookmark.fill")}
                    Button {tab=2;category = .appearance} label:{Label("外观",systemImage:"paintpalette")}
                    Divider()
                    Button {importer=true} label:{Label("导入 PDF",systemImage:"folder.badge.plus")}
                    Button {if library.connected {library.scan()} else {tab=1}} label:{Label("同步百度网盘",systemImage:"arrow.triangle.2.circlepath")}
                    Button(samples ? "隐藏样书":"展示样书"){samples.toggle();if samples {library.resetDemo()}}
                } label:{Image(systemName:"ellipsis").frame(width:44,height:44).glass()}
                }
            }
            HStack(spacing:0){
                if wide {Button {if tab==2 {settingsSidebar.toggle()} else {sidebar.toggle();tab=0}} label:{Image(systemName:"sidebar.left").frame(width:47,height:34)}}
                ForEach(0..<3,id:\.self){i in
                    Button(["书库","来源","设置"][i]){tab=i}.frame(width:wide ? 65:47,height:34)
                        .background {
                            if tab==i {
                                Capsule().fill(.primary.opacity(0.10))
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.2),lineWidth:0.6))
                                    .matchedGeometryEffect(id:"selected",in:tabMotion)
                            }
                        }
                }
                Button {tab=0;search.toggle();query=""} label:{Image(systemName:search ? "xmark":"magnifyingglass").frame(width:wide ? 43:34,height:34)}
            }.padding(5).glass()
        }.font(.system(size:wide ? 16:14,weight:.bold)).buttonStyle(.plain)
    }
    func shelf(width:CGFloat)->some View {
        let margin:CGFloat=width>700 ? width*0.039:16
        let ideal=shelfStyle == .spines ? CGFloat(120):shelfStyle.idealWidth
        let columns=max(shelfStyle == .rows ? 1:2,Int(round((width-2*margin)/(ideal*scale.factor))))
        let spacing:CGFloat=shelfStyle == .spines ? 4:14
        let cell=max(44,(width-2*margin-spacing*CGFloat(columns-1))/CGFloat(columns))
        let rowSpacing:CGFloat=shelfStyle == .spines ? cell*0.46:shelfStyle == .rows ? 10:21
        let entries=snapshot.sets
        let history=snapshot.history
        return ScrollView {
            VStack(alignment:.leading,spacing:0) {
                if library.scanning {
                    HStack {ProgressView();Text(library.status).font(.caption);Spacer();Button("停止"){library.cancel()}}
                        .padding(.horizontal,18).padding(.top,10)
                }
                if showHistory && !history.isEmpty && !search {
                    Text("继续阅读").font(.system(size:width>700 ? 20:19,weight:.bold)).padding(.horizontal,18).padding(.top,20).padding(.bottom,14)
                    ScrollView(.horizontal,showsIndicators:false) {
                        LazyHStack(spacing:11) {
                            ForEach(history.prefix(15)) { v in
                                ContinueCard(book:v,width:min(300,max(228,width*0.224)),open:{library.open(v)}) {command in
                                    perform(command,on:v)
                                }
                            }
                        }.scrollTargetLayout().padding(.horizontal,18)
                    }.scrollTargetBehavior(.viewAligned).buttonStyle(ShelfPress())
                }
                if !loaded { ProgressView().frame(maxWidth:.infinity).padding(40) }
                else if entries.isEmpty {
                    ContentUnavailableView {
                        Label("书库里还没有匹配的漫画",systemImage:"books.vertical")
                    } actions:{Button("添加来源"){tab=1}}.padding(.top,76)
                }
                if !entries.isEmpty && (heading || search) {
                    HStack(spacing:9) {
                        Text(search ? "搜索结果":"我的书库").font(.title3.bold())
                        Text("\(entries.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            ShelfPicker(style:$shelfStyle,tint:$shelfTint)
                        } label:{
                            Label(shelfStyle.rawValue,systemImage:shelfStyle.icon)
                                .font(.subheadline.weight(.medium)).padding(.horizontal,13).frame(height:36).glass()
                        }.accessibilityIdentifier("shelfTitleMenu")
                    }.padding(.horizontal,18).padding(.top,22)
                }
                LazyVStack(alignment:.leading,spacing:rowSpacing) {
                    ForEach(0..<((entries.count+columns-1)/columns),id:\.self){ row in
                        HStack(alignment:.bottom,spacing:spacing) {
                            ForEach(row*columns..<min(entries.count,(row+1)*columns),id:\.self){i in
                                let set=entries[i]
                                Button { selected=set } label:{
                                    SeriesTile(set:set,width:cell,style:shelfStyle,index:i)
                                }.buttonStyle(ShelfPress()).accessibilityLabel(set.title)
                            }
                        }.padding(.horizontal,margin).frame(maxWidth:.infinity,alignment:.leading)
                            .overlay(alignment:.bottom) {
                                ShelfRail(finish:finish).offset(y:7).allowsHitTesting(false)
                            }
                            .scrollTransition(.interactive.threshold(.visible(0.18)),axis:.vertical) { tile,phase in
                                tile.scaleEffect(reduce || phase.isIdentity ? 1:0.985)
                                    .opacity(reduce || phase.isIdentity ? 1:0.86)
                            }
                    }
                }.id(shelfStyle).transition(.opacity).padding(.top,heading ? 14:26).padding(.bottom,36)
            }
        }.refreshable {if library.connected {library.scan()} }
    }
}
