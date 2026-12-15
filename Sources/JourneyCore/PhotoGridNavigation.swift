/// Row navigation for independently wrapped photo sections, in the same order as the grid.
public enum PhotoGridNavigation {
    public static func targetIndex(from current: Int?, movingRows direction: Int, sectionCounts: [Int], columns: Int) -> Int? {
        guard columns > 0, direction == -1 || direction == 1 else { return nil }
        var sections: [Range<Int>] = [], total = 0
        for count in sectionCounts {
            guard count >= 0 else { return nil }
            let (end, overflow) = total.addingReportingOverflow(count)
            guard !overflow else { return nil }
            if count > 0 { sections.append(total..<end) }
            total = end
        }
        guard total > 0 else { return nil }
        guard let current, let sectionIndex = sections.firstIndex(where: { $0.contains(current) }) else {
            return direction > 0 ? 0 : total - 1
        }
        let section = sections[sectionIndex], offset = current - section.lowerBound
        let column = offset % columns, row = offset / columns
        let targetRow = row + direction
        let rowCount = (section.count - 1) / columns + 1
        if targetRow >= 0 && targetRow < rowCount {
            let rowStart = targetRow * columns
            return section.lowerBound + rowStart + min(column, section.count - rowStart - 1)
        }
        let targetSectionIndex = sectionIndex + direction
        guard sections.indices.contains(targetSectionIndex) else { return nil }
        let target = sections[targetSectionIndex]
        let rowStart = direction > 0 ? 0 : ((target.count - 1) / columns) * columns
        return target.lowerBound + rowStart + min(column, target.count - rowStart - 1)
    }
}
