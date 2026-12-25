import CoreGraphics
import Foundation
import SwiftUI
import SpltCore
import Testing
@testable import Splt

/// Writes the home page's balance orbit and settle moment from the app's own code.
///
/// The website draws the sample Lisbon trip (SampleData) the way the group screen does: OrbitLayout
/// places the people, OrbitScene and ArcGeometry draw each payment as a ribbon with an arrowhead,
/// OrbitMorph pairs the arcs that slide into each other when Simplify Debts is turned on, and
/// SettleArcGeometry draws the settle stage. The output is website/_data/sample.json, which the page
/// and website/assets/orbit.css read when Jekyll builds the site. CI fails if running this changes the file.
@Suite("Website sample")
@MainActor
struct WebsiteSampleTests {
    /// Colors as on the App Store screenshots: you in pine, Maya plum, Jonas olive, Priya indigo,
    /// Diego sienna and Hana lagoon. Fixed here, since the color book depends on the device.
    private static let hues = ["Jamie Rivera": 5, "Maya Chen": 10, "Jonas Weber": 3, "Priya Nair": 8, "Diego Alvarez": 1, "Hana Sato": 6]
    private static let orbitSide: CGFloat = 340
    private static let stageWidth: CGFloat = 343

    @Test func writesTheHomePageSample() throws {
        // the sample's own clock, as -sampledata runs it, so the amounts are the ones the screenshots show
        let services = try DataServices.inMemory(now: SampleClock().tick)
        // a fixed you, so the debts come out the same on every run. Spare cents go by the order of people's
        // ids, and a real device's random id sorts after the sample friends' fixed ones almost every time,
        // so this one does too: the amounts are the ones -sampledata and the screenshots show.
        let me = Person(
            id: PersonID(rawValue: UUID(uuidString: "8B5F2C1E-7A3D-4E91-9C26-3F1A8D0B5E47")!),
            name: "Jamie Rivera", kind: .me, avatarSeed: 0, createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try services.people.add(me)
        let sample = try SampleData.populate(into: services)
        #expect(sample.me.id == me.id)

        let trip = sample.trip
        let people = [sample.me, sample.maya, sample.jonas, sample.priya, sample.diego, sample.hana]
        #expect(Set(people.map(\.id)) == Set(trip.memberIDs))
        let balances = try services.groups.balances(for: trip.id)
        let direct = balances.ledger.debts.filter { $0.amount.currencyCode == "USD" }
        let simple = balances.ledger.simplifiedDebts.filter { $0.amount.currencyCode == "USD" }
        #expect(simple.count < direct.count, "simplifying should take payments away")
        // the same payments, to the cent, as the app's sample mode, which the screenshots are taken in
        let app = SampleData.previewServices()
        let appTrip = try #require(try app.groups.groups(includeArchived: false).first { $0.id == trip.id })
        let appDebts = try app.groups.balances(for: appTrip.id).ledger.simplifiedDebts
        #expect(appDebts.map(\.amount.minorUnits).sorted() == simple.map(\.amount.minorUnits).sorted())

        let board = OrbitBoard(
            members: people, me: me.id, nets: balances.netBalances["USD"] ?? [:], debts: simple, currencyCode: "USD"
        )
        let hue = Dictionary(uniqueKeysWithValues: people.map { ($0.id, Self.hues[$0.name] ?? 0) })
        let ids = board.people
        let size = CGSize(width: Self.orbitSide, height: Self.orbitSide)
        let oldScene = OrbitScene(size: size, people: ids, transfers: direct.map(OrbitTransfer.init))
        let newScene = OrbitScene(size: size, people: ids, transfers: simple.map(OrbitTransfer.init))
        let layout = newScene.layout
        let center = board.center(for: .none)
        #expect(center.kind == .owes)

        func arcs(_ scene: OrbitScene) -> [[String: Any]] {
            scene.arcs.map { ["d": Self.path(Self.outline($0.geometry)), "hue": hue[$0.transfer.debtor] ?? 0] }
        }
        // in the app's list only your own payments take a direction's color
        func tone(_ transfer: OrbitTransfer) -> String {
            transfer.debtor == me.id ? "owe" : transfer.creditor == me.id ? "owed" : ""
        }
        func rows(_ debts: [Debt]) -> [[String: Any]] {
            debts.map(OrbitTransfer.init)
                .sorted { $0.amount.minorUnits != $1.amount.minorUnits ? $0.amount.minorUnits > $1.amount.minorUnits : $0.id < $1.id }
                .map { ["text": board.sentence(for: $0), "amount": Self.money($0.amount), "tone": tone($0)] }
        }
        // widest at the bottom, as the ring draws them, so thin arcs stay on top
        let morph: [[String: Any]] = OrbitMorph.pairs(from: oldScene.transfers, to: newScene.transfers)
            .compactMap { pair -> (pair: MorphPair, from: ArcGeometry, to: ArcGeometry)? in
                OrbitMorph.geometry(for: pair, in: oldScene, target: newScene).map { (pair, $0.from, $0.to) }
            }
            .sorted { max($0.from.width, $0.to.width) > max($1.from.width, $1.to.width) }
            .map { entry in
                let first = entry.pair.start ?? entry.pair.end
                let last = entry.pair.end ?? entry.pair.start
                return [
                    "from": Self.path(Self.outline(entry.from)),
                    "to": Self.path(Self.outline(entry.to)),
                    "fromHue": first.map { hue[$0.debtor] ?? 0 } ?? 0,
                    "toHue": last.map { hue[$0.debtor] ?? 0 } ?? 0,
                ]
            }

        let nodes: [[String: Any]] = board.nodes.enumerated().map { index, node in
            let point = layout.positions[index]
            let label = layout.labelPosition(index)
            return [
                "initials": AvatarStyle.initials(for: node.name),
                "label": node.isMe ? "You" : node.firstName,
                "hue": hue[node.id] ?? 0,
                "x": Self.round(point.x), "y": Self.round(point.y),
                "lx": Self.round(label.x), "ly": Self.round(label.y),
            ]
        }
        let diameter = layout.centerRadius * 2
        let figureSize = OrbitCenterView.fittedSize(
            for: Self.money(center.amount), width: diameter * 0.84, preferred: min(HeroAmount.baseSize, diameter * 0.42)
        )
        // the caption over the figure, 2 points apart, the pair centered in the disc as the VStack is
        let captionLine: CGFloat = 20
        let figureLine = figureSize * 1.19
        let top = layout.center.y - (captionLine + 2 + figureLine) / 2
        let orbit: [String: Any] = [
            "side": Self.round(Self.orbitSide),
            "cx": Self.round(layout.center.x), "cy": Self.round(layout.center.y),
            "ring": Self.round(layout.ringRadius),
            "disc": Self.round(layout.centerRadius),
            "node": Self.round(layout.nodeRadius),
            "initialsSize": Self.round(layout.nodeRadius * 0.8),
            "figureSize": Self.round(figureSize),
            "captionY": Self.round(top + captionLine / 2),
            "figureY": Self.round(top + captionLine + 2 + figureLine / 2),
            "caption": "You owe",
            "amount": Self.money(center.amount),
            "nodes": nodes,
            "direct": ["arcs": arcs(oldScene), "rows": rows(direct), "count": direct.count],
            "simple": ["arcs": arcs(newScene), "rows": rows(simple), "count": simple.count],
            "morph": morph,
        ]

        // the settle moment: you pay the person you owe the most, all of it
        let payment = try #require(simple.filter { $0.debtor == me.id }.max { $0.amount.minorUnits < $1.amount.minorUnits })
        let receiver = try #require(people.first { $0.id == payment.creditor })
        let diameterStage: CGFloat = 40
        let inset: CGFloat = 14
        let peak = diameterStage * 0.75
        let height = diameterStage + peak + 28
        let rowY = height - diameterStage / 2 - 14
        let start = CGPoint(x: inset + diameterStage / 2, y: rowY)
        let end = CGPoint(x: Self.stageWidth - inset - diameterStage / 2, y: rowY)
        let geometry = SettleArcGeometry(start: start, end: end, radius: diameterStage / 2 + 6, peak: peak, knobInset: 26 / 2 + 2)
        let curve = geometry.controlPoints(contraction: 0)
        let knob = geometry.point(at: geometry.knobT(for: 1), contraction: 0)
        let ringWidth = Self.stageWidth - inset * 2 + 16
        let ringHeight = diameterStage + 16
        let settle: [String: Any] = [
            "width": Self.round(Self.stageWidth), "height": Self.round(height), "row": Self.round(rowY),
            "arc": "M\(Self.round(curve.from.x)) \(Self.round(curve.from.y)) Q\(Self.round(curve.control.x)) \(Self.round(curve.control.y)) \(Self.round(curve.to.x)) \(Self.round(curve.to.y))",
            "knobT": Self.round(CGFloat(geometry.knobT(for: 1)), places: 4),
            // the same curve around the middle of the row, which the page scales to nothing as the app contracts it
            "arcLocal": "M\(Self.round(curve.from.x - (start.x + end.x) / 2)) 0 Q0 \(Self.round(curve.control.y - rowY)) \(Self.round(curve.to.x - (start.x + end.x) / 2)) 0",
            "knobX": Self.round(knob.x), "knobY": Self.round(knob.y),
            "middle": Self.round((start.x + end.x) / 2),
            "ringX": Self.round((Self.stageWidth - ringWidth) / 2), "ringY": Self.round(rowY - ringHeight / 2),
            "ringWidth": Self.round(ringWidth), "ringHeight": Self.round(ringHeight),
            "payer": ["initials": AvatarStyle.initials(for: me.name), "hue": hue[me.id] ?? 0, "x": Self.round(start.x)],
            "receiver": ["initials": AvatarStyle.initials(for: receiver.name), "hue": hue[receiver.id] ?? 0, "x": Self.round(end.x), "name": receiver.name.split(separator: " ").first.map(String.init) ?? receiver.name],
            "headline": SettleStage.spokenPayment(
                payer: SettleParticipant(id: me.id, name: "You", color: .clear, avatarName: me.name),
                receiver: SettleParticipant(id: receiver.id, name: receiver.name.split(separator: " ").first.map(String.init) ?? receiver.name, color: .clear)
            ),
            "amount": Self.money(payment.amount),
            "zero": Self.money(.zero(currencyCode: "USD")),
            "note": "Settled up",
        ]

        // the balance link a friend without an iPhone gets: who owes whom and the recent expenses, with no
        // reply code, so the sample offers nothing to send back. Fixed colors and calendar, as above.
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        let everyone = try services.people.people(ids: trip.memberIDs)
        var snapshot = BalanceSnapshot(
            group: trip, me: me.id, people: Dictionary(uniqueKeysWithValues: everyone.map { ($0.id, $0) }),
            expenses: try services.expenses.expenses(in: trip.id), balances: balances, includesExpenses: true,
            now: Date(timeIntervalSince1970: 1_778_241_600 + 8 * 86_400), calendar: gmt, replyToken: nil
        )
        let huesByFirstName = Dictionary(uniqueKeysWithValues: Self.hues.map { (String($0.key.split(separator: " ")[0]), $0.value) })
        snapshot.members = snapshot.members.map { member in
            var member = member
            if let fixed = huesByFirstName[String(member.name.split(separator: " ").first ?? "")] { member.colorIndex = fixed }
            return member
        }
        let link = try BalanceLink.url(for: snapshot)
        let decoded = try BalanceLink.snapshot(fromFragment: try #require(link.fragment))
        #expect(decoded.groupName == "Lisbon Trip")
        #expect(decoded.replyToken == nil, "the sample offers nothing to send back")

        let data = try JSONSerialization.data(
            withJSONObject: ["orbit": orbit, "settle": settle, "balanceLink": "/b/#" + (link.fragment ?? "")],
            options: [.prettyPrinted, .sortedKeys]
        )
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "website/_data")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (String(decoding: data, as: UTF8.self) + "\n")
            .write(to: folder.appending(path: "sample.json"), atomically: true, encoding: .utf8)
    }

    // MARK: Drawing

    /// The arc's outline as the ring fills it: the ribbon and its arrowhead, at the app's default contrast.
    private static func outline(_ geometry: ArcGeometry) -> [CGPoint] {
        geometry.arrowOutline()
    }

    /// An SVG path of straight lines through the points, closed. Every outline has the same number of
    /// points, so a browser can slide one into another.
    private static func path(_ points: [CGPoint]) -> String {
        guard let first = points.first else { return "" }
        let rest = points.dropFirst().map { "L\(round($0.x)) \(round($0.y))" }.joined(separator: " ")
        return "M\(round(first.x)) \(round(first.y)) \(rest) Z"
    }

    private static func round(_ value: CGFloat, places: Int = 2) -> Double {
        let scale = pow(10, Double(places))
        let rounded = (Double(value) * scale).rounded() / scale
        return rounded == 0 ? 0 : rounded
    }

    private static func money(_ money: Money) -> String {
        MoneyFormatting.magnitudeString(money, locale: Locale(identifier: "en_US"))
    }
}
