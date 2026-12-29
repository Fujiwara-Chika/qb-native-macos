import SwiftUI

struct SidebarView: View {
    @Environment(Store.self) private var store
    @Binding var selection: SidebarFilter

    @State private var statusExpanded = true
    @State private var categoriesExpanded = true
    @State private var tagsExpanded = true

    var body: some View {
        List(selection: $selection) {
            Section(isExpanded: $statusExpanded) {
                ForEach(SidebarFilter.statusFilters) { filter in
                    row(filter)
                }
            } header: {
                sectionHeader("状态", expanded: statusExpanded)
            }

            if !store.sidebarCategories.isEmpty {
                Section(isExpanded: $categoriesExpanded) {
                    ForEach(store.sidebarCategories, id: \.self) { category in
                        row(.category(category))
                    }
                } header: {
                    sectionHeader("分类", expanded: categoriesExpanded)
                }
            }

            if !store.sidebarTags.isEmpty {
                Section(isExpanded: $tagsExpanded) {
                    ForEach(store.sidebarTags, id: \.self) { tag in
                        row(.tag(tag))
                    }
                } header: {
                    sectionHeader("标签", expanded: tagsExpanded)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 196, ideal: 212, max: 280)
    }

    private func sectionHeader(_ title: String, expanded: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .rotationEffect(.degrees(expanded ? 0 : -90))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
        .padding(.top, 2)
    }

    private func row(_ filter: SidebarFilter) -> some View {
        HStack(spacing: 7) {
            Image(systemName: filter.symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(iconColor(filter))
                .frame(width: 18)
            Text(filter.title)
                .font(.system(size: 12.5))
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(countText(filter))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .tag(filter)
    }

    private func iconColor(_ filter: SidebarFilter) -> Color {
        switch filter {
        case .all: return .accentColor
        case .downloading, .stalledDownloading, .running: return .accentColor
        case .seeding, .stalledUploading, .completed, .active: return .green
        case .stopped, .inactive, .stalled, .moving: return .secondary
        case .checking: return .orange
        case .error: return .red
        case .category: return .accentColor
        case .tag: return .secondary
        }
    }

    private func countText(_ filter: SidebarFilter) -> String {
        let n = store.counts[filter.key] ?? 0
        return "\(n)"
    }
}
