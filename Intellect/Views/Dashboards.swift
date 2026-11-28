import Charts
import SwiftUI

struct TodayView: View {
    let library: Library
    let sync: SyncController
    let add: () -> Void
    let open: (String) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let stats = library.statistics(now: timeline.date)
            DashboardLayout {
                let saved = library.articles.filter { !$0.state.archived && !$0.state.completed }
                if saved.isEmpty {
                    Panel {
                        Text("Your reading queue is clear").font(.headline)
                        Button("Save an Article", systemImage: "plus", action: add).buttonStyle(.borderedProminent)
                    }
                } else {
                    let inProgress = saved.filter { $0.lastRead > 0 }.sorted { $0.lastRead > $1.lastRead }
                    let unread = saved.filter { $0.lastRead == 0 }.sorted { $0.article.added > $1.article.added }
                    queuePanel("Continue reading", entries: inProgress, times: stats.articleTimes)
                    queuePanel("Read next", entries: unread, times: stats.articleTimes)
                }
                #if os(iOS)
                Label(sync.status, systemImage: sync.connected ? "arrow.triangle.2.circlepath" : "internaldrive")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
            }
        }
    }

    @ViewBuilder private func queuePanel(_ title: String, entries: [LibraryArticle], times: [String: TimeInterval]) -> some View {
        if !entries.isEmpty {
            Panel {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(entries) { entry in
                    Button { open(entry.id) } label: {
                        ArticleRow(entry: entry, seconds: times[entry.id, default: 0])
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

struct Metric: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        Panel {
            Image(systemName: icon).foregroundStyle(Palette.accent).accessibilityHidden(true)
            Text(value).font(.title2.monospacedDigit().weight(.semibold)).lineLimit(1).minimumScaleFactor(0.55)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct NextMilestone: View {
    let next: Milestone
    let seconds: Double

    var body: some View {
        Panel {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Next milestone").font(.caption).foregroundStyle(.secondary)
                    Text(next.name).font(.headline)
                }
                Spacer()
                Text("\(next.hours.formatted())h").font(.callout.monospacedDigit()).foregroundStyle(Palette.accent)
            }
            ProgressView(value: min(1, seconds / (Double(next.hours) * 3600)))
                .tint(Palette.accent).accessibilityLabel("Milestone progress")
        }
    }
}

struct AchievementsView: View {
    let library: Library

    var body: some View {
        let stats = library.statistics()
        DashboardLayout {
            HStack(spacing: 12) {
                Metric(title: "Intellectual level", value: "\(stats.level.formatted())", icon: "sparkle")
                Metric(title: "Total XP", value: stats.xp.formatted(), icon: "bolt")
            }
            if let next = stats.next { NextMilestone(next: next, seconds: stats.lifetime) }
            Panel {
                Text("Personal records").font(.headline).accessibilityAddTraits(.isHeader)
                LabeledContent("Longest streak", value: "\(stats.longestStreak) days")
                LabeledContent("Best reading day", value: durationLabel(stats.bestDay))
                let longest = Statistics.union(library.intervals).map(\.duration).max() ?? 0
                LabeledContent("Longest continuous reading", value: durationLabel(longest))
            }
            Panel {
                Text("Lifetime milestones").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(Milestone.all) { milestone in
                    let unlocked = stats.lifetime >= Double(milestone.hours) * 3600
                    HStack(spacing: 12) {
                        Image(systemName: unlocked ? "seal.fill" : "seal").foregroundStyle(unlocked ? Palette.accent : .secondary)
                            .accessibilityLabel(unlocked ? "Earned" : "Locked")
                        Text(milestone.name)
                        Spacer()
                        Text("\(milestone.hours.formatted()) h").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
        }
    }
}

struct InsightsView: View {
    let library: Library
    @State private var period: Period = .month

    enum Period: String, CaseIterable { case week = "Week", month = "Month", year = "Year" }

    struct Bucket: Identifiable {
        let date: Date
        let seconds: TimeInterval
        var id: Date { date }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let stats = library.statistics(now: timeline.date)
            let goal = Double(library.preferences.goal) * 60
            let ratio = stats.today / goal
            DashboardLayout {
                Text(timeline.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(.title2, design: .serif, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .accessibilityAddTraits(.isHeader)
                Panel {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 32) { ring(ratio, time: stats.today); daily(stats, goal: goal) }
                        VStack(alignment: .leading, spacing: 20) { ring(ratio, time: stats.today); daily(stats, goal: goal) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                }
                HStack(spacing: 12) {
                    Metric(title: "Current streak", value: stats.streak == 1 ? "1 day" : "\(stats.streak) days", icon: "flame")
                    Metric(title: "Lifetime reading", value: durationLabel(stats.lifetime), icon: "infinity")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    Metric(title: "This week", value: durationLabel(stats.total(.weekOfYear)), icon: "calendar")
                    Metric(title: "This month", value: durationLabel(stats.total(.month)), icon: "calendar")
                    Metric(title: "This year", value: durationLabel(stats.total(.year)), icon: "calendar")
                    Metric(title: "Daily average", value: durationLabel(stats.average), icon: "chart.line.uptrend.xyaxis")
                    Metric(title: "Articles completed", value: library.articles.filter(\.state.completed).count.formatted(), icon: "checkmark.circle")
                    Metric(title: "Longest streak", value: "\(stats.longestStreak) days", icon: "flame")
                }
                Panel {
                    Text("Reading trends").font(.headline).accessibilityAddTraits(.isHeader)
                    Picker("Range", selection: $period) {
                        ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Chart(buckets(stats)) { item in
                        BarMark(x: .value("Date", item.date, unit: period == .year ? .month : .day),
                                y: .value("Minutes", item.seconds / 60))
                        .foregroundStyle(Palette.accent.gradient)
                        .cornerRadius(3)
                    }.chartYAxisLabel("Minutes").frame(height: 200)
                }
                Panel { ActivityHeatmap(stats: stats) }
                Panel {
                    Text("Time by category").font(.headline).accessibilityAddTraits(.isHeader)
                    if stats.categoryTimes.isEmpty {
                        Text("Read an article to see its category here.").font(.callout).foregroundStyle(.secondary)
                    } else {
                        let data = stats.categoryTimes.sorted { $0.value > $1.value }
                        Chart(data, id: \.key) { category in
                            BarMark(x: .value("Minutes", category.value / 60), y: .value("Category", category.key))
                                .foregroundStyle(Palette.accent.gradient)
                        }
                        .chartXAxisLabel("Minutes").frame(height: CGFloat(max(100, data.count * 35)))
                    }
                }
            }
        }
    }

    private func ring(_ ratio: Double, time: TimeInterval) -> some View {
        ZStack {
            Circle().stroke(Palette.accent.opacity(0.13), lineWidth: 12)
            if ratio > 0 {
                Circle().trim(from: 0, to: min(1, ratio))
                    .stroke(Palette.accent.gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.45), value: ratio)
            }
            VStack(spacing: 0) {
                Text(durationLabel(time)).font(.title2.monospacedDigit().weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
                Text("today").font(.caption).foregroundStyle(.secondary)
            }.padding(13)
        }
        .frame(width: 112, height: 112).padding(6).accessibilityHidden(true)
    }

    private func daily(_ stats: Statistics, goal: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Daily reading goal").font(.headline)
            Text(stats.today >= goal ? "Goal reached" : "\(durationLabel(stats.today)) of \(durationLabel(goal))")
                .font(.title2.weight(.semibold))
            if stats.today >= goal {
                Text("\(durationLabel(stats.today)) read today").foregroundStyle(.secondary).font(.subheadline)
            } else {
                Text("\(Int(stats.today / goal * 100))% complete").foregroundStyle(.secondary).font(.subheadline)
            }
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func buckets(_ stats: Statistics) -> [Bucket] {
        let calendar = stats.calendar
        let component: Calendar.Component = period == .year ? .month : .day
        let end = calendar.dateInterval(of: component, for: stats.now)?.start ?? stats.now
        let count = switch period { case .week: 7; case .month: 30; case .year: 12 }
        return (0..<count).reversed().compactMap { age in
            guard let date = calendar.date(byAdding: component, value: -age, to: end),
                  let interval = calendar.dateInterval(of: component, for: date) else { return nil }
            let seconds = stats.days.reduce(0) { $0 + (interval.contains($1.key) && $1.key < interval.end ? $1.value : 0) }
            return Bucket(date: date, seconds: seconds)
        }
    }
}

struct ActivityHeatmap: View {
    let stats: Statistics
    @State private var selected: Date?
    @ScaledMetric(relativeTo: .caption) private var size = 11.0

    var body: some View {
        let calendar = stats.calendar
        let end = calendar.startOfDay(for: stats.now)
        let first = calendar.date(byAdding: .day, value: -364, to: end) ?? end
        let start = calendar.dateInterval(of: .weekOfYear, for: first)?.start ?? first
        let allDays = (0..<371).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        VStack(alignment: .leading, spacing: 10) {
            Text("Reading activity").font(.headline).accessibilityAddTraits(.isHeader)
            Text(selected.map { "\($0.formatted(date: .abbreviated, time: .omitted))  ·  \(durationLabel(stats.days[$0, default: 0]))" } ??
                 "Last 365 days").font(.caption).foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 3) {
                        ForEach(0..<53, id: \.self) { week in
                            VStack(spacing: 3) {
                                ForEach(0..<7, id: \.self) { day in
                                    let index = week * 7 + day
                                    if allDays.indices.contains(index), allDays[index] >= first, allDays[index] <= end {
                                        cell(allDays[index])
                                    } else {
                                        Color.clear.frame(width: size, height: size).accessibilityHidden(true)
                                    }
                                }
                            }.id(week)
                        }
                    }.padding(.vertical, 6)
                }.onAppear { proxy.scrollTo(52, anchor: .trailing) }
            }
            HStack(spacing: 5) {
                Spacer()
                Text("Less").font(.caption2).foregroundStyle(.secondary)
                ForEach([0, 0.22, 0.44, 0.67, 1], id: \.self) { opacity in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(opacity == 0 ? Palette.ink.opacity(0.08) : Palette.accent.opacity(opacity))
                        .frame(width: 10, height: 10)
                }
                Text("More").font(.caption2).foregroundStyle(.secondary)
            }.accessibilityHidden(true)
        }
    }

    private func cell(_ day: Date) -> some View {
        let minutes = stats.days[day, default: 0] / 60
        let opacity = min(1, 0.22 + floor(minutes / 15) * 0.22)
        return Button { selected = day } label: {
            RoundedRectangle(cornerRadius: 2)
                .fill(minutes == 0 ? Palette.ink.opacity(0.08) : Palette.accent.opacity(opacity))
                .overlay { if selected == day { RoundedRectangle(cornerRadius: 2).strokeBorder(Palette.ink) } }
                .frame(width: size, height: size)
        }.buttonStyle(.plain)
            .accessibilityLabel(day.formatted(date: .abbreviated, time: .omitted))
            .accessibilityValue(durationLabel(minutes * 60))
    }
}
