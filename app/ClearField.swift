// ClearField.swift: the shared typing field of a Mantra Swift app (rule input-clear-x-everywhere). Marko, 26.12.2026: "When I
// hover over something like this, always on the far right corner there will be X which deletes what's inside, so I can start
// to type from the scratch." Copy this file unchanged; the caller gives the width, the background and the border.
//   ClearField("Search", text: $q).frame(width: 200).background(..., in: Capsule())
// The X has its own place at the right end, so the text never runs under it.
import SwiftUI

struct ClearField: View {
    let title: String
    @Binding var text: String
    @State private var over: Bool
    @FocusState private var focused: Bool
    /// over: whether the pointer is on the field when it appears (the tests; a window off the screen has no pointer)
    init(_ title: String, text: Binding<String>, over: Bool = false) { self.title = title; _text = text; _over = State(initialValue: over) }
    var body: some View {
        let shown = over && !text.isEmpty
        HStack(spacing: 4) {
            TextField(title, text: $text).textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
            Button { text = ""; focused = true } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }.buttonStyle(.plain).focusable(false).opacity(shown ? 1 : 0).disabled(!shown).accessibilityHidden(!shown)
                .accessibilityLabel("Clear " + title).help("Clear")
        }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 5).contentShape(Rectangle()).onHover { over = $0 }
    }
}
