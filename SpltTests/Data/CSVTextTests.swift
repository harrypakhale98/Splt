import Testing
@testable import Splt

@Suite("CSV text")
struct CSVTextTests {
    @Test func readsSimpleRows() {
        #expect(CSVText.rows("a,b,c\n1,2,3\n") == [["a", "b", "c"], ["1", "2", "3"]])
    }

    @Test func readsQuotedFieldsWithCommasQuotesAndLineBreaks() {
        let text = "title,note\n\"Dinner, with friends\",\"said \"\"hi\"\"\nthen left\"\n"
        #expect(CSVText.rows(text) == [["title", "note"], ["Dinner, with friends", "said \"hi\"\nthen left"]])
    }

    @Test func handlesWindowsLineEndingsBlankLinesAndABOM() {
        #expect(CSVText.rows("\u{FEFF}a,b\r\n\r\n1,2\r\n") == [["a", "b"], ["1", "2"]])
    }

    @Test func keepsEmptyFieldsAndTheLastRowWithoutANewline() {
        #expect(CSVText.rows("a,,c\n,,") == [["a", "", "c"], ["", "", ""]])
    }

    @Test func writesAndReadsBackTrickyFields() {
        let fields = ["plain", "with,comma", "with \"quote\"", "two\nlines", "windows\r\nlines", "old mac\rline", ""]
        #expect(CSVText.rows(CSVText.line(fields)) == [fields])
    }

    @Test func formulaLookingTextIsNeutralizedAndRestored() {
        for text in ["=SUM(A1)", "+1", "-2", "@cmd"] {
            let safe = CSVText.neutralized(text)
            #expect(safe.hasPrefix("'"))
            #expect(CSVText.restored(safe) == text)
        }
        #expect(CSVText.neutralized("Dinner") == "Dinner")
        #expect(CSVText.restored("'quoted") == "'quoted")
    }

    @Test(arguments: ["'-5 tip", "''=x", "'", "''", "'a", "plain", "-1", "", "''+'"])
    func everyTitleComesBackAsItWasWritten(text: String) {
        #expect(CSVText.restored(CSVText.neutralized(text)) == text)
    }

    @Test func aCellOfThousandsOfApostrophesIsReadWithoutRunningOutOfStack() {
        let text = String(repeating: "'", count: 200_000) + "=1+1"
        let written = CSVText.neutralized(text)
        #expect(written.count == text.count + 1)
        #expect(CSVText.restored(written) == text)
    }

    @Test func aMemberNameIsNoLongerThanAnyNameCanBe() {
        let huge = String(repeating: "a", count: RecordLimits.name * 4)
        let columns = GroupCSVImporter.memberColumns(in: ["Date", huge], from: 1)
        #expect(columns.first?.name.count ?? 0 <= RecordLimits.name)
    }
}
