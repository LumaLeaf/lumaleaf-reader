import hashlib
import unittest

from preview import preview_version, select, verify_native


class PreviewTests(unittest.TestCase):
    def test_only_forward_patches(self):
        pin = "native-v0.2.5"
        self.assertFalse(select(pin, pin))
        self.assertTrue(select(pin, "native-v0.2.10"))
        for tag in ["native-v0.2.4", "native-v0.3.0", "native-v1.2.6",
                    "native-v0.2.06", "native-v0.2.6-rc", "main"]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                select(pin, tag)

    def test_preview_is_newer_than_baseline(self):
        self.assertEqual(preview_version("0.2.3", "v0.2.0"), "0.2.3")
        self.assertEqual(preview_version("0.2.3", "v0.2.3"), "0.2.4")

    def test_checksums_and_both_platform_assets_are_required(self):
        files = {"quirewise.dll": b"windows", "libquirewise.so": b"linux"}
        sums = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n"
                       for name, data in files.items()).encode()
        files["SHA256SUMS"] = sums
        release = {"assets": [
            dict(name=name, state="uploaded", digest="sha256:" + hashlib.sha256(data).hexdigest())
            for name, data in files.items()
        ]}
        verify_native(release, sums)
        with self.assertRaises(ValueError):
            verify_native(release, sums + b"\n")
        release["assets"][1]["digest"] = "sha256:" + "0" * 64
        with self.assertRaises(ValueError):
            verify_native(release, sums)
