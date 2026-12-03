import Foundation

/// A display-only comparison using the same 42-day sample and median as AnalysisInsights.session.
/// It does not replace the stored load, classify fitness, or prescribe training.
struct SessionLoadComparison {
    let currentLoad: Double?
    let typicalLoad: Double?
    let ratio: Double?
    let sampleCount: Int
    let estimated: Bool

    init(run: RunTrainingAnalysis, history: [RunTrainingAnalysis]) {
        estimated = run.load.estimated == true
        currentLoad = run.load.usable && (run.load.value ?? -1) >= 0 ? run.load.value : nil
        let cutoff = run.date.addingTimeInterval(-42 * 86400)
        let comparable = history.filter {
            $0.id != run.id && $0.date >= cutoff && $0.date < run.date &&
            $0.calibrationKey == run.calibrationKey && $0.version == run.version && $0.load.usable
        }
        sampleCount = comparable.count
        let median = TrainingAnalysisMath.median(comparable.compactMap { $0.load.value })
        if sampleCount >= 6, let median, median.isFinite, median > 0 {
            typicalLoad = median
        } else {
            typicalLoad = nil
        }
        if let currentLoad, let typicalLoad, (currentLoad / typicalLoad).isFinite {
            ratio = currentLoad / typicalLoad
        } else {
            ratio = nil
        }
    }

    var headline: String {
        guard currentLoad != nil else { return "本次负荷暂不可用" }
        guard let ratio else { return "本次负荷已记录" }
        if (ratio * 10).rounded() / 10 == 1 { return "本次接近近期典型值" }
        if ratio == 0 { return "本次负荷为 0" }
        if ratio < 0.05 { return "本次低于近期典型值的 0.1 倍" }
        return "本次约为近期典型值的 \(String(format: "%.1f", ratio)) 倍"
    }

    var context: String {
        guard currentLoad != nil else { return "本次还没有足够的数据计算负荷对照。" }
        if sampleCount < 6 { return "此前 42 天有 \(sampleCount) 次可比记录，满 6 次后显示对照。" }
        guard ratio != nil else { return "近期参照暂不可比较，先保留本次结果。" }
        return "近期典型值：此前 42 天 \(sampleCount) 次跑步的中位数"
    }

    var note: String {
        (estimated ? "心率参考来自年龄估算。" : "") + "负荷综合时长与心率强度，不是体能或恢复评分。"
    }

    /// Both bars use one scale. Invalid comparisons do not produce empty or misleading bars.
    var currentFraction: Double? { fraction(currentLoad) }
    var typicalFraction: Double? { fraction(typicalLoad) }
    private func fraction(_ value: Double?) -> Double? {
        guard ratio != nil, let value, let currentLoad, let typicalLoad else { return nil }
        let maximum = max(currentLoad, typicalLoad)
        guard maximum > 0 else { return nil }
        return value / maximum
    }
}

/// Display-only shares of recorded Apple zone durations. Unknown time is never a zone.
struct HeartRateZoneDistribution {
    let seconds: [Double?]
    let knownSeconds: Double?
    let coverage: Double?
    var hasMissingDurations: Bool { seconds.contains(where: { $0 == nil }) }
    var uncoveredFraction: Double? { coverage.map { 1 - $0 } }

    init(seconds: [Double?], coverage: Double?) {
        self.seconds = seconds.map { value in
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value
        }
        let known = self.seconds.compactMap { $0 }
        let total = known.reduce(0, +)
        knownSeconds = !known.isEmpty && total.isFinite ? total : nil
        self.coverage = coverage.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
    }

    func fraction(at index: Int) -> Double? {
        guard seconds.indices.contains(index), let seconds = seconds[index],
              let total = knownSeconds, total > 0 else { return nil }
        return seconds / total
    }
}
