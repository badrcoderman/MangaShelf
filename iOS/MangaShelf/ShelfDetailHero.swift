import SwiftUI

struct ShelfDetailHero<Cover: View>: View {
    @Environment(\.locale) private var interfaceLocale
    let title: String
    let author: String
    let source: String
    let status: String
    let sourceID: String?
    let sourceLanguage: String?
    let statusSymbol: String
    @ViewBuilder var cover: () -> Cover
    @Environment(\.dynamicTypeSize) private var typeSize
    init(title: String, author: String, source: String, status: String,
         sourceID: String? = nil, sourceLanguage: String? = nil, statusSymbol: String = "circle.slash",
         @ViewBuilder cover: @escaping () -> Cover) {
        self.title = title; self.author = author; self.source = source; self.status = status
        self.sourceID = sourceID; self.sourceLanguage = sourceLanguage; self.statusSymbol = statusSymbol; self.cover = cover
    }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            cover().aspectRatio(contentMode: .fill)
                .frame(width: typeSize.isAccessibilitySize ? 88 : 104,
                       height: typeSize.isAccessibilitySize ? 128 : 150)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(title).shelfFont(.title3, weight: .bold).foregroundStyle(ShelfStyle.text)
                    .textSelection(.enabled).accessibilityIdentifier("detail.title")
                Text(author).shelfFont(.subheadline, weight: .medium).foregroundStyle(ShelfStyle.text.opacity(0.85))
                HStack(alignment: .center, spacing: 5) {
                    TachiIcon(symbol: statusSymbol, size: 15).accessibilityHidden(true)
                    Text("\(status) · \(source)").shelfFont(.footnote)
                }
                NavigationLink {
                    if let sourceID {
                        SourceCatalogView(sourceId: sourceID, sourceTitle: source,
                                          sourceLanguage: sourceLanguage, initialQuery: title)
                    } else { SourceSearchChooserView(query: title) }
                } label: {
                    TachiLabel(L10n.string(sourceID == nil ? "Global search" : "Search source"), systemImage: "magnifyingglass")
                        .shelfFont(.footnote, weight: .medium)
                        .foregroundStyle(ShelfStyle.accent)
                }.frame(minHeight: 40, alignment: .leading).accessibilityIdentifier("detail.global-search")
            }.foregroundStyle(ShelfStyle.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 12)
            .background {
                GeometryReader { geometry in
                    cover()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height + 60)
                        .blur(radius: 26)
                        .overlay(ShelfStyle.background.opacity(0.55))
                        .overlay {
                            LinearGradient(colors: [.clear, ShelfStyle.background.opacity(0.85), ShelfStyle.background],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }.accessibilityHidden(true)
            }
    }
}
