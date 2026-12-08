# Owner-supplied typography for STRAP

The source files are in `ios/Strap/Fonts/` at historical commit
`cad1338d0504faa86886ee8af2e897cfaff3b158`. The 11 faces include Proxima
Nova light, regular, medium, semibold, bold and three italic weights, plus DIN
Pro light, regular and bold. Use only files licensed for the intended use.

## Private iPhone build

From the repository root, with FontTools installed on the build machine:

```sh
python scripts/prepare_private_typography.py /path/to/authorized/Fonts
(cd ios && xcodegen generate --spec project.private.yml)
```

The preparer stages the 11 faces in the Git-ignored `ios/PrivateFontResources/`
folder. It copies nine matching files byte for byte. The remaining two
historical files use `OTS-derived-font` in their Mac PostScript name record and
the correct name in their Windows record. The preparer recognizes their exact
SHA-256 hashes and makes the name records consistent in the local copies,
leaving the glyphs and metrics intact. The private project includes that folder
as a resource. Running ordinary `xcodegen generate` uses the public
configuration, which omits it even when the staging directory exists.

More → App Preferences → Private Typography shows the active PostScript names
and their source after launch. Run the `TypographyTests` suite using the
private spec to require all eleven names to resolve in both CoreText and UIKit.
Then open the signed private build on iPhone to check its rendered typography.
Standard CI uses the public configuration. The repository owner can dispatch the
iOS workflow with `verify_private_typography` enabled to check all eleven faces
on a disposable iPhone simulator. The verification job uploads no font files,
screenshots, or build artifacts.

## On-device import

The ordinary build can also import individual licensed TTF/OTF files through
the same settings panel. For the two historical files with inconsistent names,
import the prepared copies. STRAP checks the font's Core Graphics identity when
saving it in Application Support. Imports are excluded from backup, stay on
the device across in-place IPA upgrades, and take precedence over private build
resources on restart. Removing the app also removes its imports.

At launch, STRAP registers each file with CoreText, then confirms the requested
PostScript name resolves in both CoreText and UIKit before reporting it active.
The shared body, italic and numeric roles use the corresponding active face.
Navigation labels use the body role and respect Dynamic Type. System chrome,
Watch, and widgets keep their existing fonts.
