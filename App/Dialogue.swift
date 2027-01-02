import SwiftUI
import Vision
import Translation

struct Caption:Equatable,Identifiable {
    var id=UUID()
    let page:Int
    var rect:CGRect
    var source:String
    var translation=""
}

private actor DialogueOCR {
    static let shared=DialogueOCR()

    func scan(_ frame:PageFrame,language:SourceLanguage,rtl:Bool) throws -> [Caption] {
        var result=[Caption]()
        for (page,image) in frame.images.enumerated() {
            try Task.checkCancellation()
            guard let bitmap=image.cgImage else {continue}
            let request=VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection=true
            request.minimumTextHeight=0.006
            let code=language == .japanese ? "ja-JP":language == .korean ? "ko-KR":"en-US"
            request.recognitionLanguages=[code]
            try VNImageRequestHandler(cgImage:bitmap,options:[:]).perform([request])
            try Task.checkCancellation()
            var lines=[Caption]()
            for region in request.results ?? [] {
                guard let match=region.topCandidates(1).first,match.confidence>=0.22 else {continue}
                let text=match.string.trimmingCharacters(in:.whitespacesAndNewlines)
                guard text.rangeOfCharacter(from:.letters) != nil else {continue}
                let b=region.boundingBox
                let rect=CGRect(x:b.minX,y:1-b.maxY,width:b.width,height:b.height)
                lines.append(Caption(page:page,rect:rect,source:text))
            }
            result += Self.group(lines,language:language,rtl:rtl,aspect:image.size.width/image.size.height)
        }
        return result
    }

    // Join nearby lines inside a speech bubble before translation. Japanese
    // vertical columns are read from the right; horizontal rows from the top.
    private static func group(_ lines:[Caption],language:SourceLanguage,rtl:Bool,aspect:CGFloat)->[Caption] {
        var groups=[Caption]()
        for vertical in [false,true] {
            let sorted=lines.filter { ($0.rect.height > 1.25*$0.rect.width*aspect) == vertical }
                .sorted { vertical ? $0.rect.maxX>$1.rect.maxX : $0.rect.minY<$1.rect.minY }
            for line in sorted {
                let b=line.rect
                let next=groups.indices.reversed().first { i in
                    let a=groups[i].rect
                    let tall=a.height>1.25*a.width*aspect
                    guard tall==vertical else {return false}
                    if vertical {
                        let overlap=min(a.maxY,b.maxY)-max(a.minY,b.minY)
                        let gap=a.minX-b.maxX
                        return gap >= -b.width*0.3 && gap<b.width*0.85 && overlap>min(a.height,b.height)*0.52
                    }
                    let overlap=min(a.maxX,b.maxX)-max(a.minX,b.minX)
                    let gap=b.minY-a.maxY
                    return gap >= -b.height*0.3 && gap<b.height*0.75 && overlap>min(a.width,b.width)*0.52
                }
                if let next {
                    groups[next].rect=groups[next].rect.union(b)
                    groups[next].source+=(language == .japanese ? "":" ")+line.source
                } else {groups.append(line)}
            }
        }
        return groups.sorted { a,b in
            let rowA=Int(a.rect.minY*10),rowB=Int(b.rect.minY*10)
            if rowA != rowB {return rowA<rowB}
            return rtl ? a.rect.midX>b.rect.midX:a.rect.midX<b.rect.midX
        }
    }
}

struct TranslationTool:View {
    let frame:PageFrame
    let language:SourceLanguage
    let rtl:Bool
    let controls:Bool
    @Binding var captions:[Caption]
    @State private var lines=[Caption]()
    @State private var status="正在识别文字"
    @State private var failed=false
    @State private var details=false
    @State private var retry=0
    @State private var legacy=false
    var body:some View {
        VStack {
            if !lines.isEmpty && !failed {
                if #available(iOS 18.0,*) {
                    TranslationWorker(language:language,lines:lines) { translated,problem in
                        if let problem {
                            failed=true
                            status=problem
                        } else {
                            captions=translated
                            status="译文对照 · \(translated.count)"
                        }
                    }.id(retry)
                } else if #available(iOS 17.4,*) {
                    Button("打开系统翻译"){legacy=true}
                        .translationPresentation(isPresented:$legacy,text:lines.map(\.source).joined(separator:"\n"))
                        .padding(9).background(.black.opacity(0.85),in:Capsule())
                }
            }
            if controls || captions.isEmpty {
                HStack(spacing:10) {
                    if !failed && captions.isEmpty && status.hasPrefix("正在") {ProgressView().controlSize(.small)}
                    Button(status){details=true}
                    if failed {Button("重试"){lines=[];failed=false;retry+=1}}
                }
                .font(.footnote.weight(.semibold)).padding(.horizontal,14).padding(.vertical,9)
                .background(.black.opacity(0.82),in:Capsule())
            }
        }
        .foregroundStyle(.white).tint(.white)
        .task(id:retry) {
            do {
                status="正在识别文字"
                let found=try await DialogueOCR.shared.scan(frame,language:language,rtl:rtl)
                try Task.checkCancellation()
                lines=found
                if found.isEmpty {
                    failed=true;status="没有识别到文字，检查原文语言"
                } else if #available(iOS 18.0,*) {
                    status="正在翻译 \(found.count) 段对话"
                } else if #available(iOS 17.4,*) {
                    status="查看识别原文"
                } else {status="仅识别原文 · 系统翻译需 17.4 或更新"}
            } catch {
                if !Task.isCancelled {failed=true;status="文字识别失败"}
            }
        }
        .sheet(isPresented:$details) {
            NavigationStack {
                List {
                    if failed {
                        Text("检查原文语言和系统翻译语言包。竖排、手写字或低清扫描件可能识别不全。")
                    }
                    ForEach(captions.isEmpty ? lines:captions){ item in
                        VStack(alignment:.leading,spacing:7) {
                            Text("第 \(frame.first+item.page+1) 页").font(.caption).foregroundStyle(.secondary)
                            Text(item.source).foregroundStyle(.secondary)
                            if !item.translation.isEmpty {Text(item.translation).font(.headline)}
                        }.textSelection(.enabled)
                    }
                }.navigationTitle("原文与译文").navigationBarTitleDisplayMode(.inline)
                .toolbar {Button("完成"){details=false}}
            }
        }
    }
}

@available(iOS 18.0,*)
private struct TranslationWorker:View {
    let language:SourceLanguage
    let lines:[Caption]
    let complete:@MainActor ([Caption],String?)->Void

    var body:some View {
        Color.clear.frame(width:1,height:1)
            .translationTask(source:Locale.Language(identifier:language.code),target:Locale.Language(identifier:"zh-Hans")) { session in
                do {
                    let requests=lines.map { TranslationSession.Request(sourceText:$0.source,clientIdentifier:$0.id.uuidString) }
                    let responses=try await session.translations(from:requests)
                    try Task.checkCancellation()
                    var output=lines
                    for reply in responses {
                        if let index=output.firstIndex(where:{$0.id.uuidString==reply.clientIdentifier}) {
                            output[index].translation=reply.targetText
                        }
                    }
                    try Task.checkCancellation()
                    await complete(output,output.contains(where:{!$0.translation.isEmpty}) ? nil:"暂时没有译文")
                } catch {
                    if !Task.isCancelled { await complete([],"翻译中断，请检查语言包") }
                }
            }
    }
}
