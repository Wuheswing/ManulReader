import SwiftUI

struct Paper: UIViewRepresentable {
    let image:UIImage
    let turn:(Bool)->Void
    let rtl:Bool
    let toggle:()->Void

    final class Surface:UIScrollView,UIScrollViewDelegate,UIGestureRecognizerDelegate {
        let picture=UIImageView()
        var bindings:Paper
        var previous=CGSize.zero
        init(_ model:Paper) {
            bindings=model
            super.init(frame:.zero)
            delegate=self
            minimumZoomScale=1
            maximumZoomScale=5
            showsHorizontalScrollIndicator=false
            showsVerticalScrollIndicator=false
            contentInsetAdjustmentBehavior = .never
            addSubview(picture)
            picture.contentMode = .scaleAspectFit
            let pan=UIPanGestureRecognizer(target:self,action:#selector(swipe(_:)))
            pan.maximumNumberOfTouches=1
            pan.delegate=self
            let single=UITapGestureRecognizer(target:self,action:#selector(hit(_:)))
            let double=UITapGestureRecognizer(target:self,action:#selector(magnify(_:)))
            double.numberOfTapsRequired=2
            single.require(toFail:double)
            addGestureRecognizer(pan)
            addGestureRecognizer(single)
            addGestureRecognizer(double)
        }
        required init?(coder:NSCoder){nil}
        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != previous {
                previous=bounds.size
                setZoomScale(1,animated:false)
                picture.frame=CGRect(origin:.zero,size:previous)
                contentSize=previous
            }
        }
        func viewForZooming(in scrollView:UIScrollView)->UIView? { picture }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer)->Bool {
            other === panGestureRecognizer || other === pinchGestureRecognizer
        }
        @objc private func swipe(_ g:UIPanGestureRecognizer) {
            guard g.state == .ended,zoomScale<1.01,!isZooming,!isZoomBouncing else { return }
            let d=g.translation(in:self)
            let along=abs(d.x)>abs(d.y) ? d.x:d.y
            guard abs(along)>32 else { return }
            bindings.turn(abs(d.y)>abs(d.x) ? d.y<0 : ((d.x>0)==bindings.rtl))
        }
        @objc private func hit(_ tap:UITapGestureRecognizer) {
            let x=(tap.location(in:self).x-bounds.minX)/max(1,bounds.width)
            if x>0.29 && x<0.71 || zoomScale>1.01 { bindings.toggle() }
            else { bindings.turn((x<=0.29)==bindings.rtl) }
        }
        @objc private func magnify(_ tap:UITapGestureRecognizer) {
            if zoomScale>1.01 { setZoomScale(1,animated:true);return }
            let p=tap.location(in:picture)
            let w=bounds.width/2.5,h=bounds.height/2.5
            zoom(to:CGRect(x:p.x-w/2,y:p.y-h/2,width:w,height:h),animated:true)
        }
    }
    func makeUIView(context:Context)->Surface { Surface(self) }
    func updateUIView(_ view:Surface,context:Context) {
        view.bindings=self
        if view.picture.image !== image {
            view.setZoomScale(1,animated:false)
            view.picture.image=image
            view.setNeedsLayout()
        }
    }
}

struct Reader:View {
    @EnvironmentObject private var library:Library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("repair") private var quality=0
    @AppStorage("split") private var splitDefault=true
    @AppStorage("rtl") private var defaultRTL=true
    @State private var volume:Volume
    @State private var engine:PDFBook
    @State private var displayed:UIImage?
    @State private var last:Rendered?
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

    init(_ item:Volume) {
        _volume=State(initialValue:item)
        _engine=State(initialValue:PDFBook(item,token:Storage.token))
    }
    var split:Bool { volume.split ?? splitDefault }
    var rtl:Bool { volume.rtl ?? defaultRTL }
    var paired:Bool { split && last?.seam != nil }
    var pageText:String {
        let number="\(volume.page+1) / \(volume.count)"
        if !paired { return number }
        return number + ((volume.part==0)==rtl ? " · 右半页":" · 左半页")
    }
    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let displayed {
                Paper(image:displayed,turn:turn,rtl:rtl,toggle:{
                    withAnimation(.easeOut(duration:0.18)){controls.toggle()}
                    if controls { scheduleHide() }
                }).ignoresSafeArea()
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
                        Button { showOptions=true } label: { Image(systemName:"slider.horizontal.3").frame(width:44,height:44) }
                    }.padding(12).background(.black.opacity(0.78))
                    Spacer()
                    VStack(spacing:8) {
                        HStack {
                            Button("上一页"){turn(false)}.accessibilityIdentifier("previous")
                            Spacer()
                            Text(pageText).font(.subheadline.monospacedDigit()).accessibilityIdentifier("pagination")
                            Spacer()
                            Button("下一页"){turn(true)}.accessibilityIdentifier("next")
                        }.buttonStyle(.bordered).tint(.white)
                        if volume.count>1 {
                            Slider(value:Binding(get:{scrub ?? Double(volume.page)},set:{scrub=$0}),in:0...Double(volume.count-1),step:1) { edit in
                                if edit { autoHide?.cancel() }
                                else if let seek=scrub { scrub=nil;load(Int(seek),0) }
                            }.tint(.white)
                        }
                        HStack {
                            Button(split ? "自动拆页":"整页"){changeSplit()}
                            Spacer()
                            Button(original ? "返回修复":"看原图") { original.toggle();load(volume.page,volume.part) }.disabled(quality==0)
                            Spacer()
                            Button(rtl ? "右滑前进":"左滑前进"){changeDirection()}
                        }.font(.caption.weight(.medium))
                    }.padding(18).background(.black.opacity(0.8))
                }
                .transition(.opacity)
            }
            if waiting {
                HStack{ProgressView();Text("正在读取第 \(requested+1) 页")}.font(.caption).padding().background(.thinMaterial,in:Capsule()).allowsHitTesting(false)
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
        .task { load(volume.page,volume.part) }
        .onDisappear { task?.cancel();autoHide?.cancel() }
        .sheet(isPresented:$showOptions,onDismiss:{scheduleHide()}) {
            NavigationStack {
                Form {
                    Section("AI 画质修复 · 本机运行") {
                        Picker("修复强度",selection:$quality) {Text("关闭").tag(0);Text("自然").tag(1);Text("加强").tag(2)}.pickerStyle(.segmented)
                        Text("修复扫描噪点和模糊线条。原文件不会改变。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("横向跨页自动裁成两页",isOn:Binding(get:{split},set:{_ in changeSplit()}))
                    Toggle("右滑前进，先读右半页",isOn:Binding(get:{rtl},set:{_ in changeDirection()}))
                    Text("上滑前进，下滑返回。双击或捏合缩放，点中央显示工具栏。").font(.footnote)
                }.navigationTitle("阅读设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成"){showOptions=false} }
            }.presentationDetents([.medium,.large])
        }
        .onChange(of:quality) { _,_ in original=false;load(volume.page,volume.part) }
    }
    func scheduleHide() {
        autoHide?.cancel()
        guard !showOptions,!waiting,volume.origin != .test else {return}
        autoHide=Task {
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
            if !showOptions && error==nil { withAnimation{controls=false} }
        }
    }
    func changeDirection() {
        volume.rtl = !rtl
        if paired { volume.part=1-volume.part }
        library.progress(volume)
        scheduleHide()
    }
    func changeSplit() {
        volume.split = !split
        if let last { show(last,index:volume.page,half:0) }
    }
    func turn(_ forward:Bool) {
        guard !waiting,error==nil else {return}
        if paired,let last, (forward && volume.part==0 || !forward && volume.part==1) {
            show(last,index:volume.page,half:forward ? 1:0);return
        }
        let target=volume.page+(forward ? 1:-1)
        if target>=0 && target<volume.count { load(target,forward ? 0:1);return }
        let siblings=library.items.filter{$0.series==volume.series && $0.origin==volume.origin}.sorted{$0.title.localizedStandardCompare($1.title) == .orderedAscending}
        if let i=siblings.firstIndex(where:{$0.id==volume.id}),siblings.indices.contains(i+(forward ? 1:-1)) {
            volume=siblings[i+(forward ? 1:-1)]
            engine=PDFBook(volume,token:Storage.token)
            last=nil;displayed=nil
            load(forward ? 0:-1,forward ? 0:1);return
        }
        let msg=forward ? "已读至末页":(rtl ? "已是首页，向右或向上滑动":"已是首页，向左或向上滑动")
        notice=msg
        Task {try? await Task.sleep(for:.seconds(1.8)); if notice==msg {notice=nil}}
    }
    func load(_ index:Int,_ half:Int) {
        autoHide?.cancel()
        task?.cancel()
        notice=nil;error=nil;waiting=true
        requested=max(0,index);desiredHalf=half
        let book=engine
        let mode=original ? 0:quality
        task=Task {
            do {
                var n=index
                if n<0 { let first=try await book.render(0,cover:true);n=first.total-1 }
                let result=try await book.render(n,quality:mode)
                try Task.checkCancellation()
                show(result,index:n,half:half)
            } catch {
                if !Task.isCancelled {self.error=error.localizedDescription;waiting=false;controls=true}
            }
        }
    }
    func show(_ result:Rendered,index:Int,half:Int) {
        last=result
        volume.count=result.total;volume.page=index
        volume.part=paired ? half:0
        var page=result.image
        if split,let seam=result.seam,let raw=page.cgImage {
            let mid=Int((seam*CGFloat(raw.width)).rounded())
            let right=(half==0)==rtl
            let box=CGRect(x:right ? mid:0,y:0,width:right ? raw.width-mid:mid,height:raw.height)
            if let cropped=raw.cropping(to:box) { page=UIImage(cgImage:cropped) }
        }
        displayed=page
        volume.done=index==result.total-1 && (!paired || half==1)
        volume.opened=Date()
        library.progress(volume)
        waiting=false
        scheduleHide()
    }
}
