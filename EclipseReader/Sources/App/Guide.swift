import SwiftUI

/// A plain-language tour of what everything does: from Settings, the end of the setup, and the reader's settings.
struct GuideView: View {
    @AppStorage(Features.novelsKey) private var novelsOn = false
    @AppStorage(Features.booksKey) private var booksOn = false
    var body: some View {
        List {
            Section {
                Text("Everything in eclipsereader, in a minute. Each part is also explained where you change it.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            Section("Reading manga and comics") {
                item("hand.tap", "Turning pages", "Tap the left or right edge, or swipe. Manga reads right to left, so its left edge goes forward. Tap the middle to show or hide the controls. Keyboards and game controllers turn pages too.")
                item("book.pages", "LTR · RTL · Scroll", "The first button in the reader's bottom bar sets how this series reads: right-to-left page turns (manga), left-to-right (comics), or one continuous vertical strip (manhwa, manhua, webtoons). It's detected for you; change it when it guesses wrong.")
                item("plus.magnifyingglass", "Zoom", "Double-tap to zoom in (how far is in Settings › Reader), pinch for anything in between.")
                item("character.bubble", "Translate", "The speech-bubble button reads the text on the page and translates it on your device, drawn over the art or in a side panel. Long-press it in a raw series to always translate that series.")
                item("bookmark", "Bookmarks", "The bookmark button marks the page you're on. Find them all in the library's ⋯ menu › Bookmarks.")
                item("sun.min", "Dim artwork", "Darkens the pages for this reading session, below the phone's own brightness.")
                item("flame", "Warm filter", "Tints pages amber for reading at night. It stays on until you turn it down, in the reader's settings or Settings › Reader.")
                item("wand.and.stars", "Enhance scanned pages", "Cleans up scans on this device: grey paper turns white, faded ink turns black, JPEG noise is removed and small pages are upscaled to your screen with sharp lettering. Hold two fingers on a page to see the original. Uses more battery; leave it off for clean digital pages.")
                item("hand.draw", "Compare a scan", "Hold two fingers on the art to compare the original at the same zoom. To turn enhancing on or off for one series, use the reader's ⋯ menu › Enhance scans for this series.")
                item("slider.horizontal.3", "Find a page", "Hold and drag the page slider: the page you'd land on shows in the middle, with two pages either side, so you can see where you are. Release to jump, or use Return to go back.")
                item("crop", "Blank borders", "Plain white or black borders around scanned pages are trimmed automatically so the art fills the screen. A border with any drawing or lettering in it is kept. Switch it off in Settings › Reader to always see whole pages.")
                item("rectangle.split.2x1", "Spreads", "Turn the phone sideways (or unfold the Duo) for two pages side by side. In portrait, a double-page spread can be split into two pages.")
                item("rectangle.split.2x1", "Pairs", "If double-page art lands split across two pages, tap Pairs in the reader's bottom bar to shift the pairing by one page. It's remembered for that series.")
                item("lock.rotation", "Rotation lock", "Lock in the reader's bottom bar keeps the screen the way it faces now, for reading lying down. It stays locked in the reader until you tap it again.")
                item("paintpalette", "Background", "Settings › Reader › Background sets the colour around pages: black, dark grey, or white to match the paper.")
                item("arrow.down.to.line", "Auto-scroll", "In vertical strips, the bottom bar can glide the strip at the speed you pick until you touch it.")
            }
            Section("Your library") {
                item("plus.circle", "Adding series", "Search every site at once in Browse (your recent searches sit under the search field), open a series and tap Add, or paste a link with the + button. Files (CBZ, CBR, ZIP, PDF, folders of images) import from the + button too.")
                item("star", "Favourites and categories", "Long-press a cover for options. Favourites get a tab in the library. Make your own shelves in Settings › Library › Categories; each one gets a tab.")
                item("line.3.horizontal.decrease", "Sort and covers", "The lines button at the top of the library sets the order and how the covers look. The launch quote, Continue reading and suggestions are in Settings › Library.")
                item("sparkles", "Updates", "New chapters are checked every few hours when you open the app (or tap Check now in Updates). Swipe a chapter to clear it, or tap Clear all. Turn on notifications in the Updates tab.")
                item("arrow.down.circle", "Downloads", "Download chapters with the arrow on a series page or by swiping a chapter. Settings › Downloads has Wi-Fi only, download ahead while reading, and delete after reading.")
                item("checkmark.circle", "Mark as read", "The tick on a series page marks every chapter read. To start over, use ⋯ › Mark all as unread.")
                item("eye.slash", "Hidden series", "Long-press a cover › Hide. The library's ⋯ menu shows them again, after Face ID.")
                item("folder.badge.gearshape", "Your own collection", "Add manga › Watch a folder: each folder inside is a series and its files are chapters. New chapters you drop in are added when you open the app or pull down to check.")
                item("square.and.arrow.down.on.square", "Coming from Mihon or Tachimanga", "Settings › Backup & restore › Import from Mihon, Tachiyomi or Tachimanga brings over your library, read chapters, categories and tracker links from a .tachibk backup.")
                item("note.text", "Notes and quiet series", "On a series' ⋯ menu: add a note of your own, or stop checking that series for new chapters.")
            }
            Section("Sources and sign-ins") {
                item("safari", "Sources", "Browse groups sites by what they offer. Browse › Add or manage sources lets you rename, hide, remove, reorder and favourite them, add your own, or add a whole list (pasted, from a file, or a link you subscribe to).")
                item("person.crop.circle.badge.checkmark", "Signing in", "Sign in on a site inside the in-app browser, like you would in Safari; it stays signed in. In a source's settings, “Read with my browser sign-in” makes the reader load that site through the same session, so what your account can see opens in the reader too. Your password and session never leave the browser.")
                item("square.stack.3d.up.badge.automatic", "Fill missing chapters", "On a series' ⋯ menu: when a site is missing chapters, the same series on another site fills the gaps. Filled chapters give way once the main site has them.")
                item("arrow.triangle.swap", "Migrate", "Moves a series to another site and keeps your place, if its site closes or moves.")
                item("sparkles.rectangle.stack", "Similar series", "On a series' ⋯ menu: what AniList readers recommend for it.")
                item("arrow.triangle.2.circlepath", "AniList and MyAnimeList", "Sign in under Settings › Tracking, then link a series from its ⋯ menu. Finished chapters update your list; progress only moves forward.")
            }
            if novelsOn || booksOn {
                Section("Novels and books") {
                    item("text.book.closed", "Set like a printed book", "Typeface, size, spacing, margins and paper colour are under the Aa button. Turn the phone sideways for two pages side by side.")
                    item("highlighter", "Passages", "Open the contents menu to search, highlight a sentence, add a note or read aloud. Saved highlights appear in Bookmarks.")
                    if novelsOn {
                        item("arrow.right.to.line", "Chapter to chapter", "A novel carries straight on into the next chapter when you turn past the last page. The list button jumps anywhere.")
                        item("character.bubble", "Translating raws", "Japanese, Chinese and Korean novels translate paragraph by paragraph on the device with the speech-bubble button. Syosetu starts each chapter in Japanese.")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(EclipseBackground())
        .navigationTitle("Guide").navigationBarTitleDisplayMode(.inline)
    }
    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(Eclipse.highlight).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
