import SwiftUI
import AppKit
import UniformTypeIdentifiers

class ClipboardMonitor: ObservableObject {
    @Published var items: [HistoryItem] = [] {
        didSet {
            print("ClipboardMonitor: items updated, count: \(items.count)")

            // Optimization: Process delta (insertions and removals) rather than an O(N) recalculation
            let diff = items.difference(from: oldValue)

            // If the entire array was replaced (e.g. initial load or empty), diff could have many changes,
            // but for typical clipboard updates (insert at 0, or single delete), this is O(1).

            var localAppNames = self.appNames
            var localCategoryCounts = self.categoryCounts

            for change in diff {
                switch change {
                case .insert(offset: _, element: let item, associatedWith: _):
                    // Collect App Names (First wins logic)
                    if let bid = item.appBundleID {
                        if localAppNames[bid] == nil {
                            localAppNames[bid] = item.appName ?? "Unknown"
                        }
                        let appCategoryID = HistoryItem.Category.app(bid).id
                        localCategoryCounts[appCategoryID, default: 0] += 1
                    }
                    localCategoryCounts[item.category.id, default: 0] += 1

                case .remove(offset: _, element: let item, associatedWith: _):
                    // Cleanup App Names and Category Counts
                    if let bid = item.appBundleID {
                        let appCategoryID = HistoryItem.Category.app(bid).id
                        localCategoryCounts[appCategoryID, default: 0] -= 1

                        // Clean up empty categories to prevent dictionary growth
                        if localCategoryCounts[appCategoryID] == 0 {
                            localCategoryCounts.removeValue(forKey: appCategoryID)
                        }

                        // Only remove app name if there are no more items for this app.
                        // We check the category count for the app ID.
                        // If it's removed or 0, we can safely remove the app name.
                        if localCategoryCounts[appCategoryID] == nil || localCategoryCounts[appCategoryID] == 0 {
                             localAppNames.removeValue(forKey: bid)
                        }
                    }

                    localCategoryCounts[item.category.id, default: 0] -= 1
                    if localCategoryCounts[item.category.id] == 0 {
                        localCategoryCounts.removeValue(forKey: item.category.id)
                    }

                    // Detect and cleanup removed images
                    if case .image(let id) = item.type {
                        // Ensure the image isn't still referenced by another item (rare but possible via duplicate detection bypass)
                        if !items.contains(where: { if case .image(let i) = $0.type { return i == id } else { return false } }) {
                            ImageStore.shared.delete(id: id)
                        }
                    }
                }
            }

            self.appNames = localAppNames
            self.categoryCounts = localCategoryCounts

            save()
        }
    }

    // Cache for O(1) app name lookup
    public private(set) var appNames: [String: String] = [:]
    @Published public private(set) var categoryCounts: [String: Int] = [:]
    private var changeCount = 0
    private let pasteboard = NSPasteboard.general
    private let persistenceManager = PersistenceManager.shared

    // Optimized Persistence URL
    private var persistenceURL: URL? {
        return persistenceManager.historyFileURL
    }

    // Legacy support structure for migration
    private struct LegacyHistoryItem: Codable {
        let id: UUID
        let content: String
        let type: LegacyItemType
        let date: Date
        let appBundleID: String?
        let appName: String?

        enum LegacyItemType: Codable {
            case text
            case link(URL)
            case image(Data)
        }
    }

    init() {
        // Load existing history
        load()
        // Save logo in background to avoid blocking main thread initialization
        DispatchQueue.global(qos: .utility).async {
            self.saveLogo()
        }
        
        // Start monitoring
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            self.checkForChanges()
        }
    }
    
    private func saveLogo() {
        DispatchQueue.global(qos: .utility).async {
            // 1. Save logo file inside the folder (as requested previously)
            guard let folderURL = PersistenceManager.shared.persistenceDirectory else { return }
            let logoURL = folderURL.appendingPathComponent("logo.png")
            
            // Try module first (SPM), then main (App Bundle)
            var resourceURL = Bundle.module.url(forResource: "logo", withExtension: "png")
            if resourceURL == nil {
                 resourceURL = Bundle.main.url(forResource: "logo", withExtension: "png")
            }
            
            // 2. Set the FOLDER ICON (Minimal Style)
            // Composite the app logo onto the standard folder icon
            let folderIcon = NSWorkspace.shared.icon(for: .folder)
            let newIcon = NSImage(size: folderIcon.size)
            
            newIcon.lockFocus()
            // Draw base folder
            folderIcon.draw(in: NSRect(origin: .zero, size: folderIcon.size))
            
            // Draw logo centered and scaled
            let scale: CGFloat = 0.6
            let logoSize = NSSize(width: folderIcon.size.width * scale, height: folderIcon.size.height * scale)
            let logoOrigin = NSPoint(
                x: (folderIcon.size.width - logoSize.width) / 2,
                y: (folderIcon.size.height - logoSize.height) / 2
            )
            
            appLogo.draw(in: NSRect(origin: logoOrigin, size: logoSize), from: .zero, operation: .sourceOver, fraction: 1.0)
            newIcon.unlockFocus()
            
            // Set icon on main thread as it's a UI operation
            DispatchQueue.main.async {
                NSWorkspace.shared.setIcon(newIcon, forFile: folderURL.path, options: [])
            }
        }
    }
    
    private func save() {
        let itemsToSave = self.items
        DispatchQueue.global(qos: .background).async {
            guard let url = self.persistenceURL else { return }
            do {
                let data = try JSONEncoder().encode(itemsToSave)
                // Atomic write prevents corruption if app crashes during write
                try data.write(to: url, options: .atomic)
                print("Saved \(itemsToSave.count) items to disk")
            } catch {
                print("Failed to save history: \(error)")
            }
        }
    }
    
    // Legacy support for migration
    private struct LegacyHistoryItem: Codable {
        let content: String
        let type: LegacyItemType
        let date: Date
        let appBundleID: String?
        let appName: String?

        enum LegacyItemType: Codable {
            case text
            case link(URL)
            case image(Data)
        }
    }

    private func load() {
        // Load in background to prevent blocking main thread (CRASH FIX)
        DispatchQueue.global(qos: .userInitiated).async {
            guard let url = self.persistenceURL else { return }

            if !FileManager.default.fileExists(atPath: url.path) { return }
            
            do {
                let data = try Data(contentsOf: url)
                
                // 1. Try decoding current format
                if let loaded = try? JSONDecoder().decode([HistoryItem].self, from: data) {
                    DispatchQueue.main.async {
                        // Merge loaded items to avoid replacing items added during async load
                        let existingIDs = Set(self.items.map { $0.id })
                        let newItems = loaded.filter { !existingIDs.contains($0.id) }
                        self.items.append(contentsOf: newItems)
                        print("Loaded \(loaded.count) items from disk, merged \(newItems.count)")
                    }
                    return
                }

                // 2. Try decoding legacy format and migrate
                print("Attempting migration from legacy format...")
                let legacyLoaded = try JSONDecoder().decode([LegacyHistoryItem].self, from: data)

                var migratedItemsBuffer = [HistoryItem?](repeating: nil, count: legacyLoaded.count)
                let lock = NSLock()

                DispatchQueue.concurrentPerform(iterations: legacyLoaded.count) { i in
                    let legacy = legacyLoaded[i]
                    let type: HistoryItem.ItemType
                    switch legacy.type {
                    case .text:
                        type = .text
                    case .link(let url):
                        type = .link(url)
                    case .image(let imageData):
                        // Save image to new store concurrently
                        if let id = ImageStore.shared.save(data: imageData) {
                            type = .image(id)
                        } else {
                            // Fallback if save fails, skip or handle error
                            print("Migration: Failed to save image for item \(legacy.id)")
                            return
                        }
                    }
                    var item = HistoryItem(content: legacy.content, type: type, date: legacy.date, appBundleID: legacy.appBundleID, appName: legacy.appName)
                    item.id = legacy.id

                    lock.lock()
                    migratedItemsBuffer[i] = item
                    lock.unlock()
                }

                let migratedItems = migratedItemsBuffer.compactMap { $0 }

                DispatchQueue.main.async {
                    let existingIDs = Set(self.items.map { $0.id })
                    let newItems = migratedItems.filter { !existingIDs.contains($0.id) }
                    self.items.append(contentsOf: newItems)
                    print("Migrated and loaded \(migratedItems.count) items from disk, merged \(newItems.count)")
                    // Trigger save to persist migration (will save new small JSON)
                    self.save()
                }

            } catch {
                print("Failed to load new format, trying legacy: \(error)")
                // 2. Try legacy format
                do {
                    let data = try Data(contentsOf: url)
                    let legacyItems = try JSONDecoder().decode([LegacyHistoryItem].self, from: data)
                    print("Found \(legacyItems.count) legacy items. Migrating...")

                    var newItemsBuffer = [HistoryItem?](repeating: nil, count: legacyItems.count)
                    let lock = NSLock()

                    DispatchQueue.concurrentPerform(iterations: legacyItems.count) { i in
                        let item = legacyItems[i]
                        let newType: HistoryItem.ItemType
                        switch item.type {
                        case .text:
                            newType = .text
                        case .link(let url):
                            newType = .link(url)
                        case .image(let data):
                            guard let uuid = ImageStore.shared.save(data: data) else { return }
                            newType = .image(uuid)
                        }

                        let newItem = HistoryItem(
                            content: item.content,
                            type: newType,
                            date: item.date,
                            appBundleID: item.appBundleID,
                            appName: item.appName
                        )
                        var finalItem = newItem
                        finalItem.id = item.id

                        lock.lock()
                        newItemsBuffer[i] = finalItem
                        lock.unlock()
                    }

                    let newItems = newItemsBuffer.compactMap { $0 }

                    // Update UI and Save converted
                    DispatchQueue.main.async {
                        let existingIDs = Set(self.items.map { $0.id })
                        let itemsToMerge = newItems.filter { !existingIDs.contains($0.id) }
                        self.items.append(contentsOf: itemsToMerge)
                        print("Migrated \(newItems.count) legacy items to new format, merged \(itemsToMerge.count)")
                        self.save()
                    }
                } catch {
                    print("Failed to load history (legacy): \(error)")
                }
            }
        }
    }

    func checkForChanges() {
        if pasteboard.changeCount != changeCount {
            changeCount = pasteboard.changeCount
            
            // Capture source app
            let frontmost = NSWorkspace.shared.frontmostApplication
            let bundleID = frontmost?.bundleIdentifier
            let appName = frontmost?.localizedName
            
            // Ignore our own pasteboard changes
            if bundleID == Bundle.main.bundleIdentifier {
                return
            }
            
            // 1. Check for Files (Finder)
            var handledAsFile = false
            if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let firstURL = urls.first {
                // Is it an image file?
                // OPTIMIZATION: Check extension first to avoid main thread I/O
                let ext = firstURL.pathExtension
                if !ext.isEmpty, let utType = UTType(filenameExtension: ext), utType.conforms(to: .image) {
                    
                    // Load in background to avoid blocking main thread
                    DispatchQueue.global(qos: .userInitiated).async {
                        // Double check with resource values (robust check off main thread)
                        guard let typeID = try? firstURL.resourceValues(forKeys: [.typeIdentifierKey]).typeIdentifier,
                              let fileType = UTType(typeID),
                              fileType.conforms(to: .image) else { return }

                        if let data = try? Data(contentsOf: firstURL) {
                            DispatchQueue.main.async {
                                // Check duplicate
                                if let first = self.items.first, case .image(let oldData) = first.type, oldData.count == data.count { return }

                                let newItem = HistoryItem(content: firstURL.lastPathComponent, type: .image(data), appBundleID: bundleID, appName: appName)
                                print("Detected file copy: Image from \(appName ?? "Unknown")")
                                self.items.insert(newItem, at: 0)
                            }
                        }
                    }
                    return
                }
            }
            
            if handledAsFile { return }

            // 2. Check for Images (TIFF/PNG from apps)
            // Use readObjects(forClasses: [NSImage.self]) for better coverage
            if pasteboard.canReadObject(forClasses: [NSImage.self], options: nil),
               let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
               let firstImage = images.first,
               let tiffData = firstImage.tiffRepresentation {
                 
                 // Check duplicate by loading old data
                 if let first = items.first, case .image(let oldID) = first.type,
                    let oldData = ImageStore.shared.load(id: oldID),
                    oldData.count == tiffData.count { return }
                 
                 if let imageID = ImageStore.shared.save(data: tiffData) {
                     let newItem = HistoryItem(content: "Image Clip", type: .image(imageID), appBundleID: bundleID, appName: appName)
                     print("Detected image copy from \(appName ?? "Unknown")")
                     DispatchQueue.main.async { self.items.insert(newItem, at: 0) }
                 }
                 return
            }

        // 3. Check for Strings/URLs
        if let str = pasteboard.string(forType: .string) {
            if let first = items.first, first.content == str { return }

            let type: HistoryItem.ItemType
            if let url = URL(string: str), url.scheme != nil, url.host != nil {
                type = .link(url)
            } else {
                type = .text
            }

            let newItem = HistoryItem(content: str, type: type, appBundleID: bundleID, appName: appName)
            print("Detected text/link copy from \(appName ?? "Unknown")")
            DispatchQueue.main.async { self.items.insert(newItem, at: 0) }
        }
    }
    
    }
    func copyItem(_ item: HistoryItem) {
        pasteboard.clearContents()
        var success = false
        
        switch item.type {
        case .text, .link:
            success = pasteboard.writeObjects([item.content as NSString])
        case .image(let id):
            if let data = ImageStore.shared.load(id: id),
               let image = NSImage(data: data) {
                success = pasteboard.writeObjects([image])
            }
        }
        
        if success {
            print("Successfully wrote to clipboard")
            // Update local changeCount to match the new pasteboard state
            // to avoid detecting our own write as a new change.
            // Update changeCount to ignore this self-induced change
            self.changeCount = pasteboard.changeCount
        } else {
            print("Failed to write to clipboard")
        }
    }
    func deleteItems(withIDs idsToDelete: Set<UUID>) {
        items.removeAll { idsToDelete.contains($0.id) }
    }

}

// Legacy structure for migration
private struct LegacyHistoryItem: Codable {
    let content: String
    let type: LegacyItemType
    let date: Date
    let appBundleID: String?
    let appName: String?

    enum LegacyItemType: Codable {
        case text
        case link(URL)
        case image(Data)
    }
}
