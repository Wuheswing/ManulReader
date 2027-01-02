import SwiftUI

enum ShelfOrder:String,CaseIterable {
    case name="名称",latest="最近阅读",count="卷数",progress="阅读进度"
    static var initial:ShelfOrder {UserDefaults.standard.bool(forKey:"recent") ? .latest:.name}
}
enum BookScale:String,CaseIterable {
    case small="紧凑",medium="标准",large="宽松"
    var factor:CGFloat {
        switch self {case .small:return 0.8;case .medium:return 1;case .large:return 1.21}
    }
}
struct SourceFilters:View {
    @EnvironmentObject private var library:Library
    @State private var open=false
    @State private var editing=false
    @AppStorage("sourceOrder") private var order="全部|本地|合集|百度网盘|已离线|未读"
    private let icons=["全部":"books.vertical.fill","本地":"internaldrive.fill","合集":"archivebox.fill","百度网盘":"cloud.fill","已离线":"arrow.down.circle.fill","未读":"book.closed.fill"]
    private var labels:[String]{order.components(separatedBy:"|")}
    var body:some View {
        Button {open=true} label:{
            HStack(spacing:7) {
                Image(systemName:icons[library.filter] ?? "books.vertical.fill")
                Text(library.filter).lineLimit(1)
                Image(systemName:"chevron.down").font(.subheadline.bold()).foregroundStyle(.secondary)
            }.padding(.horizontal,13).frame(height:44).glass()
        }
        .popover(isPresented:$open,arrowEdge:.top) {
            VStack(spacing:3) {
                ForEach(labels,id:\.self){name in
                    Button {library.filter=name;open=false} label:{
                        HStack(spacing:12) {
                            Image(systemName:"checkmark").font(.caption.bold()).opacity(name==library.filter ? 1:0)
                            Image(systemName:icons[name] ?? "book").frame(width:23).foregroundStyle(name=="百度网盘" ? Color.blue:Color.primary)
                            Text(name)
                            Spacer()
                            if name=="百度网盘" && library.connected {Image(systemName:"checkmark.circle.fill").font(.caption).foregroundStyle(.green)}
                        }.frame(height:38).contentShape(Rectangle())
                    }
                }
                Divider().padding(.vertical,6)
                Button {open=false;editing=true} label:{
                    Label("重新排序标签",systemImage:"arrow.up.arrow.down").frame(maxWidth:.infinity,alignment:.leading).frame(height:40).padding(.leading,25)
                }
            }.font(.body.weight(.medium)).padding(16).frame(width:235)
                .foregroundStyle(.primary).buttonStyle(.plain).presentationCompactAdaptation(.popover)
        }
        .sheet(isPresented:$editing) {
            NavigationStack {
                List {
                    ForEach(labels,id:\.self) {name in Label(name,systemImage:icons[name] ?? "book")}
                        .onMove { from,to in
                            var value=labels
                            value.move(fromOffsets:from,toOffset:to)
                            order=value.joined(separator:"|")
                        }
                }.environment(\.editMode,.constant(.active)).navigationTitle("重新排序标签")
                    .toolbar {Button("完成"){editing=false}}
            }
        }
    }
}

struct ShelfDisplayOptions:View {
    @AppStorage("showHistory") var history=true
    @AppStorage("showShelfTitle") var heading=false
    @AppStorage("showIndicator") var indicator=true
    @AppStorage("bookScale") var scale=BookScale.medium
    @AppStorage("samples") var samples=true
    @EnvironmentObject var library:Library
    var body:some View {
        Picker("尺寸",selection:$scale) {
            ForEach(BookScale.allCases,id:\.self) {Text($0.rawValue).tag($0)}
        }
        Toggle("继续阅读",isOn:$history)
        Toggle("书库标题与数量",isOn:$heading)
        Toggle("阅读中标记",isOn:$indicator)
        Toggle("显示样书",isOn:$samples).onChange(of:samples){_,show in if show {library.resetDemo()}}
    }
}

struct LayoutButton:View {
    @AppStorage("shelfStyle") var style=ShelfStyle.initial
    @AppStorage("shelfOrder") private var order=ShelfOrder.initial
    @AppStorage("reverseSort") private var reverse=false
    @State private var open=false
    @State private var detail=0
    let appearance:()->Void
    private var modes:[ShelfStyle] { [.rows,.covers,.spines,.stack,.poster] }
    var body:some View {
        Button {detail=0;open=true} label:{
            Image(systemName:style == .spines ? "chart.bar.fill":style.icon)
                .frame(width:44,height:44).glass()
        }.accessibilityIdentifier("shelfStyles").accessibilityLabel("书库布局")
        .popover(isPresented:$open,arrowEdge:.top) {
            VStack(spacing:8) {
                if detail==0 {
                    HStack(spacing:2) {
                        ForEach(modes,id:\.self) { mode in
                            Button {style=mode;open=false} label:{
                                VStack(spacing:6) {
                                    Image(systemName:mode.icon).font(.body)
                                    Text(short(mode)).font(.caption.bold())
                                }.frame(maxWidth:.infinity).frame(height:56)
                                    .background(.primary.opacity(style==mode ? 0.11:0),in:RoundedRectangle(cornerRadius:15))
                            }.accessibilityAddTraits(style==mode ? .isSelected:[])
                        }
                    }
                    Divider()
                    action("排序",1)
                    action("显示选项",2)
                    Divider()
                    Button {open=false;appearance()} label:{
                        Label("外观",systemImage:"paintpalette").frame(maxWidth:.infinity,alignment:.leading).padding(9)
                    }
                } else {
                    Button {detail=0} label:{
                        Label(detail==1 ? "排序":"显示选项",systemImage:"chevron.left")
                            .frame(maxWidth:.infinity,alignment:.leading).padding(8)
                    }
                    Divider()
                    if detail==1 {
                        ForEach(ShelfOrder.allCases,id:\.self){sort in
                            Button {order=sort} label:{
                                HStack {
                                    Text(sort.rawValue)
                                    Spacer()
                                    if order==sort {Image(systemName:"checkmark").foregroundStyle(.blue)}
                                }.padding(8).contentShape(Rectangle())
                            }
                        }
                        Divider()
                        Toggle("反向排列",isOn:$reverse).padding(8)
                    } else {
                        VStack(alignment:.leading,spacing:14) {
                            ShelfDisplayOptions()
                        }.pickerStyle(.segmented).padding(8)
                    }
                }
            }.padding(12).frame(width:294)
                .font(.body.weight(.medium)).buttonStyle(.plain).foregroundStyle(.primary)
                .presentationCompactAdaptation(.popover)
        }
    }
    func action(_ label:String,_ index:Int)->some View {
        Button {detail=index} label:{
            HStack {
                Text(label)
                Spacer()
                Image(systemName:"chevron.right").font(.footnote.bold())
            }.padding(9).contentShape(Rectangle())
        }
    }
    func short(_ mode:ShelfStyle)->String {
        switch mode {case .spines:return "书脊";case .rows:return "列表";case .covers:return "网格";case .poster:return "海报";case .stack:return "叠放"}
    }
}
