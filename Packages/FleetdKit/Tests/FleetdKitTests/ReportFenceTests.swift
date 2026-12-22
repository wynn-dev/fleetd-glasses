import Foundation
import Testing
@testable import FleetdKit

@Suite struct ReportFenceTests {
    private func fence(_ kind: String, _ body: String) -> ReportFence? { ReportFence(language: kind, body: body) }

    @Test func plainCodeIsNoFence() {
        #expect(fence("swift", "let a = 1") == nil)
        #expect(ReportFence(language: nil, body: "{}") == nil)
    }

    @Test func aChartKeepsWhatAReportAsksOfIt() throws {
        guard case .chart(let chart)? = fence("chart", #"{"chart":"bar","title":"Cups","x":["Mon","Tue"],"series":[{"name":"Milk","values":[3,4]},{"name":"Black","values":[1,2]}],"stacked":true,"horizontal":true,"unit":"cups"}"#) else { Issue.record("not a chart"); return }
        #expect(chart.form == .bar && chart.stacked && chart.sideways && chart.unit == "cups")
        #expect(chart.series.map(\.name) == ["Milk", "Black"])
    }

    @Test func aChartWithoutAFormIsALine() {
        guard case .chart(let chart)? = fence("chart", #"{"x":[1,2],"series":[{"name":"A","values":[1,2]}],"stacked":true}"#) else { Issue.record("not a chart"); return }
        #expect(chart.form == .line && !chart.stacked && chart.x == ["1", "2"])
    }

    @Test func statsKnowGoodNewsFromBad() {
        let body = #"[{"label":"Cups","value":1582,"delta":"+34%"},{"label":"Wait","value":"3 min","delta":-1.8,"good":"down"},{"label":"Returns","value":"11","delta":"+3","good":"down"},{"label":"Staff","value":"5","delta":0}]"#
        guard case .stats(_, let stats)? = fence("stats", body) else { Issue.record("no stats"); return }
        #expect(stats.map(\.tone) == [.good, .good, .bad, .neutral])
        #expect(stats.map(\.change) == ["+34%", "-1.8", "+3", "0"])
        #expect(stats[0].value == "1,582")
    }

    @Test func checksReadAsAListOrAnObject() {
        guard case .checks(let title, let checks)? = fence("checks", #"{"title":"Visit","items":[{"label":"Water","status":"pass"},{"label":"Lights","status":"fail","note":"Off"}]}"#) else { Issue.record("no checks"); return }
        #expect(title == "Visit" && checks.map(\.status) == [.pass, .fail] && checks[1].note == "Off")
    }

    @Test func aHeatmapAndADiagramAreTables() {
        #expect(fence("heatmap", #"{"rows":["Fri"],"columns":["8","10"],"values":[[22,null]]}"#) == .table(TableCard(columns: ["", "8", "10"], rows: [["Fri", "22", ""]])))
        #expect(fence("diagram", #"{"nodes":[{"id":"a","label":"Till"},"Printer"],"edges":[{"from":"a","to":"Printer","label":"prints"}]}"#) == .table(TableCard(columns: ["From", "To", "What"], rows: [["Till", "Printer", "prints"]])))
    }

    @Test func aHeatmapSaysItsUnitAndScale() {
        #expect(fence("heatmap", #"{"title":"Rush","subtitle":"Last week","unit":"cups","low":"quiet","high":"busy","rows":["Fri"],"columns":["8"],"values":[[1234567]]}"#)
            == .table(TableCard(title: "Rush", note: "Last week\nIn cups\nLow: quiet, High: busy", columns: ["", "8"], rows: [["Fri", "1,234,567"]])))
    }

    @Test func aDiagramKeepsEveryPartWithWhatItIs() {
        let body = #"{"title":"Orders","subtitle":"From till to cup","groups":[{"id":"front","label":"Front"}],"nodes":[{"id":"a","label":"Till","sub":"Takes orders","group":"front"},{"id":"b","label":"Printer"},"Spare"],"edges":[{"from":"a","to":"b"}]}"#
        #expect(fence("diagram", body) == .tables([
            TableCard(title: "Orders", note: "From till to cup", columns: ["Part", "What it is", "Group"], rows: [["Till", "Takes orders", "Front"], ["Printer", "", ""], ["Spare", "", ""]]),
            TableCard(columns: ["From", "To"], rows: [["Till", "Printer"]]),
        ]))
        #expect(fence("diagram", #"{"nodes":["Till","Printer"]}"#) == .table(TableCard(columns: ["Part"], rows: [["Till"], ["Printer"]])))
    }

    @Test func aDrawingThatBreaksARuleIsItsDataOrItsSource() {
        #expect(fence("chart", #"{"chart":"pie","x":["Oat","Whole"],"series":[{"name":"Litres","values":[61]}]}"#) == .table(TableCard(columns: ["", "Litres"], rows: [["Oat", "61"], ["Whole", ""]])))
        #expect(fence("checks", #"[{"label":"Water","status":"maybe"}]"#) == .table(TableCard(columns: ["Label", "Status"], rows: [["Water", "maybe"]])))
        #expect(fence("chart", "{ not json") == .broken)
        #expect(fence("stats", "[]") == .broken)
    }
}
