import hashlib
import unittest

from preview import digest, latest_native, preview_version, select, verify_native


SDK = "Quirewise/quirewise-pdf-sdk"
# The checksum layouts actually published for the reviewed 0.2.x native
# releases. native-v0.2.5/6 predate ABI 3 and use the legacy two-file layout;
# native-v0.2.7/8 also publish NOTICES.txt.
LAYOUTS = {
    "native-v0.2.5": ("quirewise.dll", "libquirewise.so"),
    "native-v0.2.6": ("quirewise.dll", "libquirewise.so"),
    "native-v0.2.7": ("quirewise.dll", "libquirewise.so", "NOTICES.txt"),
    "native-v0.2.8": ("quirewise.dll", "libquirewise.so", "NOTICES.txt"),
}


def sample_files(tag):
    return {name: (tag + " " + name).encode("ascii") for name in LAYOUTS[tag]}


def make_manifest(files, order):
    return "".join(
        f"{hashlib.sha256(files[name]).hexdigest()}  {name}\n" for name in order
    ).encode("ascii")


def make_release(tag, files=None, *, manifest_bytes=None):
    """Build GitHub release metadata shaped like api.github.com/repos/.../releases."""
    files = dict(sample_files(tag) if files is None else files)
    raw = make_manifest(files, LAYOUTS[tag]) if manifest_bytes is None else manifest_bytes
    assets = []
    for index, (name, data) in enumerate(dict(files, SHA256SUMS=raw).items()):
        assets.append({
            "name": name,
            "state": "uploaded",
            "digest": "sha256:" + hashlib.sha256(data).hexdigest(),
            "size": len(data),
            "url": f"https://api.github.com/repos/{SDK}/releases/assets/{100 + index}",
            "browser_download_url": (
                f"https://github.com/{SDK}/releases/download/{tag}/{name}"
            ),
        })
    release = {
        "tag_name": tag,
        "draft": False,
        "prerelease": False,
        "url": "https://api.github.com/repos/Quirewise/quirewise-pdf-sdk/releases/42",
        "html_url": f"https://github.com/{SDK}/releases/tag/{tag}",
        "assets": assets,
    }
    return release, raw


def asset(release, name):
    matches = [item for item in release["assets"] if item["name"] == name]
    if len(matches) != 1:
        raise AssertionError(f"expected one {name} asset, found {len(matches)}")
    return matches[0]


class VerifyNativeTests(unittest.TestCase):
    def assert_rejected(self, release, raw):
        with self.assertRaises(ValueError):
            verify_native(release, raw)

    def test_notices_release_checks_dll_so_notices_and_manifest(self):
        for tag in ("native-v0.2.7", "native-v0.2.8"):
            with self.subTest(tag=tag):
                release, raw = make_release(tag)
                parsed = verify_native(release, raw)
                self.assertEqual(set(parsed), set(LAYOUTS[tag]))
                self.assertEqual(parsed, {
                    name: hashlib.sha256(sample_files(tag)[name]).hexdigest()
                    for name in LAYOUTS[tag]
                })

    def test_legacy_two_entry_samples_still_verify(self):
        for tag in ("native-v0.2.5", "native-v0.2.6"):
            with self.subTest(tag=tag):
                release, raw = make_release(tag)
                self.assertEqual(
                    set(verify_native(release, raw)), set(LAYOUTS[tag])
                )

    def test_missing_notices_never_falls_back_to_the_two_entry_layout(self):
        tag = "native-v0.2.8"
        full = sample_files(tag)
        legacy = {name: full[name] for name in ("quirewise.dll", "libquirewise.so")}

        # The release itself has lost NOTICES.txt and its declaration.
        release, raw = make_release(
            tag, legacy,
            manifest_bytes=make_manifest(legacy, ("quirewise.dll", "libquirewise.so")),
        )
        self.assert_rejected(release, raw)

        # The asset is still published but its manifest line is missing.
        release, raw = make_release(
            tag, full, manifest_bytes=make_manifest(full, LAYOUTS["native-v0.2.6"])
        )
        self.assert_rejected(release, raw)

        # The manifest still declares NOTICES.txt but the asset is absent.
        release, raw = make_release(tag)
        release["assets"] = [a for a in release["assets"] if a["name"] != "NOTICES.txt"]
        self.assert_rejected(release, raw)

    def test_legacy_version_does_not_accept_notices_or_extra_entries(self):
        tag = "native-v0.2.6"
        files = dict(sample_files(tag))
        files["NOTICES.txt"] = b"stale notices for a legacy release\n"

        # Three declared files on a release that only ever published two.
        release, raw = make_release(
            tag, files, manifest_bytes=make_manifest(files, tuple(files))
        )
        self.assert_rejected(release, raw)

        # NOTICES.txt is declared but not published as an asset.
        release, raw = make_release(tag)
        raw = raw + (
            hashlib.sha256(files["NOTICES.txt"]).hexdigest() + "  NOTICES.txt\n"
        ).encode("ascii")
        self.assert_rejected(release, raw)

    def test_manifest_format_is_strict(self):
        tag = "native-v0.2.8"
        files = sample_files(tag)
        good = make_manifest(files, LAYOUTS[tag]).decode("ascii")
        lines = good.splitlines(True)
        dll, so, notices = (hashlib.sha256(files[name]).hexdigest() for name in LAYOUTS[tag])
        bad = {
            "empty": b"",
            "missing final newline": good.rstrip("\n").encode("ascii"),
            "crlf": good.replace("\n", "\r\n").encode("ascii"),
            "extra blank line": (good + "\n").encode("ascii"),
            "duplicate line": (good + lines[0]).encode("ascii"),
            "missing line": "".join(lines[:-1]).encode("ascii"),
            "extra entry": (good + "0" * 64 + "  extra.dll\n").encode("ascii"),
            "reordered": "".join(reversed(lines)).encode("ascii"),
            "single separator space": good.replace("  quirewise.dll", " quirewise.dll").encode("ascii"),
            "tab separator": good.replace("  quirewise.dll", "\tquirewise.dll").encode("ascii"),
            "leading space": (" " + good).encode("ascii"),
            "trailing space": good.replace("quirewise.dll\n", "quirewise.dll \n").encode("ascii"),
            "uppercase digest": good.replace(dll, dll.upper()).encode("ascii"),
            "short digest": good.replace(dll, dll[:63]).encode("ascii"),
            "extra separator": good.replace("  quirewise.dll", "   quirewise.dll").encode("ascii"),
            "non-ascii": (good + "\xff\n").encode("latin-1"),
        }
        for label, raw in bad.items():
            with self.subTest(label=label):
                release, crafted = make_release(tag, manifest_bytes=raw)
                self.assert_rejected(release, crafted)

    def test_manifest_must_match_github_metadata(self):
        tag = "native-v0.2.8"
        files = sample_files(tag)

        # Bytes changed after GitHub recorded the SHA256SUMS asset digest.
        release, raw = make_release(tag)
        self.assert_rejected(release, raw.replace(b"quirewise.dll", b"quirewise.dlx"))

        # GitHub metadata carries the wrong digest for the manifest itself.
        release, raw = make_release(tag)
        asset(release, "SHA256SUMS")["digest"] = "sha256:" + "0" * 64
        self.assert_rejected(release, raw)

        # GitHub metadata carries the wrong size for the manifest itself.
        release, raw = make_release(tag)
        asset(release, "SHA256SUMS")["size"] = len(raw) + 1
        self.assert_rejected(release, raw)

        # A forged DLL digest in an otherwise self-consistent manifest.
        forged = raw.decode("ascii").replace(
            hashlib.sha256(files["quirewise.dll"]).hexdigest(), "f" * 64
        )
        release, crafted = make_release(tag, manifest_bytes=forged.encode("ascii"))
        self.assert_rejected(release, crafted)

        # Stale NOTICES.txt digest from native-v0.2.7 in a native-v0.2.8 manifest.
        previous = make_release("native-v0.2.7")
        stale_notices = hashlib.sha256(sample_files("native-v0.2.7")["NOTICES.txt"]).hexdigest()
        stale = raw.decode("ascii").replace(
            hashlib.sha256(files["NOTICES.txt"]).hexdigest(), stale_notices
        )
        release, crafted = make_release(tag, manifest_bytes=stale.encode("ascii"))
        self.assert_rejected(release, crafted)
        self.assertNotEqual(stale_notices, hashlib.sha256(files["NOTICES.txt"]).hexdigest())
        self.assertIsNotNone(previous)

        # The complete manifest from the previous release paired with new metadata.
        release, _ = make_release(tag)
        self.assert_rejected(release, previous[1])

    def test_release_assets_are_exact_unique_uploaded_and_sourced(self):
        tag = "native-v0.2.8"
        verify_native(*make_release(tag))

        # An extra file from another release must not be picked up.
        release, raw = make_release(tag)
        extra = dict(asset(release, "SHA256SUMS"))
        extra["name"] = "artifact-manifest.json"
        extra["browser_download_url"] = (
            f"https://github.com/{SDK}/releases/download/{tag}/artifact-manifest.json"
        )
        release["assets"].append(extra)
        self.assert_rejected(release, raw)

        # Two assets with the same expected name are ambiguous.
        release, raw = make_release(tag)
        release["assets"].append(dict(asset(release, "quirewise.dll")))
        self.assert_rejected(release, raw)

        # A required asset is missing.
        release, raw = make_release(tag)
        release["assets"] = [a for a in release["assets"] if a["name"] != "libquirewise.so"]
        self.assert_rejected(release, raw)

        # No assets at all.
        release, raw = make_release(tag)
        release["assets"] = []
        self.assert_rejected(release, raw)

        for name in ("quirewise.dll", "libquirewise.so", "NOTICES.txt", "SHA256SUMS"):
            for state in ("starter", "pending", ""):
                with self.subTest(name=name, state=state):
                    release, raw = make_release(tag)
                    asset(release, name)["state"] = state
                    self.assert_rejected(release, raw)

            for digest_value in ("", "sha256:", "sha256:" + "A" * 64,
                                 "sha256:" + "0" * 63, "md5:" + "0" * 32, None):
                with self.subTest(name=name, digest=digest_value):
                    release, raw = make_release(tag)
                    asset(release, name)["digest"] = digest_value
                    self.assert_rejected(release, raw)

        for field, value in (
            ("browser_download_url",
             f"https://github.com/Quirewise/other-repo/releases/download/{tag}/NOTICES.txt"),
            ("browser_download_url",
             f"https://github.com/{SDK}/releases/download/native-v0.2.7/NOTICES.txt"),
            ("browser_download_url", "https://example.invalid/NOTICES.txt"),
            ("browser_download_url", ""),
            ("url", "https://api.github.com/repos/Quirewise/other-repo/releases/assets/1"),
            ("url", ""),
        ):
            with self.subTest(field=field, value=value):
                release, raw = make_release(tag)
                asset(release, "NOTICES.txt")[field] = value
                self.assert_rejected(release, raw)

        for field, value in (
            ("draft", True),
            ("prerelease", True),
            ("draft", None),
            ("url", "https://api.github.com/repos/Quirewise/other-repo/releases/42"),
            ("html_url", f"https://github.com/{SDK}/releases/tag/native-v0.2.7"),
            ("tag_name", "native-v0.2.7"),
        ):
            with self.subTest(field=field, value=value):
                release, raw = make_release(tag)
                release[field] = value
                self.assert_rejected(release, raw)

    def test_unknown_release_format_stops(self):
        for tag in ("native-v0.2.4", "native-v0.3.0", "v0.66.0", "", None):
            with self.subTest(tag=tag):
                release, raw = make_release("native-v0.2.8")
                release["tag_name"] = tag
                self.assert_rejected(release, raw)

        # A plausible future layout is not assumed to be reviewed.
        release, raw = make_release("native-v0.2.8")
        release["tag_name"] = "native-v0.2.9"
        release["html_url"] = f"https://github.com/{SDK}/releases/tag/native-v0.2.9"
        for item in release["assets"]:
            item["browser_download_url"] = item["browser_download_url"].replace(
                "native-v0.2.8", "native-v0.2.9"
            )
        self.assert_rejected(release, raw)


class DigestTests(unittest.TestCase):
    def test_digest_requires_one_uploaded_sha256_asset(self):
        release, _ = make_release("native-v0.2.6")
        expected = hashlib.sha256(sample_files("native-v0.2.6")["quirewise.dll"]).hexdigest()
        self.assertEqual(digest(release, "quirewise.dll"), expected)

        release, _ = make_release("native-v0.2.6")
        release["assets"].append(dict(asset(release, "quirewise.dll")))
        with self.assertRaises(ValueError):
            digest(release, "quirewise.dll")

        release, _ = make_release("native-v0.2.6")
        asset(release, "quirewise.dll")["state"] = "pending"
        with self.assertRaises(ValueError):
            digest(release, "quirewise.dll")

        release, _ = make_release("native-v0.2.6")
        asset(release, "quirewise.dll")["digest"] = "sha256:not-a-digest"
        with self.assertRaises(ValueError):
            digest(release, "quirewise.dll")

        release, _ = make_release("native-v0.2.6")
        with self.assertRaises(ValueError):
            digest(release, "missing.dll")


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


if __name__ == "__main__":
    unittest.main()
