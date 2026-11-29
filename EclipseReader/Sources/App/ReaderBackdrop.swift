import SwiftUI
import UIKit

extension ReaderBackdrop {
    var uiColor: UIColor {
        switch self {
        case .black: .black
        case .grey: UIColor(white: 0.16, alpha: 1)
        case .white: .white
        }
    }
    /// The colour set in Settings › Reader, for the reader's UIKit views.
    @MainActor static var current: UIColor { (LibraryModel.current?.state.preferences.backdrop ?? .black).uiColor }
}

/// The reader's warm filter and dimming, for UIKit views that draw their own copy of a page
/// (the long-press preview). ReaderView keeps these current.
@MainActor
enum ReaderTint {
    static var warmth: Double = 0
    static var dimming: Double = 0
}
