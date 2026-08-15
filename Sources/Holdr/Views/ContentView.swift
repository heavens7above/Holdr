// Made and Dev by Sam
import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var clipboardMonitor: ClipboardMonitor
    @EnvironmentObject var appDiscovery: AppDiscovery
    @State private var selectedCategory: HistoryItem.Category? = .all
    // We don't need separate selectedAppID now, using Category enum
    
    @State private var searchText = ""
    @State private var showCopyFeedback = false
    @State private var filteredItems: [HistoryItem] = []

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selectedCategory, clipboardMonitor: clipboardMonitor)
        } detail: {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()
                
                if filteredItems.isEmpty {
                    if searchText.isEmpty {
                        VStack(spacing: 16) {
                            Image(systemName: "clipboard")
                                .font(.system(size: 60))
                                .foregroundColor(.secondary.opacity(0.5))
                                .accessibilityHidden(true)
                            Text("No clippings found")
                                .font(.title2)
                                .fontWeight(.medium)
                                .foregroundColor(.secondary)
                            Text("Copy text or images to see them here.")
                                .font(.callout)
                                .foregroundColor(.secondary.opacity(0.8))
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        VStack(spacing: 16) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 60))
                                .foregroundColor(.secondary.opacity(0.5))
                                .accessibilityHidden(true)
                            Text("No matches found")
                                .font(.title2)
                                .fontWeight(.medium)
                                .foregroundColor(.secondary)
                            Text("No clips match \"\(searchText)\"")
                                .font(.callout)
                                .foregroundColor(.secondary.opacity(0.8))
                                .multilineTextAlignment(.center)

                            Button("Clear Search") {
                                searchText = ""
                            }
                            .buttonStyle(.bordered)
                            .keyboardShortcut(.escape, modifiers: [])
                            .help("Press Escape to clear search")
                            .accessibilityLabel("Clear search criteria")
                        }
                        .padding()
                    }
                } else {
                    List {
                        ForEach(filteredItems) { item in
                            Button(action: { copyToClipboard(item) }) {
                                ClipCardView(item: item)
                            }
                            .buttonStyle(.plain)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .contextMenu {
                                Button(action: { copyToClipboard(item) }) {
                                    Label("Copy", systemImage: "doc.on.doc")
                                }
                                Button(role: .destructive, action: { deleteItem(item) }) {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .onDrag {
                                switch item.type {
                                case .text, .link:
                                    return NSItemProvider(object: item.content as NSString)
                                case .image(let id):
                                    if let data = ImageStore.shared.load(id: id) {
                                        return NSItemProvider(item: data as NSData, typeIdentifier: "public.tiff")
                                    } else {
                                        return NSItemProvider()
                                    }
                                }
                            }
                        }
                        .onDelete(perform: deleteItems)
                    }
                    .listStyle(.plain)
                }
                
                // Copy Feedback Toast
                if showCopyFeedback {
                    VStack {
                        Spacer()
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Copied to Clipboard")
                        }
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.75))
                                .shadow(radius: 10)
                        )
                        .padding(.bottom, 30)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    .zIndex(100)
                    .accessibilityHidden(true)
                }
            }
            .navigationTitle(selectedCategory?.rawValue ?? "All")
            .searchable(text: $searchText, placement: .toolbar, prompt: "Search clippings")
            .onChange(of: showCopyFeedback) { show in
                if show {
                    NSAccessibility.post(
                        element: NSApp,
                        notification: .announcement,
                        userInfo: [.announcement: "Copied to clipboard"]
                    )
                }
            }
            .onAppear { updateFilteredItems() }
            .onChange(of: searchText) { _ in updateFilteredItems() }
            .onChange(of: selectedCategory) { _ in updateFilteredItems() }
            .onChange(of: clipboardMonitor.items) { _ in updateFilteredItems() }
        }
        .frame(minWidth: 600, minHeight: 400)
    }
    
    private func updateFilteredItems() {
        let currentSearchText = searchText
        let currentCategory = selectedCategory ?? .all

        filteredItems = clipboardMonitor.items.filter { item in
            // 1. Check search text (faster fail if it doesn't match)
            if !currentSearchText.isEmpty {
                if !item.content.localizedCaseInsensitiveContains(currentSearchText) {
                    return false
                }
            }

            // 2. Check category filter
            switch currentCategory {
            case .all: return true
            case .text: return item.category == .text
            case .link: return item.category == .link
            case .image: return item.category == .image
            case .app(let bundleID): return item.appBundleID == bundleID
            }
        }
    }

    private func copyToClipboard(_ item: HistoryItem) {
        clipboardMonitor.copyItem(item)

        // Post accessibility announcement
        let announcement = "Copied to clipboard"
        NSAccessibilityPostNotificationWithUserInfo(
            NSApp.mainWindow ?? NSApp,
            .announcementRequested,
            [.announcement: announcement]
        )

        withAnimation(.spring()) {
            showCopyFeedback = true
        }
        
        // Hide after delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation {
                showCopyFeedback = false
            }
        }
    }
    
    private func deleteItems(at offsets: IndexSet) {
        let currentFilteredItems = filteredItems
        var idsToDelete = Set<UUID>(minimumCapacity: offsets.count)
        for index in offsets {
            idsToDelete.insert(currentFilteredItems[index].id)
        }
        clipboardMonitor.deleteItems(withIDs: idsToDelete)
    }
    
    private func deleteItem(_ item: HistoryItem) {
        clipboardMonitor.deleteItems(withIDs: [item.id])
    }
}
