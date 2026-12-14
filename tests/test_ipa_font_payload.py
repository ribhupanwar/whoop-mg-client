import io
import tempfile
import unittest
import warnings
from pathlib import Path
from zipfile import ZipFile

from scripts.prepare_private_typography import FACES
from scripts.verify_ipa_font_payload import APP, WATCH, font_payload_checks


class IPAFontPayloadTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.staging = Path(self.directory.name)
        for face in FACES:
            (self.staging / f"{face}.ttf").write_bytes(face.encode("ascii"))

    def entries(self, watch=False):
        roots = (APP, WATCH) if watch else (APP,)
        return [
            (root + f"PrivateFontResources/{face}.ttf", face.encode("ascii"))
            for root in roots for face in FACES
        ]

    def checks(self, entries, watch=False):
        data = io.BytesIO()
        with ZipFile(data, "w") as ipa:
            for name, content in entries:
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)
                    ipa.writestr(name, content)
        with ZipFile(data) as ipa:
            return font_payload_checks(ipa, self.staging, watch)

    def test_both_expected_layouts_pass(self):
        for watch in (False, True):
            with self.subTest(watch=watch):
                self.assertTrue(all(self.checks(self.entries(watch), watch).values()))

    def test_iphone_only_rejects_watch_fonts(self):
        self.assertFalse(self.checks(self.entries(True))["only approved font resources"])

    def test_watch_requires_every_approved_face(self):
        result = self.checks(self.entries(True)[:-1], True)
        self.assertFalse(result["only approved font resources"])
        self.assertFalse(result["original font files"])

    def test_rejects_extra_font_even_if_approved_copy_exists(self):
        extra = APP + "Unexpected/Extra.otf"
        self.assertFalse(self.checks(self.entries(True) + [(extra, b"extra")], True)["only approved font resources"])

    def test_watch_font_bytes_must_match_staging(self):
        entries = self.entries(True)
        entries[-1] = (entries[-1][0], b"changed")
        result = self.checks(entries, True)
        self.assertTrue(result["only approved font resources"])
        self.assertFalse(result["original font files"])

    def test_duplicate_font_path_rejected(self):
        entries = self.entries(True)
        self.assertFalse(self.checks(entries + [entries[-1]], True)["only approved font resources"])
