import SwiftUI

@MainActor final class ReaderDelegate:NSObject,UIApplicationDelegate {
    private static var allowed=UIInterfaceOrientationMask.all
    func application(_ application:UIApplication,supportedInterfaceOrientationsFor window:UIWindow?)->UIInterfaceOrientationMask {
        Self.allowed
    }
    static func lock(_ enabled:Bool) {
        let scene=UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first{$0.activationState == .foregroundActive}
        allowed = .all
        guard let scene else {return}
        let direction:UIInterfaceOrientation
        if #available(iOS 26.0,*) {direction=scene.effectiveGeometry.interfaceOrientation}
        else {direction=scene.interfaceOrientation}
        if enabled && direction != .unknown {allowed=UIInterfaceOrientationMask(rawValue:1 << direction.rawValue)}
        for window in scene.windows {
            var controller=window.rootViewController
            while let current=controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller=current.presentedViewController
            }
        }
    }
}

extension View {
    func privacyCurtain(_ hidden:Bool)->some View {
        overlay {
            if hidden {
                Color(uiColor:.systemBackground).ignoresSafeArea()
                    .overlay(Image(systemName:"books.vertical.fill").font(.largeTitle).foregroundStyle(.secondary))
            }
        }
    }
}

struct Bookmark:Codable,Identifiable {
    var id=UUID()
    var book:String
    var page:Int
    var half:Int
}
@MainActor @Observable final class Bookmarks {
    static let shared=Bookmarks()
    private static let key="reader.marks"
    private(set) var marks:[Bookmark] {
        didSet {UserDefaults.standard.set(try? JSONEncoder().encode(marks),forKey:Self.key)}
    }
    private init() {
        marks=(try? JSONDecoder().decode([Bookmark].self,from:UserDefaults.standard.data(forKey:Self.key) ?? Data())) ?? []
    }
    func find(_ volume:Volume)->Bookmark? {
        marks.first{$0.book==volume.id && $0.page==volume.page && $0.half==volume.part}
    }
    func removeAll(for book:String) {marks.removeAll{$0.book==book}}
    func remove(_ mark:Bookmark) { marks.removeAll{$0.id==mark.id} }
    func toggle(_ volume:Volume) {
        if let mark=find(volume) {remove(mark)}
        else {marks.insert(Bookmark(book:volume.id,page:volume.page,half:volume.part),at:0)}
    }
}

struct BookmarkList:View {
    @EnvironmentObject var library:Library
    var bookID:String?=nil
    var seek:((Bookmark)->Void)?=nil
    var body:some View {
        let store=Bookmarks.shared
        let visible=library.items
        let known=Set(visible.map(\.id))
        let entries=store.marks.filter{bookID==nil ? known.contains($0.book):$0.book==bookID}
        Section("书签") {
            if entries.isEmpty {
                ContentUnavailableView("还没有书签",systemImage:"bookmark",description:Text("阅读时轻点书签图标，就能保存当前页。"))
            }
            ForEach(entries) { mark in
                let volume=visible.first{$0.id==mark.book} ?? (bookID==mark.book ? library.current:nil)
                Button {
                    if let seek {seek(mark)}
                    else if var volume {
                        volume.page=mark.page
                        volume.part=mark.half
                        library.current=volume
                    }
                } label:{
                    HStack {
                        Image(systemName:"bookmark.fill").foregroundStyle(.pink)
                        Text(volume.map{$0.series+" · "+$0.title} ?? "此卷已移出书库").lineLimit(2)
                        Spacer()
                        Text("第 \(mark.page+1) 页"+(mark.half==1 ? " · 后半":"")).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(volume==nil)
                    .swipeActions {Button("移除",role:.destructive){store.remove(mark)}}
            }
        }
    }
}

// The backdrop must never own the touch. A bar can contain several
// independent buttons and the scrubber has a drag recognizer of its own.
extension View {
    func readerGlass()->some View {
        background {
            Capsule().fill(.regularMaterial)
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12),lineWidth:0.7))
                .shadow(color:.black.opacity(0.12),radius:6,y:2)
                .allowsHitTesting(false)
        }
    }
    func shortcutTarget()->some View {
        frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
    }
}

struct ReaderButtonStyle:ButtonStyle {
    let pressing:(Bool)->Void
    func makeBody(configuration:Configuration)->some View {
        configuration.label.contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.58:1)
            .onChange(of:configuration.isPressed) { _,pressed in pressing(pressed) }
    }
}

struct ReaderStrip:View {
    let engine:PDFBook
    let total:Int
    let first:Int
    let last:Int
    let rtl:Bool
    let visible:Bool
    @Binding var scrub:Double?
    let pause:()->Void
    let seek:(Int)->Void
    let turn:(Bool)->Void

    var body:some View {
        HStack(spacing:0) {
            arrow(rtl)
            GeometryReader { g in
                let width=max(1,g.size.width)
                let count=max(1,min(total,Int(width/25)))
                let current=scrub.map{Int($0)} ?? first
                let focus=PageGeometry.slot(current,total:total,cells:count)
                if visible {
                    HStack(spacing:1) {
                        ForEach(0..<count,id:\.self) { i in
                            let position=rtl ? count-i-1:i
                            let index=position==focus ? current:PageGeometry.slot(position,total:count,cells:total)
                            let selected=position==focus || (scrub==nil && index==last)
                            PageMiniature(engine:engine,index:index,focus:current,selected:selected,dragging:scrub != nil)
                                .frame(maxWidth:.infinity).frame(height:selected ? 48:38)
                        }
                    }.frame(width:width,height:50)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:0).onChanged { drag in
                            if scrub==nil {pause()}
                            let x=max(0,min(1,drag.location.x/width))
                            let fraction=rtl ? 1-x:x
                            if count==total {scrub=Double(min(total-1,Int(fraction*CGFloat(total))))}
                            else {scrub=Double((fraction*CGFloat(total-1)).rounded())}
                        }.onEnded { _ in
                            if let scrub {self.scrub=nil;seek(Int(scrub))}
                        })
                }
            }.frame(height:50)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("阅读进度")
                .accessibilityValue("第 \(first+1) 页，共 \(total) 页")
                .accessibilityAdjustableAction { direction in turn(direction == .increment) }
            arrow(!rtl)
        }.padding(.horizontal,3).padding(.vertical,2)
            .frame(maxWidth:min(CGFloat(total)*37+90,640)).readerGlass()
    }
    private func arrow(_ forward:Bool)->some View {
        Button {turn(forward)} label:{
            Image(systemName:forward==rtl ? "chevron.left":"chevron.right")
                .font(.footnote.bold()).frame(width:44,height:46).contentShape(Rectangle())
        }.accessibilityLabel(forward ? "下一页":"上一页")
            .accessibilityIdentifier(forward ? "next":"previous")
    }
}

private struct PageMiniature:View {
    let engine:PDFBook
    let index:Int
    let focus:Int
    let selected:Bool
    let dragging:Bool
    @State private var image:UIImage?
    var body:some View {
        GeometryReader { g in
            ZStack {
                Color.primary.opacity(selected ? 0.19:0.06)
                if let image {
                    Image(uiImage:image).resizable().scaledToFill().frame(width:g.size.width,height:g.size.height)
                } else {
                    Text(String(index+1)).font(.caption2.monospacedDigit().bold()).minimumScaleFactor(0.5).lineLimit(1)
                }
            }.frame(width:g.size.width,height:g.size.height).clipped()
                .overlay(Rectangle().strokeBorder(selected ? Color.blue:Color.primary.opacity(0.10),lineWidth:selected ? 2:0.5))
        }.task(id:"\(engine.item.id)/\(index)/\(focus)/\(dragging)") {
            image=nil
            if let thumb=await engine.thumbnail(index,allowLocal:!dragging && (abs(index-focus)<=2 || index==0)),!Task.isCancelled {
                image=thumb
            }
        }
    }
}
