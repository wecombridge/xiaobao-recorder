import XCTest
import KeeperCore
final class ProductNavigationTests:XCTestCase {
 func testProductNavigationOnlyIncludesDailyPages(){
  XCTAssertEqual(KeeperPage.allCases.map(\.rawValue),["overview","recording","library","settings"])
  XCTAssertEqual(KeeperPage.allCases.map(\.title),["概览","录音","录音库","设置"])
  XCTAssertTrue(KeeperPage.allCases.allSatisfy{!$0.symbol.isEmpty})
 }
 func testNormalLaunchAndUnknownSmokeRouteAlwaysOpenRecording(){
  XCTAssertEqual(KeeperPage.initial(arguments:[]),.recording)
  XCTAssertEqual(KeeperPage.initial(arguments:["--tab","settings"]),.recording)
  XCTAssertEqual(KeeperPage.initial(arguments:["--smoke-test","--tab","settings"]),.settings)
  XCTAssertEqual(KeeperPage.initial(arguments:["--smoke-test","--tab","diagnostics"]),.recording)
  XCTAssertEqual(KeeperPage.initial(arguments:["--smoke-test","--tab"]),.recording)
 }
 func testEveryConnectionPhaseHasPlainProductLanguage(){
  let phases:[KeeperPhase]=[.stopped,.waitingBluetooth,.scanning,.connecting,.discoveringServices,.discoveringCommands,.subscribing,.writingInit,.waitingBind,.writingBind,.awaitingBinding,.ready,.awaitingHeartbeat,.panelBusy,.disconnecting,.retryWaiting,.suspended,.failed]
  for p in phases {
   let s=ProductConnectionPresentation(phase:p)
   XCTAssertFalse(s.title.isEmpty);XCTAssertFalse(s.subtitle.isEmpty)
   for technical in ["绑定","保活","SN","FF01","ATT","面板"]{XCTAssertFalse((s.title+s.subtitle).contains(technical))}
  }
  XCTAssertEqual(ProductConnectionPresentation(phase:.ready).title,"已连接")
  XCTAssertTrue(ProductConnectionPresentation(phase:.waitingBluetooth).subtitle.contains("蓝牙"))
 }
 func testSettingsNeverEchoRawErrorsOrClaimUnconfirmedSuccess(){
  XCTAssertEqual(ProductSettingsFeedback.message(isBusy:true,reply:"private token"),"正在保存设置…")
  XCTAssertEqual(ProductSettingsFeedback.message(isBusy:false,reply:"设置已读回确认"),"设置已保存")
  let failure=ProductSettingsFeedback.message(isBusy:false,reply:"ATT 0x14 secret")
  XCTAssertFalse(failure.contains("secret"));XCTAssertFalse(failure.contains("已保存"))
 }
}
