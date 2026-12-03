import Foundation
import CoreGraphics

@main struct ActivityChartTimelineTests {
    private struct Sample { var seconds: Double; var segment: Int }
    private static var checks = 0
    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() { fatalError("FAIL: " + message) }
    }

    static func main() {
        let aligned = ActivityChartTimeline.displayRange(seriesElapsed: [0, 1200, 2640], dataEnds: [2640, 1440, 2400], workoutElapsed: 3000)
        check(aligned == 0...3000, "elapsed workout duration keeps a pause and unsampled tail on every chart")
        check(ActivityChartTimeline.displayRange(seriesElapsed: [0, 2640], dataEnds: [1440, 2800], workoutElapsed: nil) == 0...2800,
              "later auxiliary samples extend the shared axis when workout end is unavailable")
        check(ActivityChartTimeline.displayRange(seriesElapsed: [2400, 0, 1800], dataEnds: [1200], workoutElapsed: 2000) == 0...2400,
              "series maximum does not assume input is already sorted and is not truncated by shorter metadata")
        check(ActivityChartTimeline.displayRange(seriesElapsed: [.nan, -.infinity, -10], dataEnds: [.infinity, -5], workoutElapsed: -.infinity) == 0...1,
              "invalid endpoints do not enter chart geometry")
        check(ActivityChartTimeline.displayRange(seriesElapsed: [], dataEnds: [], workoutElapsed: nil) == 0...1,
              "empty data retains a nonzero safe domain")
        check(ActivityChartTimeline.displayRange(seriesElapsed: [10, 490], dataEnds: [495], workoutElapsed: nil,
            presentationElapsed: 500) == 0...500,
              "detail payload preserves the real elapsed tail when an older summary has no workout end date")

        let points = [Sample(seconds: 10, segment: 0), Sample(seconds: 20, segment: 0),
                      Sample(seconds: 100, segment: 1), Sample(seconds: 110, segment: 1)]
        func selected(_ seconds: Double, _ input: [Sample] = points) -> Int? {
            ActivityChartTimeline.selectionIndex(at: seconds, in: input, time: { $0.seconds }, segment: { $0.segment })
        }
        check(selected(0) == nil, "missing beginning cannot use the first recorded sample")
        check(selected(111) == nil && selected(3000) == nil, "shared-axis missing tail cannot reuse the last heart-rate sample")
        check(selected(21) == nil && selected(60) == nil && selected(99) == nil, "all positions inside a continuity gap remain missing")
        check(selected(10) == 0 && selected(20) == 1, "actual first-segment endpoints remain selectable")
        check(selected(100) == 2 && selected(110) == 3, "actual next-segment endpoints remain selectable")
        check(selected(12) == 0 && selected(18) == 1, "continuous interval still selects its nearest displayed sample")
        check(selected(15) == 0, "equal-distance selection keeps the earlier sample")
        check(selected(106) == 3, "selection works within later continuous segments")
        check(selected(.nan) == nil && selected(.infinity) == nil && selected(-1) == nil, "invalid cursor time cannot select a sample")
        check(selected(10, []) == nil, "empty curve remains unselectable")
        check(selected(10, [points[0]]) == 0 && selected(11, [points[0]]) == nil, "single point supports only its actual timestamp")
        let duplicate = [Sample(seconds: 10, segment: 0), Sample(seconds: 10, segment: 1), Sample(seconds: 20, segment: 1)]
        check(selected(10, duplicate) == 0, "duplicate exact timestamps select a real recorded point deterministically")
        check(selected(15, duplicate) == 1, "later duplicate belongs to its own continuous interval")

        var selection = ActivityChartSelection()
        selection.selectInterval(index: 2, start: 200, end: 460, distanceKm: 1)
        check(selection.interval == 200...460 && selection.intervalIndex == 2,
              "kilometer selection uses real elapsed boundaries rather than cumulative active durations")
        check(selection.selectedSeconds == nil, "choosing a kilometer starts with its complete interval")
        selection.selectTime(300)
        check(selection.selectedSeconds == 300 && selection.interval == 200...460,
              "shared cursor changes do not discard the kilometer highlight")
        let sparseHeart = [Sample(seconds: 210, segment: 0), Sample(seconds: 220, segment: 0),
                           Sample(seconds: 400, segment: 1), Sample(seconds: 450, segment: 1)]
        check(ActivityChartTimeline.selectionIndex(at: selection.selectedSeconds!, in: sparseHeart,
            time: { $0.seconds }, segment: { $0.segment }) == nil,
              "a shared cursor in an unsampled heart-rate gap remains missing even inside the selected kilometer")
        selection.clearTime()
        check(selection.selectedSeconds == nil && selection.intervalIndex == 2,
              "clearing one shared point preserves the selected kilometer")
        selection.selectTime(300)
        selection.selectInterval(index: 3, start: 460, end: 560, distanceKm: 0.5)
        check(selection.selectedSeconds == nil && selection.intervalDistanceKm == 0.5,
              "selecting the partial tail resets the old cursor without rounding its distance")
        let valid = selection
        selection.selectInterval(index: 4, start: .nan, end: 600, distanceKm: 1)
        selection.selectInterval(index: 4, start: 600, end: 500, distanceKm: 1)
        selection.selectInterval(index: 0, start: 0, end: 10, distanceKm: 1)
        check(selection == valid, "invalid or inverted kilometer boundaries cannot corrupt the shared selection")
        selection.selectTime(.infinity)
        check(selection.selectedSeconds == nil, "invalid shared cursor positions are cleared")
        selection.selectTime(-1)
        check(selection.selectedSeconds == nil, "negative elapsed cursor positions are rejected")
        selection.clear()
        check(selection == ActivityChartSelection(), "viewing the full workout clears both range and cursor")

        check(ActivityChartTimeline.focusRange(interval: nil, fullRange: 0...3000) == 0...3000,
              "normal charts keep their original full elapsed domain")
        check(ActivityChartTimeline.focusRange(interval: 100...200, fullRange: 0...1000) == 85...215,
              "a chosen kilometer has shared surrounding context rather than an unmarked isolated slice")
        check(ActivityChartTimeline.focusRange(interval: 0...200, fullRange: 0...1000) == 0...230,
              "first-kilometer context stays within the actual workout beginning")
        check(ActivityChartTimeline.focusRange(interval: 800...1000, fullRange: 0...1000) == 770...1000,
              "final-kilometer context stays within the actual workout end")
        check(ActivityChartTimeline.focusRange(interval: 0...1100, fullRange: 0...1000) == 0...1000,
              "a stale selection outside the new workout domain cannot truncate the chart")
        let lateTicks = ActivityChartTimeline.axisTicks(in: 4000...4260)
        check(lateTicks == [4080, 4200], "focused late-workout charts retain useful absolute elapsed labels")
        check(ActivityChartTimeline.axisTicks(in: 100...105) == [100, 105],
              "very short partial tails still have readable time ticks")

        let plot = CGRect(x: 40, y: 12, width: 300, height: 80)
        check(ActivityChartInteraction.plotX(at: CGPoint(x: 190, y: 52), in: plot) == 150,
              "tap conversion subtracts the actual plot origin before consulting ChartProxy")
        check(ActivityChartInteraction.plotX(at: CGPoint(x: 40, y: 12), in: plot) == 0,
              "the first plotted elapsed coordinate remains tappable")
        check(ActivityChartInteraction.plotX(at: CGPoint(x: 340, y: 92), in: plot) == 300,
              "the last plotted elapsed coordinate remains tappable")
        check(ActivityChartInteraction.plotX(at: CGPoint(x: 39, y: 52), in: plot) == nil,
              "tapping the y-axis margin cannot create a false selected time")
        check(ActivityChartInteraction.plotX(at: CGPoint(x: 190, y: 100), in: plot) == nil,
              "tapping elapsed labels outside the plot cannot create a selected time")
        check(ActivityChartInteraction.plotX(at: CGPoint(x: CGFloat.nan, y: 52), in: plot) == nil,
              "nonfinite gesture coordinates are ignored")
        check(ActivityChartInteraction.plotX(at: .zero, in: .zero) == nil,
              "unlaid-out zero-size plots cannot select values")
        check(ActivityChartInteraction.plotX(at: .zero, in: .infinite) == nil,
              "invalid plot geometry cannot enter coordinate conversion")
        selection.selectInterval(index: 4, start: 600, end: 800, distanceKm: 1)
        let tapped = ActivityChartInteraction.applyingGestureTime(700, in: 570...830, to: selection)
        check(tapped.selectedSeconds == 700 && tapped.intervalIndex == 4 && tapped.interval == 600...800,
              "tapping chooses one shared time while keeping the selected kilometer")
        check(ActivityChartInteraction.applyingGestureTime(nil, in: 570...830, to: tapped) == tapped,
              "native gesture-end nil does not immediately erase a persistent tap selection")
        check(ActivityChartInteraction.applyingGestureTime(.infinity, in: 570...830, to: tapped) == tapped,
              "an invalid native gesture update preserves the last valid shared point")
        check(ActivityChartInteraction.applyingGestureTime(900, in: 570...830, to: tapped) == tapped,
              "a focused-chart gesture cannot select outside the visible elapsed domain")
        var clearedTap = tapped
        clearedTap.clearTime()
        check(clearedTap.selectedSeconds == nil && clearedTap.intervalIndex == 4,
              "the explicit clear action still removes a persistent tap without removing its kilometer")
        print("Activity chart timeline: \(checks) checks passed")
    }
}
