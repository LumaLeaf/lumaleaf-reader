import hashlib
import unittest

from preview import latest_native, preview_version, select, verify_native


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
        self.assertEqual(preview_version("0.2.9", "v0.2.99"), "0.2.100")

    def test_native_pin_cannot_move_the_allowed_series(self):
        for series in ["0.1", "0.3", "0.20", "1.2"]:
            with self.subTest(series=series), self.assertRaises(ValueError):
                select(f"native-v{series}.1", f"native-v{series}.2")

    def test_reader_source_and_release_must_both_be_stable_02(self):
        for value in ["0.1.9", "0.3.0", "1.0.0", "0.20.1", "0.2.01", "0.2.4-rc.1"]:
            for local, stable in [(value, "v0.2.3"), ("0.2.3", "v" + value),
                                  (value, "v" + value)]:
                with self.subTest(local=local, stable=stable), self.assertRaises(ValueError):
                    preview_version(local, stable)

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


class NativeChannel(unittest.TestCase):
    def test_shared_release_feed(self):
        def entry(tag, date, draft=False, prerelease=False):
            return dict(tag_name=tag, published_at=date, draft=draft, prerelease=prerelease)
        items = [entry('v0.63.0', '4'), entry('native-v0.2.6', '3', draft=True),
                 entry('native-v0.2.7', '5', prerelease=True), entry('native-v0.2.5', '2'),
                 entry('native-v0.2.4', '1')]
        self.assertEqual(latest_native(items)['tag_name'], 'native-v0.2.5')
        with self.assertRaises(ValueError):
            latest_native(items[:3])
        items.append(entry('native-v0.3.0', '6'))
        with self.assertRaises(ValueError):
            select('native-v0.2.5', latest_native(items)['tag_name'])
