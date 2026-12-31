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
    var strip:Int?=nil
    @State private var cover:UIImage?
    var body:some View {
        GeometryReader { g in
            ZStack {
                Color(hue:Double(book.id.utf8.reduce(0){$0+Int($1)}%100)/100,saturation:0.25,brightness:0.38)
                if let cover {
                    if let strip {
                        let h=g.size.height
                        let width=max(g.size.width,h*cover.size.width/max(1,cover.size.height))
                        Image(uiImage:cover).resizable().scaledToFill()
                            .frame(width:width,height:h)
                            .offset(x:(CGFloat(strip%4)-1.5)*(width-g.size.width)*0.19)
                    } else {
                        Image(uiImage:cover).resizable().scaledToFill().frame(width:g.size.width,height:g.size.height)
                    }
                } else { Image(systemName:"book.closed.fill").foregroundStyle(.white.opacity(0.4)) }
            }.frame(width:g.size.width,height:g.size.height).clipped()
        }
        .task(id:book.id) {
            cover=nil
            cover=try? await CoverQueue.shared.image(book)
        }
    }
}

struct Spine:View {
    let book:Volume
    let slot:Int
    let width:CGFloat
    let height:CGFloat
    var body:some View {
        ZStack {
            Jacket(book:book,strip:slot)
            LinearGradient(colors:[.black.opacity(0.66),.white.opacity(0.28),.clear,.clear,.black.opacity(0.56)],startPoint:.leading,endPoint:.trailing)
            LinearGradient(colors:[.white.opacity(0.3),.clear,.clear,.black.opacity(0.5)],startPoint:.top,endPoint:.bottom)
            Text(book.title+"  "+["①","②","③","④"][slot%4])
                .font(.system(size:min(width*0.54,21),weight:.black,design:.rounded))
                .foregroundStyle(.black)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width:height*0.63)
                .shadow(color:.white,radius:0.6,x:1,y:1).shadow(color:.white,radius:0.6,x:-1,y:-1)
                .shadow(color:.white,radius:0.6,x:1,y:-1).shadow(color:.white,radius:0.6,x:-1,y:1)
                .rotationEffect(.degrees(90)).offset(y:-height*0.09)
        }
        .frame(width:width,height:height)
        .clipShape(RoundedRectangle(cornerRadius:2))
        .overlay(RoundedRectangle(cornerRadius:2).stroke(.white.opacity(0.16),lineWidth:0.6))
    }
}

struct BundleStack:View {
    let set:CollectionSet
    let width:CGFloat
    let index:Int
    var body:some View {
        let h=width*2.16
        let top=[1.0,0.94,0.95,0.95,1,0.84,0.94,0.96,0.95][index%9]
        let n=min(4,set.items.count)
        ZStack(alignment:.bottom) {
            HStack(alignment:.bottom,spacing:0) {
                ForEach(Array(set.items.prefix(4).enumerated()),id:\.element.id) { slot,item in
                    let delta=CGFloat((slot*7+index)%5)*width*0.009
                    Spine(book:item,slot:slot,width:width/CGFloat(max(n,3)),height:h*top-delta)
                }
            }
            .frame(width:width,height:h,alignment:.bottom)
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
            .shadow(color:.black.opacity(0.85),radius:3,y:2)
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
            Jacket(book:book).blur(radius:22).scaleEffect(1.4)
            Color.black.opacity(0.46)
            HStack(spacing:0) {
                Button(action:open) {
                    HStack(spacing:11) {
                        Jacket(book:book).frame(width:h*0.51,height:h*0.78).clipShape(RoundedRectangle(cornerRadius:2))
                        VStack(alignment:.leading,spacing:2) {
                            Text(book.title).font(.system(size:h*0.15,weight:.bold)).lineLimit(1)
                            Text(book.author).foregroundStyle(.white.opacity(0.76)).lineLimit(1)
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
        .frame(width:width,height:h).clipShape(RoundedRectangle(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).stroke(.white.opacity(0.1)))
    }
}

struct Home:View {
    @EnvironmentObject var library:Library
    @AppStorage("grid") var grid=false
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
    var sets:[CollectionSet] { library.series(search ? query:"",sortedByRecent:recent).filter{samples || $0.items[0].origin != .sample} }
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
                            List(sets) { group in Button(group.title){selected=group}.lineLimit(1) }
                                .listStyle(.plain).frame(width:185)
                        }
                        shelf(width:geo.size.width-(sidebar && wide ? 185:0))
                    }
                } else if tab==1 { Sources(importer:$importer) }
                else { Preferences() }
            }
            .frame(width:geo.size.width,height:geo.size.height,alignment:.top)
        }
        .foregroundStyle(.white).tint(.white).background(Color.black.ignoresSafeArea())
        .task {
            if !started { started=true;if library.connected {library.scan()} }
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
                    Button(grid ? "实体书脊":"封面网格"){grid.toggle()}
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
                        .background(tab==i ? Color.black:Color.clear,in:Capsule())
                }
                Button {tab=0;search.toggle();query=""} label:{Image(systemName:search ? "xmark":"magnifyingglass").frame(width:wide ? 43:34,height:34)}
            }.padding(3).glass()
        }.font(.system(size:wide ? 16:14,weight:.bold)).buttonStyle(.plain)
    }
    func shelf(width:CGFloat)->some View {
        let margin:CGFloat=width>700 ? width*0.039:16
        let columns=max(2,Int(round((width-2*margin)/111)))
        let spacing:CGFloat=4
        let cell=max(44,(width-2*margin-spacing*CGFloat(columns-1))/CGFloat(columns))
        let entries=sets
        let history=library.reading.filter { (samples || $0.origin != .sample) && (library.filter=="全部" || library.visible.contains($0)) }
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
                        }.padding(.horizontal,18)
                    }.buttonStyle(.plain)
                }
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("书库里还没有匹配的漫画",systemImage:"books.vertical")
                    } actions:{Button("添加来源"){tab=1}}.padding(.top,76)
                }
                LazyVGrid(columns:Array(repeating:GridItem(.fixed(cell),spacing:spacing,alignment:.bottom),count:columns),alignment:.center,spacing:cell*0.5) {
                    ForEach(Array(entries.enumerated()),id:\.element.id) { i,set in
                        Button { selected=set } label:{
                            if grid {
                                VStack {
                                    Jacket(book:set.items[0]).frame(width:cell*0.88,height:cell*1.3).clipShape(RoundedRectangle(cornerRadius:5))
                                    Text(set.title).font(.caption.bold()).lineLimit(1)
                                }.frame(width:cell)
                            } else { BundleStack(set:set,width:cell,index:i) }
                        }.buttonStyle(.plain).accessibilityLabel(set.title)
                    }
                }.padding(.horizontal,margin).padding(.top,24).padding(.bottom,36)
            }
        }.refreshable {if library.connected {library.scan()} }
    }
}
extension View {
    func glass()->some View {
        background(Color(white:0.126),in:Capsule()).overlay(Capsule().stroke(.white.opacity(0.12),lineWidth:0.8))
    }
}
