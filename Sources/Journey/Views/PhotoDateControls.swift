import SwiftUI
import JourneyCore

struct PhotoDateControls: View {
    @Bindable var store: ArchiveStore
    @State private var date = Date()
    @State private var showsMonth = false
    private var keys: [String] { store.days.filter { $0.id != "undated" }.map(\.id) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { modes; dateActions }
                VStack(alignment: .leading, spacing: 12) { modes; dateActions }
            }
            if store.photoDateMode != .all {
                HStack {
                    Text(store.calendarDayKey == "undated" ? String(localized: "촬영 날짜 미확인") :
                        (store.photoDateMode == .month ? String((store.calendarDayKey ?? "").prefix(7)) : ArchiveDate.title(store.calendarDayKey ?? "")))
                        .font(ArchiveFont.callout)
                    Text("저장한 시각 보정·직접 지정 반영").font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                }
            }
        }
        .task(id: store.libraryURL) { restoreDateSelection() }
        .onChange(of: date) { store.calendarDayKey = CalendarPhotoDate.key(date); store.clearHiddenSelection() }
        .onChange(of: store.calendarDayKey) {
            if let key = store.calendarDayKey, let saved = CalendarPhotoDate.parse(key), date != saved { date = saved }
        }
        .onChange(of: store.photoDateMode) {
            if store.photoDateMode != .all,
               store.calendarDayKey == nil || (store.calendarDayKey == "undated" && !store.days.contains(where: { $0.id == "undated" })) {
                store.calendarDayKey = keys.last ?? "undated"
                restoreDateSelection()
            }
            if store.photoDateMode == .month, store.calendarDayKey == "undated" { store.calendarDayKey = CalendarPhotoDate.key(date) }
            store.clearHiddenSelection()
        }
    }
    private func restoreDateSelection() {
        if store.calendarDayKey == nil { store.calendarDayKey = keys.last ?? "undated" }
        if let key = store.calendarDayKey, let saved = CalendarPhotoDate.parse(key) { date = saved }
    }
    private var modes: some View {
        Picker("사진 시간 범위", selection: $store.photoDateMode) {
            Text("전체").tag(PhotoDateMode.all)
            Text("월").tag(PhotoDateMode.month)
            Text("날짜").tag(PhotoDateMode.day)
        }.pickerStyle(.segmented).frame(width: 220)
    }
    private var dateActions: some View {
        HStack(spacing: 12) {
            if store.photoDateMode != .all, store.calendarDayKey != "undated" {
                Button("사진 있는 이전 날", systemImage: "chevron.left") { move(-1) }.labelStyle(.iconOnly).disabled(adjacent(-1) == nil)
                DatePicker("날짜", selection: $date, displayedComponents: .date).environment(\.timeZone, .gmt).fixedSize()
                Button("사진 있는 다음 날", systemImage: "chevron.right") { move(1) }.labelStyle(.iconOnly).disabled(adjacent(1) == nil)
            }
            Button("달력", systemImage: "calendar") { showsMonth = true }
                .popover(isPresented: $showsMonth, arrowEdge: .bottom) {
                    PhotoMonthPicker(days: store.days, selected: date) { selected in
                        date = selected; store.calendarDayKey = CalendarPhotoDate.key(selected); store.photoDateMode = .day
                        store.clearHiddenSelection(); showsMonth = false
                    }
                }
            if store.days.contains(where: { $0.id == "undated" }) {
                Button("날짜 미확인") { store.photoDateMode = .day; store.calendarDayKey = "undated"; store.clearHiddenSelection() }
            }
        }
    }
    private func adjacent(_ delta: Int) -> String? {
        let key = store.calendarDayKey ?? ""
        return delta < 0 ? keys.last(where: { $0 < key }) : keys.first(where: { $0 > key })
    }
    private func move(_ delta: Int) {
        if let key = adjacent(delta), let selected = CalendarPhotoDate.parse(key) { date = selected; store.calendarDayKey = key; store.clearHiddenSelection() }
    }
}
