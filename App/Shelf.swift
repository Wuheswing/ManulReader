import SwiftUI
import UniformTypeIdentifiers

@main
struct MochiShelfApp:App {
    @StateObject private var library=Library()
    var body:some Scene {
        WindowGroup {
            Home().environmentObject(library).preferredColorScheme(.dark)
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
        .task(id:book.id) {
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
    func artwork(_ books:[Volume],_ key:String,_ width:CGFloat,_ scale:CGFloat,_ index:Int) async throws -> UIImage {
        if let hit=cache.object(forKey:key as NSString) { return hit }
        var images=[UIImage?]()
        for book in books {
            try Task.checkCancellation()
            images.append(try? await CoverQueue.shared.image(book))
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
                UIColor.darkGray.setFill()
                cg.fill(rect)
                if let art=images[i] {
                    let dw=max(w,h*art.size.width/max(1,art.size.height))
                    let dx=(CGFloat(i)-1.5)*(dw-w)*0.19
                    art.draw(in:CGRect(x:rect.midX-dw/2+dx,y:rect.minY,width:dw,height:h))
                }
                if let gradient {
                    cg.drawLinearGradient(gradient,start:CGPoint(x:x,y:0),end:CGPoint(x:x+w,y:0),options:[])
                }
                let name=book.title+"  "+["①","②","③","④"][i]
                let style=NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                style.alignment = .center
                let font=UIFont.systemFont(ofSize:min(w*0.54,21),weight:.black)
                cg.translateBy(x:rect.midX,y:rect.minY+h*0.41)
                cg.rotate(by:.pi/2)
                let textBox=CGRect(x:-h*0.315,y:-font.lineHeight/2,width:h*0.63,height:font.lineHeight+1)
                let attrs:[NSAttributedString.Key:Any]=[.font:font,.paragraphStyle:style,.foregroundColor:UIColor.black,.strokeColor:UIColor.white,.strokeWidth:-7]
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

private struct Spines:View {
    let books:[Volume]
    let width:CGFloat
    let index:Int
    @Environment(\.displayScale) private var scale
    @State private var art:UIImage?
    var body:some View {
        let key="\(width)-\(scale)-\(index%45)-"+books.map{$0.id+"|"+$0.title}.joined(separator:"/")
        ZStack {
            if let art { Image(uiImage:art).resizable() }
            else { RoundedRectangle(cornerRadius:3).fill(Color(white:0.115)) }
        }
        .task(id:key) {
            let next=try? await SpineArt.shared.artwork(books,key,width,scale,index)
            if !Task.isCancelled { art=next }
        }
    }
}

struct BundleStack:View {
    let set:CollectionSet
    let width:CGFloat
    let index:Int
    var body:some View {
        let h=width*2.16
        ZStack(alignment:.bottom) {
            Spines(books:Array(set.items.prefix(4)),width:width,index:index)
                .frame(width:width,height:h)
            ZStack {
                LinearGradient(colors:[Color(white:0.135),Color(white:0.205),Color(white:0.125)],startPoint:.topLeading,endPoint:.bottomTrailing)
                VStack(spacing:width*0.026) {
                    Rectangle().fill(.white.opacity(0.2)).frame(width:width*0.62,height:0.6)
                    Text(set.title)
                        .font(.custom("Songti SC",size:width*0.142).weight(.semibold))
                        .lineLimit(2).minimumScaleFactor(0.58).multilineTextAlignment(.center)
                        .padding(.horizontal,5)
                    Rectangle().fill(.white.opacity(0.22)).frame(width:width*0.62,height:0.6)
                }
                if set.items.contains(where:{$0.opened != nil && !$0.done}) {
                    Circle().fill(.green).frame(width:5,height:5).offset(y:width*0.18)
                }
            }
            .frame(width:width+1,height:width*0.51)
            .overlay(RoundedRectangle(cornerRadius:2).stroke(.white.opacity(0.13),lineWidth:0.7))
            .clipShape(RoundedRectangle(cornerRadius:2))
            .padding(.bottom,width*0.036)
        }.frame(width:width,height:h)
    }
}

struct ContinueCard:View {
    let book:Volume
    let width:CGFloat
    let open:()->Void
    let details:()->Void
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
                            Text(book.series).font(.system(size:h*0.155,weight:.bold)).lineLimit(1)
                            Text(book.title).foregroundStyle(.white.opacity(0.76)).lineLimit(1)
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
                Button(action:details){Image(systemName:"ellipsis").font(.headline).frame(width:36,height:h)}
            }
        }
        .frame(width:width,height:h).bevel(16)
    }
}

struct Home:View {
    @EnvironmentObject var library:Library
    @AppStorage("shelfStyle") var shelfStyle=ShelfStyle.initial
    @AppStorage("shelfTint") var shelfTint=ShelfTint.mist
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var tabMotion
    private var move:Animation? {reduce ? nil:.spring(duration:0.32,bounce:0.12)}
    @AppStorage("recent") var recent=false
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
    var shelfQuery:ShelfQuery? {
        guard library.current==nil,tab==0 else { return nil }
        return ShelfQuery(revision:library.revision,filter:library.filter,search:search ? query:"",recent:recent,samples:samples)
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
                else { Preferences().transition(.opacity) }
            }
            .frame(width:geo.size.width,height:geo.size.height,alignment:.top)
            .animation(move,value:tab)
            .animation(move,value:search)
            .animation(move,value:sidebar)
            .animation(move,value:shelfStyle)
            .animation(move,value:shelfTint)
        }
        .foregroundStyle(.white).tint(.white).background {ShelfBackdrop(tint:shelfTint).animation(move,value:shelfTint)}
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
        .fileImporter(isPresented:$importer,allowedContentTypes:[.pdf],allowsMultipleSelection:true) { result in
            if case let .success(files)=result { tab=0;Task {await library.addLocal(files)} }
        }
        .fullScreenCover(item:$library.current){item in Reader(item).environmentObject(library).preferredColorScheme(.dark)}
        .alert("墨架",isPresented:Binding(get:{library.message != nil},set:{_ in library.message=nil})) { Button("知道了"){library.message=nil} } message:{ Text(library.message ?? "") }
    }
    func toolbar(_ wide:Bool)->some View {
        ZStack {
            HStack(spacing:8) {
                Menu {
                    ForEach(["全部","百度网盘","本地","已离线","未读"],id:\.self){ label in
                        Button(label){tab=0;library.filter=label}
                    }
                    if !wide { Button("阅读统计"){stats=true} }
                } label:{
                    HStack(spacing:6) {
                        Image(systemName:"books.vertical.fill")
                        if wide { Text(library.filter);Image(systemName:"chevron.down").foregroundStyle(.secondary) }
                    }.padding(.horizontal,wide ? 12:10).frame(height:40).glass()
                }
                if wide { Button {stats=true} label:{Image(systemName:"chart.bar.fill").frame(width:40,height:40).glass()} }
                Spacer()
                Menu {
                    ShelfPicker(style:$shelfStyle,tint:$shelfTint)
                    Divider()
                    Button(recent ? "按名称排序":"按最近阅读排序"){recent.toggle()}
                    Button("导入 PDF"){importer=true}
                    Button("同步百度网盘"){if library.connected {library.scan()} else {tab=1}}
                    Button(samples ? "隐藏样书":"展示样书"){samples.toggle();if samples {library.resetDemo()}}
                } label:{Image(systemName:"ellipsis").frame(width:40,height:40).glass()}
            }
            HStack(spacing:0){
                if wide {Button {sidebar.toggle();tab=0} label:{Image(systemName:"sidebar.left").frame(width:47,height:34)}}
                ForEach(0..<3,id:\.self){i in
                    Button(["书库","来源","设置"][i]){tab=i}.frame(width:wide ? 61:49,height:34)
                        .background {
                            if tab==i {
                                Capsule().fill(.white.opacity(0.19))
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.2),lineWidth:0.6))
                                    .matchedGeometryEffect(id:"selected",in:tabMotion)
                            }
                        }
                }
                Button {tab=0;search.toggle();query=""} label:{Image(systemName:search ? "xmark":"magnifyingglass").frame(width:wide ? 43:34,height:34)}
            }.padding(4).glass()
        }.font(.system(size:wide ? 16:14,weight:.bold)).buttonStyle(.plain)
    }
    func shelf(width:CGFloat)->some View {
        let margin:CGFloat=width>700 ? width*0.039:16
        let columns=max(shelfStyle == .rows ? 1:2,Int(round((width-2*margin)/shelfStyle.idealWidth)))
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
                if !history.isEmpty && !search {
                    Text("继续阅读").font(.system(size:width>700 ? 20:19,weight:.bold)).padding(.horizontal,18).padding(.top,20).padding(.bottom,14)
                    ScrollView(.horizontal,showsIndicators:false) {
                        LazyHStack(spacing:11) {
                            ForEach(history.prefix(15)) { v in
                                ContinueCard(book:v,width:min(300,max(228,width*0.224)),open:{library.open(v)},details:{
                                    selected=entries.first(where:{$0.items.contains(where:{$0.id==v.id})})
                                })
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
                if !entries.isEmpty {
                    HStack(spacing:9) {
                        Text(search ? "搜索结果":"我的书库").font(.title3.bold())
                        Text("\(entries.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            ShelfPicker(style:$shelfStyle,tint:$shelfTint)
                        } label:{
                            Label(shelfStyle.rawValue,systemImage:shelfStyle.icon)
                                .font(.subheadline.weight(.medium)).padding(.horizontal,13).frame(height:36).glass()
                        }.accessibilityIdentifier("shelfStyles")
                    }.padding(.horizontal,18).padding(.top,22)
                }
                LazyVGrid(columns:Array(repeating:GridItem(.fixed(cell),spacing:spacing,alignment:.bottom),count:columns),alignment:.center,spacing:rowSpacing) {
                    ForEach(Array(entries.enumerated()),id:\.element.id) { i,set in
                        Button { selected=set } label:{
                            SeriesTile(set:set,width:cell,style:shelfStyle,index:i)
                        }.buttonStyle(ShelfPress()).accessibilityLabel(set.title)
                            .scrollTransition(.interactive.threshold(.visible(0.18)),axis:.vertical) { tile,phase in
                                tile.scaleEffect(reduce || phase.isIdentity ? 1:0.975)
                                    .opacity(reduce || phase.isIdentity ? 1:0.82)
                            }
                    }
                }.id(shelfStyle).transition(.opacity).padding(.horizontal,margin).padding(.top,14).padding(.bottom,36)
            }
        }.refreshable {if library.connected {library.scan()} }
    }
}
