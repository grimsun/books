import Observation
import SwiftUI

/// Opens the reader from anywhere. `RootView` owns the one full-screen cover, so the reader never
/// hangs off a List row: a cover presented from a cell can't present its own sheets on iPhone.
@Observable
@MainActor
final class ReaderPresenter {
    var document: ReaderDocument?
    @ObservationIgnored private var onClose: (() -> Void)?

    func open(_ document: ReaderDocument, onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.document = document
    }

    func didClose() {
        let action = onClose
        onClose = nil
        action?()
    }
}
