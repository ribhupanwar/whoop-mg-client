# Licensed STRAP typography

The owner confirmed that the Proxima Nova and DIN Pro licenses allow embedding
in publicly downloadable STRAP IPAs. Both iPhone build configurations embed
the eleven licensed faces. No standalone font files are added to the source
tree. Watch and widget typography use their own resources.

The XcodeGen spec stages the pinned font files from commit
`cad1338d0504faa86886ee8af2e897cfaff3b158` before generating the iPhone project.
A shallow checkout fetches that exact commit when needed. SHA-256 verifies all
eleven source files. Nine faces are copied byte for byte, and the two known
Proxima Nova Medium and Semibold files receive only SFNT PostScript-name and
checksum repairs. The original files and glyph metrics remain intact. The
staging directory is ignored by Git.

Use ordinary `xcodegen generate` from `ios`. The older
`xcodegen generate --spec project.private.yml` command generates the same
licensed iPhone configuration. Both use Python 3. Normal builds need no
separate font installation.

At launch STRAP registers the bundled fonts through CoreText and confirms each
active PostScript name in CoreText and UIKit. More → App Preferences → Private
Typography shows the source of each active face. Earlier on-device imports
remain available as a fallback when a bundled face cannot be activated. The
app's shared body and numeric typography select the appropriate active faces.

The standard iOS workflow verifies licensed resources in both IPA variants
and runs `TypographyTests` on an iPhone simulator. The repository owner can
also dispatch the simulator-only check independently. Physical iPhone
rendering and signing remain device checks.
