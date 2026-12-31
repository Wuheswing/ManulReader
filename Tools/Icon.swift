import AppKit
let ctx=CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:4096,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(red:0.085,green:0.079,blue:0.11,alpha:1)
ctx.fill(CGRect(x:0,y:0,width:1024,height:1024))
func shape(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat) {
    ctx.addPath(CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:r,cornerHeight:r,transform:nil))
    ctx.fillPath()
}
for i in 0..<3 {
    ctx.saveGState()
    ctx.translateBy(x:212+CGFloat(i)*199,y:234)
    if i==2 {ctx.rotate(by: -0.20)}
    let h=CGFloat([497,588,480][i])
    ctx.setFillColor(red:1,green:i==1 ? 0.37:0.93,blue:i==1 ? 0.23:0.82,alpha:1)
    shape(0,0,166,h,28)
    ctx.setFillColor(red:0.1,green:0.09,blue:0.13,alpha:1)
    shape(31,80,104,16,8)
    shape(31,115,104,16,8)
    shape(58,h-110,50,50,25)
    ctx.restoreGState()
}
let data=NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!
try data.write(to:URL(fileURLWithPath:"Art/Assets.xcassets/AppIcon.appiconset/Icon.png"))
