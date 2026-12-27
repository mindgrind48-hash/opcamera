import XCTest
@testable import OPcamera

final class AGLUTParserTests: XCTestCase {
    func testParseValidIdentity2x2x2Cube() throws {
        let cube = """
        # Sample AG Test LUT
        TITLE "AG Identity 2"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.0 0.0 0.0
        DOMAIN_MAX 1.0 1.0 1.0
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let parsed = try AGLUTEngine.parseCubeText(cube)
        XCTAssertEqual(parsed.title, "AG Identity 2")
        XCTAssertEqual(parsed.dimension, 2)
        XCTAssertEqual(parsed.cubeData.count, 2 * 2 * 2 * 4 * MemoryLayout<Float>.size)
    }

    func testMalformedCubeThrows() {
        XCTAssertThrowsError(try AGLUTEngine.parseCubeText("LUT_3D_SIZE 2\n0 0 0\n1 1 1\n"))
        XCTAssertThrowsError(try AGLUTEngine.parseCubeText("TITLE \"Missing Size\"\n0 0 0\n"))
    }

    func testLibraryImportRenameDeleteCRUD() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ag_lut_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let engine = AGLUTEngine(directory: tmpDir)

        let cube = """
        LUT_3D_SIZE 2
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let meta = try engine.importCube(text: cube, suggestedName: "Warm Test", category: "Film")
        XCTAssertEqual(engine.loadLibrary().count, 1)

        try engine.renameLUT(id: meta.id, newName: "AG Golden LUT")
        XCTAssertEqual(engine.loadLibrary().first?.name, "AG Golden LUT")

        try engine.deleteLUT(id: meta.id)
        XCTAssertTrue(engine.loadLibrary().isEmpty)
    }
}
