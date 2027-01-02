import AppKit
import DamsonTerminal
import SwiftUI

/// The fonts a pane is drawn with: the fixed-width one, and the proportional one for prose
/// when that is on. An empty `text` is the system font.
struct FontChoice: Hashable {
    var fixed: String
    var usesText: Bool
    var text: String

    static func textName(_ family: String) -> String { family.isEmpty ? localized("System Font") : family }
}

/// A sample of terminal output in one font combination, drawn by the terminal's own renderer.
struct FontPreview: View {
    let choice: FontChoice
    let size: Double
    let theme: DamsonTheme
    var ligatures = false
    var koreanFamily: String?
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    @State private var failed = false

    private static let cols = 44
    private static let rows = sample.split(separator: "\n").count
    private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 300
        return c
    }()

    private var key: String {
        let h = theme.toHexColors()
        return ([choice.fixed, choice.usesText ? "text:" + choice.text : "-", "\(size)", "\(ligatures)",
                 koreanFamily ?? "-",
                 "\(displayScale)", h.bg, h.fg, h.cursor] + h.ansi).joined(separator: "|")
    }

    private var config: DamsonConfig {
        DamsonConfig(
            fontFamily: choice.fixed, fontSize: CGFloat(size),
            proportionalFontFamily: choice.usesText ? choice.text : nil,
            koreanFontFamily: koreanFamily,
            theme: theme, ligatures: ligatures, backgroundOpacity: 1,
            padding: NSSize(width: 10, height: 8), argv: [], env: [:])
    }

    var body: some View {
        // Sized before the image exists: a Form row does not grow when its content arrives
        // later, and the preview would lie over the rows next to it.
        let natural = TerminalPreview.size(config: config, cols: Self.cols, rows: Self.rows, scale: displayScale)
        ZStack(alignment: .topLeading) {
            Color(nsColor: theme.background)
            if let image {
                // Actual size, shrunk only when a large font would not fit.
                Image(decorative: image, scale: displayScale)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: natural.width, maxHeight: natural.height, alignment: .topLeading)
            } else if failed {
                Text("Preview unavailable").font(.caption).foregroundColor(.secondary).padding(8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: natural.height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
        .accessibilityHidden(true)
        .task(id: key) { await render() }
    }

    @MainActor private func render() async {
        let cacheKey = key as NSString
        if let hit = Self.cache.object(forKey: cacheKey) { image = hit; return }
        // Let the cards of one screenful appear one by one instead of blocking the window,
        // and drop those already scrolled past.
        await Task.yield()
        guard !Task.isCancelled else { return }
        guard let drawn = TerminalPreview.image(of: Self.sample, config: config, cols: Self.cols,
                                                rows: Self.rows,
                                                scale: displayScale) else { failed = true; return }
        Self.cache.setObject(drawn, forKey: cacheKey)
        image = drawn
    }

    /// Something of everything the choice affects: prose in both scripts, a box around it,
    /// columns with figures, code, icons and a prompt.
    static let sample: String = {
        func pad(_ s: String, _ width: Int) -> String {
            s + String(repeating: " ", count: max(0, width - s.reduce(0) { $0 + (Cell.isWide($1) ? 2 : 1) }))
        }
        let bar = String(repeating: "─", count: cols - 2)
        func boxed(_ s: String) -> String { "\u{1b}[36m│\u{1b}[0m " + pad(s, cols - 4) + " \u{1b}[36m│\u{1b}[0m" }
        func file(_ name: String, _ bytes: String, _ note: String) -> String {
            "\u{1b}[34m" + pad(name, 14) + "\u{1b}[0m"
                + String(repeating: " ", count: 5 - bytes.count) + bytes + "  " + note
        }
        return [
            "\u{1b}[36m╭\(bar)╮\u{1b}[0m",
            boxed("Easy to read, with borders in place."),
            boxed("본문은 읽기 좋게, 테두리는 반듯하게."),
            "\u{1b}[36m╰\(bar)╯\u{1b}[0m",
            file("README.md", "4096", "Illustrated guide"),
            file("main.swift", "812", "프로그램 시작점"),
            "\u{1b}[35mif\u{1b}[0m count != 0 { \u{1b}[35mreturn\u{1b}[0m \u{1b}[33m\"done\"\u{1b}[0m }",
            "\u{1b}[1mBold text\u{1b}[0m → \u{1b}[32m✓ 12 passed\u{1b}[0m \u{1b}[31m0 failed\u{1b}[0m",
            "\u{1b}[32m❯\u{1b}[0m git commit -m \"글꼴 변경\"",
        ].joined(separator: "\n")
    }()
}

/// Every combination side by side: hold one font and see all the choices for the other.
/// Clicking a card applies it at once, so open windows follow along; Revert goes back to
/// what was set when the sheet opened.
struct FontComparison: View {
    @Binding var choice: FontChoice
    let fixedFonts: [String]
    let textFonts: [String]
    let theme: DamsonTheme
    let ligatures: Bool

    private enum Axis: Hashable { case text, fixed }
    @State private var axis = Axis.text
    @State private var query = ""
    @State private var original: FontChoice?
    @Environment(\.dismiss) private var dismiss

    /// One size for all cards, so they compare by face alone.
    private static let cardSize: Double = 12

    private struct Card: Identifiable {
        let title: String
        let choice: FontChoice
        var id: FontChoice { choice }
    }

    private var cards: [Card] {
        let all: [Card]
        switch axis {
        case .text:
            all = [Card(title: localized("Fixed-width only"), choice: with(\.usesText, false))]
                + ([""] + textFonts).map {
                    Card(title: FontChoice.textName($0),
                         choice: FontChoice(fixed: choice.fixed, usesText: true, text: $0))
                }
        case .fixed:
            all = fixedFonts.map { Card(title: $0, choice: with(\.fixed, $0)) }
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    private func with<V>(_ path: WritableKeyPath<FontChoice, V>, _ value: V) -> FontChoice {
        var c = choice
        c[keyPath: path] = value
        return c
    }

    private var held: String {
        switch axis {
        case .text: return String(localized: "Each shown with \(choice.fixed) for borders and columns.")
        case .fixed: return choice.usesText
            ? String(localized: "Each shown with \(FontChoice.textName(choice.text)) for prose.")
            : localized("Each shown on its own; proportional text is off.")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Compare", selection: $axis) {
                    Text("Proportional fonts").tag(Axis.text)
                    Text("Fixed-width fonts").tag(Axis.fixed)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Text(held).font(.caption).foregroundColor(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                TextField("Filter", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
            }
            .padding(12)
            Divider()
            gallery
            Divider()
            HStack {
                Button("Revert") { if let original { choice = original } }
                    .disabled(original == nil || original == choice)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 780, height: 600)
        .onAppear { if original == nil { original = choice } }
    }

    private var gallery: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 350), spacing: 14)], spacing: 14) {
                    ForEach(cards) { card($0) }
                }
                .padding(14)
                if cards.isEmpty { Text("No matching fonts").foregroundColor(.secondary).padding() }
            }
            .onAppear { proxy.scrollTo(choice, anchor: .center) }
            .onChange(of: axis) { _ in
                DispatchQueue.main.async { proxy.scrollTo(choice, anchor: .center) }
            }
        }
    }

    private func card(_ c: Card) -> some View {
        let selected = c.choice == choice
        return Button { choice = c.choice } label: {
            VStack(alignment: .leading, spacing: 6) {
                FontPreview(choice: c.choice, size: Self.cardSize, theme: theme, ligatures: ligatures)
                HStack(spacing: 5) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(selected ? .accentColor : .secondary)
                    Text(c.title).lineLimit(1)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 9)
                .fill(Color.accentColor.opacity(selected ? 0.16 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(c.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
