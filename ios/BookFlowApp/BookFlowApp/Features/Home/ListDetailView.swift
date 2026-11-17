import SwiftUI

struct ListDetailView: View {
    let environment: AppEnvironment
    let list: CuratedBookList

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(list.title)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(list.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }

            ForEach(list.books) { book in
                NavigationLink {
                    BookDetailView(environment: environment, bookID: book.id, recommendationReason: nil, initialBook: book)
                } label: {
                    ListBookRow(book: book)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("List")
        .navigationBarTitleDisplayMode(.inline)
    }
}

