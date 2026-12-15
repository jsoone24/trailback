import SwiftUI
import JourneyCore

struct PhotoMonthPicker: View {
    let days: [PhotoDay]
    let selected: Date
    let select: (Date) -> Void
    @State private var month: Date
    init(days: [PhotoDay], selected: Date, select: @escaping (Date) -> Void) {
        self.days = days; self.selected = selected; self.select = select
        _month = State(initialValue: selected)
    }
    private var calendar: Calendar { CalendarPhotoDate.calendar }
    private var first: Date { calendar.dateInterval(of: .month, for: month)!.start }
    private var dates: [Date?] {
        let offset = (calendar.component(.weekday, from: first) + 6) % 7
        let count = calendar.range(of: .day, in: .month, for: first)!.count
        return Array(repeating: nil, count: offset) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: first) }
    }
    /// The week's day letters from Sunday, in the app's language.
    private static var weekdays: [String] {
        guard AppLanguage.isEnglish else { return ["일", "월", "화", "수", "목", "금", "토"] }
        var calendar = Calendar(identifier: .gregorian); calendar.locale = AppLanguage.locale
        return calendar.veryShortStandaloneWeekdaySymbols
    }
    private var title: String {
        let parts = calendar.dateComponents([.year, .month], from: month)
        return String(localized: "\(String(parts.year ?? 0))년 \(String(parts.month ?? 0))월")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("이전 달", systemImage: "chevron.left") { step(-1) }.labelStyle(.iconOnly)
                Spacer(); Text(title).font(ArchiveFont.title3); Spacer()
                Button("다음 달", systemImage: "chevron.right") { step(1) }.labelStyle(.iconOnly)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 8) {
                ForEach(Array(Self.weekdays.enumerated()), id: \.offset) { Text($0.element).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText) }
                ForEach(Array(dates.enumerated()), id: \.offset) { _, date in
                    if let date {
                        let key = CalendarPhotoDate.key(date)
                        let count = days.first { $0.id == key }?.photos.count ?? 0
                        Button { select(date) } label: {
                            VStack(spacing: 4) {
                                Text("\(calendar.component(.day, from: date))").font(ArchiveFont.headline)
                                Text(count == 0 ? " " : AppLanguage.photos(count)).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                            }.frame(maxWidth: .infinity, minHeight: 48)
                                .background(CalendarPhotoDate.key(selected) == key ? Color.teal.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))
                                .contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityLabel("\(key), 사진 \(count)장")
                            .accessibilityAddTraits(CalendarPhotoDate.key(selected) == key ? [.isSelected] : [])
                    } else { Color.clear.frame(height: 48).accessibilityHidden(true) }
                }
            }
        }.padding(20).frame(width: 390).font(ArchiveFont.body)
    }
    private func step(_ value: Int) { if let date = calendar.date(byAdding: .month, value: value, to: first) { month = date } }
}
