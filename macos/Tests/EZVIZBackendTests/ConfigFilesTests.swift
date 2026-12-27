import XCTest
@testable import EZVIZBackend

final class ConfigFilesTests: XCTestCase {
    func testDotEnvLikePythonDotenv() {
        let env = DotEnv.parse("""
        # chú thích
        EZVIZ_APP_KEY=abc123   # cuối dòng
        export EZVIZ_APP_SECRET = 'a#b $x'
        QUOTED="dòng\\n2 \\"x\\""
        EMPTY=
        BARE
        URL=http://x/y#z
        COPY=${EZVIZ_APP_KEY}-${THIEU:-mac-dinh}
        HONG="chưa đóng
        """)
        XCTAssertEqual(env["EZVIZ_APP_KEY"], "abc123")
        XCTAssertEqual(env["EZVIZ_APP_SECRET"], "a#b $x")
        XCTAssertEqual(env["QUOTED"], "dòng\n2 \"x\"")
        XCTAssertEqual(env["EMPTY"], "")
        XCTAssertEqual(env["BARE"], "")
        XCTAssertEqual(env["URL"], "http://x/y#z")
        XCTAssertEqual(env["COPY"], "abc123-mac-dinh")
        XCTAssertNil(env["HONG"])
    }

    func testSecretsNameTheMissingField() throws {
        let project = try TempProject()
        XCTAssertThrowsError(try Secrets.load(project: project.path)) { XCTAssertEqual(($0 as? ConfigError)?.field, ".env") }
        try project.write(".env", "EZVIZ_APP_KEY=FAKEAPPKEY1234abcd\n")
        XCTAssertThrowsError(try Secrets.load(project: project.path)) {
            XCTAssertEqual("\($0)", "EZVIZ_APP_SECRET: chưa điền trong .env")
        }
    }

    func testRedactorHidesSecretsAndQueries() {
        Redactor.register("FAKESECRET5678wxyz")
        let text = Redactor.redact("lỗi FAKESECRET5678wxyz ở https://a.b/c.jpg?token=1&x=2 xong")
        XCTAssertEqual(text, "lỗi *** ở https://a.b/c.jpg?*** xong")
        XCTAssertEqual(Redactor.tail("FAKEAPPKEY1234abcd"), "****abcd")
    }

    func testTomlReportsLineNumber() {
        XCTAssertThrowsError(try Toml.parse("a = 1\nb = \"x\n")) { XCTAssertEqual(($0 as? TomlError)?.line, 2) }
    }

    func testDataFolderMustNotHoldEnv() throws {
        let project = try TempProject()
        try project.write("data/.env", "")
        try project.write("config.toml", "[[cameras]]\nname = \"A\"\nserial = \"S\"\ndoor = true\n")
        XCTAssertThrowsError(try Config.load(project: project.path)) {
            XCTAssertEqual("\($0)", "data_dir: thư mục dữ liệu không được chứa .env")
        }
    }

    func testShopTime() throws {
        let date = try XCTUnwrap(ShopTime.parse("2026-12-31T18:30:00+00:00"))
        XCTAssertEqual(ShopTime.iso(date), "2027-01-01T01:30:00+07:00")
        XCTAssertEqual(ShopTime.parse("2026-12-31T18:30:00Z"), date)
        XCTAssertEqual(ShopTime.parse("2027-01-01T01:30:00.123456+07:00"), date)
        XCTAssertNil(ShopTime.parse("2026-02-30T00:00:00+07:00"))
        XCTAssertEqual(ShopTime.shift("2026-12-27", by: 5), "2027-01-01")
    }
}
