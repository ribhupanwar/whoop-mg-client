import UIKit

struct TextEditorProView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> TextEditorProController {
        TextEditorProController()
    }
    func updateUIViewController(_ controller: TextEditorProController, context: Context) { }
}

final class TextEditorProController: UIViewController, UITextViewDelegate {
    private let editor = UITextView()
    private let copyButton = UIButton(type: .system)
    private let selectButton = UIButton(type: .system)
    private let cutButton = UIButton(type: .system)
    private let status = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "EditMenu Pro"
        view.backgroundColor = .systemBackground
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.backgroundColor = .secondarySystemBackground
        editor.layer.cornerRadius = 12
        editor.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        editor.delegate = self

        copyButton.setTitle("Copy", for: .normal)
        copyButton.addTarget(self, action: #selector(copySelection), for: .touchUpInside)
        cutButton.setTitle("Cut", for: .normal)
        cutButton.addTarget(self, action: #selector(cutSelection), for: .touchUpInside)
        selectButton.setTitle("Select All", for: .normal)
        selectButton.addTarget(self, action: #selector(selectEverything), for: .touchUpInside)

        var configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconAndLabel
        let paste = UIPasteControl(configuration: configuration)
        paste.target = editor
        paste.accessibilityLabel = "Paste"

        let toolbar = UIStackView(arrangedSubviews: [selectButton, copyButton, cutButton, paste])
        toolbar.axis = .horizontal
        toolbar.alignment = .center
        toolbar.distribution = .fillEqually
        toolbar.spacing = 6

        status.font = .preferredFont(forTextStyle: .caption1)
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        status.text = "Selection tools stay visible above this editor."
        let stack = UIStackView(arrangedSubviews: [toolbar, editor, status])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            toolbar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        refreshButtons()
    }

    @objc private func selectEverything() {
        editor.becomeFirstResponder()
        editor.selectedRange = NSRange(location: 0, length: (editor.text as NSString).length)
        refreshButtons()
    }
    @objc private func copySelection() {
        guard editor.selectedRange.length > 0 else { return }
        editor.copy(nil)
        status.text = "Copied selection."
    }
    @objc private func cutSelection() {
        guard editor.selectedRange.length > 0 else { return }
        editor.cut(nil)
        refreshButtons()
    }
    func textViewDidChange(_ textView: UITextView) { refreshButtons() }
    func textViewDidChangeSelection(_ textView: UITextView) { refreshButtons() }
    private func refreshButtons() {
        selectButton.isEnabled = !editor.text.isEmpty
        copyButton.isEnabled = editor.selectedRange.length > 0
        cutButton.isEnabled = editor.selectedRange.length > 0
    }
}
