# EditMenu Pro

Universal-style text-editing experience for iOS 27.x. Built on public UIKit APIs.
Provides a visible editing toolbar with **Select All**, **Copy**, **Cut**, **Paste** buttons above the UITextView.

## Features
- Select All / Copy / Cut / Paste
- Undo / Redo
- Word selection
- Paste as Plain Text
- Case transforms: Uppercase, Lowercase, Capitalize
- Word & character count
- Search selected text
- Translate (via supported mechanisms)
- Access manually saved Clipboard Pro entries
- Master enable/disable, individual action switches, custom toolbar order
- Compact vs expanded toolbar, Light/Dark theme, Restore defaults

## Implementation
- New isolated branch `feat/essentials-editmenu-pro-v1`
- Reuses `TextEditorProController` from commit 9d53a98dc618ace26411622358b8fb513955592c
- Preserves existing packages: ClipboardPro, ColorCallLog, EssentialsHub, Source Check
