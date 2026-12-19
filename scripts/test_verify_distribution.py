import io
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from verify_distribution import check, verify


class DistributionTests(unittest.TestCase):
    def test_archive_requires_real_assets_and_rejects_overlays(self):
        with tempfile.TemporaryDirectory() as folder:
            package = Path(folder) / "app.ipa"
            with ZipFile(package, "w") as z:
                z.writestr("Payload/Runner.app/Runner", b"binary")
            with self.assertRaises(SystemExit):
                check(package)
            with ZipFile(package, "a") as z:
                z.writestr("Payload/Runner.app/flutter_assets/AssetManifest.bin", b"data")
            check(package)
            with ZipFile(package, "a") as z:
                z.writestr("Payload/Runner.app/flutter_assets/assets/bookshop/extra.json", b"{}")
            with self.assertRaises(SystemExit):
                check(package)

    def test_credentials_and_partial_matches(self):
        for name in [".env", "keys/preview.jks", "lib/extensions/local.dart",
                     "keys\\key.properties", "settings.sqlite", "../escape"]:
            with self.subTest(name=name), self.assertRaises(ValueError):
                verify(name, io.BytesIO())
        data = b"0" * (1024 * 1024 - 6) + b"-----BEGIN " + b"PRIVATE KEY-----"
        with self.assertRaises(ValueError):
            verify("App", io.BytesIO(data))


if __name__ == "__main__":
    unittest.main()
