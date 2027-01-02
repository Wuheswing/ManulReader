import SwiftUI

struct Paper: UIViewRepresentable {
    let frame:PageFrame
    let captions:[Caption]
    let style:ReadingStyle
    let animate:Bool
    let forward:Bool
    let turn:(Bool)->Void
    let rtl:Bool
    let toggle:()->Void

    final class Surface:UIScrollView,UIScrollViewDelegate,UIGestureRecognizerDelegate {
        let canvas=UIView()
        private let bindingArt=BindingArt()
        private var bound:Bool {bindings.style.boundBook && bindings.frame.isSpread}
        var pictures=[UIImageView]()
        var labels=[UILabel]()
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
            addSubview(canvas)
            bindingArt.install(in:canvas)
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
            install()
        }
        required init?(coder:NSCoder){nil}

        private func install() {
            setZoomScale(1,animated:false)
            pictures.forEach{$0.removeFromSuperview()}
            pictures=bindings.frame.images.map { image in
                let view=UIImageView(image:image)
                view.layer.minificationFilter = .linear
                canvas.addSubview(view)
                return view
            }
            previous = .zero
            setNeedsLayout()
            layoutIfNeeded()
        }

        func update(_ model:Paper) {
            let old=bindings
            bindings=model
            double.isEnabled=model.style.doubleZoom>1
            let changed=old.frame.id != model.frame.id
            let resize=old.style.fit != model.style.fit || old.style.margin != model.style.margin ||
                old.style.gap != model.style.gap || old.rtl != model.rtl || old.style.boundBook != model.style.boundBook
            guard changed || resize else {
                // Progressive AI upgrades keep the current zoom, pan and OCR geometry.
                if old.frame.images.first !== model.frame.images.first {
                    for i in pictures.indices {pictures[i].image=model.frame.images[i]}
                }
                if old.style.shadowDepth != model.style.shadowDepth {decorate()}
                if old.captions != model.captions { layoutCaptions() }
                return
            }
            bindingArt.stop()
            layer.removeAnimation(forKey:"page")
            guard changed,model.animate,!resize,model.style.effect != .instant else {install();return}
            if bound && old.frame.isSpread && !model.style.vertical &&
                (model.style.effect == .slide || model.style.effect == .curl) {
                let oldLeaves=bindingArt.leaves(pictures)
                install()
                bindingArt.flip(from:oldLeaves,to:bindingArt.leaves(pictures),towardRight:model.forward==model.rtl,
                                duration:model.style.speed*1.45)
                return
            }
            if model.style.effect == .curl {
                let options:UIView.AnimationOptions=model.forward ? .transitionCurlUp:.transitionCurlDown
                UIView.transition(with:self,duration:model.style.speed,
                                  options:[options,.allowUserInteraction,.beginFromCurrentState],
                                  animations:{self.install()})
                return
            }
            let effect=CATransition()
            effect.duration=model.style.speed
            effect.timingFunction=CAMediaTimingFunction(name:.easeOut)
            effect.type=model.style.effect == .fade ? .fade:.push
            if model.style.vertical {
                let up=model.forward != (model.style.axis == .down)
                effect.subtype=up ? .fromTop:.fromBottom
            } else {
                effect.subtype=model.forward == model.rtl ? .fromLeft:.fromRight
            }
            layer.add(effect,forKey:"page")
            install()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != previous,bounds.width>0,bounds.height>0,!pictures.isEmpty else {return}
            previous=bounds.size
            setZoomScale(1,animated:false)
            let style=bindings.style
            let margin:CGFloat=style.fit == .fill ? 0:CGFloat(style.margin)+(bound ? 12:0)
            let ratios=bindings.frame.images.map{$0.size.width/max(1,$0.size.height)}
            let gap=pictures.count==2 ? CGFloat(style.gap):0
            let ratio=ratios.reduce(0,+)
            let w=max(1,bounds.width-2*margin-gap)/ratio
            let h=max(1,bounds.height-2*margin)
            let height:CGFloat
            switch style.fit {
            case .page:height=min(w,h)
            case .width:height=w
            case .height:height=h
            case .fill:height=PageGeometry.fillHeight(viewport:bounds.size,ratio:ratio,gap:gap)
            }
            let size=CGSize(width:height*ratio+gap,height:height)
            canvas.frame=CGRect(origin:.zero,size:size)
            var x:CGFloat=0
            for slot in pictures.indices {
                let i=bindings.rtl ? pictures.count-1-slot:slot
                let width=height*ratios[i]
                pictures[i].frame=CGRect(x:x,y:0,width:width,height:height)
                x+=width+gap
            }
            contentSize=size
            centerImage()
            if style.fit == .fill {
                contentOffset=PageGeometry.fillOffset(content:size,viewport:bounds.size,rtl:bindings.rtl)
            } else {
                let start=bindings.rtl ? max(-contentInset.left,size.width-bounds.width+contentInset.right) : -contentInset.left
                contentOffset=CGPoint(x:start,y:-contentInset.top)
            }
            decorate()
            layoutCaptions()
        }
        private func decorate() {
            let middle:CGFloat
            if pictures.count==2 {
                let left=pictures[0].frame.minX<pictures[1].frame.minX ? pictures[0]:pictures[1]
                middle=left.frame.maxX+CGFloat(bindings.style.gap)/2
            } else { middle=canvas.bounds.midX }
            bindingArt.draw(size:canvas.bounds.size,middle:middle,enabled:bound,strength:bindings.style.shadowDepth)
        }
        func layoutCaptions() {
            labels.forEach{$0.removeFromSuperview()}
            labels=[]
            for item in bindings.captions where pictures.indices.contains(item.page) && !item.translation.isEmpty {
                let paper=pictures[item.page].frame
                guard paper.width>0,paper.height>0 else {continue}
                let box=item.rect.applying(CGAffineTransform(scaleX:paper.width,y:paper.height))
                let fontSize=min(20,max(10,paper.width*0.027))
                let width=min(paper.width,max(box.width+6,min(paper.width*0.32,CGFloat(item.translation.count+1)*fontSize)))
                let label=UILabel()
                label.font=UIFont.systemFont(ofSize:fontSize,weight:.semibold)
                label.numberOfLines=0
                label.textAlignment = .center
                label.lineBreakMode = .byCharWrapping
                label.textColor = .black
                label.backgroundColor=UIColor.white.withAlphaComponent(0.96)
                label.layer.cornerRadius=4
                label.clipsToBounds=true
                label.text=item.translation
                let height=min(paper.height,label.sizeThatFits(CGSize(width:width,height:paper.height)).height+5)
                let x=max(0,min(paper.width-width,box.midX-width/2))
                var y=max(0,min(paper.height-height,box.midY-height/2))
                for other in labels where other.superview === pictures[item.page] {
                    if other.frame.intersects(CGRect(x:x,y:y,width:width,height:height)) {
                        y=min(paper.height-height,other.frame.maxY+1)
                    }
                }
                label.frame=CGRect(x:x,y:y,width:width,height:height)
                pictures[item.page].addSubview(label)
                labels.append(label)
            }
        }
        func centerImage() {
            let margin:CGFloat=bindings.style.fit == .fill ? 0:CGFloat(bindings.style.margin)+(bound ? 12:0)
            let x=max(margin,(bounds.width-contentSize.width)/2)
            let y=max(margin,(bounds.height-contentSize.height)/2)
            let inset=UIEdgeInsets(top:y,left:x,bottom:y,right:x)
            if contentInset != inset { contentInset=inset }
        }
        func scrollViewDidZoom(_ scrollView:UIScrollView) { centerImage() }
        func viewForZooming(in scrollView:UIScrollView)->UIView? { canvas }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer)->Bool {
            other === panGestureRecognizer || other === pinchGestureRecognizer
        }
        @objc private func swipe(_ g:UIPanGestureRecognizer) {
            if g.state == .began {
                initialOffset=contentOffset
                zoomingGesture=isZooming || zoomScale>1.01
            }
            guard bindings.style.gesture != .tap,g.state == .ended,zoomScale<1.01,!isZooming,!isZoomBouncing,!zoomingGesture else { return }
            let d=g.translation(in:self)
            let across=abs(d.x)>abs(d.y)
            let axis=bindings.style.axis
            guard abs(across ? d.x:d.y)>CGFloat(bindings.style.threshold),
                  across ? !bindings.style.vertical : axis != .horizontal else {return}
            let start=across ? initialOffset.x:initialOffset.y
            let leading=across ? -contentInset.left : -contentInset.top
            let trailing=across ? contentSize.width-bounds.width+contentInset.right : contentSize.height-bounds.height+contentInset.bottom
            let viewport=across ? bounds.width:bounds.height
            let allowance:CGFloat=bindings.style.fit == .fill ? max(2,viewport*0.12):2
            guard (across ? d.x:d.y)>0 ? start<=leading+allowance : start>=trailing-allowance else {return}
            bindings.turn(across ? (d.x>0)==bindings.rtl : (d.y>0)==(axis == .down))
        }
        @objc private func hit(_ tap:UITapGestureRecognizer) {
            let p=tap.location(in:self)
            let vertical=bindings.style.vertical
            let x=vertical ? (p.y-bounds.minY)/max(1,bounds.height):(p.x-bounds.minX)/max(1,bounds.width)
            let zone=CGFloat(bindings.style.hotZone)
            if bindings.style.gesture == .swipe || (x>zone && x<1-zone) || zoomScale>1.01 { bindings.toggle() }
            else { bindings.turn((x<=zone)==(vertical ? bindings.style.axis == .down:bindings.rtl)) }
        }
        @objc private func magnify(_ tap:UITapGestureRecognizer) {
            if zoomScale>1.01 { setZoomScale(1,animated:true);return }
            let p=tap.location(in:canvas)
            let factor=CGFloat(bindings.style.doubleZoom)
            let w=bounds.width/factor,h=bounds.height/factor
            zoom(to:CGRect(x:p.x-w/2,y:p.y-h/2,width:w,height:h),animated:true)
        }
    }
    func makeUIView(context:Context)->Surface { Surface(self) }
    func updateUIView(_ view:Surface,context:Context) { view.update(self) }
}
