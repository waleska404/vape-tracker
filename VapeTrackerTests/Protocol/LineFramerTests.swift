import Foundation
import Testing
@testable import VapeTracker

struct LineFramerTests {
    private func json(_ text: String) -> LineFramer.Output { .json(Data(text.utf8)) }

    @Test func reassemblesByteByByte() {
        var framer = LineFramer()
        var outputs: [LineFramer.Output] = []
        for byte in Data("{\"a\":\"ñ\"}\n".utf8) { outputs += framer.append(Data([byte])) }
        #expect(outputs == [json("{\"a\":\"ñ\"}")])
    }

    @Test func splitsSeveralLinesAndKeepsTheRest() {
        var framer = LineFramer()
        #expect(framer.append(Data("{1}\n{2}\n{3".utf8)) == [json("{1}"), json("{2}")])
        #expect(framer.append(Data("}\n".utf8)) == [json("{3}")])
    }

    @Test func dropsLogsAndBlankLines() {
        var framer = LineFramer()
        let text = "Puff started\r\n\r\n----------------\r\n  {1}\nUser: {PERSONAL}\n"
        #expect(framer.append(Data(text.utf8)) == [json("  {1}")])
    }

    @Test func acceptsTheLongestLineAndRecoversFromALongerOne() {
        var framer = LineFramer()
        let longest = "{" + String(repeating: "x", count: LineFramer.maximumLineLength - 1)
        #expect(framer.append(Data((longest + "\n").utf8)) == [json(longest)])
        #expect(framer.append(Data((longest + "xyz\n{1}\n").utf8)) == [.failure(.lineTooLong), json("{1}")])
    }

    @Test func reportsInvalidUTF8OnlyInsideJSON() {
        var framer = LineFramer()
        #expect(framer.append(Data([0xFF, 0x0A])) == [])
        #expect(framer.append(Data([0x7B, 0xFF, 0x7D, 0x0A])) == [.failure(.invalidEncoding)])
        #expect(framer.append(Data("{1}\n".utf8)) == [json("{1}")])
    }
}
