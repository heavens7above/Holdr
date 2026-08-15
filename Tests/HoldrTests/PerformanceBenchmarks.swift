import XCTest
@testable import Holdr

final class PerformanceBenchmarks: XCTestCase {

    func testResizeLogoPerformance() {
        measure {
            for _ in 0..<100 {
                _ = resizeLogoBaseline()
            }
        }
    }

    func testComputedPropertyFilteringPerformance() {
        let items = createMockItems(count: 1000)
        let searchText = "test"
        let category = HistoryItem.Category.text

        measure {
            for _ in 0..<1000 {
                _ = computeFilteredItems(items: items, searchText: searchText, selectedCategory: category)
            }
        }
    }

    private func createMockItems(count: Int) -> [HistoryItem] {
        return (0..<count).map { i in
            let type: HistoryItem.ItemType = (i % 2 == 0) ? .text : .link(URL(string: "https://example.com")!)
            return HistoryItem(content: "Item \(i) test content", type: type)
        }
    }

    private func computeFilteredItems(items: [HistoryItem], searchText: String, selectedCategory: HistoryItem.Category?) -> [HistoryItem] {
        return items.filter { item in
            if !searchText.isEmpty {
                if !item.content.localizedCaseInsensitiveContains(searchText) {
                    return false
                }
            }

            guard let category = selectedCategory else { return true }
            switch category {
            case .all: return true
            case .text: return item.category == .text
            case .link: return item.category == .link
            case .image: return item.category == .image
            case .app(let bundleID): return item.appBundleID == bundleID
            }
        }
    }

    private func resizeLogoBaseline() -> NSImage? {
        var logoURL = Bundle.module.url(forResource: "menubar_icon", withExtension: "png")
        if logoURL == nil {
            logoURL = Bundle.main.url(forResource: "menubar_icon", withExtension: "png")
        }

        guard let url = logoURL else { return nil }
        guard let nsImage = NSImage(contentsOf: url) else { return nil }

        let size = NSSize(width: 22, height: 22)
        let resized = NSImage(size: size)

        resized.lockFocus()
        nsImage.draw(in: NSRect(origin: .zero, size: size))
        resized.unlockFocus()

        resized.isTemplate = false

        return resized
    }
}
