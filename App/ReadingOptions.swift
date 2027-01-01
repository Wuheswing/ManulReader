import SwiftUI

enum PageFit:String,Codable,CaseIterable {
    case page="整页",width="适宽",height="适高"
}
enum PageSurround:String,Codable,CaseIterable {
    case black="纯黑",gray="深灰",paper="米白",white="纯白"
    var color:Color {
        switch self {
        case .black:return .black
        case .gray:return Color(white:0.16)
        case .paper:return Color(red:0.94,green:0.9,blue:0.8)
        case .white:return .white
        }
    }
}
enum SwipeAxis:String,Codable,CaseIterable {
    case both="横竖均可",horizontal="仅横向",vertical="仅竖向"
}

struct ReadingStyle:Codable,Equatable {
    var fit=PageFit.page
    var background=PageSurround.black
    var margin=0.0
    var dim=0.0
    var warmth=0.0
    var overlap=0.0
    var axis=SwipeAxis.both
    var tap=true
    var hotZone=0.29
    var doubleZoom=2.5
    var hideDelay=5
    var pageNumber=false
    var autoVolume=true
    var preload=true
    var transition=true
    var threshold=32.0
}

@Observable final class ReadingPreferences {
    static let shared=ReadingPreferences()
    private static let key="readingStyle.v1"
    var style:ReadingStyle {
        didSet {
            if let data=try? JSONEncoder().encode(style) {
                UserDefaults.standard.set(data,forKey:Self.key)
            }
        }
    }
    private init() {
        style=UserDefaults.standard.data(forKey:Self.key).flatMap {try? JSONDecoder().decode(ReadingStyle.self,from:$0)} ?? ReadingStyle()
    }
}

struct ReadingOptions:View {
    @Binding var rtl:Bool
    @Binding var split:Bool
    @AppStorage("repair") private var quality=0
    @Bindable private var preferences=ReadingPreferences.shared
    @State private var confirm=false
    var inBook=false
    var resetBook:(()->Void)?
    init(rtl:Binding<Bool>,split:Binding<Bool>,inBook:Bool=false,resetBook:(()->Void)?=nil) {
        _rtl=rtl
        _split=split
        self.inBook=inBook
        self.resetBook=resetBook
    }
    var body:some View {
        Group {
            Section {
                Toggle("右滑前进，先读右半页",isOn:$rtl).accessibilityIdentifier("rtlSwitch")
                Toggle("自动拆分横向双页",isOn:$split).accessibilityIdentifier("splitSwitch")
                if let resetBook { Button("本卷恢复默认方向与拆页",action:resetBook) }
            } header:{Text(inBook ? "本卷设置":"默认阅读方式")}
              footer:{Text(inBook ? "以上两项仅对本卷生效，下方设置适用于所有漫画。":"可在阅读器中单独调整每卷的方向与拆页。")}
            Section("页面布局") {
                Picker("缩放方式",selection:$preferences.style.fit) {
                    ForEach(PageFit.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                if preferences.style.fit != .page {
                    Text("超出屏幕时拖动查看，滑到边缘后再划一次翻页。").font(.footnote).foregroundStyle(.secondary)
                }
                adjustment("页面边距",value:$preferences.style.margin,range:0...48,step:2,unit:" pt")
                if split { adjustment("中缝保留",value:$preferences.style.overlap,range:0...8,step:1,unit:"%") }
                Picker("背景",selection:$preferences.style.background) {
                    ForEach(PageSurround.allCases,id:\.self){color in
                        HStack { Circle().fill(color.color).frame(width:14,height:14);Text(color.rawValue) }.tag(color)
                    }
                }
            }
            Section {
                Picker("AI 画质修复",selection:$quality) {
                    Text("关闭").tag(0);Text("自然").tag(1);Text("加强").tag(2)
                }.pickerStyle(.segmented)
                adjustment("降低亮度",value:$preferences.style.dim,range:0...70,step:5,unit:"%")
                adjustment("暖色滤镜",value:$preferences.style.warmth,range:0...35,step:5,unit:"%")
            } header:{Text("AI 画质修复与护眼")}
              footer:{Text("修复在设备上完成，开启后渲染耗时会增加。亮度与滤镜只影响阅读画面。")}
            Section("翻页与手势") {
                Picker("滑动翻页",selection:$preferences.style.axis) {
                    ForEach(SwipeAxis.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }
                adjustment("翻页距离",value:$preferences.style.threshold,range:16...80,step:4,unit:" pt")
                Toggle("轻点屏幕两侧翻页",isOn:$preferences.style.tap).accessibilityIdentifier("tapSwitch")
                if preferences.style.tap {
                    adjustment("单侧点击区",value:$preferences.style.hotZone,range:0.15...0.4,step:0.01,unit:"%",factor:100)
                }
                Picker("双击放大",selection:$preferences.style.doubleZoom) {
                    Text("关闭").tag(1.0)
                    ForEach([1.5,2,2.5,3,4],id:\.self){z in Text("\(z, specifier:"%.1f") 倍").tag(z)}
                }
                Toggle("淡入翻页",isOn:$preferences.style.transition)
                Toggle("到卷末自动切换下一卷",isOn:$preferences.style.autoVolume)
            }
            Section("阅读工具栏") {
                Toggle("隐藏工具栏后保留页码",isOn:$preferences.style.pageNumber)
                Picker("自动隐藏",selection:$preferences.style.hideDelay) {
                    Text("常显").tag(0)
                    ForEach([3,5,8,15],id:\.self){Text("\($0) 秒").tag($0)}
                }
                Text("轻点画面中央可显示或隐藏工具栏。").font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("提前加载相邻页",isOn:$preferences.style.preload)
            } footer:{Text("按翻页方向提前渲染一页。在线阅读时会额外使用流量，关闭可减少预读。")}
            Section {
                Button("恢复阅读设置",role:.destructive){confirm=true}
                    .confirmationDialog("恢复全局阅读设置和\(inBook ? "本卷偏好":"默认翻页方式")？",isPresented:$confirm,titleVisibility:.visible) {
                        Button("恢复",role:.destructive){
                            preferences.style=ReadingStyle()
                            quality=0
                            if let resetBook {resetBook()} else {rtl=true;split=true}
                        }
                    }
            }
        }
    }
    private func adjustment(_ label:String,value:Binding<Double>,range:ClosedRange<Double>,step:Double,unit:String,factor:Double=1)->some View {
        VStack(spacing:4) {
            HStack {
                Text(label)
                Spacer()
                Text("\(Int((value.wrappedValue*factor).rounded()))"+unit)
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value:value,in:range,step:step).accessibilityLabel(label)
        }
    }
}
