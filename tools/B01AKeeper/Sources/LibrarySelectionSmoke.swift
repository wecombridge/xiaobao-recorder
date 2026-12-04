import AppKit
import Foundation
import KeeperCore

/// Synthetic-only in-process native layout regression. No Accessibility, hardware or private data.
@MainActor
final class LibrarySelectionSmoke {
    private let model:KeeperModel
    private let workspace:SessionWorkspaceModel
    private let window:NSWindow
    private var rows:[SessionRecord]=[]
    private var outer:NSScrollView?
    private var outerBaseline:NSRect = .zero
    private var documentHeight:CGFloat=0
    private var inspectorBaseline:NSRect = .zero
    private var baseline:NSRect = .zero
    private var windowBaseline:NSRect = .zero
    private var samples:[[String:Double]]=[]
    private var headerBaseline:NSRect = .zero
    private var navigationBaseline:NSRect = .zero
    private var viewportBaseline:NSRect = .zero
    private var statusBaseline:NSRect = .zero
    private var busyMode:Bool{CommandLine.arguments.contains("--smoke-busy-navigation")}
    private init(model:KeeperModel,workspace:SessionWorkspaceModel,window:NSWindow){self.model=model;self.workspace=workspace;self.window=window}
    static func run(model:KeeperModel,workspace:SessionWorkspaceModel,window:NSWindow){
        guard workspace.isSmokeTest,CommandLine.arguments.contains("--smoke-test") else{exit(2)}
        let runner=LibrarySelectionSmoke(model:model,workspace:workspace,window:window)
        runner.model.selectedPage = .library
        runner.later(0.4){runner.seed()}
    }
    private func later(_ seconds:Double=0.025,_ action:@escaping @MainActor ()->Void){DispatchQueue.main.asyncAfter(deadline:.now()+seconds){action()}}
    private func seed(){
        do{
            let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("LibrarySelectionSynthetic-"+UUID().uuidString)
            try RecordingFolders.prepareRoot(root:root)
            for index in 0..<3 {
                let a=try ContinuousArchive(parent:root,segmentSeconds:1,layout:.fixedSession,archiveStartDate:Date(timeIntervalSince1970:1_800_000_000+Double(index)*60),reserveBytes:0)
                try a.appendCompressed(Array(repeating:0,count:80));try a.appendPCM(Data(repeating:0,count:1280))
                try a.finish(complete:index != 1,reason:index == 1 ? "synthetic-incomplete":"finished")
                rows.append(try SessionLibrary.session(at:a.directory))
            }
            workspace.sessions=rows;workspace.selectedSessionID=nil
            later(0.3){self.start()}
        }catch{fail("synthetic fixture failed")}
    }
    private func all(_ root:NSView)->[NSView]{[root]+root.subviews.flatMap{all($0)}}
    private func marker(_ name:String)throws->NSView{
        guard let root=window.contentView,let result=all(root).first(where:{$0.identifier?.rawValue==name && !$0.isHiddenOrHasHiddenAncestor}) else{throw Failure()}
        return result
    }
    private struct Failure:Error{}
    private func listFrame()throws->NSRect{
        guard let root=window.contentView else{throw Failure()};root.layoutSubtreeIfNeeded()
        let view=try marker("product-library-list");return view.convert(view.bounds,to:root)
    }
    private func start(){
        do{
            baseline=try listFrame();windowBaseline=window.frame
            if let root=window.contentView {
                let header=try marker("product-header"),nav=try marker("product-navigation")
                headerBaseline=header.convert(header.bounds,to:root);navigationBaseline=nav.convert(nav.bounds,to:root)
                if busyMode {
                    let viewport=try marker("product-content"),status=try marker("product-task-status")
                    viewportBaseline=viewport.convert(viewport.bounds,to:root);statusBaseline=status.convert(status.bounds,to:root)
                }
            }
            if let root=window.contentView {let inspector=try marker("product-library-inspector");inspectorBaseline=inspector.convert(inspector.bounds,to:root)}
            if let root=window.contentView {
                let list=baseline
                outer=all(root).compactMap{$0 as? NSScrollView}.filter{$0.convert($0.bounds,to:root).contains(NSPoint(x:list.midX,y:list.midY))}.max(by:{$0.bounds.width*$0.bounds.height < $1.bounds.width*$1.bounds.height})
                outerBaseline=outer?.contentView.bounds ?? .zero;documentHeight=outer?.documentView?.frame.height ?? 0
            }
            workspace.selectedSessionID=rows[0].id
            later{if self.busyMode{self.sampleBusy(0)}else{self.sample(0)}}
        }catch{fail("cannot inspect native recording list")}
    }
    private func sampleBusy(_ index:Int){
        do{
            guard let root=window.contentView else{throw Failure()};root.layoutSubtreeIfNeeded()
            func bounds(_ id:String)throws->NSRect{let view=try marker(id);return view.convert(view.bounds,to:root)}
            let h=try bounds("product-header"),n=try bounds("product-navigation"),v=try bounds("product-content"),s=try bounds("product-task-status")
            guard h==headerBaseline,n==navigationBaseline,v==viewportBaseline,s==statusBaseline,window.frame==windowBaseline else{fail("deletion moved header/navigation/content/status: \(navigationBaseline) -> \(n)");return}
            if workspace.isBusy {
                let progress=try marker("product-task-progress");let visible=progress.convert(progress.visibleRect,to:root).intersection(root.bounds)
                guard visible.width>0,visible.height>0 else{throw Failure()}
            }
            samples.append(["frame":Double(index),"headerY":h.minY,"navigationY":n.minY,"contentY":v.minY,"contentHeight":v.height,"statusY":s.minY,"statusHeight":s.height,"sessionCount":Double(workspace.sessions.count)])
            if [5,25,45].contains(index){
                workspace.selectedSessionID=workspace.sessions.first?.id
                workspace.message=index==25 ? String(repeating:"Synthetic processing status ",count:30):"正在将选定会话移到废纸篓…";workspace.isBusy=true
            }
            if [15,35,55].contains(index){
                workspace.sessions.removeFirst();workspace.selectedSessionID=nil;workspace.products=[:]
                workspace.isBusy=false;workspace.message="合成删除状态已完成；未移动任何真实录音。"
            }
            if index<59{later{self.sampleBusy(index+1)}}else{
                guard workspace.sessions.isEmpty,!workspace.isBusy else{throw Failure()}
                if let i=CommandLine.arguments.firstIndex(of:"--smoke-layout-dir"),CommandLine.arguments.indices.contains(i+1){
                    let output=URL(fileURLWithPath:CommandLine.arguments[i+1],isDirectory:true).appendingPathComponent("busy-state-frames.json")
                    try JSONSerialization.data(withJSONObject:["frames":samples,"syntheticOnly":true,"actualFilesystemDeletion":false],options:[.sortedKeys]).write(to:output,options:.withoutOverwriting)
                }
                print("GUI_BUSY_NAVIGATION_PASSED transitions=6 samples=60 simulatedLocalRemovals=3 emptyLibrary=true headerStable=true navigationStable=true viewportStable=true statusVisible=true syntheticOnly=true")
                fflush(stdout);NSApp.terminate(nil)
            }
        }catch{fail("busy-state fixture unavailable")}
    }
    private func sample(_ index:Int){
        do{
            let frame=try listFrame()
            guard let content=window.contentView else{throw Failure()}
            let h=try marker("product-header"),n=try marker("product-navigation")
            let header=h.convert(h.bounds,to:content),nav=n.convert(n.bounds,to:content)
            guard header==headerBaseline,nav==navigationBaseline else{fail("busy transition moved global navigation: \(navigationBaseline) -> \(nav)");return}
            if busyMode {
                if workspace.isBusy {
                    let progress=try marker("product-task-progress")
                    let visible=progress.convert(progress.visibleRect,to:content).intersection(content.bounds)
                    guard visible.width>0,visible.height>0 else{throw Failure()}
                }
                if [5,25,45].contains(index){workspace.message=index==25 ? String(repeating:"Synthetic processing status ",count:30):"正在将选定会话移到废纸篓…";workspace.isBusy=true}
                if [15,35,55].contains(index){workspace.isBusy=false;workspace.message=""}
            }
            samples.append(["frame":Double(index),"headerY":header.minY,"navigationY":nav.minY,"navigationHeight":nav.height,"x":frame.minX,"y":frame.minY,"width":frame.width,"height":frame.height,"outerY":outer?.contentView.bounds.minY ?? 0,"documentHeight":outer?.documentView?.frame.height ?? 0])
            if index==5{workspace.products=["transcript.txt":String(repeating:"Synthetic transcript only. ",count:2000)]}
            if index==1,workspace.selectedSessionID == nil{fail("selection binding did not select a recording");return}
            if index==11{workspace.selectedSessionID=rows[1].id}
            if index==23{workspace.selectedSessionID=rows[2].id}
            if index==35{workspace.selectedSessionID=rows[0].id}
            if index==36{workspace.selectedSessionID=rows[1].id}
            if index==37{workspace.selectedSessionID=rows[0].id}
            guard let root=window.contentView else{throw Failure()}
            let inspector=try marker("product-library-inspector");let detail=inspector.convert(inspector.bounds,to:root)
            guard abs(detail.minY-inspectorBaseline.minY)<=1,abs(detail.width-inspectorBaseline.width)<=1,abs(detail.height-inspectorBaseline.height)<=1 else{fail("selection changed inspector geometry",frame:detail);return}
            guard abs((outer?.contentView.bounds.minY ?? 0)-outerBaseline.minY)<=1,
                  abs((outer?.documentView?.frame.height ?? 0)-documentHeight)<=1,
                  abs(frame.minX-baseline.minX)<=1,abs(frame.minY-baseline.minY)<=1,abs(frame.width-baseline.width)<=1,abs(frame.height-baseline.height)<=1,window.frame==windowBaseline else{
                fail("selection changed recording-list geometry",frame:frame);return
            }
            if index<59{later{self.sample(index+1)}}else{
                guard workspace.selectedSessionID==rows[0].id else{throw Failure()}
                if let index=CommandLine.arguments.firstIndex(of:"--smoke-layout-dir"),CommandLine.arguments.indices.contains(index+1){
                    let directory=URL(fileURLWithPath:CommandLine.arguments[index+1],isDirectory:true)
                    let data=try JSONSerialization.data(withJSONObject:["frames":samples,"selectionDriver":"production-selection-binding","syntheticOnly":true],options:[.sortedKeys])
                    try data.write(to:directory.appendingPathComponent("selection-frames.json"),options:.withoutOverwriting)
                }
                if busyMode{print("GUI_BUSY_NAVIGATION_PASSED transitions=6 samples=60 headerStable=true navigationStable=true statusVisible=true syntheticOnly=true")}
                print("GUI_LIBRARY_SELECTION_PASSED samples=60 selections=6 selectionBinding=true asyncProducts=true listStable=true windowStable=true defaultIdle=true")
                fflush(stdout);NSApp.terminate(nil)
            }
        }catch{fail("selection fixture unavailable")}
    }
    private func fail(_ reason:String,frame:NSRect?=nil){
        let selected=rows.firstIndex(where:{$0.id==workspace.selectedSessionID}) ?? -1
        let table=window.contentView.flatMap{all($0).compactMap{$0 as? NSTableView}.first(where:{$0.numberOfRows>=rows.count})}
        print("GUI_LIBRARY_SELECTION_FAILED \(reason) selectedIndex=\(selected) tableRow=\(table?.selectedRow ?? -1) responder=\(String(describing:type(of:window.firstResponder))) baseline=\(baseline) current=\(frame ?? .zero) documentHeight=\(documentHeight)->\(outer?.documentView?.frame.height ?? 0) outerY=\(outerBaseline.minY)->\(outer?.contentView.bounds.minY ?? 0)")
        fflush(stdout);exit(1)
    }
}
