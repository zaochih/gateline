import Foundation
import Testing
@testable import TransitKit

@Suite struct 记录备注 {
    private func event(_ hexes: String...) -> Event {
        Event(date: .now, amount: 0, isTopUp: false, stop: Stop(city: "6900", kind: "地铁", line: "", station: ""), isKnown: false, terminal: "",
              raw: hexes.map { RawRecord(sfi: 0x18, hex: $0) })
    }

    @Test func 写改删() {
        let event = event("AA", "BB")
        let written = event.setting(note: " 出差 ", in: nil)
        #expect(written == ["AA": "出差", "BB": "出差"])
        #expect(event.setting(note: "回家", in: written) == ["AA": "回家", "BB": "回家"])
        #expect(event.setting(note: "  ", in: written) == nil)
    }

    @Test func 不影响别的记录() {
        let others = ["CC": "别的"]
        let written = event("AA").setting(note: "出差", in: others)
        #expect(written == ["AA": "出差", "CC": "别的"])
        #expect(event("AA").setting(note: "", in: written) == others)
    }

    @Test func 只剩一条原文也认得() {
        let written = event("AA", "BB").setting(note: "出差", in: nil)
        #expect(event("BB").note(in: written) == "出差")
        #expect(event("CC").note(in: written) == nil)
        #expect(event("AA").note(in: nil) == nil)
    }
}
