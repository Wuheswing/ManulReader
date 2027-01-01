import SwiftUI

struct Reader:View {
    @EnvironmentObject private var library:Library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("repair") private var quality=0
    @AppStorage("split") private var splitDefault=true
    @AppStorage("rtl") private var defaultRTL=true
    @State private var volume:Volume
    @State private var engine:PDFBook
    @State private var displayed:PageFrame?
    @State private var wide:Bool?
    @State private var translating=false
    @State private var captions=[Caption]()
    @State private var animateTurn=false
    @Bindable private var preferences=ReadingPreferences.shared
    @State private var waiting=true
    @State private var controls=true
    @State private var error:String?
    @State private var notice:String?
    @State private var requested=0
    @State private var desiredHalf=0
    @State private var scrub:Double?
    @State private var task:Task<Void,Never>?
    @State private var autoHide:Task<Void,Never>?
    @State private var original=false
    @State private var showOptions=false
    @State private var prefetch:Task<Void,Never>?
    @State private var warmTarget:Int?
    @State private var movingForward=true
    @State private var showSpinner=false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var style:ReadingStyle {ReadingPreferences.shared.style}

    init(_ item:Volume) {
        _volume=State(initialValue:item)
        _engine=State(initialValue:PDFBook(item))
    }
    var split:Bool { volume.split ?? splitDefault }
    var rtl:Bool { volume.rtl ?? defaultRTL }
    var layout:LayoutRequest {
        LayoutRequest(facing:style.layout.facing(wide:wide ?? false),
                      soloCover:style.soloCover,split:split,rtl:rtl,trim:style.trim,overlap:style.overlap)
    }
    var paired:Bool {displayed?.divided == true}
    var pageText:String {
        if let page=displayed,page.first != page.last {
            return "\(page.first+1)–\(page.last+1) / \(page.total)"
        }
        let number="\(volume.page+1) / \(volume.count)"
        if !paired { return number }
        return number + ((volume.part==0)==rtl ? " · 右半页":" · 左半页")
    }
    var body:some View {
        ZStack {
            style.background.color.ignoresSafeArea()
            if let displayed {
                Paper(frame:displayed,captions:translating ? captions:[],style:style,
                      animate:animateTurn && !reduceMotion,forward:movingForward,turn:turn,rtl:rtl,toggle:{
                    withAnimation(.easeOut(duration:0.18)){controls.toggle()}
                    if controls { scheduleHide() }
                }).ignoresSafeArea()
            }
            if style.warmth>0 {Color.orange.opacity(style.warmth/100).ignoresSafeArea().allowsHitTesting(false)}
            if style.dim>0 {Color.black.opacity(style.dim/100).ignoresSafeArea().allowsHitTesting(false)}
            if style.pageNumber && !controls {
                Text(pageText).monospacedDigit().font(.caption).padding(7)
                    .background(.black.opacity(0.6),in:Capsule()).padding()
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
                    .allowsHitTesting(false)
            }
            if translating,let page=displayed,!waiting,error==nil {
                TranslationTool(frame:page,language:style.language,rtl:rtl,controls:controls,captions:$captions)
                    .id(page.id.uuidString+style.language.code)
                    .padding(.top,controls ? 78:8)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }
            if controls {
                VStack(spacing:0) {
                    HStack {
                        Button { dismiss() } label: { Image(systemName:"chevron.backward").frame(width:40,height:44) }
                        VStack(alignment:.leading,spacing:3) {
                            Text(volume.series).font(.headline).lineLimit(1)
                            Text(volume.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button {
                            translating.toggle();captions=[];scheduleHide()
                        } label:{
                            Text(translating ? "原文":"译").font(.headline)
                                .frame(width:46,height:36)
                                .background(translating ? Color.green.opacity(0.42):Color.white.opacity(0.14),in:Capsule())
                        }
                        .accessibilityLabel(translating ? "关闭翻译":"生肉翻译")
                        .accessibilityIdentifier("translate")
                        .disabled(displayed==nil || waiting)
                        .contextMenu {
                            Picker("原文语言",selection:$preferences.style.language) {
                                ForEach(SourceLanguage.allCases,id:\.self){Text($0.rawValue).tag($0)}
                            }
                        }
                        Button { autoHide?.cancel();showOptions=true } label: { Image(systemName:"slider.horizontal.3").frame(width:44,height:44) }.accessibilityLabel("阅读设置").accessibilityIdentifier("options")
                    }.padding(12).background(.black.opacity(0.78))
                    Spacer()
                    VStack(spacing:8) {
                        HStack {
                            Button("上一页"){turn(false)}.accessibilityIdentifier("previous")
                            Spacer()
                            Text(scrub.map{"\(Int($0)+1) / \(volume.count)"} ?? pageText).font(.subheadline.monospacedDigit()).accessibilityIdentifier("pagination")
                            Spacer()
                            Button("下一页"){turn(true)}.accessibilityIdentifier("next")
                        }.buttonStyle(.bordered).tint(.white)
                        if volume.count>1 {
                            Slider(value:Binding(get:{scrub ?? Double(volume.page)},set:{scrub=$0}),in:0...Double(volume.count-1),step:1) { edit in
                                if edit { autoHide?.cancel() }
                                else if let seek=scrub { scrub=nil;load(Int(seek),0) }
                            }.tint(.white)
                        }
                        shortcuts
                    }.padding(18).background(.black.opacity(0.8))
                }
                .transition(.opacity)
            }
            if waiting && (showSpinner || displayed==nil) {
                HStack{ProgressView();Text("正在读取第 \(max(0,requested)+1) 页")}.font(.caption).padding().background(.thinMaterial,in:Capsule()).allowsHitTesting(false)
            }
            if let notice { Text(notice).font(.callout).padding().background(.thickMaterial,in:Capsule()).allowsHitTesting(false) }
            if let error {
                VStack(spacing:16) {
                    Text(error).multilineTextAlignment(.center)
                    HStack {
                        Button("返回"){dismiss()}
                        Button("首页"){load(0,0)}
                        Button("重试"){load(requested,desiredHalf)}
                    }.buttonStyle(.borderedProminent).tint(.indigo)
                }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:22)).padding()
            }
        }
        .foregroundStyle(.white)
        .statusBarHidden(!controls)
        .onGeometryChange(for:Bool.self) { geo in
            geo.size.width>geo.size.height
        } action:{ value in
            wide=value
        }
        .task(id:waiting) {
            showSpinner=false
            if waiting {do {try await Task.sleep(for:.milliseconds(180));showSpinner=true} catch {}}
        }
        .onDisappear { task?.cancel();autoHide?.cancel();prefetch?.cancel() }
        .sheet(isPresented:$showOptions,onDismiss:{scheduleHide()}) {
            NavigationStack {
                Form {
                    ReadingOptions(rtl:Binding(get:{rtl},set:{value in if value != rtl {changeDirection()}}),
                                   split:Binding(get:{split},set:{value in if value != split {changeSplit()}}),
                                   inBook:true,resetBook:resetBook)
                }.tint(.green).navigationTitle("阅读设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成"){showOptions=false}.accessibilityIdentifier("optionsDone") }
            }.presentationDetents([.large])
        }
        .onChange(of:quality) { _,_ in original=false;load(waiting ? requested:volume.page,waiting ? desiredHalf:volume.part) }
        .onChange(of:wide == nil ? nil:layout) { before,after in
            guard let after else {return}
            guard let before else {load(volume.page,volume.part);return}
            let flip=before.rtl != after.rtl && paired && !waiting
            load(waiting ? requested:volume.page,waiting ? desiredHalf:(flip ? 1-volume.part:volume.part))
        }
        .onChange(of:style.language) { _,_ in captions=[] }
        .onChange(of:style.preload) { _,_ in warmNext() }
    }
    private var shortcuts:some View {
        HStack(spacing:6) {
            Menu {
                Picker("页面布局",selection:$preferences.style.layout) {
                    ForEach(PageLayout.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }
                Toggle("封面单独显示",isOn:$preferences.style.soloCover)
                Toggle("单页模式拆分跨页",isOn:Binding(get:{split},set:{volume.split=$0}))
            } label:{Text(style.layout == .auto ? (layout.facing ? "自动双页":"自动单页"):style.layout.rawValue)}
            .accessibilityIdentifier("layoutMenu")
            Spacer()
            Menu {
                Picker("缩放",selection:$preferences.style.fit) {
                    ForEach(PageFit.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }
                Toggle("自动裁白边",isOn:$preferences.style.trim)
            } label:{Text(style.fit.rawValue)}
            Spacer()
            if quality==0 {
                Menu("AI 修复") {
                    Button("自然"){quality=1};Button("加强"){quality=2};Button("精修"){quality=3}
                }
            } else {
                Button(original ? "返回修复":"看原图") {
                    original.toggle();load(volume.page,volume.part)
                }.disabled(waiting)
            }
            Spacer()
            Menu {
                ForEach(ReadingDirection.allCases,id:\.self) { direction in
                    Button(direction.rawValue) {setDirection(direction)}
                }
                Divider()
                Picker("翻页方式",selection:$preferences.style.effect) {
                    ForEach(TurnEffect.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }
            } label:{Text(style.direction(rtl).rawValue)}
        }.font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
    }
    func setDirection(_ direction:ReadingDirection) {
        switch direction {
        case .left,.right:
            volume.rtl=direction == .right
            preferences.style.axis = .horizontal
        case .up:preferences.style.axis = .vertical
        case .down:preferences.style.axis = .down
        case .both:preferences.style.axis = .both
        }
        library.progress(volume)
        scheduleHide()
    }
    func scheduleHide() {
        autoHide?.cancel()
        guard !showOptions,!waiting,volume.origin != .test,style.hideDelay>0 else {return}
        autoHide=Task {
            do { try await Task.sleep(for:.seconds(style.hideDelay)) } catch { return }
            if !showOptions && error==nil { withAnimation{controls=false} }
        }
    }
    func resetBook() {
        volume.rtl=nil
        volume.split=nil
        library.progress(volume)
    }
    func changeDirection() {
        volume.rtl = !rtl
        library.progress(volume)
    }
    func changeSplit() {
        volume.split = !split
        library.progress(volume)
    }
    func turn(_ forward:Bool) {
        guard !waiting,error==nil else {return}
        movingForward=forward
        guard let page=displayed else {return}
        if paired, (forward && volume.part==0 || !forward && volume.part==1) {
            load(volume.page,forward ? 1:0,animate:true);return
        }
        let target=forward ? page.last+1:page.first-1
        if target>=0 && target<volume.count { load(target,forward ? 0:1,animate:true);return }
        let siblings=style.autoVolume ? library.items.filter{$0.series==volume.series && $0.origin==volume.origin}.sorted{$0.title.localizedStandardCompare($1.title) == .orderedAscending} : []
        if let i=siblings.firstIndex(where:{$0.id==volume.id}),siblings.indices.contains(i+(forward ? 1:-1)) {
            prefetch?.cancel();warmTarget=nil
            volume=siblings[i+(forward ? 1:-1)]
            engine=PDFBook(volume)
            displayed=nil;captions=[]
            load(forward ? 0:-1,forward ? 0:1);return
        }
        let msg=forward ? "已读至末页":"已是首页"
        notice=msg
        Task {try? await Task.sleep(for:.seconds(1.8)); if notice==msg {notice=nil}}
    }
    func load(_ index:Int,_ half:Int,animate:Bool=false) {
        autoHide?.cancel()
        task?.cancel()
        if warmTarget != index { prefetch?.cancel() }
        warmTarget=nil
        notice=nil;error=nil;waiting=true
        requested=index;desiredHalf=half
        let book=engine,request=layout
        let mode=original ? 0:quality
        task=Task {
            do {
                var n=index
                if n<0 { let first=try await book.render(0,cover:true);n=first.total-1 }
                let result=try await PageFrame.read(book:book,index:n,half:half,quality:mode,layout:request)
                try Task.checkCancellation()
                animateTurn=animate
                captions=[]
                displayed=result
                volume.count=result.total
                volume.page=n
                volume.part=result.half
                volume.done=result.last==result.total-1 && (!result.divided || result.half==1)
                volume.opened=Date()
                library.progress(volume)
                waiting=false
                scheduleHide()
                warmNext()
            } catch {
                if !Task.isCancelled {self.error=error.localizedDescription;waiting=false;controls=true}
            }
        }
    }
    func warmNext() {
        guard let page=displayed else {return}
        let target=movingForward ? page.last+1:page.first-1
        guard style.preload,!waiting,target>=0,target<volume.count else {
            prefetch?.cancel()
            warmTarget=nil
            return
        }
        if warmTarget==target { return }
        prefetch?.cancel()
        warmTarget=target
        let book=engine,mode=original ? 0:quality
        prefetch=Task(priority:.utility) {
            do {
                try await Task.sleep(for:.milliseconds(100))
                _=try await book.render(target,quality:mode)
            } catch { /* The foreground request handles retries and error presentation. */ }
        }
    }
}
