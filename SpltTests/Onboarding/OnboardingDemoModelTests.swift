import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Welcome tour sample split")
@MainActor
struct OnboardingDemoModelTests {
    private func model(_ currency: String = "USD") -> OnboardingDemoModel {
        OnboardingDemoModel(currencyCode: currency, myName: "Priya")
    }

    @Test func itStartsAsAnEqualSplitOfADinner() {
        let demo = model("INR")
        #expect(demo.method == .equal)
        #expect(demo.total == Money(minorUnits: 120_000, currencyCode: "INR"))
        #expect(demo.shares.map(\.minorUnits) == [60_000, 60_000])
        #expect(demo.barData.weights == [5_000, 5_000])
        #expect(demo.barData.canDrag)
    }

    @Test func theSampleFitsTheCurrency() {
        #expect(model("USD").total.minorUnits == 12_000)
        #expect(model("GBP").total.minorUnits == 10_000)
        #expect(model("JPY").total.minorUnits == 12_000)
        #expect(model("KWD").total.minorUnits == 40_000)
        #expect(model("VND").total.minorUnits == 1_200_000)
        #expect(model("CHF").total.minorUnits == 12_000)
    }

    @Test(arguments: ["USD", "EUR", "GBP", "INR", "JPY", "KRW", "IDR", "VND", "KWD", "CHF"])
    func everyFivePercentIsAWholeAmount(_ currency: String) {
        let total = model(currency).total.minorUnits
        #expect(total * 500 % SplitBarMath.basisPoints == 0)
        #expect(total * 500 / SplitBarMath.basisPoints % Currency.minorUnitScale(for: currency) == 0)
    }

    @Test func theFirstDragTurnsTheSplitIntoPercentages() {
        let demo = model()
        let result = demo.drag(0, toFraction: 0.5)
        #expect(demo.method == .percentage)
        #expect(result.snappedTo == .equal)
        #expect(demo.barData.weights == [5_000, 5_000])
    }

    @Test func dividersClickIntoRoundPercentages() {
        let demo = model()
        let result = demo.drag(0, toFraction: 0.66)
        #expect(result.snappedTo == .percent)
        #expect(demo.basisPoints == [6_500, 3_500])
        #expect(demo.friendShare == Money(minorUnits: 4_200, currencyCode: "USD"))
    }

    @Test func freeDragsMoveInWholePercents() {
        let demo = model()
        let result = demo.drag(0, toFraction: 0.723)
        #expect(result.snappedTo == nil)
        #expect(demo.basisPoints == [7_200, 2_800])
        #expect(demo.shares.map(\.minorUnits).reduce(0, +) == demo.total.minorUnits)
    }

    @Test func nobodyDropsBelowTheMinimum() {
        let demo = model()
        demo.drag(0, toFraction: 0.01)
        #expect(demo.basisPoints == [300, 9_700])
        demo.drag(0, toFraction: 1)
        #expect(demo.basisPoints == [9_700, 300])
    }

    @Test func aStepMovesOnePercentAndLeavesTheEqualSplit() {
        let demo = model()
        demo.step(demo.friend.id, increase: true)
        #expect(demo.method == .percentage)
        #expect(demo.basisPoints == [4_900, 5_100])
        demo.step(demo.me.id, increase: true)
        #expect(demo.basisPoints == [5_000, 5_000])
    }

    @Test func changingTheCurrencyKeepsTheSplit() {
        let demo = model()
        demo.drag(0, toFraction: 0.7)
        demo.currencyCode = "JPY"
        #expect(demo.basisPoints == [7_000, 3_000])
        #expect(demo.shares.map(\.minorUnits) == [8_400, 3_600])
    }

    @Test func youKeepYourHueAndSamGetsCobalt() {
        let demo = model()
        #expect(demo.hues[demo.me.id] == PersonPalette.meIndex)
        #expect(demo.hues[demo.friend.id] == OnboardingDemoModel.friendHue)
        #expect(OnboardingDemoModel.friendHue != PersonPalette.meIndex)
    }

    @Test func yourNameFollowsWhatYouType() {
        let demo = model()
        demo.myName = "Maya Lin"
        #expect(demo.me.name == "Maya Lin")
        #expect(demo.barData.segments.first?.person.name == "Maya Lin")
    }

    // MARK: The website's copy of this sample

    /// Writes what the sample does at every step to website/assets/test, so the website's split bar
    /// demo (website/assets/split-demo.js) is checked against the app by split-demo.mjs there.
    /// Every drag position to a quarter of a percent, and every split the steps can reach.
    @Test func writesFixturesForTheWebsiteDemo() throws {
        let locale = Locale(identifier: "en_US")
        let fresh = model()
        func text(_ money: Money) -> String { MoneyFormatting.magnitudeString(money, locale: locale) }
        func state(_ demo: OnboardingDemoModel) -> [String: Any] {
            let data = demo.barData
            return [
                "weights": data.weights,
                "shares": demo.shares.map(\.minorUnits),
                "amounts": demo.shares.map(text),
                "percents": data.segments.map { SplitBarLabels.percent($0, scale: data.scale, locale: locale) },
            ]
        }

        var drags: [[String: Any]] = []
        for quarter in 0...400 {
            let demo = model()
            let fraction = Double(quarter) / 400
            let result = demo.drag(0, toFraction: fraction)
            var entry: [String: Any] = ["fraction": fraction, "weights": result.weights]
            entry["snapped"] = result.snappedTo.map { kind -> String in
                switch kind {
                case .equal: "equal"
                case .wholeAmount: "wholeAmount"
                case .percent: "percent"
                }
            } ?? NSNull()
            drags.append(entry)
        }

        // every split the one percent steps reach, from the least you can pay to the most
        var steps: [[String: Any]] = []
        let down = model()
        var previous: [Int64] = []
        while down.barData.weights != previous {
            previous = down.barData.weights
            down.step(down.me.id, increase: false)
        }
        repeat {
            steps.append(state(down))
            previous = down.barData.weights
            down.step(down.me.id, increase: true)
        } while down.barData.weights != previous

        let fixtures: [String: Any] = [
            "currency": fresh.currencyCode,
            "total": fresh.total.minorUnits,
            "totalText": text(fresh.total),
            "friend": OnboardingDemoModel.friendName,
            "hues": [PersonPalette.meIndex, OnboardingDemoModel.friendHue],
            "minimum": SplitBarMath.minimumSegment(count: 2, scale: SplitBarMath.basisPoints),
            "equal": state(fresh),
            "drags": drags,
            "steps": steps,
        ]
        let data = try JSONSerialization.data(withJSONObject: fixtures, options: [.prettyPrinted, .sortedKeys])
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "website/assets/test")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (String(decoding: data, as: UTF8.self) + "\n")
            .write(to: folder.appending(path: "split-demo-fixtures.json"), atomically: true, encoding: .utf8)
        #expect(steps.count == 95)
    }
}
