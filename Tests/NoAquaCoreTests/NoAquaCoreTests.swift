import XCTest
@testable import NoAquaCore

final class NoAquaCoreTests: XCTestCase {
    func testProtocolDetection() {
        XCTAssertEqual(ProtocolDetector.detect(prefix: Data("NADP\u{01}".utf8)), .nadp)
        XCTAssertEqual(ProtocolDetector.detect(prefix: Data("RFB 003.008\n".utf8)), .rfb)
        XCTAssertEqual(ProtocolDetector.detect(prefix: Data("GET /install.sh HTTP/1.1".utf8)), .httpGet)
        XCTAssertEqual(ProtocolDetector.detect(prefix: Data("HEAD /install.sh HTTP/1.1".utf8)), .httpHead)
        XCTAssertEqual(ProtocolDetector.detect(prefix: Data("XXXX".utf8)), .unknown)
        XCTAssertNil(ProtocolDetector.detect(prefix: Data("NA".utf8)))
    }

    func testNADPRoundTripMessages() throws {
        let hello = NADPHello(sessionName: "i3-alpine", width: 1280, height: 800, kind: "x11")
        let pointer = NADPPointerEvent(x: 420, y: 210, eventKind: .down, button: 0, scrollX: -3, scrollY: 5)
        let key = NADPKeyEvent(keyCode: 36, unicodeScalar: 13, isDown: true, modifiersMask: 0x05)
        let resize = NADPResize(width: 1440, height: 900, scale: 2)

        var bgra = Data(count: 16 * 8 * 4)
        for i in 0..<bgra.count {
            bgra[i] = UInt8(i % 251)
        }
        let rawFrame = NADPFrame(x: 4, y: 8, width: 16, height: 8, encoding: .rawBGRA, pixelData: bgra)
        let zlibFrame = NADPFrame(x: 0, y: 0, width: 16, height: 8, encoding: .zlibBGRA, pixelData: bgra)

        var stream = Data()
        stream.append(NADPCodec.streamHeader)
        stream.append(try NADPCodec.encode(.hello(hello)))
        stream.append(try NADPCodec.encode(.frame(rawFrame)))
        stream.append(try NADPCodec.encode(.frame(zlibFrame)))
        stream.append(try NADPCodec.encode(.pointer(pointer)))
        stream.append(try NADPCodec.encode(.key(key)))
        stream.append(try NADPCodec.encode(.resize(resize)))
        stream.append(try NADPCodec.encode(.clipboard("hello clipboard")))
        stream.append(try NADPCodec.encode(.ping(123456789)))

        // Feed in small irregular chunks to verify stream framing
        let parser = NADPStreamParser(expectStreamHeader: true)
        var decoded: [NADPMessage] = []
        var idx = 0
        while idx < stream.count {
            let end = min(stream.count, idx + 7)
            decoded.append(contentsOf: try parser.feed(stream.subdata(in: idx..<end)))
            idx = end
        }

        XCTAssertEqual(decoded.count, 8)
        XCTAssertEqual(decoded[0], .hello(hello))
        if case .frame(let f1) = decoded[1] {
            XCTAssertEqual(f1.pixelData, bgra)
            XCTAssertEqual(f1.width, 16)
            XCTAssertEqual(f1.height, 8)
        } else {
            XCTFail("Expected raw frame")
        }
        if case .frame(let f2) = decoded[2] {
            XCTAssertEqual(f2.pixelData, bgra)
        } else {
            XCTFail("Expected zlib frame")
        }
        XCTAssertEqual(decoded[3], .pointer(pointer))
        XCTAssertEqual(decoded[4], .key(key))
        XCTAssertEqual(decoded[5], .resize(resize))
        XCTAssertEqual(decoded[6], .clipboard("hello clipboard"))
        XCTAssertEqual(decoded[7], .ping(123456789))
    }

    func testRFBHandshakeAndRawFrame() throws {
        final class MockRFBDelegate: RFBReceiverDelegate {
            var sent: [Data] = []
            var inits: [(String, Int, Int)] = []
            var frames: [(Data, Int, Int)] = []

            func rfbSend(_ data: Data) { sent.append(data) }
            func rfbDidInit(name: String, width: Int, height: Int) { inits.append((name, width, height)) }
            func rfbDidUpdateFramebuffer(bgra: Data, width: Int, height: Int) { frames.append((bgra, width, height)) }
            func rfbDidReceiveServerCutText(_ text: String) {}
        }

        let delegate = MockRFBDelegate()
        let rfb = RFBReceiver(delegate: delegate)

        // 1. Server version
        try rfb.feed(Data("RFB 003.008\n".utf8))
        XCTAssertEqual(delegate.sent.last, Data("RFB 003.008\n".utf8))

        // 2. Security types: 1 type -> None (1)
        try rfb.feed(Data([1, 1]))
        XCTAssertEqual(delegate.sent.last, Data([1]))

        // 3. SecurityResult OK (0)
        try rfb.feed(Data([0, 0, 0, 0]))
        XCTAssertEqual(delegate.sent.last, Data([1])) // ClientInit shared=1

        // 4. ServerInit: 2x2 desktop named "sway"
        var serverInit = Data(count: 24)
        serverInit[0] = 0; serverInit[1] = 2 // w=2
        serverInit[2] = 0; serverInit[3] = 2 // h=2
        serverInit[20] = 0; serverInit[21] = 0; serverInit[22] = 0; serverInit[23] = 4 // name len=4
        serverInit.append(Data("sway".utf8))
        try rfb.feed(serverInit)

        XCTAssertEqual(rfb.state, .running)
        XCTAssertEqual(delegate.inits.count, 1)
        XCTAssertEqual(delegate.inits[0].0, "sway")
        XCTAssertEqual(delegate.inits[0].1, 2)
        XCTAssertEqual(delegate.inits[0].2, 2)

        // 5. FramebufferUpdate: 1 Raw rectangle (2x2)
        var update = Data([
            0, 0, // msg=0, padding
            0, 1, // 1 rect
            0, 0, 0, 0, // x=0, y=0
            0, 2, 0, 2, // w=2, h=2
            0, 0, 0, 0  // Raw encoding = 0
        ])
        let pixels = Data([
            10, 20, 30, 0,
            40, 50, 60, 0,
            70, 80, 90, 0,
            100, 110, 120, 0
        ])
        update.append(pixels)
        try rfb.feed(update)

        XCTAssertEqual(delegate.frames.count, 1)
        XCTAssertEqual(delegate.frames[0].0.prefix(4), Data([10, 20, 30, 255]))
        XCTAssertEqual(delegate.frames[0].0.suffix(4), Data([100, 110, 120, 255]))
    }

    func testControlProtocolSerialization() throws {
        let req = ControlRequest(id: "req-1", method: "input.click", params: [
            "x": .int(100),
            "y": .int(200),
            "button": .string("left")
        ])
        let encoded = try JSONEncoder().encode(req)
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: encoded)
        XCTAssertEqual(decoded, req)

        let resp = ControlResponse.success(id: "req-1", result: .object(["ok": .bool(true)]))
        let respData = try JSONEncoder().encode(resp)
        let respDecoded = try JSONDecoder().decode(ControlResponse.self, from: respData)
        XCTAssertEqual(respDecoded, resp)
    }
}
