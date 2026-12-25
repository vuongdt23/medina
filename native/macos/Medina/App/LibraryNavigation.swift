import SwiftUI

enum LibraryDestination: String, CaseIterable, Hashable, Identifiable {
    case library
    case continueLearning

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Library"
        case .continueLearning: "Continue Learning"
        }
    }

    var symbol: String {
        switch self {
        case .library: "books.vertical"
        case .continueLearning: "play.rectangle"
        }
    }
}

struct LibrarySidebar: View {
    @Binding var selection: LibraryDestination?

    var body: some View {
        List(selection: $selection) {
            ForEach(LibraryDestination.allCases) { destination in
                Button {
                    selection = destination
                } label: {
                    Label(destination.title, systemImage: destination.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tag(Optional(destination))
                .accessibilityIdentifier("library.sidebar.\(destination.rawValue)")
                .accessibilityValue(selection == destination ? "Selected" : "")
            }
        }
        .listStyle(.sidebar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.sidebar")
        .accessibilityValue(selection?.title ?? "")
    }
}

/// Shared width-based card sizing for the Library and Continue Learning panes.
enum LibraryCardGrid {
    private static let spacing: CGFloat = 20
    private static let minimumColumnWidth: CGFloat = 340
    private static let maximumColumns = 8

    static func columns(for availableWidth: CGFloat) -> [GridItem] {
        let width = max(0, availableWidth)
        let fitted = Int((width + spacing) / (minimumColumnWidth + spacing))
        let count = min(maximumColumns, max(1, fitted))
        return Array(
            repeating: GridItem(.flexible(minimum: 280, maximum: 560), spacing: spacing),
            count: count
        )
    }
}
