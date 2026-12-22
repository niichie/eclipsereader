import SwiftUI

/// Asks before a series leaves the library, everywhere it can be removed.
private struct RemovalAlert: ViewModifier {
    @EnvironmentObject private var model: LibraryModel
    @Binding var series: MangaSeries?
    let removed: () -> Void
    func body(content: Content) -> some View {
        content.alert("Remove \(series?.title ?? "this series")?", isPresented: Binding(get: { series != nil }, set: { if !$0 { series = nil } }),
                      presenting: series) { item in
            Button("Remove", role: .destructive) { model.remove(item); removed() }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.id == LibraryModel.berserkID ? "It leaves your library. Your reading progress is kept."
                 : item.isOnline ? "Your reading progress and downloads for it are deleted too." : "Your reading progress and the app's copy of the files are deleted too.")
        }
    }
}

/// "Marked as read · Undo", for a few seconds after marking a lot at once.
private struct ReadUndoBar: ViewModifier {
    @EnvironmentObject private var model: LibraryModel
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let undo = model.readUndo {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Eclipse.highlight)
                    Text(undo.message).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Undo") { withAnimation(.snappy) { model.undoRead() } }
                        .font(.subheadline.weight(.bold)).foregroundStyle(Eclipse.highlight)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        .buttonStyle(.plain).accessibilityIdentifier("undoRead")
                }
                .foregroundStyle(.white)
                .padding(.leading, 16).padding(.trailing, 12).frame(minHeight: 52)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Eclipse.hairline))
                .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                .frame(maxWidth: 520)
                .padding(.horizontal, 14).padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.readUndo?.id)
    }
}

extension View {
    func confirmsRemoval(of series: Binding<MangaSeries?>, removed: @escaping () -> Void = {}) -> some View {
        modifier(RemovalAlert(series: series, removed: removed))
    }
    func readUndoBar() -> some View { modifier(ReadUndoBar()) }
}
