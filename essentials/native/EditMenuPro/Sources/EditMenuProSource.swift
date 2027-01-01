import Foundation
import UIKit

final class EditMenuProSource: NSSource {
    func run() {
        let controller = TextEditorProController()
        let view = TextEditorProView(controller: controller)
        view.delegate = self
        // Register toolbar actions via UIPasteControl etc.
    }
}
