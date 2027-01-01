import SwiftUI

struct Paper: UIViewRepresentable {
    let image:UIImage
    let style:ReadingStyle
    let animate:Bool
    let turn:(Bool)->Void
    let rtl:Bool
    let toggle:()->Void

    final class Surface:UIScrollView,UIScrollViewDelegate,UIGestureRecognizerDelegate {
        let picture=UIImageView()
        var bindings:Paper
        var previous=CGSize.zero
        var initialOffset=CGPoint.zero
        let double=UITapGestureRecognizer()
        var zoomingGesture=false
        init(_ model:Paper) {
            bindings=model
            super.init(frame:.zero)
            delegate=self
            minimumZoomScale=1
            maximumZoomScale=5
            showsHorizontalScrollIndicator=false
            showsVerticalScrollIndicator=false
            contentInsetAdjustmentBehavior = .never
            bounces=false
            addSubview(picture)
            picture.contentMode = .scaleAspectFit
            let pan=UIPanGestureRecognizer(target:self,action:#selector(swipe(_:)))
            pan.maximumNumberOfTouches=1
            pan.delegate=self
            let single=UITapGestureRecognizer(target:self,action:#selector(hit(_:)))
            double.addTarget(self,action:#selector(magnify(_:)))
            double.isEnabled=model.style.doubleZoom>1
            double.numberOfTapsRequired=2
            single.require(toFail:double)
            addGestureRecognizer(pan)
            addGestureRecognizer(single)
            addGestureRecognizer(double)
        }
        required init?(coder:NSCoder){nil}
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != previous, bounds.width>0,bounds.height>0,let image=picture.image else { return }
            previous=bounds.size
            setZoomScale(1,animated:false)
            let margin=CGFloat(bindings.style.margin)
            let w=max(1,bounds.width-2*margin)/image.size.width
            let h=max(1,bounds.height-2*margin)/image.size.height
            let scale:CGFloat
            switch bindings.style.fit {
            case .page:scale=min(w,h)
            case .width:scale=w
            case .height:scale=h
            }
            let size=CGSize(width:image.size.width*scale,height:image.size.height*scale)
            picture.frame=CGRect(origin:.zero,size:size)
            contentSize=size
            centerImage()
            let x=bindings.rtl ? max(-contentInset.left,size.width-bounds.width+contentInset.right) : -contentInset.left
            contentOffset=CGPoint(x:x,y:-contentInset.top)
        }
        func centerImage() {
            let margin=CGFloat(bindings.style.margin)
            let x=max(margin,(bounds.width-contentSize.width)/2)
            let y=max(margin,(bounds.height-contentSize.height)/2)
            let inset=UIEdgeInsets(top:y,left:x,bottom:y,right:x)
            if contentInset != inset { contentInset=inset }
        }
        func scrollViewDidZoom(_ scrollView:UIScrollView) { centerImage() }
        func viewForZooming(in scrollView:UIScrollView)->UIView? { picture }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer)->Bool {
            other === panGestureRecognizer || other === pinchGestureRecognizer
        }
        @objc private func swipe(_ g:UIPanGestureRecognizer) {
            if g.state == .began {
                initialOffset=contentOffset
                zoomingGesture=isZooming || zoomScale>1.01
            }
            guard g.state == .ended,zoomScale<1.01,!isZooming,!isZoomBouncing,!zoomingGesture else { return }
            let d=g.translation(in:self)
            let across=abs(d.x)>abs(d.y)
            let axis=bindings.style.axis
            guard abs(across ? d.x:d.y)>CGFloat(bindings.style.threshold),
                  across ? axis != .vertical : axis != .horizontal else {return}
            let start=across ? initialOffset.x:initialOffset.y
            let leading=across ? -contentInset.left : -contentInset.top
            let trailing=across ? contentSize.width-bounds.width+contentInset.right : contentSize.height-bounds.height+contentInset.bottom
            guard (across ? d.x:d.y)>0 ? start<=leading+2 : start>=trailing-2 else {return}
            bindings.turn(across ? (d.x>0)==bindings.rtl:d.y<0)
        }
        @objc private func hit(_ tap:UITapGestureRecognizer) {
            let x=(tap.location(in:self).x-bounds.minX)/max(1,bounds.width)
            let zone=CGFloat(bindings.style.hotZone)
            if !bindings.style.tap || (x>zone && x<1-zone) || zoomScale>1.01 { bindings.toggle() }
            else { bindings.turn((x<=zone)==bindings.rtl) }
        }
        @objc private func magnify(_ tap:UITapGestureRecognizer) {
            if zoomScale>1.01 { setZoomScale(1,animated:true);return }
            let p=tap.location(in:picture)
            let factor=CGFloat(bindings.style.doubleZoom)
            let w=bounds.width/factor,h=bounds.height/factor
            zoom(to:CGRect(x:p.x-w/2,y:p.y-h/2,width:w,height:h),animated:true)
        }
    }
    func makeUIView(context:Context)->Surface { Surface(self) }
    func updateUIView(_ view:Surface,context:Context) {
        let reset=view.bindings.style.fit != style.fit || view.bindings.style.margin != style.margin || view.bindings.rtl != rtl
        view.bindings=self
        view.double.isEnabled=style.doubleZoom>1
        if view.picture.image !== image || reset {
            if view.picture.image != nil && animate && !reset {
                let effect=CATransition()
                effect.type = .fade
                effect.duration=0.13
                view.layer.add(effect,forKey:"page")
            }
            view.previous = .zero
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
    var paired:Bool { split && last?.seam != nil }
    var pageText:String {
        let number="\(volume.page+1) / \(volume.count)"
        if !paired { return number }
        return number + ((volume.part==0)==rtl ? " · 右半页":" · 左半页")
    }
    var body:some View {
        ZStack {
            style.background.color.ignoresSafeArea()
            if let displayed {
                Paper(image:displayed,style:style,animate:style.transition && !reduceMotion,turn:turn,rtl:rtl,toggle:{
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
            if controls {
                VStack(spacing:0) {
                    HStack {
                        Button { dismiss() } label: { Image(systemName:"chevron.backward").frame(width:40,height:44) }
                        VStack(alignment:.leading,spacing:3) {
                            Text(volume.series).font(.headline).lineLimit(1)
                            Text(volume.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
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
            if waiting && (showSpinner || displayed==nil) {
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
        .task { if displayed==nil { load(volume.page,volume.part) } }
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
        .onChange(of:style.overlap) { _,_ in
            if let last,!waiting { display(last,half:volume.part) }
        }
        .onChange(of:style.preload) { _,_ in warmNext() }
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
        let wasRTL=rtl
        volume.rtl=nil
        volume.split=nil
        if let last,!waiting {show(last,index:volume.page,half:paired && wasRTL != rtl ? 1-volume.part:volume.part)}
    }
    func changeDirection() {
        volume.rtl = !rtl
        if paired { volume.part=1-volume.part }
        if let last,!waiting {show(last,index:volume.page,half:volume.part)}
    }
    func changeSplit() {
        volume.split = !split
        if let last,!waiting { show(last,index:volume.page,half:0) }
    }
    func turn(_ forward:Bool) {
        guard !waiting,error==nil else {return}
        movingForward=forward
        if paired,let last, (forward && volume.part==0 || !forward && volume.part==1) {
            show(last,index:volume.page,half:forward ? 1:0);return
        }
        let target=volume.page+(forward ? 1:-1)
        if target>=0 && target<volume.count { load(target,forward ? 0:1);return }
        let siblings=style.autoVolume ? library.items.filter{$0.series==volume.series && $0.origin==volume.origin}.sorted{$0.title.localizedStandardCompare($1.title) == .orderedAscending} : []
        if let i=siblings.firstIndex(where:{$0.id==volume.id}),siblings.indices.contains(i+(forward ? 1:-1)) {
            prefetch?.cancel();warmTarget=nil
            volume=siblings[i+(forward ? 1:-1)]
            engine=PDFBook(volume)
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
        if warmTarget != index { prefetch?.cancel() }
        warmTarget=nil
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
        display(result,half:half)
        volume.done=index==result.total-1 && (!paired || half==1)
        volume.opened=Date()
        library.progress(volume)
        waiting=false
        scheduleHide()
        warmNext()
    }
    func display(_ result:Rendered,half:Int) {
        var page=result.image
        if split,let seam=result.seam,let raw=page.cgImage {
            let mid=Int((seam*CGFloat(raw.width)).rounded())
            let right=(half==0)==rtl
            let extra=Int(Double(raw.width)*style.overlap/100)
            let start=right ? max(0,mid-extra):0
            let end=right ? raw.width:min(raw.width,mid+extra)
            let box=CGRect(x:start,y:0,width:end-start,height:raw.height)
            if let cropped=raw.cropping(to:box) { page=UIImage(cgImage:cropped) }
        }
        displayed=page
    }
    func warmNext() {
        let target=volume.page+(movingForward ? 1:-1)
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
