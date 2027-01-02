import UIKit

// Lightweight compositing layers. The scan stays intact and can still be
// zoomed and translated. The middle of a single wide scan acts as its hinge.
@MainActor final class BindingArt {
    private let base=CALayer()
    private let light=CAGradientLayer()
    private let crease=CAGradientLayer()
    private let turn=CALayer()
    private var hinge:CGFloat=0
    private var depth:CGFloat=0

    func install(in canvas:UIView) {
        canvas.layer.insertSublayer(base,at:0)
        canvas.layer.addSublayer(light)
        canvas.layer.addSublayer(crease)
        canvas.layer.addSublayer(turn)
        light.zPosition=2
        crease.zPosition=3
        turn.zPosition=4
        for layer in [light,crease] {
            layer.startPoint=CGPoint(x:0,y:0.5)
            layer.endPoint=CGPoint(x:1,y:0.5)
        }
    }
    func draw(size:CGSize,middle:CGFloat,enabled:Bool,strength:Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer{CATransaction.commit()}
        hinge=middle
        depth=CGFloat(strength)
        base.isHidden = !enabled
        light.isHidden = !enabled
        crease.isHidden = !enabled
        guard enabled else {return}
        let bounds=CGRect(origin:.zero,size:size)
        base.frame=bounds
        base.backgroundColor=UIColor(white:0.3,alpha:1).cgColor
        base.shadowColor=UIColor.black.cgColor
        base.shadowOpacity=0.68
        base.shadowRadius=12
        base.shadowOffset=CGSize(width:0,height:7)
        base.shadowPath=UIBezierPath(roundedRect:bounds.insetBy(dx:-3,dy:-2),cornerRadius:5).cgPath
        base.sublayers?.forEach{$0.removeFromSuperlayer()}
        for i in (1...5).reversed() {
            let sheet=CALayer()
            let n=CGFloat(i)
            sheet.frame=bounds.insetBy(dx:-1.18*n,dy:0.46*n).offsetBy(dx:0,dy:0.87*n)
            sheet.cornerRadius=3
            sheet.backgroundColor=UIColor(white:0.95-n*0.06,alpha:1).cgColor
            sheet.borderWidth=0.5
            sheet.borderColor=UIColor(white:0.26,alpha:0.8).cgColor
            base.addSublayer(sheet)
        }
        let ink=UIColor(red:0.11,green:0.07,blue:0.04,alpha:1)
        func shadow(_ amount:CGFloat)->CGColor {ink.withAlphaComponent(amount*depth).cgColor}
        let glow=UIColor(red:1,green:0.93,blue:0.77,alpha:0.09*depth).cgColor
        light.frame=bounds
        light.locations=[0,0.009,0.05,0.24,0.76,0.95,0.991,1]
        light.colors=[shadow(0.20),shadow(0.04),glow,shadow(0),shadow(0),glow,shadow(0.04),shadow(0.20)]
        let width=min(size.width*0.21,200)
        crease.frame=CGRect(x:middle-width/2,y:0,width:width,height:size.height)
        crease.colors=[shadow(0),glow,shadow(0.07),shadow(0.28),shadow(0.57),shadow(0.83),shadow(0.48),shadow(0.2),shadow(0.045),glow,shadow(0)]
        crease.locations=[0,0.10,0.26,0.43,0.49,0.5,0.515,0.58,0.76,0.9,1]
        turn.frame=bounds
    }
    func stop() {
        turn.sublayers?.forEach{$0.removeFromSuperlayer()}
    }

    struct Leaf {
        let texture:CGImage
        let region:CGRect
        let rect:CGRect
        func layer()->CALayer {
            let page=CALayer()
            page.contents=texture
            page.contentsRect=region
            page.frame=rect
            page.isDoubleSided=false
            page.minificationFilter = .linear
            return page
        }
    }

    func leaves(_ views:[UIImageView])->[Leaf] {
        if views.count==2 {
            return views.sorted{$0.frame.minX<$1.frame.minX}.compactMap{ view in
                guard let image=view.image?.cgImage else {return nil}
                return Leaf(texture:image,region:CGRect(x:0,y:0,width:1,height:1),rect:view.frame)
            }
        }
        guard let view=views.first,let image=view.image?.cgImage else {return []}
        return [CGFloat(0),0.5].map { offset in
            Leaf(texture:image,region:CGRect(x:offset,y:0,width:0.5,height:1),
                 rect:CGRect(x:view.frame.width*offset,y:0,width:view.frame.width/2,height:view.frame.height))
        }
    }

    func flip(from:[Leaf],to:[Leaf],towardRight:Bool,duration:Double) {
        guard from.count==2,to.count==2 else {return}
        stop()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let index=towardRight ? 0:1
        let still=from[1-index].layer()
        still.frame=to[1-index].rect
        turn.addSublayer(still)
        let spread=CALayer()
        spread.frame=turn.bounds
        turn.addSublayer(spread)
        let start=CACurrentMediaTime()
        let sign:CGFloat=towardRight ? 1:-1
        for face in 0...1 {
            let slot=face==0 ? index:1-index
            let sheet=(face==0 ? from[slot]:to[slot]).layer()
            let rect=to[slot].rect
            sheet.bounds=CGRect(origin:.zero,size:rect.size)
            sheet.anchorPoint=CGPoint(x:slot==0 ? 1:0,y:0.5)
            sheet.position=CGPoint(x:hinge,y:rect.midY)
            let shade=CAGradientLayer()
            shade.frame=sheet.bounds
            shade.startPoint=CGPoint(x:0,y:0.5)
            shade.endPoint=CGPoint(x:1,y:0.5)
            shade.colors=[UIColor.black.withAlphaComponent(0.32).cgColor,UIColor.clear.cgColor,UIColor.black.withAlphaComponent(0.24).cgColor]
            sheet.addSublayer(shade)
            spread.addSublayer(sheet)
            let spin=CAKeyframeAnimation(keyPath:"transform")
            let lighting=CAKeyframeAnimation(keyPath:"opacity")
            var matrices=[NSValue](),shadows=[NSNumber]()
            for t in 0...16 {
                let phase=CGFloat(t)/16
                let angle=sign*(phase-CGFloat(face)) * .pi/2
                var transform=CATransform3DIdentity
                transform.m34 = -1/max(1200,rect.width*3)
                matrices.append(NSValue(caTransform3D:CATransform3DRotate(transform,angle,0,1,0)))
                shadows.append(NSNumber(value:Double(abs(sin(angle)))))
            }
            spin.values=matrices
            lighting.values=shadows
            for anim in [spin,lighting] {
                anim.duration=duration/2
                anim.beginTime=start+Double(face)*duration/2
                anim.timingFunction=CAMediaTimingFunction(name:face==0 ? .easeIn:.easeOut)
                anim.fillMode = .both
                anim.isRemovedOnCompletion=false
            }
            sheet.add(spin,forKey:"rotation")
            shade.add(lighting,forKey:"lighting")
        }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline:.now()+duration) { [weak spread,weak still] in
            spread?.removeFromSuperlayer()
            still?.removeFromSuperlayer()
        }
    }
}
