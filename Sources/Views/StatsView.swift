import SwiftUI
import Charts

struct StatsView: View {
    @EnvironmentObject private var store: Store
    @State private var stats = Store.TodayStats()

    var body: some View {
        NavigationStack {
            List {
                Section("Today") {
                    LabeledContent("Cards studied", value: "\(stats.reviewed)")
                    LabeledContent("Time", value: formatTime(stats.seconds))
                    LabeledContent("New cards", value: "\(stats.newCards)")
                    LabeledContent("Correct", value: stats.reviewed == 0 ? "–"
                                   : "\(Int((Double(stats.reviewed - stats.again) / Double(stats.reviewed) * 100).rounded()))%")
                }
                Section("Upcoming reviews") {
                    Chart {
                        ForEach(Array(stats.forecast.enumerated()), id: \.offset) { day, count in
                            BarMark(x: .value("Day", dayLabel(day)), y: .value("Reviews", count))
                                .foregroundStyle(Color.green.gradient)
                        }
                    }
                    .frame(height: 180)
                    .padding(.vertical, 6)
                }
                Section("Collection") {
                    LabeledContent("Notes", value: "\(stats.totalNotes)")
                    LabeledContent("Cards", value: "\(stats.totalCards)")
                    LabeledContent("Mature cards (21+ days)", value: "\(stats.matureCards)")
                }
            }
            .navigationTitle("Statistics")
            .refreshable { stats = store.todayStats() }
        }
        .onAppear { stats = store.todayStats() }
        .onReceive(store.$revision) { _ in stats = store.todayStats() }
    }

    private func dayLabel(_ offset: Int) -> String {
        switch offset {
        case 0: return "Today"
        case 1: return "Tmrw"
        default:
            let date = Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
            let f = DateFormatter()
            f.dateFormat = "EEE"
            return f.string(from: date)
        }
    }

    private func formatTime(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let m = seconds / 60
        if m < 60 { return "\(m) min" }
        return "\(m / 60)h \(m % 60)m"
    }
}
