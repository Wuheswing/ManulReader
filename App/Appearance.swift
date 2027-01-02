import SwiftUI

enum AppTheme:String,CaseIterable {
    case auto="跟随系统",light="浅色",dark="深色"
    var scheme:ColorScheme? {
        switch self {case .auto:return nil;case .light:return .light;case .dark:return .dark}
    }
    var icon:String {
        switch self {case .auto:return "circle.lefthalf.filled";case .light:return "sun.max.fill";case .dark:return "moon.fill"}
    }
}
enum ShelfFinish:String,CaseIterable {
    case standard="标准",clear="通透",wood="木质",acrylic="亚克力",steel="大马士革钢"
}
enum BundleFinish:String,CaseIterable {
    case band="腰封",basket="收纳篮",plain="叠放"
}
enum SpineFinish:String,CaseIterable {
    case cover="封面",gold="烫金",color="纯色",minimal="极简"
}

// Share actual shelf materials between the picker and the library.
struct ShelfMaterial:View {
    let finish:ShelfFinish
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        switch finish {
        case .standard:Color.clear
        case .clear:
            LinearGradient(colors:[.white.opacity(0.14),.cyan.opacity(0.05),.gray.opacity(0.09)],startPoint:.top,endPoint:.bottom)
        case .acrylic:
            LinearGradient(colors:[Color(white:0.7).opacity(0.25),.white.opacity(0.19),.gray.opacity(0.24)],startPoint:.topLeading,endPoint:.bottomTrailing)
        case .wood,.steel:
            Canvas { context,size in
                let wood=finish == .wood
                let rect=CGRect(origin:.zero,size:size)
                let base=wood ? Color(red:0.82,green:0.66,blue:0.43):Color(red:0.81,green:0.83,blue:0.85)
                context.fill(Path(rect),with:.color(base))
                if wood {
                    for i in 0..<Int(size.width/1.6) {
                        let x=CGFloat(i)*1.6
                        var grain=Path()
                        grain.move(to:CGPoint(x:x,y:0))
                        grain.addQuadCurve(to:CGPoint(x:x+sin(x)*0.7,y:size.height),control:CGPoint(x:x+sin(x*0.18)*2,y:size.height*0.48))
                        context.stroke(grain,with:.color(i%3==0 ? .white.opacity(0.11):.brown.opacity(0.16)),lineWidth:0.7+0.55*cos(x))
                    }
                } else {
                    for line in stride(from:-18,through:Int(size.height)+18,by:4) {
                        var band=Path()
                        for x in stride(from:0,through:Int(size.width)+6,by:6) {
                            let d=Double(line),t=Double(x)
                            let v=d+sin(t/27+d/14)*6+sin(t/12-d/24)*3+cos(t/52+d/9)*4
                            let point=CGPoint(x:t,y:v)
                            if x==0 {band.move(to:point)} else {band.addLine(to:point)}
                        }
                        context.stroke(band,with:.color(.white.opacity(0.45)),lineWidth:1.1)
                    }
                }
            }.overlay(.black.opacity(scheme == .dark ? 0.63:0))
        }
    }
}

struct ShelfRail:View {
    let finish:ShelfFinish
    var body:some View {
        if finish != .standard {
            let wood=finish == .wood
            let colors:[Color]=wood ? [.brown.opacity(0.7),Color(red:0.96,green:0.8,blue:0.55),Color(red:0.64,green:0.42,blue:0.21),.brown]:
                [.white.opacity(0.92),.gray.opacity(0.3),.white.opacity(0.75),.gray.opacity(0.5)]
            LinearGradient(colors:colors,startPoint:.top,endPoint:.bottom)
                .frame(height:finish == .clear ? 3:8)
                .overlay(alignment:.top) {
                    if finish == .acrylic {
                        Capsule().stroke(.white.opacity(0.85),lineWidth:1).frame(height:6).padding(.horizontal,10).offset(y:-4)
                    }
                }.shadow(color:.black.opacity(0.25),radius:3,y:3)
        }
    }
}

struct MiniShelf:View {
    let finish:ShelfFinish
    let group:BundleFinish?
    private let colors:[Color]=[.indigo,.brown,.blue,.red,.orange,.teal,.purple,.yellow]
    var body:some View {
        ZStack {
            Color(uiColor:.secondarySystemGroupedBackground)
            ShelfMaterial(finish:finish)
            HStack(alignment:.bottom,spacing:group == nil ? 4:1.5) {
                ForEach(0..<(group==nil ? 4:8),id:\.self) { i in
                    let color=colors[(i+2)%8]
                    RoundedRectangle(cornerRadius:1)
                        .fill(LinearGradient(colors:[color.opacity(0.55),color,color.opacity(0.85)],startPoint:.leading,endPoint:.trailing))
                        .frame(width:group==nil ? 23:9,height:CGFloat(42-(i*5)%7))
                        .shadow(color:.black.opacity(0.18),radius:1.5,x:1,y:1)
                        .rotationEffect(.degrees(group == .basket && i>1 && i<6 ? -7:0),anchor:.bottom)
                }
            }
            .overlay(alignment:.bottom) {
                if let group,group != .plain {
                    RoundedRectangle(cornerRadius:group == .band ? 1:5)
                        .fill(LinearGradient(colors:[.gray,.white,Color(white:0.85),.gray],startPoint:.leading,endPoint:.trailing))
                        .frame(width:48,height:group == .band ? 14:23)
                        .overlay(Text("合集").font(.system(size:7)).foregroundStyle(.black))
                }
            }
            ShelfRail(finish:finish).offset(y:23)
        }
    }
}

private struct ChoiceTile<Preview:View>:View {
    let title:String
    let selected:Bool
    @ViewBuilder var preview:()->Preview
    var body:some View {
        VStack(spacing:0) {
            preview().frame(height:76)
            HStack {
                Text(title).font(.caption.bold()).lineLimit(1)
                Spacer()
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.blue).opacity(selected ? 1:0)
            }.padding(.horizontal,9).frame(height:31)
        }.frame(width:152)
            .background(Color(uiColor:.secondarySystemGroupedBackground)).clipShape(RoundedRectangle(cornerRadius:17))
            .overlay(RoundedRectangle(cornerRadius:17).strokeBorder(selected ? Color.blue:Color.primary.opacity(0.09),lineWidth:selected ? 2.5:0.8))
            .accessibilityAddTraits(selected ? .isSelected:[])
    }
}

struct AppearancePanel:View {
    @AppStorage("theme") private var theme=AppTheme.auto
    @AppStorage("finish") private var finish=ShelfFinish.standard
    @AppStorage("bundleFinish") private var bundle=BundleFinish.band
    @AppStorage("spineFinish") private var spine=SpineFinish.cover
    @AppStorage("shelfStyle") private var style=ShelfStyle.initial
    @AppStorage("shelfTint") private var tint=ShelfTint.mist
    @Environment(\.accessibilityReduceMotion) private var reduce
    @EnvironmentObject private var library:Library
    private var previewBooks:[Volume] {
        let source=library.items.isEmpty ? Samples.items:library.items
        return Array(source.prefix(4))
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                heading("应用")
                HStack(spacing:10) {
                    ForEach(AppTheme.allCases,id:\.self) { choice in
                        Button {theme=choice} label:{
                            VStack(spacing:10) {
                                Image(systemName:choice.icon).font(.title2.bold())
                                Text(choice.rawValue).font(.footnote.bold())
                            }.frame(maxWidth:.infinity).frame(height:78)
                            .foregroundStyle(theme==choice ? Color.blue:Color.primary)
                            .background((theme==choice ? Color.blue:Color.secondary).opacity(0.09),in:RoundedRectangle(cornerRadius:16))
                            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(theme==choice ? Color.blue:Color.primary.opacity(0.08),lineWidth:theme==choice ? 2.5:1))
                        }.accessibilityAddTraits(theme==choice ? .isSelected:[])
                    }
                }.padding(14).panel()
                heading("书架")
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:12) {
                        ForEach(ShelfFinish.allCases,id:\.self){ option in
                            Button { finish=option } label:{
                                ChoiceTile(title:option.rawValue,selected:finish==option){MiniShelf(finish:option,group:nil)}
                            }
                        }
                    }
                }
                heading("合集")
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:12) {
                        ForEach(BundleFinish.allCases,id:\.self){ option in
                            Button {bundle=option;style = .spines} label:{
                                ChoiceTile(title:option.rawValue,selected:bundle==option){MiniShelf(finish:.standard,group:option)}
                            }
                        }
                    }
                }
                heading("书脊")
                HStack(spacing:10) {
                    VStack(spacing:7) {
                        ForEach(SpineFinish.allCases,id:\.self){ option in
                            Button {spine=option;style = .spines} label:{
                                HStack(spacing:8) {
                                    RoundedRectangle(cornerRadius:2)
                                        .fill(LinearGradient(colors:swatch(option),startPoint:.leading,endPoint:.trailing))
                                        .frame(width:16,height:38)
                                    Text(option.rawValue).font(.subheadline.bold())
                                    Spacer()
                                    if option==spine {Image(systemName:"checkmark").font(.caption.bold()).foregroundStyle(.blue)}
                                }.padding(.horizontal,10).frame(height:52)
                                .background(Color.blue.opacity(option==spine ? 0.1:0),in:RoundedRectangle(cornerRadius:12))
                                .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(option==spine ? Color.blue:Color.secondary.opacity(0.2),lineWidth:1))
                            }
                        }
                    }.frame(minWidth:102,idealWidth:140,maxWidth:155)
                    ZStack {
                        ShelfMaterial(finish:finish)
                        if !previewBooks.isEmpty {
                            Spines(books:previewBooks,width:92,index:0).frame(width:92,height:199)
                                .shadow(color:.black.opacity(0.19),radius:3,x:1,y:2)
                        }
                    }.frame(maxWidth:.infinity).frame(height:230).clipShape(RoundedRectangle(cornerRadius:14))
                }.padding(12).panel()
                VStack(spacing:12) {
                    ShelfPicker(style:$style,tint:$tint)
                }.pickerStyle(.menu).padding(16).frame(maxWidth:.infinity).panel()
            }.buttonStyle(ShelfPress()).padding(.horizontal,19).padding(.vertical,14)
                .animation(reduce ? nil:.easeOut(duration:0.2),value:spine)
        }
    }
    private func swatch(_ value:SpineFinish)->[Color] {
        switch value {
        case .cover:return [.blue,.white,.teal,.orange]
        case .gold:return [.black,.brown,.black]
        case .color:return [.gray,.indigo,.gray]
        case .minimal:return [.gray,.white,.white,.gray]
        }
    }
    private func heading(_ title:String)->some View {
        Text(title).font(.footnote.weight(.medium)).foregroundStyle(.secondary).padding(.leading,16).padding(.bottom,-11)
    }
}

extension View {
    func panel()->some View {
        background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:24).strokeBorder(Color.primary.opacity(0.055),lineWidth:0.7))
    }
}
