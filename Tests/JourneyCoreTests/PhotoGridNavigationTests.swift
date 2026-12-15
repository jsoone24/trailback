import Testing
@testable import JourneyCore

@Suite struct PhotoGridNavigationTests {
    @Test func movesOneVisibleRowWithoutChangingColumn() {
        #expect(PhotoGridNavigation.targetIndex(from: 1, movingRows: 1, sectionCounts: [6, 1, 1], columns: 2) == 3)
        #expect(PhotoGridNavigation.targetIndex(from: 5, movingRows: -1, sectionCounts: [6, 1, 1], columns: 2) == 3)
        #expect(PhotoGridNavigation.targetIndex(from: 4, movingRows: -1, sectionCounts: [6, 1, 1], columns: 3) == 1)
    }

    @Test func crossesDateHeadersAndClampsToAnExistingPhoto() {
        #expect(PhotoGridNavigation.targetIndex(from: 2, movingRows: 1, sectionCounts: [5, 1, 4], columns: 3) == 4)
        #expect(PhotoGridNavigation.targetIndex(from: 4, movingRows: 1, sectionCounts: [5, 1, 4], columns: 3) == 5)
        #expect(PhotoGridNavigation.targetIndex(from: 5, movingRows: -1, sectionCounts: [5, 1, 4], columns: 3) == 3)
        #expect(PhotoGridNavigation.targetIndex(from: 5, movingRows: 1, sectionCounts: [5, 1, 4], columns: 3) == 6)
    }

    @Test func respectsFirstLastAndUnknownSelection() {
        #expect(PhotoGridNavigation.targetIndex(from: 0, movingRows: -1, sectionCounts: [6, 1], columns: 2) == nil)
        #expect(PhotoGridNavigation.targetIndex(from: 6, movingRows: 1, sectionCounts: [6, 1], columns: 2) == nil)
        #expect(PhotoGridNavigation.targetIndex(from: nil, movingRows: 1, sectionCounts: [6, 1], columns: 2) == 0)
        #expect(PhotoGridNavigation.targetIndex(from: nil, movingRows: -1, sectionCounts: [6, 1], columns: 2) == 6)
        #expect(PhotoGridNavigation.targetIndex(from: 100, movingRows: 1, sectionCounts: [6, 1], columns: 2) == 0)
    }

    @Test func handlesFilteredAndSingleColumnSections() {
        #expect(PhotoGridNavigation.targetIndex(from: 0, movingRows: 1, sectionCounts: [0, 1, 0, 1], columns: 4) == 1)
        #expect(PhotoGridNavigation.targetIndex(from: 1, movingRows: -1, sectionCounts: [2, 0, 1], columns: 1) == 0)
        #expect(PhotoGridNavigation.targetIndex(from: nil, movingRows: 1, sectionCounts: [], columns: 2) == nil)
        #expect(PhotoGridNavigation.targetIndex(from: 0, movingRows: 1, sectionCounts: [0], columns: 2) == nil)
    }

    @Test func refusesInvalidGeometryAndUnrepresentableCounts() {
        #expect(PhotoGridNavigation.targetIndex(from: 0, movingRows: 1, sectionCounts: [3], columns: 0) == nil)
        #expect(PhotoGridNavigation.targetIndex(from: 0, movingRows: 0, sectionCounts: [3], columns: 2) == nil)
        #expect(PhotoGridNavigation.targetIndex(from: 0, movingRows: 1, sectionCounts: [-1, 3], columns: 2) == nil)
        #expect(PhotoGridNavigation.targetIndex(from: 0, movingRows: 1, sectionCounts: [Int.max, 1], columns: 2) == nil)
    }
}
