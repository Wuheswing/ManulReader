import UIKit

enum Samples {
    static let names=["苍海船长","龙之信使","白之幽界","紫星港","飞轮少年","墨剑旅人","夜之侦探","植物箱庭","齿轮之都","银发战士","雪原黑狼","红莲战队","棒球之夏","山里灯火","钢铁巨人","闪耀和弦","观星工房","月蚀伯爵","苍穹之翼","潮风小镇","天空遗迹","龙汉霸者","异星来客","赤砂丝路"]
    static let sheet=UIImage(named:"Jackets")?.cgImage
    static var items:[Volume] {
        var list=[Volume]()
        for (i,name) in names.enumerated() {
            for n in 1...4 {
                let id=String(format:"demo%02d-%d",i,n)
                var book=Volume(id:id,series:name,title:String(format:"Vol_%03d",n),origin:.sample,path:"\(i)",fs:Int64(n),count:6)
                if [0,1,4].contains(list.count) {
                    book.opened=Date(timeIntervalSince1970:list.count==1 ? 3:list.count==0 ? 2:1)
                    book.done=list.isEmpty;book.page=book.done ? 5:0
                }
                list.append(book)
            }
        }
        return list
    }
    static func cover(_ n:Int) throws -> UIImage {
        guard let sheet else { throw Issue("缺少样书图集") }
        let w=CGFloat(sheet.width)/6, h=CGFloat(sheet.height)/4
        let box=CGRect(x:CGFloat(n%6)*w+1,y:CGFloat(n/6)*h+1,width:w-2,height:h-2)
        guard let art=sheet.cropping(to:box) else { throw Issue("无法读取图集") }
        return UIImage(cgImage:art)
    }
    static func page(_ v:Volume,_ index:Int) throws -> UIImage {
        let n=Int(v.path) ?? 0
        if index==0 { return try cover(n) }
        let a=try cover((n+index+Int(v.fs)*3)%24)
        let b=try cover((n+index+Int(v.fs)*3+1)%24)
        let pair=index==2 || index==4
        let size=CGSize(width:pair ? 1440:720,height:1080)
        let format=UIGraphicsImageRendererFormat()
        format.scale=1
        return UIGraphicsImageRenderer(size:size,format:format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin:.zero,size:size))
            a.draw(in:CGRect(x:8,y:8,width:704,height:1064))
            if pair { b.draw(in:CGRect(x:728,y:8,width:704,height:1064)) }
        }
    }
}
