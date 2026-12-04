import SwiftUI

struct QualityCheckSheetView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedCategory: QualityIssueCategory? = nil

    private var allIssues: [QualityIssue] {
        vm.project?.qualityIssues ?? []
    }

    private var filteredIssues: [QualityIssue] {
        guard let cat = selectedCategory else { return allIssues }
        return allIssues.filter { $0.category == cat }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("校对清单（\(allIssues.count)）", systemImage: "checkmark.shield")
                    .font(.headline)
                Spacer()
                Button("重新检测") {
                    vm.rerunQualityAudit()
                }
                .controlSize(.small)
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Category filter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "全部 (\(allIssues.count))", isSelected: selectedCategory == nil, color: .accentColor) {
                        selectedCategory = nil
                    }
                    ForEach(QualityIssueCategory.allCases) { cat in
                        let cnt = allIssues.filter { $0.category == cat }.count
                        if cnt > 0 {
                            filterChip(title: "\(cat.rawValue) (\(cnt))", isSelected: selectedCategory == cat, color: colorFor(cat)) {
                                selectedCategory = cat
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .background(Color(nsColor: .textBackgroundColor))

            Divider()

            if filteredIssues.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 32))
                        .foregroundStyle(.green)
                    Text("暂无待核对项")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredIssues) { issue in
                            HStack(alignment: .top, spacing: 10) {
                                Text(issue.category.rawValue)
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(colorFor(issue.category).opacity(0.14))
                                    .foregroundStyle(colorFor(issue.category))
                                    .clipShape(Capsule())

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(issue.summary)
                                            .font(.system(size: 12, weight: .medium))
                                        if let p = issue.page {
                                            Text("P.\(p)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    if !issue.chapterTitle.isEmpty {
                                        Text(issue.chapterTitle)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !issue.detail.isEmpty {
                                        Text(issue.detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 8)
                                if issue.chapterID != nil || issue.blockID != nil {
                                    Button("定位") {
                                        vm.jumpToQualityIssue(issue)
                                        dismiss()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                            .padding(10)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15)))
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(width: 640, height: 460)
    }

    private func filterChip(title: String, isSelected: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isSelected ? color.opacity(0.18) : Color.secondary.opacity(0.08))
                .foregroundStyle(isSelected ? color : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func colorFor(_ cat: QualityIssueCategory) -> Color {
        switch cat {
        case .fidelityBlocked: return .red
        case .footnoteMismatch: return .orange
        case .numberingGap: return .purple
        case .deduped: return .blue
        case .ocrRuleFixed: return .teal
        }
    }
}
