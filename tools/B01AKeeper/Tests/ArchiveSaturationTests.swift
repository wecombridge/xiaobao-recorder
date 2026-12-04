import Foundation
import XCTest
@testable import KeeperCore

final class ArchiveSaturationTests:XCTestCase {
    func testLegalBoundaryCountsAsCompleteFrameNotGap()throws {
        let parent=FileManager.default.temporaryDirectory.appendingPathComponent("siren-valid-boundary-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let archive=try ContinuousArchive(parent:parent)
        try archive.appendCompressed(Array(repeating:0,count:40))
        try archive.appendPCM(Data(repeating:0,count:640))
        XCTAssertThrowsError(try archive.noteValidSaturation(sourceFrame:1))
        try archive.noteValidSaturation(sourceFrame:0)
        XCTAssertThrowsError(try archive.noteValidSaturation(sourceFrame:0))
        try archive.finish(complete:true,reason:"finished")
        let manifest=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:archive.directory.appendingPathComponent("manifest.json"))) as? [String:Any])
        XCTAssertEqual(manifest["complete"] as? Bool,true)
        XCTAssertEqual(manifest["countsMatch"] as? Bool,true)
        XCTAssertEqual(manifest["missingPCMFrames"] as? Int,0)
        XCTAssertEqual(manifest["validSaturationFrames"] as? Int,1)
        XCTAssertThrowsError(try archive.noteValidSaturation(sourceFrame:0))
    }
}
