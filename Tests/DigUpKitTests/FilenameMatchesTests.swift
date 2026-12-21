import Testing
import DigUpKit

@Suite struct FilenameMatchesTests {
    @Test func exactAndStemBeforePartial() {
        let names = FilenameMatches("budget")
        #expect(names.ranked(["/a/new budget.pdf", "/b/budget draft", "/a/Budget.xlsx", "/a/budget",
                              "/a/Budget.xlsx", "/b/budget notes", "/budget/other"])
            == ["/a/budget", "/a/Budget.xlsx", "/b/budget draft", "/b/budget notes", "/a/new budget.pdf"])
    }

    @Test func multipleWordsAndSpelling() {
        #expect(FilenameMatches("report cafe").ranked(["/Café-annual-REPORT.pdf", "/cafe.txt"]) == ["/Café-annual-REPORT.pdf"])
        #expect(FilenameMatches("בירםצק").ranked(["/Chrome.txt"]) == ["/Chrome.txt"])
        #expect(FilenameMatches("123").ranked(["/photo123.jpg"]) == ["/photo123.jpg"])
        #expect(FilenameMatches("a*").partials.isEmpty)
        #expect(FilenameMatches("ab").partials.isEmpty)
        #expect(FilenameMatches("ab").ranked(["/ab.pdf", "/cab.pdf"]) == ["/ab.pdf"])
    }
}
