import SwiftUI

enum PageFit:String,Codable,CaseIterable {
    case page="整页",width="适宽",height="适高",fill="铺满"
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
    case both="横竖均可",horizontal="仅横向",vertical="仅竖向",down="下滑前进"
}

enum TurnEffect:String,Codable,CaseIterable {
    case slide="推移",curl="卷页",fade="淡入",instant="无动画"
}
enum PageLayout:String,Codable,CaseIterable {
    case auto="自动",single="单页",double="双页"
    func facing(wide:Bool)->Bool { self == .double || (self == .auto && wide) }
}
enum GestureMode:String,Codable,CaseIterable {
    case both="滑动和点击",swipe="仅滑动",tap="仅点击"
}
enum ReadingDirection:String,CaseIterable {
    case left="左滑前进",right="右滑前进",up="上滑前进",down="下滑前进",both="横竖均可"
}
enum SourceLanguage:String,Codable,CaseIterable {
    case japanese="日语",english="英语",korean="韩语"
    var code:String {
        switch self {case .japanese:return "ja";case .english:return "en";case .korean:return "ko"}
    }
}

struct RepairPicker:View {
    @Binding var quality:Int
    var body:some View {
        Picker("AI 画质修复",selection:$quality) {
            Text("关闭").tag(0)
            Text("降噪").tag(1)
            Text("超分高质量").tag(2)
            Text("软线条超分高质量").tag(3)
        }
    }
}

struct ReadingStyle:Codable,Equatable {
    var fit=PageFit.fill
    var fullScreenVersion=1
    var floating=true
    var background=PageSurround.black
    var margin=0.0
    var dim=0.0
    var warmth=0.0
    var overlap=0.0
    var axis=SwipeAxis.both
    var gesture=GestureMode.both
    var layout=PageLayout.auto
    var soloCover=false
    var boundBook=true
    var shadowDepth=0.7
    var trim=true
    var gap=0.0
    var language=SourceLanguage.japanese
    var effect=TurnEffect.slide
    var speed=0.22
    var vertical:Bool {axis == .vertical || axis == .down}
    func direction(_ rtl:Bool)->ReadingDirection {
        switch axis {
        case .horizontal:return rtl ? .right:.left
        case .vertical:return .up
        case .down:return .down
        case .both:return .both
        }
    }
    var hotZone=0.29
    var doubleZoom=2.5
    var hideDelay=5
    var pageNumber=false
    var autoVolume=true
    var preload=true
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
        // Preferences written by 1.1 have no spread or transition fields.
        let defaults=ReadingStyle()
        guard let data=UserDefaults.standard.data(forKey:Self.key),
              var old=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let encoded=try? JSONEncoder().encode(defaults),
              let base=try? JSONSerialization.jsonObject(with:encoded) as? [String:Any] else {
            style=defaults
            return
        }
        if old["transition"] as? Bool == false {old["effect"]=TurnEffect.instant.rawValue}
        if old["tap"] as? Bool == false {old["gesture"]=GestureMode.swipe.rawValue}
        if old["fullScreenVersion"] == nil {
            old["fit"]=PageFit.fill.rawValue
        }
        let merged=base.merging(old){_,current in current}
        style=(try? JSONDecoder().decode(ReadingStyle.self,from:JSONSerialization.data(withJSONObject:merged))) ?? defaults
    }
}

enum ReadingSection { case all,reading,controls,language }

struct ReadingOptions:View {
    let section:ReadingSection
    @Binding var rtl:Bool
    @Binding var split:Bool
    @AppStorage("repair") private var quality=0
    @Bindable private var preferences=ReadingPreferences.shared
    @State private var confirm=false
    var inBook=false
    var resetBook:(()->Void)?
    init(rtl:Binding<Bool>,split:Binding<Bool>,inBook:Bool=false,section:ReadingSection = .all,resetBook:(()->Void)?=nil) {
        _rtl=rtl
        _split=split
        self.section=section
        self.inBook=inBook
        self.resetBook=resetBook
    }
    private var direction:Binding<ReadingDirection> {
        Binding(get:{preferences.style.direction(rtl)},set:{value in
            switch value {
            case .left,.right:
                rtl=value == .right
                preferences.style.axis = .horizontal
            case .up:preferences.style.axis = .vertical
            case .down:preferences.style.axis = .down
            case .both:preferences.style.axis = .both
            }
        })
    }
    var body:some View {
        Group {
            if section == .all || section == .controls {
            Section {
                Picker("翻页方向",selection:direction) {
                    ForEach(ReadingDirection.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.accessibilityIdentifier("directionPicker")
                Picker("翻页方式",selection:$preferences.style.effect) {
                    ForEach(TurnEffect.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                Picker("翻页手势",selection:$preferences.style.gesture) {
                    ForEach(GestureMode.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }
                if preferences.style.effect != .instant {
                    Picker("动画速度",selection:$preferences.style.speed) {
                        Text("快速").tag(0.14);Text("标准").tag(0.22);Text("舒缓").tag(0.38)
                    }
                }
            } header:{Text("翻页方式与方向")}
              footer:{Text("横向翻页会同步调整左右页顺序。纵向翻页可独立选择阅读顺序，点击区改为屏幕上、下两侧。")}
            }
            if section == .all || section == .reading {
            Section {
                Picker("显示页数",selection:$preferences.style.layout) {
                    ForEach(PageLayout.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                if preferences.style.layout != .single {
                    Toggle("实体书效果",isOn:$preferences.style.boundBook)
                    if preferences.style.boundBook {
                        adjustment("装订阴影",value:$preferences.style.shadowDepth,range:0...1,step:0.05,unit:"%",factor:100)
                    }
                    Toggle("封面单独显示",isOn:$preferences.style.soloCover)
                    adjustment("双页间距",value:$preferences.style.gap,range:0...32,step:2,unit:" pt")
                }
                Picker("阅读顺序",selection:$rtl) {
                    Text("先左后右").tag(false);Text("先右后左").tag(true)
                }
                Toggle("单页模式拆分横向跨页",isOn:$split).accessibilityIdentifier("splitSwitch")
                if let resetBook {Button("本卷跟随默认顺序与拆页",action:resetBook)}
            } header:{Text("单页与双页")}
              footer:{Text("自动模式下，宽屏并排显示两页，竖屏显示单页。横向跨页在双页模式下整张显示。阅读顺序和拆页可按卷保存，其余设置全局通用。")}
            Section("画面适配") {
                Toggle("自动裁白边并放大",isOn:$preferences.style.trim)
                Picker("缩放方式",selection:$preferences.style.fit) {
                    ForEach(PageFit.allCases,id:\.self){Text($0 == .fill ? "自适应":$0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                if preferences.style.fit == .fill {
                    Text("自适应会按原比例完整显示单页或双页，尽量放大到屏幕边缘。双击或双指放大后可拖动查看细节。").font(.footnote).foregroundStyle(.secondary)
                }
                if preferences.style.fit == .width || preferences.style.fit == .height {
                    Text("适宽或适高可能超出屏幕，选择自适应即可完整显示。").font(.footnote).foregroundStyle(.secondary)
                }
                if preferences.style.fit != .fill {adjustment("页面边距",value:$preferences.style.margin,range:0...48,step:2,unit:" pt")}
                if split { adjustment("中缝保留",value:$preferences.style.overlap,range:0...8,step:1,unit:"%") }
                Picker("背景",selection:$preferences.style.background) {
                    ForEach(PageSurround.allCases,id:\.self){color in
                        HStack { Circle().fill(color.color).frame(width:14,height:14);Text(color.rawValue) }.tag(color)
                    }
                }
            }
            Section {
                RepairPicker(quality:$quality)
                adjustment("降低亮度",value:$preferences.style.dim,range:0...70,step:5,unit:"%")
                adjustment("暖色滤镜",value:$preferences.style.warmth,range:0...35,step:5,unit:"%")
            } header:{Text("AI 画质修复与护眼")}
              footer:{Text("降噪保留原尺寸。超分高质量着重增强小字和墨线边缘，软线条超分高质量会保留更多灰阶过渡。先显示原图，处理完成后自动换成高清图。")}
            }
            if section == .all || section == .language {
            Section {
                Picker("原文语言",selection:$preferences.style.language) {
                    ForEach(SourceLanguage.allCases,id:\.self){ Text($0.rawValue).tag($0) }
                }
            } header:{Text("生肉翻译")}
              footer:{Text("在阅读工具栏点「译」。系统 18 及以上支持逐页识别并叠加简体中文，首次翻译可能需要下载语言包。")}
            }
            if section == .all || section == .controls {
            Section("手势细节") {
                if preferences.style.gesture != .tap {
                    adjustment("翻页距离",value:$preferences.style.threshold,range:16...80,step:4,unit:" pt")
                }
                if preferences.style.gesture != .swipe {
                    adjustment("单侧点击区",value:$preferences.style.hotZone,range:0.15...0.4,step:0.01,unit:"%",factor:100)
                }
                Picker("双击放大",selection:$preferences.style.doubleZoom) {
                    Text("关闭").tag(1.0)
                    ForEach([1.5,2,2.5,3,4],id:\.self){z in Text("\(z, specifier:"%.1f") 倍").tag(z)}
                }
                Toggle("到卷末自动切换下一卷",isOn:$preferences.style.autoVolume)
            }
            Section("阅读工具栏") {
                Toggle("悬浮工具栏与缩略图",isOn:$preferences.style.floating)
                Toggle("隐藏工具栏后保留页码",isOn:$preferences.style.pageNumber)
                Picker("自动隐藏",selection:$preferences.style.hideDelay) {
                    Text("常显").tag(0)
                    ForEach([3,5,8,15],id:\.self){Text("\($0) 秒").tag($0)}
                }
                Text("轻点画面中央可显示或隐藏工具栏。").font(.footnote).foregroundStyle(.secondary)
            }
            }
            if section == .all || section == .reading {
            Section {
                Toggle("提前加载相邻页",isOn:$preferences.style.preload)
            } footer:{Text("提前准备下一屏，双页时同时预读两页。在线阅读会增加流量消耗。")}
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
