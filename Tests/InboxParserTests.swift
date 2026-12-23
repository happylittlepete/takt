import Foundation
import Testing

struct InboxParserTests {
    @Test func parsesAStarter() throws {
        let line = try #require(InboxParser.parse(line: "2026-12-21T07:42:00+01:00,starter,200,L-theanine"))
        guard case .event(let event) = line else { Issue.record("expected an event"); return }
        #expect(event.kind == .starter)
        #expect(event.quantity == 200)
        #expect(event.name == "L-theanine")
        #expect(event.asStarter?.amount == 200)
    }

    @Test func parsesUnitsAndStartersWithoutAnAmount() throws {
        let walk = try #require(InboxParser.parse(line: "2026-12-21T07:42:00+01:00,starter,20,Morning walk,min"))
        let shower = try #require(InboxParser.parse(line: "2026-12-21T07:42:00+01:00,starter,,Cold shower"))
        guard case .event(let a) = walk, case .event(let b) = shower else { Issue.record("expected events"); return }
        #expect(a.title == "Morning walk 20 min")
        #expect(b.title == "Cold shower")
    }

    @Test func parsesSleepFadeAndCheckIn() {
        let lines = InboxParser.parse("""
        # morning automation
        2026-12-21T07:00:00+01:00,sleep,6.5
        2026-12-21T15:10:00+01:00,fade

        2026-12-21T16:00:00+01:00,checkin,3
        """)
        #expect(lines.count == 3)
        if case .event(let sleep) = lines[0] { #expect(sleep.kind == .sleep && sleep.quantity == 6.5) }
        if case .event(let fade) = lines[1] { #expect(fade.kind == .waningFelt) }
        if case .checkIn(_, let focus, _) = lines[2] { #expect(focus == 3) }
    }

    @Test func skipsUnknownAndMalformedLines() {
        #expect(InboxParser.parse(line: "yesterday,starter,20") == nil)
        #expect(InboxParser.parse(line: "2026-12-21T07:00:00+01:00,teleport") == nil)
        #expect(InboxParser.parse(line: "2026-12-21T07:00:00+01:00,checkin,9") == nil)
    }

    /// `Int(.nan)` ends the program, and the file would be read again at the next start.
    @Test func numbersThatAreNoAmountsDoNotCrash() throws {
        for word in ["nan", "inf", "-inf", "1e300", "0.5"] {
            #expect(InboxParser.parse(line: "2026-12-21T07:00:00+01:00,checkin,\(word)") == nil)
        }
        let line = try #require(InboxParser.parse(line: "2026-12-21T07:00:00+01:00,caffeine,nan"))
        guard case .event(let event) = line else { Issue.record("expected an event"); return }
        #expect(event.quantity == nil)
    }

    @Test func sleepWithADecimalComma() throws {
        for (text, hours) in [("6,5", 6.5), ("7,25", 7.25), ("7", 7), ("6.5", 6.5)] {
            let line = try #require(InboxParser.parse(line: "2026-12-21T07:00:00+01:00,sleep,\(text)"))
            guard case .event(let event) = line else { Issue.record("expected an event"); return }
            #expect(event.quantity == hours)
            #expect(event.label == nil)
        }
    }

    @Test func sameLineSameID() {
        let a = InboxParser.parse(line: "2026-12-21T07:42:00+01:00,starter,200,L-theanine")
        let b = InboxParser.parse(line: "2026-12-21T07:42:00+01:00,starter,200,L-theanine")
        let c = InboxParser.parse(line: "2026-12-22T07:42:00+01:00,starter,200,L-theanine")
        #expect(a?.id == b?.id)
        #expect(a?.id != c?.id)
    }
}
