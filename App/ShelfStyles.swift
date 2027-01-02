import SwiftUI

enum ShelfStyle:String,CaseIterable {
    case spines="实体书脊",covers="封面网格",stack="叠放展架",poster="沉浸海报",rows="书目列表"
    static var initial:ShelfStyle {UserDefaults.standard.bool(forKey:"grid") ? .covers:.spines}
    var icon:String {
        switch self {
        case .spines:return "books.vertical"
        case .covers:return "square.grid.3x3"
        case .stack:return "square.stack.3d.forward.dottedline"
        case .poster:return "rectangle.portrait.on.rectangle.portrait"
        case .rows:return "list.bullet"
        }
    }
    var idealWidth:CGFloat {
        switch self {
        case .spines:return 111
        case .covers:return 142
        case .stack:return 182
        case .poster:return 208
        case .rows:return 420
        }
    }
}

enum ShelfTint:String,CaseIterable {
    case mist="雾蓝",jade="青玉",plum="暮紫",dark="墨黑"
    var colors:[Color] {
        switch self {
        case .mist:return [Color(red:0.10,green:0.26,blue:0.38),Color(red:0.27,green:0.18,blue:0.28)]
        case .jade:return [Color(red:0.02,green:0.31,blue:0.28),Color(red:0.09,green:0.15,blue:0.27)]
        case .plum:return [Color(red:0.31,green:0.17,blue:0.37),Color(red:0.37,green:0.14,blue:0.14)]
        case .dark:return [.black,.black]
        }
    }
}

struct ShelfBackdrop:View {
    @Environment(\.colorScheme) var scheme
    @AppStorage("finish") var finish=ShelfFinish.standard
    let tint:ShelfTint
    @Environment(\.accessibilityReduceTransparency) var reduce
    var body:some View {
        ZStack {
            Color(uiColor:.systemBackground)
            ShelfMaterial(finish:finish)
            if !reduce && tint != .dark && finish == .standard {
                GeometryReader { proxy in
                    let radius=max(proxy.size.width,proxy.size.height)
                    RadialGradient(colors:[tint.colors[0],.clear],center:UnitPoint(x:0.18,y:-0.12),startRadius:0,endRadius:radius*0.73)
                    RadialGradient(colors:[tint.colors[1].opacity(0.92),.clear],center:UnitPoint(x:0.94,y:0.16),startRadius:0,endRadius:radius*0.55)
                }.opacity(scheme == .light ? 0.055:1)
            }
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}

struct ShelfPicker:View {
    @Binding var style:ShelfStyle
    @Binding var tint:ShelfTint
    var body:some View {
        Picker("书库布局",selection:$style) {
            ForEach(ShelfStyle.allCases,id:\.self) { i in
                Label(i.rawValue,systemImage:i.icon).tag(i)
            }
        }
        Picker("玻璃底色",selection:$tint) {
            ForEach(ShelfTint.allCases,id:\.self){ i in Text(i.rawValue).tag(i) }
        }
    }
}

struct ShelfPress:ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration:Configuration)->some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduce ? 0.958:1)
            .opacity(configuration.isPressed ? 0.82:1)
            .animation(reduce ? nil:.spring(duration:0.21,bounce:0.2),value:configuration.isPressed)
    }
}

extension View {
    @ViewBuilder func glass()->some View {
        if #available(iOS 26.0,*) {
            self.glassEffect(.regular.interactive(),in:Capsule())
        } else {
            self.background(.ultraThinMaterial,in:Capsule())
                .overlay(Capsule().strokeBorder(GlassRim.stroke,lineWidth:0.8).allowsHitTesting(false))
                .shadow(color:.black.opacity(0.22),radius:8,y:3)
        }
    }
    func bevel(_ radius:CGFloat)->some View {
        clipShape(RoundedRectangle(cornerRadius:radius,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:radius,style:.continuous)
                .strokeBorder(GlassRim.stroke,lineWidth:0.85).allowsHitTesting(false))
    }
}

private enum GlassRim {
    static var stroke:LinearGradient {
        LinearGradient(colors:[.white.opacity(0.52),.white.opacity(0.12),.white.opacity(0.03),.white.opacity(0.25)],
                       startPoint:.topLeading,endPoint:.bottomTrailing)
    }
}

struct SeriesTile:View {
    let set:CollectionSet
    let width:CGFloat
    let style:ShelfStyle
    let index:Int
    var count:String {"\(set.items.count) 卷"}
    var body:some View {
        switch style {
        case .spines:BundleStack(set:set,width:width,index:index)
        case .covers:
            VStack(spacing:9) {
                Jacket(book:set.items[0]).frame(width:width,height:width*1.43).bevel(7)
                Text(set.title).font(.subheadline.weight(.medium)).lineLimit(1)
            }.frame(width:width)
        case .poster:
            ZStack(alignment:.bottomLeading) {
                Jacket(book:set.items[0])
                LinearGradient(colors:[.clear,.black.opacity(0.12),.black.opacity(0.95)],startPoint:.center,endPoint:.bottom)
                VStack(alignment:.leading,spacing:4) {
                    Text(set.title).font(.headline).lineLimit(2)
                    Text(count+" · "+set.items[0].origin.label).font(.caption).foregroundStyle(.white.opacity(0.76))
                }.padding(13)
            }.frame(width:width,height:width*1.45).bevel(15).foregroundStyle(.white)
        case .stack:
            VStack(spacing:10) {
                ZStack {
                    ForEach(Array(set.items.prefix(3).indices.reversed()),id:\.self){ i in
                        Jacket(book:set.items[i])
                            .frame(width:width*0.66,height:width*0.94).bevel(6)
                            .rotationEffect(.degrees(i==0 ? 0:i==1 ? 9:-9),anchor:.bottom)
                            .offset(x:i==0 ? 0:width*(i==1 ? 0.063:-0.063),y:i==0 ? 0:-width*0.06)
                    }
                }.frame(width:width,height:width*1.12,alignment:.bottom)
                Text(set.title).font(.subheadline.bold()).lineLimit(1)
                Text(count).font(.caption).foregroundStyle(.secondary)
            }.frame(width:width)
        case .rows:
            let next=set.next
            HStack(spacing:14) {
                Jacket(book:next).frame(width:60,height:84).bevel(5)
                VStack(alignment:.leading,spacing:7) {
                    Text(set.title).font(.headline).lineLimit(1)
                    Text(count+" · "+next.origin.label).font(.caption).foregroundStyle(.secondary)
                    Text(next.done ? "已读完":next.opened==nil ? "未读":next.title+" · 第 \(next.page+1) 页")
                        .font(.caption).foregroundStyle(.primary.opacity(0.85)).lineLimit(1)
                    ProgressView(value:next.progress).tint(.mint)
                }
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(12).frame(width:width).background(.primary.opacity(0.072)).bevel(16)
        }
    }
}
