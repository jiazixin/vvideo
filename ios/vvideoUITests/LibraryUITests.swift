import Foundation
import Network
import XCTest

@MainActor final class LibraryUITests: XCTestCase {
    private func app(light: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["VVIDEO_UI_SUITE"] = UUID().uuidString
        if light { app.launchArguments = ["-vvideo.theme", "light"] }
        app.launch()
        return app
    }
    func testConnectionValidation() {
        let app = app()
        XCTAssertTrue(app.textFields["connection.host"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.secureTextFields["connection.token"].exists)
        app.buttons["connection.submit"].tap()
        XCTAssertTrue(app.staticTexts["connection.error"].waitForExistence(timeout: 3))
    }
    func testAlbumPhotoVideoAndStorage() async throws {
        let server = try SyntheticLibrary()
        let port = try await server.start()
        defer { server.stop() }
        try exerciseLibrary(port: port)
    }
    func testLocalGoService() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["VVIDEO_GO_E2E"] == "1", "Enable the Go fixture in ios/README.md")
        try exerciseLibrary(port: 18187, light: true)
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func exerciseLibrary(port: UInt16, light: Bool = false) throws {
        let app = app(light: light)
        let host = app.textFields["connection.host"]
        XCTAssertTrue(host.waitForExistence(timeout: 8))
        host.tap()
        host.typeText("127.0.0.1")
        let portField = app.textFields["connection.port"]
        portField.tap()
        if let existing = portField.value as? String, !existing.isEmpty {
            portField.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            portField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count + 2))
        }
        portField.typeText(String(port))
        app.secureTextFields["connection.token"].tap()
        app.secureTextFields["connection.token"].typeText("synthetic\n")
        app.buttons["connection.submit"].tap()
        func button(prefix: String, name: String? = nil) -> XCUIElement {
            let identifiers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            return name.map { identifiers.matching(NSPredicate(format: "label == %@", $0)).firstMatch }
                ?? identifiers.firstMatch
        }
        let library = button(prefix: "library.")
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        // Password AutoFill may cover the new home immediately after submitting the synthetic token.
        if #available(iOS 26, *) {
            let later = app.buttons.matching(NSPredicate(format: "label IN %@", ["以后", "Not Now"])).firstMatch
            if later.waitForExistence(timeout: 5) {
                later.tap()
                XCTAssertTrue(later.waitForNonExistence(timeout: 5))
            }
        }
        let searchButton = app.buttons["home.search"]
        XCTAssertTrue(searchButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
        searchButton.tap()
        let query = app.textFields["home.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        query.tap()
        query.typeText("NoSuchLibrary")
        XCTAssertTrue(library.waitForNonExistence(timeout: 3))
        app.buttons["home.search"].tap()
        XCTAssertTrue(library.waitForExistence(timeout: 3))
        attachScreenshot(app, name: "Library home")
        library.tap()
        let album = app.collectionViews["album.collection"]
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["directory.menu"].exists)
        XCTAssertTrue(button(prefix: "folder.").waitForExistence(timeout: 8))
        let search = app.textFields["directory.search"]
        search.tap()
        search.typeText("photo-1\n")
        let photo = button(prefix: "media.", name: "photo-1.png")
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertTrue(button(prefix: "media.", name: "movie-1.mp4").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["directory.clearSearch"].exists)
        app.buttons["directory.clearSearch"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        photo.tap()
        let info = app.buttons["viewer.details"]
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        attachScreenshot(app, name: "Photo controls")
        info.tap()
        let detailForm = app.descendants(matching: .any)["detail.form"].firstMatch
        XCTAssertTrue(detailForm.waitForExistence(timeout: 4))
        app.buttons["detail.close"].tap()
        XCTAssertTrue(detailForm.waitForNonExistence(timeout: 4))
        let filename = app.staticTexts["viewer.filename"]
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.4))
        middle.doubleTap()
        app.swipeLeft()
        XCTAssertEqual(filename.label, "photo-1.png")
        middle.doubleTap()
        app.swipeLeft()
        XCTAssertTrue(filename.wait(for: \.label, toEqual: "photo-2.png", timeout: 6))
        app.buttons["viewer.back"].tap()
        button(prefix: "media.", name: "movie-1.mp4").tap()
        XCTAssertTrue(app.buttons["viewer.play"].waitForExistence(timeout: 5))
        let frame = app.descendants(matching: .any)["viewer.frame"].firstMatch
        XCTAssertTrue(frame.waitForExistence(timeout: 15))
        let timeline = app.descendants(matching: .any)["viewer.timeline"].firstMatch
        XCTAssertTrue(timeline.exists)
        // Let the two-second fixture stop so normal playback cannot satisfy the drag assertion.
        let end = Duration.seconds(2).formatted(.time(pattern: .minuteSecond))
        let zero = Duration.zero.formatted(.time(pattern: .minuteSecond))
        let one = Duration.seconds(1).formatted(.time(pattern: .minuteSecond))
        let finished = NSPredicate(format: "value == %@", "\(end) / \(end)")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: timeline)], timeout: 5),
            .completed)
        let origin = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.5))
        origin.tap()
        XCTAssertEqual(timeline.value as? String, "\(zero) / \(end)")
        origin.press(
            forDuration: 0.1, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.5)))
        XCTAssertEqual(timeline.value as? String, "\(one) / \(end)")
        let hold = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.37))
        let faster = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.37))
        hold.press(forDuration: 0.8, thenDragTo: faster, withVelocity: .slow, thenHoldForDuration: 0.7)
        XCTAssertTrue(app.buttons["viewer.play"].exists)
        XCTAssertEqual(filename.label, "movie-1.mp4")
        let mute = app.buttons["viewer.mute"]
        let audible = mute.label
        mute.tap()
        XCTAssertNotEqual(mute.label, audible)
        attachScreenshot(app, name: "Video transport")
        app.swipeUp()
        XCTAssertTrue(filename.wait(for: \.label, toEqual: "movie-2.mkv", timeout: 6))
        XCTAssertTrue(frame.wait(for: \.label, toEqual: "movie-2.mkv", timeout: 15))
        XCTAssertNotEqual(mute.label, audible)
        mute.tap()
        XCTAssertEqual(mute.label, audible)
        app.buttons["viewer.back"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["home.settings"].tap()
        app.buttons["settings.storage"].tap()
        let clear = app.buttons["storage.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(app.staticTexts["storage.cleared"].waitForExistence(timeout: 5))
    }
}

/// A loopback-only fixture for testing the real connection form, HTTP transport and image pipeline.
private final class SyntheticLibrary: Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "vvideo.ui-test.fixture")
    private let movie: Data
    private let mkv: Data
    private let png: Data
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let asset = try XCTUnwrap(Bundle(for: LibraryUITests.self).url(forResource: "color-bars", withExtension: "mp4"))
        movie = try Data(contentsOf: asset)
        let bundle = Bundle(for: LibraryUITests.self)
        mkv = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: "color-bars", withExtension: "mkv")))
        png = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: "chart", withExtension: "png")))
    }
    func start() async throws -> UInt16 {
        let (stream, signal) = AsyncThrowingStream<UInt16, Error>.makeStream()
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready:
                if let port = listener.port?.rawValue {
                    signal.yield(port)
                    signal.finish()
                }
            case .failed(let error): signal.finish(throwing: error)
            case .cancelled: signal.finish(throwing: CancellationError())
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] client in
            guard let self else {
                client.cancel()
                return
            }
            client.start(queue: self.queue)
            self.receive(client, data: Data())
        }
        listener.start(queue: queue)
        var iterator = stream.makeAsyncIterator()
        let port = try await iterator.next()
        return try XCTUnwrap(port)
    }
    func stop() { listener.cancel() }
    private func receive(_ client: NWConnection, data: Data) {
        guard data.count < 8192 else {
            client.cancel()
            return
        }
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192 - data.count) { chunk, _, _, _ in
            guard let chunk, !chunk.isEmpty else {
                client.cancel()
                return
            }
            let bytes = data + chunk
            guard let header = String(data: bytes, encoding: .utf8), header.contains("\r\n\r\n") else {
                self.receive(client, data: bytes)
                return
            }
            let result = self.response(header)
            client.send(content: result, completion: .contentProcessed { _ in client.cancel() })
        }
    }
    private func response(_ header: String) -> Data {
        let words = header.split(separator: " ")
        let path = words.count > 1 ? String(words[1]) : ""
        let head = words.first == "HEAD"
        let folder = #"{"id":1,"name":"Fixture","revision":1,"library_id":"lib"}"#
        var body = Data()
        var mime = "application/json"
        var status = "200 OK"
        var fields = ""
        func item(_ id: String) -> String {
            let video = id.hasPrefix("movie")
            let size = id.hasSuffix("mkv") ? mkv.count : video ? movie.count : png.count
            return
                #"{"id":"\#(id)","library_id":"lib","directory_id":1,"version":"v1","name":"\#(id)","kind":"\#(video ? "video":"image")","status":"ready","size_bytes":\#(size),"duration_ms":2000,"width":\#(video ? 96:64),"height":64,"effective_at":"2026-10-27T08:00:00.000Z","modified_at":"2026-10-27T08:00:00.000Z"}"#
        }
        if path == "/api/info" {
            body = Data(
                #"{"version":"test","capabilities":["directory_covers","search","index_hints","thumbnails"]}"#.utf8)
        } else if !header.lowercased().contains("authorization: bearer synthetic\r\n") {
            status = "401 Unauthorized"
        } else if path == "/api/libraries" {
            body = Data(
                #"{"items":[{"id":"lib","name":"Fixture","directory_id":1,"healthy":true},{"id":"archive","name":"Archive","directory_id":3,"healthy":false}]}"#
                    .utf8)
        } else if path.hasPrefix("/api/directories/1/children") {
            body = Data(#"{"items":[{"id":2,"library_id":"lib","name":"child","revision":1}]}"#.utf8)
        } else if path.hasPrefix("/api/directories/1/search") {
            body = Data("{\"directories\":[],\"items\":[\(item("photo-1.png"))],\"truncated\":false}".utf8)
        } else if path.hasPrefix("/api/directories/1/media") {
            let videos = ["movie-1.mp4", "movie-2.mkv"]
            let photos = ["photo-1.png", "photo-2.png"]
            let ids = path.contains("kind=video") ? videos : path.contains("kind=image") ? photos : photos + videos
            body = Data(
                "{\"directory\":\(folder),\"items\":[\(ids.map(item).joined(separator:","))],\"healthy\":true,\"anchor_found\":true}"
                    .utf8)
        } else if path.contains("/thumbnail?") || path.contains("/bytes?") {
            let video = path.contains("/movie-") && path.contains("/bytes?")
            body = video ? (path.contains(".mkv/") ? mkv : movie) : png
            mime = video ? (path.contains(".mkv/") ? "video/x-matroska" : "video/mp4") : "image/png"
            fields = "ETag: \"v1\"\r\nAccept-Ranges: bytes\r\n"
            if let field = header.lowercased().components(separatedBy: "\r\n").first(where: {
                $0.hasPrefix("range: bytes=")
            }),
                let dash = field.firstIndex(of: "-"),
                let lower = Int(field[field.index(field.startIndex, offsetBy: 13)..<dash]), lower >= 0,
                lower < body.count
            {
                let upper = min(body.count - 1, Int(field[field.index(after: dash)...]) ?? body.count - 1)
                if upper >= lower {
                    fields += "Content-Range: bytes \(lower)-\(upper)/\(body.count)\r\n"
                    body = body.subdata(in: lower..<upper + 1)
                    status = "206 Partial Content"
                }
            }
        } else {
            body = Data(#"{"items":[]}"#.utf8)
        }
        return Data(
            "HTTP/1.1 \(status)\r\n\(fields)Content-Type: \(mime)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                .utf8) + (head ? Data() : body)
    }
}
