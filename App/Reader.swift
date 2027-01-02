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
    @State private var exitAfterOptions=false
    @State private var warm:PageJob?
    @State private var active:PageJob?
    @State private var bufferedTurn:Bool?
    @State private var improving=false
    @Environment(\.scenePhase) private var phase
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
            style.background.color.ignoresSafeArea().zIndex(-2).allowsHitTesting(false)
            if let displayed {
                Paper(frame:displayed,captions:translating ? captions:[],style:style,
                      animate:animateTurn && !reduceMotion,forward:movingForward,turn:turn,rtl:rtl,toggle:{
                    autoHide?.cancel()
                    controls.toggle()
                    if controls {scheduleHide()} else {expanded=false;scrub=nil}
                }).ignoresSafeArea().zIndex(-1)
            }
            if style.warmth>0 {Color.orange.opacity(style.warmth/100).ignoresSafeArea().allowsHitTesting(false)}
            if style.dim>0 {Color.black.opacity(style.dim/100).ignoresSafeArea().allowsHitTesting(false)}
            if style.pageNumber && !controls {
                Text(pageText).foregroundStyle(.white).monospacedDigit().font(.caption).padding(7)
                    .background(.black.opacity(0.6),in:Capsule()).padding()
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
                    .allowsHitTesting(false)
            }
            if translating,let page=displayed,!waiting,error==nil {
                TranslationTool(frame:page,language:style.language,rtl:rtl,controls:controls,captions:$captions)
                    .id(page.id.uuidString+style.language.code)
                    .padding(.top,controls ? 92:8)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }

            if waiting && (showSpinner || displayed==nil) {
                HStack{ProgressView();Text("正在读取第 \(max(0,requested)+1) 页")}.font(.caption).padding().background(.thinMaterial,in:Capsule()).allowsHitTesting(false)
            }
            if let notice { Text(notice).font(.callout).padding().background(.thickMaterial,in:Capsule()).allowsHitTesting(false) }
            if let error {
                VStack(spacing:16) {
                    Text(error).multilineTextAlignment(.center)
                    HStack {
                        Button("返回"){closeReader()}
                        Button("首页"){load(0,0)}
                        Button("重试"){load(requested,desiredHalf)}
                    }.buttonStyle(.borderedProminent).tint(.indigo)
                }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:22)).padding()
            }
        }
        .overlay {
            // Keep the control hierarchy independent of PDF swaps and page transitions.
            if controls {
                ZStack {
                    if style.floating { floatingControls }
                    else { classicControls.environment(\.colorScheme,.dark) }
                }
                .buttonStyle(ReaderButtonStyle { pressed in
                    if pressed {autoHide?.cancel()} else {scheduleHide()}
                })
                .transition(.identity)
            }
        }
        .accessibilityAction(.escape) { closeReader() }
        .foregroundStyle(.primary)
        .statusBarHidden(!controls)
        .onGeometryChange(for:Bool.self) { geo in
            geo.size.width+geo.safeAreaInsets.leading+geo.safeAreaInsets.trailing > geo.size.height+geo.safeAreaInsets.top+geo.safeAreaInsets.bottom
        } action:{ value in
            wide=value
        }
        .task(id:waiting) {
            showSpinner=false
            if waiting {do {try await Task.sleep(for:.milliseconds(180));showSpinner=true} catch {}}
        }
        .onDisappear {if locked {ReaderDelegate.lock(false);locked=false};task?.cancel();autoHide?.cancel();active?.cancel();warm?.cancel();library.flushProgress()}
        .onChange(of:phase) {_,value in
            if value == .background && volume.privateBook==true {closeReader();return}
            if value != .active {library.flushProgress();warm?.cancel();warm=nil}
            else {warmNext()}
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
            warm?.cancel();warm=nil
        }
        .sheet(isPresented:$showMarks,onDismiss:{scheduleHide()}) {
            NavigationStack {
                List {
                    BookmarkList(bookID:volume.id) { mark in
                        showMarks=false
                        load(mark.page,mark.half)
                    }
                }.navigationTitle(volume.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar {Button("完成"){showMarks=false}}
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$showOptions,onDismiss:{
            if exitAfterOptions {closeReader()} else {scheduleHide()}
        }) {
            NavigationStack {
                Form {
                    ReadingOptions(rtl:Binding(get:{rtl},set:{value in if value != rtl {changeDirection()}}),
                                   split:Binding(get:{split},set:{value in if value != split {changeSplit()}}),
                                   inBook:true,resetBook:resetBook)
                }.tint(.green).navigationTitle("阅读设置").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.topBarLeading) {
                        Button("返回书库"){exitAfterOptions=true;showOptions=false}
                    }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("完成"){showOptions=false}.accessibilityIdentifier("optionsDone")
                    }
                }
            }.presentationDetents([.large])
        }
        .onChange(of:quality) { _,_ in original=false;load(waiting ? requested:volume.page,waiting ? desiredHalf:volume.part) }
        .onChange(of:wide == nil ? nil:layout) { before,after in
            guard let after else {return}
            guard let before else {load(volume.page,volume.part);return}
            let flip=before.rtl != after.rtl && paired && !waiting
            load(waiting ? requested:volume.page,waiting ? desiredHalf:(flip ? 1-volume.part:volume.part))
        }
        .onChange(of:style.floating) {_,_ in expanded=false;scrub=nil}
        .onChange(of:style.language) { _,_ in captions=[] }
        .onChange(of:style.preload) { _,_ in warmNext() }
    }
    private func closeReader() {
        autoHide?.cancel()
        task?.cancel()
        active?.cancel()
        warm?.cancel()
        library.flushProgress()
        if library.current != nil {library.current=nil} else {dismiss()}
    }

    @State private var expanded=false
    @State private var showMarks=false
    @State private var locked=false
    @Environment(\.colorScheme) private var scheme
    private var classicControls:some View {
        VStack(spacing:0) {
            HStack {
                Button { closeReader() } label: { Image(systemName:"chevron.backward").frame(width:48,height:48).contentShape(Rectangle()) }.accessibilityLabel("关闭阅读").accessibilityIdentifier("closeReader")
                VStack(alignment:.leading,spacing:3) {
                    Text(volume.series).font(.headline).lineLimit(1)
                    Text(volume.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                translationButton
                Button { autoHide?.cancel();showOptions=true } label: { Image(systemName:"slider.horizontal.3").frame(width:48,height:48).contentShape(Rectangle()) }.accessibilityLabel("阅读设置").accessibilityIdentifier("options")
            }.padding(12).background(.ultraThinMaterial).background(.black.opacity(0.5))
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
            }.padding(18).background(.ultraThinMaterial).background(.black.opacity(0.5))
        }
    }
    private var floatingControls:some View {
        GeometryReader { g in
            let short=g.size.height<460
            VStack(spacing:8) {
                HStack {
                    Button {closeReader()} label:{
                        Image(systemName:"xmark").font(.title3.bold()).frame(width:50,height:50)
                            .readerGlass().contentShape(Rectangle())
                    }.accessibilityLabel("关闭阅读").accessibilityIdentifier("closeReader")
                    Spacer()
                    Button {
                        withAnimation(reduceMotion ? nil:.easeOut(duration:0.18)){expanded.toggle()}
                        scheduleHide()
                    } label:{
                        Text(volume.title).font(.headline).lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal,20).frame(height:46).readerGlass().contentShape(Rectangle())
                    }.accessibilityIdentifier("expandTools").accessibilityHint("展开或收起布局和画质选项")
                    Spacer()
                    Button {autoHide?.cancel();showMarks=true} label:{
                        ZStack {
                            Circle().fill(Color.primary.opacity(0.08))
                            if volume.origin == .test { Image(systemName:"book") }
                            else { Jacket(book:volume).clipShape(Circle()).padding(4) }
                        }.frame(width:50,height:50).readerGlass().contentShape(Rectangle())
                    }.accessibilityLabel("本卷书签").accessibilityIdentifier("bookmarkList")
                }
                HStack {
                    Spacer()
                    Text(scrub.map{"\(Int($0)+1) / \(volume.count) 页"} ?? pageText+" 页")
                        .font(.subheadline.monospacedDigit().bold()).padding(.horizontal,13).frame(height:33)
                        .readerGlass().accessibilityIdentifier("pagination").allowsHitTesting(false)
                }
                Spacer(minLength:0)
                HStack {
                    Spacer()
                    if short {HStack(spacing:0){rail}.readerGlass()}
                    else {VStack(spacing:0){rail}.readerGlass()}
                }
                if expanded {
                    shortcuts.padding(.horizontal,16).frame(maxWidth:620,minHeight:44).readerGlass()
                        .transition(.opacity.combined(with:.move(edge:.bottom)))
                }
                if let page=displayed {
                    ReaderStrip(engine:engine,total:page.total,first:page.first,last:page.last,rtl:rtl,
                                visible:controls,scrub:$scrub,pause:{autoHide?.cancel()},seek:{load($0,0)},turn:turn)
                }
            }.padding(.horizontal,14).padding(.vertical,short ? 2:10)
                .frame(width:g.size.width,height:g.size.height,alignment:.top)
        }
        .foregroundStyle(scheme == .light ? Color.black:Color.white)
        .tint(scheme == .light ? Color.black:Color.white)
    }

    @ViewBuilder private var rail:some View {
        let marked=Bookmarks.shared.find(volume) != nil
        Button {
            Bookmarks.shared.toggle(volume)
            scheduleHide()
        } label:{
            Image(systemName:marked ? "bookmark.fill":"bookmark")
                .foregroundStyle(marked ? Color.pink:Color.primary).frame(width:50,height:48).contentShape(Rectangle())
        }.accessibilityIdentifier("toggleMark").accessibilityLabel(marked ? "移除书签":"添加书签").disabled(waiting || displayed==nil)
        Button {
            locked.toggle()
            ReaderDelegate.lock(locked)
            scheduleHide()
        } label:{
            Image(systemName:locked ? "lock.rotation":"lock.open.rotation").frame(width:50,height:48).contentShape(Rectangle())
        }.accessibilityLabel(locked ? "解除方向锁定":"锁定阅读方向")
        translationButton
        Button {autoHide?.cancel();showOptions=true} label:{
            Image(systemName:"slider.horizontal.3").frame(width:50,height:48).contentShape(Rectangle())
        }.accessibilityLabel("阅读设置").accessibilityIdentifier("options")
    }
    private var translationButton:some View {
        Button {
            translating.toggle();captions=[];scheduleHide()
        } label:{
            Text(translating ? "原文":"译").font(.headline)
                .frame(width:50,height:48).contentShape(Rectangle())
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
    }
    private var shortcuts:some View {
        HStack(spacing:6) {
            Menu {
                Picker("页面布局",selection:$preferences.style.layout) {
                    ForEach(PageLayout.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }
                Toggle("实体书效果",isOn:$preferences.style.boundBook)
                Toggle("封面单独显示",isOn:$preferences.style.soloCover)
                Toggle("单页模式拆分跨页",isOn:Binding(get:{split},set:{volume.split=$0}))
            } label:{Text(style.layout == .auto ? (layout.facing ? "自动双页":"自动单页"):style.layout.rawValue).shortcutTarget()}
            .accessibilityIdentifier("layoutMenu")
            Spacer()
            Menu {
                Picker("缩放",selection:$preferences.style.fit) {
                    ForEach(PageFit.allCases,id:\.self){Text($0 == .fill ? "自适应全屏":$0.rawValue).tag($0)}
                }
                Toggle("自动裁白边",isOn:$preferences.style.trim)
            } label:{Text(style.fit == .fill ? "自适应":style.fit.rawValue).shortcutTarget()}
            Spacer()
            Menu {
                RepairPicker(quality:$quality)
                if quality>0 {
                    Button(original ? "返回修复":"看原图") {
                        original.toggle();load(volume.page,volume.part)
                    }.disabled(waiting)
                }
            } label:{
                HStack(spacing:4) {
                    if improving { ProgressView().controlSize(.mini) }
                    Text(original ? "原图":quality==0 ? "AI 修复":["关闭","降噪","超分","软线超分"][min(3,max(0,quality))])
                }.shortcutTarget()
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
            } label:{Text(style.direction(rtl).rawValue).shortcutTarget()}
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
        guard controls,!showMarks,!expanded,scrub==nil,!showOptions,!waiting,volume.origin != .test,style.hideDelay>0 else {return}
        autoHide=Task {
            do { try await Task.sleep(for:.seconds(style.hideDelay)) } catch { return }
            guard !Task.isCancelled,controls,!waiting,!showOptions,!showMarks,!expanded,scrub==nil,error==nil else {return}
            controls=false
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
        guard error==nil else {return}
        if waiting {if displayed != nil {bufferedTurn=forward};return}
        movingForward=forward
        guard let page=displayed else {return}
        if paired, (forward && volume.part==0 || !forward && volume.part==1) {
            load(volume.page,forward ? 1:0,animate:true);return
        }
        let target=forward ? page.last+1:page.first-1
        if target>=0 && target<volume.count { load(target,forward ? 0:1,animate:true);return }
        let siblings=style.autoVolume && volume.privateBook != true ? library.items.filter{$0.series==volume.series && $0.origin==volume.origin}.sorted{$0.title.localizedStandardCompare($1.title) == .orderedAscending} : []
        if let i=siblings.firstIndex(where:{$0.id==volume.id}),siblings.indices.contains(i+(forward ? 1:-1)) {
            warm?.cancel();warm=nil
            scrub=nil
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
        active?.cancel()
        notice=nil;error=nil;waiting=true;improving=false;bufferedTurn=nil
        requested=index;desiredHalf=half
        let mode=original ? 0:quality
        let job:PageJob
        if let warm,warm.matches(index,half,layout,mode) {
            job=warm
        } else {
            warm?.cancel()
            job=PageJob(book:engine,index:index,half:half,layout:layout,mode:mode,speculative:false)
        }
        warm=nil
        active=job
        task=Task {
            do {
                let raw=try await job.raw.value
                try Task.checkCancellation()
                let result=job.ready ?? raw
                animateTurn=animate
                captions=[]
                displayed=result
                volume.count=result.total
                volume.page=index<0 ? result.last:index
                volume.part=result.half
                volume.done=result.last==result.total-1 && (!result.divided || result.half==1)
                volume.opened=Date()
                library.progress(volume)
                waiting=false
                scheduleHide()
                if let next=bufferedTurn {
                    bufferedTurn=nil
                    turn(next)
                    if Task.isCancelled {return}
                }
                warmNext()
                if job.ready==nil,let enhanced=job.refined {
                    improving=true
                    do {
                        let high=try await enhanced.value
                        try Task.checkCancellation()
                        displayed=high
                    } catch {
                        if Task.isCancelled {return}
                        notice="画质修复暂不可用，已显示原图"
                    }
                    improving=false
                }
                active=nil
            } catch {
                if !Task.isCancelled {
                    self.error=error.localizedDescription;waiting=false;controls=true
                    active=nil;bufferedTurn=nil
                }
            }
        }
    }
    func warmNext() {
        guard let page=displayed,style.preload,!waiting,phase == .active else {
            warm?.cancel();warm=nil;return
        }
        let samePage=page.divided && page.half==(movingForward ? 0:1)
        let target=samePage ? page.first:(movingForward ? page.last+1:page.first-1)
        let part=samePage ? 1-page.half:(movingForward ? 0:1)
        guard target>=0,target<volume.count else {
            warm?.cancel();warm=nil;return
        }
        let mode=original ? 0:quality
        if warm?.matches(target,part,layout,mode)==true {return}
        warm?.cancel()
        warm=PageJob(book:engine,index:target,half:part,layout:layout,mode:mode,speculative:true)
    }
}
