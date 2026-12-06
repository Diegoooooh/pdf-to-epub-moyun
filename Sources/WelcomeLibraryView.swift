import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 启动页：macOS 26 Tahoe 风格悬浮圆角 Liquid Glass 左侧书库侧边栏 + 右侧「开始导入 / 书籍详情」工作区
struct WelcomeLibraryView: View {
    @ObservedObject var vm: AppViewModel
    @Binding var isDropTargeted: Bool

    enum LibraryCategory: Hashable {
        case all
        case starred
        case drafts
        case exported
        case folder(UUID)
    }

    @State private var selectedCategory: LibraryCategory = .all
    @State private var selectedEntryID: UUID? = nil
    @State private var searchText: String = ""
    @State private var editingDescriptionText: String = ""

    // Folder creation & rename sheets/popovers
    @State private var showNewFolderSheet: Bool = false
    @State private var newFolderName: String = ""
    @State private var newFolderColor: String = "teal"
    @State private var pendingAssignEntryIDAfterCreate: UUID? = nil

    @State private var renamingFolder: BookFolder? = nil
    @State private var renameFolderText: String = ""

    // Drag-and-drop hover state
    @State private var hoveredDropCategory: LibraryCategory? = nil
    @State private var hoveredEntryID: UUID? = nil
    @State private var isDetailCoverHovered: Bool = false
    @State private var isDetailCoverDropTargeted: Bool = false
    @State private var showDetailCoverPopover: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let folderPalette: [(id: String, label: String, color: Color)] = [
        ("teal", "青墨", .teal),
        ("blue", "海蓝", .blue),
        ("indigo", "靛蓝", .indigo),
        ("purple", "绛紫", .purple),
        ("orange", "琥珀", .orange),
        ("pink", "绯红", .pink),
        ("green", "竹青", .green)
    ]

    private func folderColor(for name: String) -> Color {
        Self.folderPalette.first(where: { $0.id == name })?.color ?? .teal
    }

    private func folderName(for id: UUID?) -> String? {
        guard let id = id else { return nil }
        return vm.bookFolders.first(where: { $0.id == id })?.name
    }

    private func folderObject(for id: UUID?) -> BookFolder? {
        guard let id = id else { return nil }
        return vm.bookFolders.first(where: { $0.id == id })
    }

    private var selectedEntry: ConversionHistoryEntry? {
        guard let sid = selectedEntryID else { return nil }
        return vm.historyEntries.first(where: { $0.id == sid })
    }

    private var filteredEntries: [ConversionHistoryEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return vm.historyEntries.filter { entry in
            // 1. Category filter
            let matchesCategory: Bool = {
                switch selectedCategory {
                case .all:
                    return true
                case .starred:
                    return entry.isStarred
                case .drafts:
                    return entry.lastExportedEPUBPath == nil
                case .exported:
                    return entry.lastExportedEPUBPath != nil
                case .folder(let fid):
                    return entry.folderID == fid
                }
            }()
            guard matchesCategory else { return false }

            // 2. Real-time search across title, author, and folder name
            if q.isEmpty { return true }
            if entry.title.lowercased().contains(q) { return true }
            if entry.author.lowercased().contains(q) { return true }
            if let fName = folderName(for: entry.folderID), fName.lowercased().contains(q) { return true }
            return false
        }
    }

    var body: some View {
        ZStack {
            // Subtle Tahoe-inspired ambient canvas so the floating Liquid Glass sidebar genuinely refracts depth
            ambientCanvasBackground

            HStack(spacing: 18) {
                // LEFT: Floating Rounded Liquid Glass Sidebar (Search + Categories + Rich Book Collection)
                floatingLiquidGlassSidebar
                    .frame(width: 356)
                    .frame(maxHeight: .infinity)

                // RIGHT: Main Workspace (Default: Start Import | Selected Book Detail Card)
                rightWorkspacePanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .padding(.top, 10)
        }
        .sheet(isPresented: $showNewFolderSheet) {
            newFolderDialog
        }
        .sheet(item: $renamingFolder) { folder in
            renameFolderDialog(folder: folder)
        }
    }

    // MARK: - Ambient Tahoe Aurora Canvas Background (Calm Breathing Glow)

    private var isAIAmbientMode: Bool {
        selectedEntry == nil && vm.selectedImportMode != .offlineOnly
    }

    private var ambientCanvasBackground: some View {
        AmbientAuroraBackgroundView(isAIMode: isAIAmbientMode)
    }

    // MARK: - Left Floating Rounded Liquid Glass Sidebar (macOS 26 Tahoe Style)

    private var floatingLiquidGlassSidebar: some View {
        VStack(spacing: 0) {
            // 1. Sidebar Header + Quick Actions
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.teal)
                    Text("墨韵书库")
                        .font(.system(size: 14, weight: .bold))
                }

                Spacer()

                Button {
                    pendingAssignEntryIDAfterCreate = nil
                    newFolderName = ""
                    newFolderColor = "teal"
                    showNewFolderSheet = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("新建自定义文件夹")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // 2. Liquid Glass Capsule Search Bar (Title / Author / Folder)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("搜索书名、作者或分类…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.62))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.24 : 0.85),
                                Color.primary.opacity(0.10)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            // 3. Smart Categories + Custom Folders Strip
            categoryCollectionArea
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                .frame(height: 0.8)
                .padding(.horizontal, 12)

            // 4. Current Filter Subheader
            HStack {
                Text(currentCategoryTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(filteredEntries.count) 本")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)

            // 5. Information-Rich Scrollable Book Collection List
            if filteredEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: searchText.isEmpty ? "books.vertical" : "magnifyingglass")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary.opacity(0.55))
                    Text(searchText.isEmpty ? "此分类暂无书籍" : "未找到匹配「\(searchText)」的书籍")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !searchText.isEmpty {
                        Button("清除搜索") { searchText = "" }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, 24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredEntries) { entry in
                            sidebarBookCard(entry)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
            }
        }
        .background(liquidGlassSurface(cornerRadius: 22))
    }

    // MARK: - Smart Categories & Custom Folders

    private var currentCategoryTitle: String {
        switch selectedCategory {
        case .all: return "全部书籍"
        case .starred: return "星标收藏"
        case .drafts: return "编辑草稿"
        case .exported: return "已导出 EPUB"
        case .folder(let fid): return folderName(for: fid) ?? "文件夹"
        }
    }

    private var categoryCollectionArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 2x2 Compact Glass Smart Collection Pills
            let allCount = vm.historyEntries.count
            let starCount = vm.historyEntries.filter(\.isStarred).count
            let draftCount = vm.historyEntries.filter { $0.lastExportedEPUBPath == nil }.count
            let exportedCount = vm.historyEntries.filter { $0.lastExportedEPUBPath != nil }.count

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                smartCategoryPill(category: .all, title: "全部书籍", icon: "tray.full.fill", tint: .teal, count: allCount)
                smartCategoryPill(category: .starred, title: "星标收藏", icon: "star.fill", tint: .orange, count: starCount, acceptsStarDrop: true)
                smartCategoryPill(category: .drafts, title: "编辑草稿", icon: "doc.text.fill", tint: .blue, count: draftCount)
                smartCategoryPill(category: .exported, title: "已导出", icon: "checkmark.seal.fill", tint: .green, count: exportedCount)
            }

            // Custom Folders Section
            HStack {
                Text("自定义文件夹")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if vm.bookFolders.isEmpty {
                    Button {
                        pendingAssignEntryIDAfterCreate = nil
                        newFolderName = ""
                        newFolderColor = "teal"
                        showNewFolderSheet = true
                    } label: {
                        Text("+ 新建")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.teal)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)

            if !vm.bookFolders.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(vm.bookFolders) { folder in
                            customFolderChip(folder)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    private func smartCategoryPill(
        category: LibraryCategory,
        title: String,
        icon: String,
        tint: Color,
        count: Int,
        acceptsStarDrop: Bool = false
    ) -> some View {
        let isSelected = (selectedCategory == category)
        let isDropHover = (hoveredDropCategory == category)

        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedCategory = category
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : tint)
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text("\(count)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? .white.opacity(0.90) : .secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(
                        isSelected
                        ? AnyShapeStyle(LinearGradient(colors: [tint, tint.opacity(0.82)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        : AnyShapeStyle(colorScheme == .dark ? Color.white.opacity(isDropHover ? 0.16 : 0.06) : Color.white.opacity(isDropHover ? 0.85 : 0.45))
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isDropHover ? tint : (isSelected ? Color.white.opacity(0.32) : Color.primary.opacity(0.08)),
                        lineWidth: isDropHover ? 1.6 : 0.8
                    )
            )
            .shadow(color: isSelected ? tint.opacity(0.24) : .clear, radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .dropDestination(for: String.self) { items, _ in
            guard acceptsStarDrop,
                  let raw = items.first,
                  let entryID = UUID(uuidString: raw),
                  let entry = vm.historyEntries.first(where: { $0.id == entryID }) else { return false }
            if !entry.isStarred {
                vm.toggleHistoryEntryStar(entryID: entryID)
            }
            return true
        } isTargeted: { targeting in
            if acceptsStarDrop {
                hoveredDropCategory = targeting ? category : (hoveredDropCategory == category ? nil : hoveredDropCategory)
            }
        }
    }

    private func customFolderChip(_ folder: BookFolder) -> some View {
        let cat = LibraryCategory.folder(folder.id)
        let isSelected = (selectedCategory == cat)
        let isDropHover = (hoveredDropCategory == cat)
        let tint = folderColor(for: folder.colorName)
        let count = vm.historyEntries.filter { $0.folderID == folder.id }.count

        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedCategory = cat
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: folder.iconName)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? .white : tint)
                Text(folder.name)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(isSelected ? .white.opacity(0.88) : .secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(
                Capsule()
                    .fill(
                        isSelected
                        ? AnyShapeStyle(tint)
                        : AnyShapeStyle(colorScheme == .dark ? Color.white.opacity(isDropHover ? 0.18 : 0.07) : Color.white.opacity(isDropHover ? 0.90 : 0.52))
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isDropHover ? tint : (isSelected ? Color.white.opacity(0.32) : tint.opacity(0.28)),
                        lineWidth: isDropHover ? 1.8 : 0.8
                    )
            )
            .scaleEffect(isDropHover ? 1.04 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isDropHover)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let entryID = UUID(uuidString: raw) else { return false }
            vm.assignHistoryEntry(entryID: entryID, toFolder: folder.id)
            return true
        } isTargeted: { targeting in
            hoveredDropCategory = targeting ? cat : (hoveredDropCategory == cat ? nil : hoveredDropCategory)
        }
        .contextMenu {
            Button {
                renameFolderText = folder.name
                renamingFolder = folder
            } label: {
                Label("重命名文件夹", systemImage: "pencil")
            }
            Button(role: .destructive) {
                if selectedCategory == cat {
                    selectedCategory = .all
                }
                vm.deleteBookFolder(id: folder.id)
            } label: {
                Label("删除文件夹", systemImage: "trash")
            }
        }
    }

    // MARK: - Information-Rich Sidebar Book Card (Drag + Context Menu + Single/Double Click)

    private func sidebarBookCard(_ entry: ConversionHistoryEntry) -> some View {
        let isSelected = (selectedEntryID == entry.id)
        let isHovered = (hoveredEntryID == entry.id)
        let assignedFolder = folderObject(for: entry.folderID)
        let isDark = (colorScheme == .dark)

        let cardFill: Color = {
            if isSelected {
                return isDark ? Color.teal.opacity(0.22) : Color.teal.opacity(0.12)
            }
            if isHovered {
                return isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.68)
            }
            return isDark ? Color.white.opacity(0.035) : Color.white.opacity(0.42)
        }()

        let cardStroke: Color = isSelected
            ? Color.teal.opacity(0.55)
            : (isDark ? Color.white.opacity(0.10) : Color.white.opacity(0.75))

        return sidebarBookCardContent(entry: entry, isHovered: isHovered, assignedFolder: assignedFolder)
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(cardFill))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(cardStroke, lineWidth: isSelected ? 1.2 : 0.8))
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .onHover { inside in
                hoveredEntryID = inside ? entry.id : (hoveredEntryID == entry.id ? nil : hoveredEntryID)
            }
            .onTapGesture(count: 2) {
                vm.openHistoryEntry(entry)
            }
            .onTapGesture(count: 1) {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    selectedEntryID = entry.id
                }
            }
            .draggable(entry.id.uuidString) {
                HStack(spacing: 6) {
                    Image(systemName: "book.closed.fill").foregroundStyle(.teal)
                    Text(entry.title).font(.caption).lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
            }
            .contextMenu {
                bookContextMenu(for: entry)
            }
    }

    private func sidebarBookCardContent(
        entry: ConversionHistoryEntry,
        isHovered: Bool,
        assignedFolder: BookFolder?
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                if let data = entry.coverThumbnailData, let nsImg = NSImage(data: data) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.teal.opacity(0.14))
                        .overlay(
                            Image(systemName: "book.closed.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.teal)
                        )
                }
            }
            .frame(width: 42, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 5) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    Button {
                        vm.toggleHistoryEntryStar(entryID: entry.id)
                    } label: {
                        Image(systemName: entry.isStarred ? "star.fill" : "star")
                            .font(.system(size: 11))
                            .foregroundStyle(entry.isStarred ? .orange : .secondary.opacity(isHovered ? 0.85 : 0.35))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .help(entry.isStarred ? "取消星标" : "标星收藏")
                }

                Text(entry.author)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if let f = assignedFolder {
                        let fColor = folderColor(for: f.colorName)
                        HStack(spacing: 3) {
                            Image(systemName: f.iconName)
                                .font(.system(size: 9))
                            Text(f.name)
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(fColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(fColor.opacity(0.13)))
                    }

                    Text("\(entry.chapterCount) 章 · \(entry.totalPages) 页")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(Self.dateFormatter.string(from: entry.lastModified))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary.opacity(0.82))
                        .monospacedDigit()
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
        }
    }

    @ViewBuilder
    private func bookContextMenu(for entry: ConversionHistoryEntry) -> some View {
        Button {
            vm.openHistoryEntry(entry)
        } label: {
            Label("打开继续编辑", systemImage: "pencil.and.outline")
        }

        Button {
            vm.toggleHistoryEntryStar(entryID: entry.id)
        } label: {
            Label(entry.isStarred ? "取消星标" : "标星收藏", systemImage: entry.isStarred ? "star.slash" : "star.fill")
        }

        Menu {
            ForEach(vm.bookFolders) { folder in
                Button {
                    vm.assignHistoryEntry(entryID: entry.id, toFolder: folder.id)
                } label: {
                    Label(folder.name, systemImage: entry.folderID == folder.id ? "checkmark.circle.fill" : folder.iconName)
                }
            }
            if !vm.bookFolders.isEmpty {
                Divider()
            }
            if entry.folderID != nil {
                Button {
                    vm.assignHistoryEntry(entryID: entry.id, toFolder: nil)
                } label: {
                    Label("移出当前文件夹", systemImage: "folder.badge.minus")
                }
            }
            Button {
                pendingAssignEntryIDAfterCreate = entry.id
                newFolderName = ""
                newFolderColor = "teal"
                showNewFolderSheet = true
            } label: {
                Label("新建文件夹并移入…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("移动到文件夹", systemImage: "folder")
        }

        Menu {
            Button {
                vm.pickCoverImage(forEntryID: entry.id)
            } label: {
                Label("选择本地图片…", systemImage: "photo.on.rectangle")
            }
            if let src = entry.sourcePDFPath, FileManager.default.fileExists(atPath: src) {
                Button {
                    vm.openPDFCoverPagePicker(forEntryID: entry.id)
                } label: {
                    Label("从原 PDF 选页截取…", systemImage: "doc.viewfinder")
                }
                Button {
                    vm.restoreDefaultCover(forEntryID: entry.id)
                } label: {
                    Label("恢复默认封面（第 1 页）", systemImage: "arrow.counterclockwise")
                }
            }
        } label: {
            Label("更改封面", systemImage: "photo")
        }

        if let epubPath = entry.lastExportedEPUBPath {
            Button {
                vm.revealExportedEPUB(path: epubPath)
            } label: {
                Label("定位已导出 EPUB", systemImage: "doc.viewfinder")
            }
        }

        Divider()

        Button(role: .destructive) {
            if selectedEntryID == entry.id {
                selectedEntryID = nil
            }
            vm.deleteHistoryEntry(entry)
        } label: {
            Label("删除此存档", systemImage: "trash")
        }
    }

    private func statusBadge(isExported: Bool) -> some View {
        Text(isExported ? "已导出" : "草稿")
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(isExported ? Color.green.opacity(0.15) : Color.orange.opacity(0.15)))
            .foregroundStyle(isExported ? .green : .orange)
    }

    // MARK: - Right Workspace Panel (Default: Start Import | Selected Book Detail Card)

    @ViewBuilder
    private var rightWorkspacePanel: some View {
        if let entry = selectedEntry {
            selectedBookDetailCard(entry)
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else {
            startImportCard
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
        }
    }

    // MARK: - Right View A: Start Import Workspace

    private var startImportCard: some View {
        VStack {
            Spacer(minLength: 0)

            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.10) : Color.clear)
                    .background(liquidGlassSurface(cornerRadius: 24))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.28),
                                style: StrokeStyle(lineWidth: isDropTargeted ? 2.2 : 1.4, dash: [8, 6])
                            )
                            .padding(8)
                    )

                VStack(spacing: 20) {
                    VStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [Color.teal.opacity(0.22), Color.teal.opacity(0.06)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 68, height: 68)
                            Image(systemName: "books.vertical.fill")
                                .font(.system(size: 30))
                                .foregroundStyle(.teal)
                        }

                        Text("墨韵EPUB")
                            .font(.system(size: 24, weight: .bold))
                        Text("开始导入 PDF 或 EPUB，打造 Kindle 精排电子书")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }

                    // 2-Mode PDF Import Selector
                    VStack(spacing: 9) {
                        ForEach(PDFImportMode.allCases) { mode in
                            let isSelected = (vm.selectedImportMode == mode)
                            let accent: Color = (mode == .offlineOnly ? .teal : .purple)
                            Button {
                                vm.selectedImportMode = mode
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(isSelected ? accent : .secondary)
                                    Image(systemName: mode.iconName)
                                        .frame(width: 18)
                                        .foregroundStyle(accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mode.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text(mode.shortTag)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 13)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isSelected ? accent.opacity(0.11) : Color.primary.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(isSelected ? accent.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                        }

                        if vm.selectedImportMode != .offlineOnly {
                            HStack(spacing: 6) {
                                let ocrReady = vm.geminiConfig.hasActiveOCRKey
                                let textReady = vm.geminiConfig.hasTextKey
                                Image(systemName: ocrReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(ocrReady ? .green : .orange)
                                Text("OCR：\(ocrReady ? vm.geminiConfig.activeOCRDisplayName : "未配置")  |  精排：\(textReady ? vm.geminiConfig.modelName : "未配置")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Button("API 设置") {
                                    vm.preferredAPISettingsTab = ocrReady ? 1 : 0
                                    vm.showGeminiSettingsSheet = true
                                }
                                .buttonStyle(.link)
                                .font(.caption2)
                            }
                            .padding(.horizontal, 4)
                        }
                    }

                    VStack(spacing: 10) {
                        Button {
                            vm.openPDFPanel()
                        } label: {
                            Label("选择 PDF / EPUB 开始导入", systemImage: "folder.badge.plus")
                                .font(.system(size: 13.5, weight: .semibold))
                                .frame(minWidth: 230)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)
                        .controlSize(.large)

                        HStack(spacing: 10) {
                            Toggle(isOn: $vm.geminiConfig.enableFootnoteExtraction) {
                                Text("识别脚注")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.62))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        vm.geminiConfig.enableFootnoteExtraction ? Color.teal.opacity(0.38) : Color.primary.opacity(0.10),
                                        lineWidth: 0.9
                                    )
                            )
                            .onChange(of: vm.geminiConfig.enableFootnoteExtraction) { _, _ in
                                vm.geminiConfig.save()
                            }
                            .help(vm.geminiConfig.enableFootnoteExtraction
                                  ? "已开启：自动识别并生成 Kindle 弹窗脚注（已启用省 Token 精准复核）"
                                  : "已关闭：跳过脚注排版与 AI 复核，自动删去正文注码与页底注释，仅保留纯净正文")

                            HStack(spacing: 2) {
                                Button {
                                    vm.defaultWritingMode = .horizontal
                                } label: {
                                    Text("输出横排")
                                        .font(.system(size: 11.5, weight: vm.defaultWritingMode == .horizontal ? .semibold : .regular))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            Capsule()
                                                .fill(vm.defaultWritingMode == .horizontal ? Color.teal : Color.clear)
                                        )
                                        .foregroundStyle(vm.defaultWritingMode == .horizontal ? .white : .primary)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    vm.defaultWritingMode = .verticalRTL
                                } label: {
                                    Text("输出竖排")
                                        .font(.system(size: 11.5, weight: vm.defaultWritingMode == .verticalRTL ? .semibold : .regular))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            Capsule()
                                                .fill(vm.defaultWritingMode == .verticalRTL ? Color.teal : Color.clear)
                                        )
                                        .foregroundStyle(vm.defaultWritingMode == .verticalRTL ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(2.5)
                            .background(
                                Capsule()
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.62))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        vm.defaultWritingMode == .verticalRTL ? Color.teal.opacity(0.42) : Color.primary.opacity(0.10),
                                        lineWidth: 0.9
                                    )
                            )
                            .help(vm.defaultWritingMode == .verticalRTL
                                  ? "输出传统竖排 EPUB：标准右翻、直角引号「」『』、1-2位数字纵中横、古籍典雅风格与浅灰楷体夹注"
                                  : "输出标准现代横排 EPUB（导入后仍可在工作台随时一键切换横/竖排）")
                        }
                    }

                    Text("支持直接拖拽 .pdf / .epub 文件到窗口任意位置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(30)
            }
            .frame(maxWidth: 540, maxHeight: 510)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right View B: Selected Book Detail & Action Card

    private func selectedBookDetailCard(_ entry: ConversionHistoryEntry) -> some View {
        VStack {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 20) {
                // Top Bar: Back to Start Import + Star Toggle
                HStack {
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            selectedEntryID = nil
                        }
                    } label: {
                        Label("返回开始导入", systemImage: "chevron.left")
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        vm.toggleHistoryEntryStar(entryID: entry.id)
                    } label: {
                        Label(entry.isStarred ? "已标星" : "标星收藏", systemImage: entry.isStarred ? "star.fill" : "star")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(entry.isStarred ? .orange : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(Capsule().fill(entry.isStarred ? Color.orange.opacity(0.14) : Color.primary.opacity(0.05)))
                    }
                    .buttonStyle(.plain)
                }

                // Cover + Core Title Info (Compact Header)
                HStack(alignment: .center, spacing: 18) {
                    Button {
                        showDetailCoverPopover = true
                    } label: {
                        ZStack(alignment: .bottom) {
                            if let data = entry.coverThumbnailData, let nsImg = NSImage(data: data) {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color.teal.opacity(0.14))
                                    .overlay(
                                        Image(systemName: "book.closed.fill")
                                            .font(.system(size: 32))
                                            .foregroundStyle(.teal)
                                    )
                            }

                            if isDetailCoverHovered || isDetailCoverDropTargeted {
                                HStack(spacing: 3) {
                                    Image(systemName: "photo")
                                        .font(.system(size: 9.5))
                                    Text(isDetailCoverDropTargeted ? "松手更换" : "更换封面")
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.62))
                            }
                        }
                        .frame(width: 92, height: 130)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isDetailCoverDropTargeted ? Color.teal : Color.primary.opacity(0.15), lineWidth: isDetailCoverDropTargeted ? 2.2 : 1)
                        )
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .onHover { isDetailCoverHovered = $0 }
                    .onDrop(of: [.fileURL, .image], isTargeted: $isDetailCoverDropTargeted) { providers in
                        vm.applyDroppedCoverImage(from: providers, forEntryID: entry.id)
                    }
                    .popover(isPresented: $showDetailCoverPopover, arrowEdge: .trailing) {
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                showDetailCoverPopover = false
                                vm.pickCoverImage(forEntryID: entry.id)
                            } label: {
                                Label("选择本地图片…", systemImage: "photo.on.rectangle")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if let src = entry.sourcePDFPath, FileManager.default.fileExists(atPath: src) {
                                Button {
                                    showDetailCoverPopover = false
                                    vm.openPDFCoverPagePicker(forEntryID: entry.id)
                                } label: {
                                    Label("从原 PDF 选页截取…", systemImage: "doc.viewfinder")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                Divider()
                                Button {
                                    showDetailCoverPopover = false
                                    vm.restoreDefaultCover(forEntryID: entry.id)
                                } label: {
                                    Label("恢复默认封面（第 1 页）", systemImage: "arrow.counterclockwise")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(10)
                        .frame(width: 190)
                    }
                    .help("点击更换封面，或直接把图片拖到封面上")

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            statusBadge(isExported: entry.lastExportedEPUBPath != nil)
                            if entry.ocrPageCount > 0 {
                                Text("含 OCR \(entry.ocrPageCount) 页")
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                                    .foregroundStyle(.orange)
                            }
                        }

                        Text(entry.title)
                            .font(.system(size: 20, weight: .bold))
                            .lineLimit(2)

                        Text(entry.author)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                // Editorial Songti Book Description Card (Editable & Auto-Saved)
                bookDescriptionCard(entry)

                // Left-Aligned Folder Selector Row
                HStack(spacing: 8) {
                    Text("所属文件夹")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Menu {
                        Button {
                            vm.assignHistoryEntry(entryID: entry.id, toFolder: nil)
                        } label: {
                            Label("未归类", systemImage: entry.folderID == nil ? "checkmark.circle.fill" : "tray")
                        }

                        if !vm.bookFolders.isEmpty {
                            Divider()
                            ForEach(vm.bookFolders) { folder in
                                Button {
                                    vm.assignHistoryEntry(entryID: entry.id, toFolder: folder.id)
                                } label: {
                                    Label(folder.name, systemImage: entry.folderID == folder.id ? "checkmark.circle.fill" : folder.iconName)
                                }
                            }
                        }

                        Divider()
                        Button {
                            pendingAssignEntryIDAfterCreate = entry.id
                            newFolderName = ""
                            newFolderColor = "teal"
                            showNewFolderSheet = true
                        } label: {
                            Label("新建文件夹并移入…", systemImage: "folder.badge.plus")
                        }
                    } label: {
                        let curFolder = folderObject(for: entry.folderID)
                        HStack(spacing: 5) {
                            Image(systemName: curFolder?.iconName ?? "folder")
                                .font(.caption)
                                .foregroundStyle(curFolder.map { folderColor(for: $0.colorName) } ?? .secondary)
                            Text(curFolder?.name ?? "未归类")
                                .font(.system(size: 12, weight: .medium))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))
                    }
                    .menuStyle(.borderlessButton)
                    .focusEffectDisabled()
                    .fixedSize()

                    Spacer()
                }

                // Metadata Summary Grid
                HStack(spacing: 12) {
                    metaMetricBox(label: "总页数", value: "\(entry.totalPages) 页", icon: "doc.plaintext")
                    metaMetricBox(label: "章节数", value: "\(entry.chapterCount) 章", icon: "list.bullet.indent")
                    metaMetricBox(label: "最近编辑", value: Self.dateFormatter.string(from: entry.lastModified), icon: "clock")
                }

                if let srcPath = entry.sourcePDFPath, !srcPath.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("源文件：\(URL(fileURLWithPath: srcPath).lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if FileManager.default.fileExists(atPath: srcPath) {
                            Button("在访达中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: srcPath)])
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }

                // Action Buttons Row
                HStack(spacing: 10) {
                    Button {
                        vm.openHistoryEntry(entry)
                    } label: {
                        Label("继续精修编辑", systemImage: "pencil.and.outline")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(minWidth: 148)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                    .controlSize(.large)

                    if let epubPath = entry.lastExportedEPUBPath {
                        Button {
                            vm.revealExportedEPUB(path: epubPath)
                        } label: {
                            Label("定位已导出 EPUB", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    Spacer()

                    Button(role: .destructive) {
                        selectedEntryID = nil
                        vm.deleteHistoryEntry(entry)
                    } label: {
                        Label("删除存档", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.top, 4)
            }
            .padding(28)
            .background(liquidGlassSurface(cornerRadius: 24))
            .frame(maxWidth: 560)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bookDescriptionCard(_ entry: ConversionHistoryEntry) -> some View {
        let isDark = (colorScheme == .dark)
        let paperBg = isDark
            ? Color.white.opacity(0.045)
            : Color(red: 0.992, green: 0.986, blue: 0.968).opacity(0.84)
        let borderCol = isDark
            ? Color.white.opacity(0.10)
            : Color(red: 0.62, green: 0.56, blue: 0.48).opacity(0.20)
        let trimmedLen = editingDescriptionText.trimmingCharacters(in: .whitespacesAndNewlines).count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.teal.opacity(0.75))
                    .frame(width: 2.5, height: 13)
                Text("本书简介")
                    .font(.custom("Songti SC", size: 13.5).weight(.semibold))
                    .tracking(1.6)
                    .foregroundStyle(.primary.opacity(0.85))
                Spacer()
                Text(trimmedLen > 0 ? "\(trimmedLen) 字 · 已自动保存" : "点击即可编辑")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary.opacity(0.75))
            }

            Rectangle()
                .fill(borderCol)
                .frame(height: 0.7)

            ZStack(alignment: .topLeading) {
                if editingDescriptionText.isEmpty {
                    Text("点击此处撰写本书简介、版本考略或阅读札记…")
                        .font(.custom("Songti SC", size: 14))
                        .foregroundStyle(.secondary.opacity(0.62))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $editingDescriptionText)
                    .font(.custom("Songti SC", size: 14))
                    .lineSpacing(6)
                    .foregroundStyle(.primary.opacity(0.92))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 118, maxHeight: 170)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(paperBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderCol, lineWidth: 0.9)
        )
        .onAppear {
            editingDescriptionText = entry.bookDescription ?? ""
        }
        .onChange(of: entry.id) { _, _ in
            editingDescriptionText = entry.bookDescription ?? ""
        }
        .onChange(of: editingDescriptionText) { _, newValue in
            if (entry.bookDescription ?? "") != newValue {
                vm.updateHistoryEntryDescription(entryID: entry.id, description: newValue)
            }
        }
    }

    private func metaMetricBox(label: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
        )
    }

    // MARK: - Elevated Creamy Frosted-Glass Island Surface (Clearly Floats Above Background)

    private func liquidGlassSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = (colorScheme == .dark)

        return ZStack {
            shape
                .fill(.regularMaterial)

            // Balanced creamy frosted glass (62–70% opacity): clearly elevated above the backdrop while preserving authentic Liquid Glass translucency
            shape
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.70),
                                Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.64)
                            ]
                            : [
                                Color.white.opacity(0.70),
                                Color(red: 0.985, green: 0.99, blue: 0.995).opacity(0.62)
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // Crisp white specular rim highlight for floating island elevation
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [Color.white.opacity(0.28), Color.white.opacity(0.10), Color.white.opacity(0.14)]
                            : [Color.white.opacity(0.95), Color.white.opacity(0.65), Color.black.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.1
                )
        }
        .shadow(color: .black.opacity(isDark ? 0.28 : 0.06), radius: 4, x: 0, y: 2)
        .shadow(color: .black.opacity(isDark ? 0.50 : 0.14), radius: 26, x: 0, y: 12)
    }

    // MARK: - Folder Create / Rename Sheets

    private var newFolderDialog: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建文件夹")
                .font(.headline)

            TextField("输入文件夹名称（如：史料、论文、文学）", text: $newFolderName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitCreateFolder() }

            HStack(spacing: 8) {
                Text("标识颜色")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Self.folderPalette, id: \.id) { item in
                    Button {
                        newFolderColor = item.id
                    } label: {
                        Circle()
                            .fill(item.color)
                            .frame(width: 20, height: 20)
                            .overlay(
                                Circle()
                                    .strokeBorder(.white, lineWidth: newFolderColor == item.id ? 2.5 : 0)
                            )
                            .shadow(color: newFolderColor == item.id ? item.color.opacity(0.5) : .clear, radius: 3)
                    }
                    .buttonStyle(.plain)
                    .help(item.label)
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    pendingAssignEntryIDAfterCreate = nil
                    showNewFolderSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("创建") {
                    commitCreateFolder()
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .keyboardShortcut(.defaultAction)
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func commitCreateFolder() {
        guard let created = vm.createBookFolder(name: newFolderName, iconName: "folder.fill", colorName: newFolderColor) else { return }
        if let targetEntryID = pendingAssignEntryIDAfterCreate {
            vm.assignHistoryEntry(entryID: targetEntryID, toFolder: created.id)
            pendingAssignEntryIDAfterCreate = nil
        } else {
            selectedCategory = .folder(created.id)
        }
        showNewFolderSheet = false
    }

    private func renameFolderDialog(folder: BookFolder) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名文件夹")
                .font(.headline)

            TextField("新文件夹名称", text: $renameFolderText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    vm.renameBookFolder(id: folder.id, newName: renameFolderText)
                    renamingFolder = nil
                }

            HStack {
                Spacer()
                Button("取消") { renamingFolder = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    vm.renameBookFolder(id: folder.id, newName: renameFolderText)
                    renamingFolder = nil
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .keyboardShortcut(.defaultAction)
                .disabled(renameFolderText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

/// 启动页底层氛围流光背景（严格位于左右两个悬浮岛的底层：离线/书目为清雅蓝绿+绿松石蓝+淡天青；AI 模式为 2.8s 环绕跑马灯蓝紫粉流光）
private struct AmbientAuroraBackgroundView: View {
    let isAIMode: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = (colorScheme == .dark)
        let alphaBoost: Double = isDark ? 1.25 : 1.0

        let cBlue   = Color(red: 0.20, green: 0.48, blue: 0.99) // AI 冰蓝
        let cViolet = Color(red: 0.58, green: 0.28, blue: 0.98) // AI 幻紫
        let cPink   = Color(red: 0.96, green: 0.36, blue: 0.72) // AI 柔粉
        let cCyan   = Color(red: 0.16, green: 0.78, blue: 0.96) // AI 霓青

        let cTeal      = Color(red: 0.06, green: 0.64, blue: 0.58) // 蓝绿
        let cTurquoise = Color(red: 0.12, green: 0.80, blue: 0.82) // 绿松石蓝
        let cSky       = Color(red: 0.38, green: 0.78, blue: 0.96) // 淡天青

        let orb1Color = isAIMode ? cBlue : cTeal
        let orb2Color = isAIMode ? cViolet : cTurquoise
        let orb3Color = isAIMode ? cPink : cSky
        let orb4Color = isAIMode ? cCyan : cTurquoise

        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            // Unified calm flow speed (~5.5s cycle) for both Offline and AI modes
            let phase = t * 1.15
            let rotDeg = (phase * 180.0 / .pi).truncatingRemainder(dividingBy: 360.0)

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height

                ZStack {
                    Color(nsColor: .windowBackgroundColor)

                    // Perimeter rotating marquee ribbon (stronger in AI mode, subtle in offline mode)
                    RoundedRectangle(cornerRadius: 0)
                        .strokeBorder(
                            AngularGradient(
                                gradient: Gradient(colors: isAIMode
                                    ? [cBlue, cViolet, cPink, cCyan, cBlue]
                                    : [cTeal, cTurquoise, cSky, cTeal]),
                                center: .center,
                                angle: .degrees(rotDeg)
                            ),
                            lineWidth: isAIMode ? 120 : 85
                        )
                        .opacity((isAIMode ? 0.30 : 0.18) * alphaBoost)
                        .blur(radius: 65)

                    // Orb 1: Sweeping along top & left perimeter
                    Circle()
                        .fill(orb1Color.opacity((isAIMode ? 0.28 : 0.20) * alphaBoost))
                        .frame(width: max(380, w * 0.44), height: max(380, w * 0.44))
                        .blur(radius: 90)
                        .position(
                            x: w * (0.50 + 0.42 * cos(phase)),
                            y: h * (0.50 + 0.40 * sin(phase))
                        )

                    // Orb 2: Counter-orbiting along right & bottom perimeter
                    Circle()
                        .fill(orb2Color.opacity((isAIMode ? 0.26 : 0.18) * alphaBoost))
                        .frame(width: max(420, w * 0.48), height: max(420, w * 0.48))
                        .blur(radius: 95)
                        .position(
                            x: w * (0.50 + 0.42 * cos(phase + .pi * 0.66)),
                            y: h * (0.50 + 0.40 * sin(phase + .pi * 0.66))
                        )

                    // Orb 3: Third marquee wave (rose-pink / pale sky)
                    Circle()
                        .fill(orb3Color.opacity((isAIMode ? 0.25 : 0.17) * alphaBoost))
                        .frame(width: max(400, w * 0.45), height: max(400, w * 0.45))
                        .blur(radius: 95)
                        .position(
                            x: w * (0.50 + 0.42 * cos(phase + .pi * 1.33)),
                            y: h * (0.50 + 0.40 * sin(phase + .pi * 1.33))
                        )

                    // Orb 4: Soft counter-rotating center-edge glow between the two islands
                    Circle()
                        .fill(orb4Color.opacity((isAIMode ? 0.18 : 0.14) * alphaBoost))
                        .frame(width: max(320, w * 0.34), height: max(320, w * 0.34))
                        .blur(radius: 85)
                        .position(
                            x: w * (0.36 + 0.12 * cos(-phase * 1.2)),
                            y: h * (0.50 + 0.34 * sin(-phase * 1.2))
                        )

                    // Soft top titlebar gradient veil: smoothly dissolves the top bar into the aurora canvas without a harsh white seam
                    VStack(spacing: 0) {
                        let topBase = Color(nsColor: .windowBackgroundColor)
                        LinearGradient(
                            stops: [
                                .init(color: topBase.opacity(isDark ? 0.78 : 0.86), location: 0.0),
                                .init(color: topBase.opacity(isDark ? 0.52 : 0.58), location: 0.40),
                                .init(color: topBase.opacity(isDark ? 0.18 : 0.22), location: 0.72),
                                .init(color: topBase.opacity(0.0), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 118)
                        Spacer(minLength: 0)
                    }
                    .allowsHitTesting(false)
                }
                .animation(.easeInOut(duration: 0.65), value: isAIMode)
            }
        }
        .ignoresSafeArea()
    }
}

/// 窗口标题栏无缝透明辅助器：在启动页时隐藏原生硬白底与底部分割线，让底层极光背景自然延伸至标题栏下方并用柔和渐变过渡
struct SeamlessTitlebarWindowAccessor: NSViewRepresentable {
    let isSeamless: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            apply(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            apply(to: nsView.window)
        }
    }

    private func apply(to window: NSWindow?) {
        guard let window = window else { return }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        if isSeamless {
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        } else {
            window.titlebarAppearsTransparent = false
            window.titlebarSeparatorStyle = .automatic
        }
    }
}
