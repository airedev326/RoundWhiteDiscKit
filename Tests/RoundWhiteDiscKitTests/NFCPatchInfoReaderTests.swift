import XCTest
@testable import RoundWhiteDiscKit

final class NFCPatchInfoReaderTests: XCTestCase {
    private let valid = bytes("00a50001000200010060541e020401040c04305252433938394151c6ca")
    private let badCRC = bytes("00a50001000200010060541e020401040c04305252433938394151c6cb")
    private let filler = Data([0xa5, 0xa5, 0xa5, 0xa5])
    private let headerThenFiller = Data([0x00, 0xa5, 0xa5, 0xa5])

    private final class Script {
        private var replies: [Data]
        private let fallback: Data?
        private(set) var calls: [[Int]] = []

        init(_ replies: [Data], then fallback: Data? = nil) {
            self.replies = replies
            self.fallback = fallback
        }

        func send(round: Int, attempt: Int) throws -> Data {
            calls.append([round, attempt])
            if !replies.isEmpty {
                return replies.removeFirst()
            }
            guard let fallback else {
                throw ScriptError.noReplyLeft
            }
            return fallback
        }
    }

    private enum ScriptError: Error {
        case noReplyLeft
        case tagLost
    }

    private func read(_ script: Script) async throws -> Libre3NFCPatchInfo {
        try await NFCPatchInfoReader.read { round, attempt in
            try script.send(round: round, attempt: attempt)
        }
    }

    func testValidReplyIsReadOnce() async throws {
        let script = Script([valid])
        let patchInfo = try await read(script)
        XCTAssertEqual(patchInfo.stateByte, 0x04)
        XCTAssertEqual(script.calls, [[1, 1]])
    }

    func testFillerIsSentAgainInTheSameRound() async throws {
        let script = Script([filler, Data(), Data([0x00, 0x00]), valid])
        _ = try await read(script)
        XCTAssertEqual(script.calls, [[1, 1], [1, 2], [1, 3], [1, 4]])
    }

    func testUnreadableReplyStartsANewRound() async throws {
        let script = Script([headerThenFiller, badCRC, valid])
        _ = try await read(script)
        XCTAssertEqual(script.calls, [[1, 1], [2, 1], [3, 1]])
    }

    func testFillerAtTheLastAttemptStartsANewRound() async throws {
        let script = Script(Array(repeating: filler, count: 5) + [valid])
        _ = try await read(script)
        XCTAssertEqual(script.calls.last, [2, 1])
        XCTAssertEqual(script.calls.count, 6)
    }

    func testOnlyFillerStopsAfterFiveRoundsOfFiveAttempts() async {
        let script = Script([], then: filler)
        do {
            _ = try await read(script)
            XCTFail("Expected invalidPatchInfo")
        } catch {
            XCTAssertEqual(error as? Libre3NFCError, .invalidPatchInfo(filler))
        }
        let expected = (1...5).flatMap { round in (1...5).map { [round, $0] } }
        XCTAssertEqual(script.calls, expected)
    }

    func testBadCRCStopsAfterFiveRounds() async {
        let script = Script([], then: badCRC)
        do {
            _ = try await read(script)
            XCTFail("Expected invalidPatchInfo")
        } catch {
            XCTAssertEqual(error as? Libre3NFCError, .invalidPatchInfo(badCRC))
        }
        XCTAssertEqual(script.calls, [[1, 1], [2, 1], [3, 1], [4, 1], [5, 1]])
    }

    func testSendErrorStopsAtOnce() async {
        var calls = 0
        do {
            _ = try await NFCPatchInfoReader.read { _, _ in
                calls += 1
                throw ScriptError.tagLost
            }
            XCTFail("Expected tagLost")
        } catch {
            XCTAssertEqual(error as? ScriptError, .tagLost)
        }
        XCTAssertEqual(calls, 1)
    }

    func testFillerReplyDetection() {
        XCTAssertTrue(NFCPatchInfoReader.isFillerReply(Data()))
        XCTAssertTrue(NFCPatchInfoReader.isFillerReply(Data([0xa5, 0xa5, 0xa5])))
        XCTAssertTrue(NFCPatchInfoReader.isFillerReply(Data([0x00, 0x00])))
        XCTAssertFalse(NFCPatchInfoReader.isFillerReply(Data([0x00])))
        XCTAssertFalse(NFCPatchInfoReader.isFillerReply(headerThenFiller))
        XCTAssertFalse(NFCPatchInfoReader.isFillerReply(valid))
    }
}

private func bytes(_ hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        data.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return data
}
