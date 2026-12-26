"""Select a compatible native release and the Windows upgrade baseline."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess


def patch_number(tag, prefix):
    # Validate each source independently, even when both refs have moved together.
    match = re.fullmatch(re.escape(prefix) + r"0\.2\.(0|[1-9][0-9]*)", tag)
    if not match:
        raise ValueError(f"Automation requires a stable 0.2.x release, got {tag}")
    return int(match[1])


def select(pin, candidate):
    old = patch_number(pin, "native-v")
    new = patch_number(candidate, "native-v")
    if new < old:
        raise ValueError(f"Manual review required: {pin} -> {candidate}")
    return new > old


SDK = "Quirewise/quirewise-pdf-sdk"
RELEASES_API = f"https://api.github.com/repos/{SDK}/releases/"
RELEASES_WEB = f"https://github.com/{SDK}/releases/"

# The checksum layouts actually published for the reviewed stable native
# releases. native-v0.2.5 and native-v0.2.6 are ABI 2 releases and publish the
# legacy two-entry layout (DLL and SO). native-v0.2.7 and native-v0.2.8 are the
# ABI 3 releases and also publish NOTICES.txt. These versions are explicit:
# a release whose manifest omits a declaration is not downgraded to the legacy
# layout, and a tag that is not listed here stops verification until its
# published layout has been reviewed.
NATIVE_FORMATS = {
    "native-v0.2.5": ("quirewise.dll", "libquirewise.so"),
    "native-v0.2.6": ("quirewise.dll", "libquirewise.so"),
    "native-v0.2.7": ("quirewise.dll", "libquirewise.so", "NOTICES.txt"),
    "native-v0.2.8": ("quirewise.dll", "libquirewise.so", "NOTICES.txt"),
}

_DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
_CHECKSUM_LINE = re.compile(r"([0-9a-f]{64})  ([A-Za-z0-9][A-Za-z0-9._-]*)")
_RELEASE_URL = re.compile(re.escape(RELEASES_API) + r"[0-9]+")
_ASSET_URL = re.compile(re.escape(RELEASES_API) + r"assets/[0-9]+")


def latest_native(releases=None):
    # The SDK also publishes regular vX.Y.Z releases on the same repository.
    if releases is None:
        pages = json.loads(subprocess.check_output([
            "gh", "api", "--paginate", "--slurp", f"repos/{SDK}/releases?per_page=100",
        ]))
        releases = [item for page in pages for item in page]
    stable = [item for item in releases if not item["draft"] and not item["prerelease"]
              and item["tag_name"].startswith("native-v")]
    if not stable:
        raise ValueError("No published native release")
    return max(stable, key=lambda item: item["published_at"])


def latest_reader():
    data = json.loads(subprocess.check_output(
        ["gh", "api", "repos/LumaLeaf/lumaleaf-reader/releases/latest"]
    ))
    if data["draft"] or data["prerelease"]:
        raise ValueError("Only published stable releases are supported")
    return data


def digest(release, name):
    asset, = [item for item in release["assets"] if item["name"] == name]
    value = asset.get("digest") or ""
    if asset["state"] != "uploaded" or not re.fullmatch(r"sha256:[0-9a-f]{64}", value):
        raise ValueError(f"Missing verified digest: {name}")
    return value[7:]


def _hash(data):
    return hashlib.sha256(data).hexdigest()


def _native_asset(release, name, tag):
    matches = [item for item in release["assets"] if item.get("name") == name]
    if len(matches) != 1:
        raise ValueError(f"Expected one {name} asset, found {len(matches)}")
    asset = matches[0]
    if asset.get("state") != "uploaded":
        raise ValueError(f"Native asset is not uploaded: {name}")
    value = asset.get("digest")
    if not isinstance(value, str) or not _DIGEST.fullmatch(value):
        raise ValueError(f"Missing verified digest: {name}")
    if asset.get("browser_download_url") != f"{RELEASES_WEB}download/{tag}/{name}":
        raise ValueError(f"Unexpected download source: {name}")
    if not isinstance(asset.get("url"), str) or not _ASSET_URL.fullmatch(asset["url"]):
        raise ValueError(f"Unexpected asset source: {name}")
    size = asset.get("size")
    if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
        raise ValueError(f"Missing asset size: {name}")
    return asset, value[7:]


def _check_release(release, tag):
    if release.get("tag_name") != tag:
        raise ValueError(f"Release tag does not match {tag}")
    if release.get("draft") is not False or release.get("prerelease") is not False:
        raise ValueError(f"Native release {tag} must be published and stable")
    if not isinstance(release.get("url"), str) or not _RELEASE_URL.fullmatch(release["url"]):
        raise ValueError(f"Native release {tag} did not come from the reviewed repository")
    if release.get("html_url") != f"{RELEASES_WEB}tag/{tag}":
        raise ValueError(f"Unexpected release page for {tag}")
    assets = release.get("assets")
    if not isinstance(assets, list) or not all(
        isinstance(item, dict) and isinstance(item.get("name"), str) for item in assets
    ):
        raise ValueError(f"Malformed release assets for {tag}")
    names = [item["name"] for item in assets]
    if len(names) != len(set(names)):
        raise ValueError(f"Duplicate release assets for {tag}")


def _parse_checksums(raw, tag):
    expected = NATIVE_FORMATS[tag]
    try:
        text = raw.decode("ascii")
    except (AttributeError, UnicodeDecodeError) as error:
        raise ValueError("SHA256SUMS must be ASCII bytes") from error
    if "\r" in text or not text.endswith("\n"):
        raise ValueError("SHA256SUMS must use LF line endings and end with a newline")
    lines = text.split("\n")[:-1]
    if len(lines) != len(expected):
        raise ValueError(
            f"SHA256SUMS must declare exactly {len(expected)} files for {tag}"
        )
    declared = {}
    for index, line in enumerate(lines):
        match = _CHECKSUM_LINE.fullmatch(line)
        if not match:
            raise ValueError(f"Malformed SHA256SUMS line {index + 1}")
        value, name = match.groups()
        if name != expected[index]:
            raise ValueError(f"Unexpected SHA256SUMS entry {index + 1}: {name}")
        declared[name] = value
    return declared


def verify_native(release, raw):
    """Verify a native release's manifest and asset metadata against each other.

    Every expected asset must be published exactly once, uploaded and sourced
    from the reviewed repository and tag. The manifest bytes must match the
    recorded SHA256SUMS digest and size, and every line must match the digest
    and declared layout for the release's explicit version.
    """
    if not isinstance(raw, (bytes, bytearray)):
        raise ValueError("SHA256SUMS must be downloaded as bytes")
    tag = release.get("tag_name")
    if tag not in NATIVE_FORMATS:
        raise ValueError(f"Unsupported native release layout: {tag}")
    _check_release(release, tag)

    files = NATIVE_FORMATS[tag]
    expected_assets = set(files) | {"SHA256SUMS"}
    published = [item["name"] for item in release["assets"]]
    if len(published) != len(expected_assets) or set(published) != expected_assets:
        raise ValueError(f"Native release {tag} has an unexpected set of assets")

    verified = {name: _native_asset(release, name, tag)
                for name in sorted(expected_assets)}
    sums, sums_digest = verified["SHA256SUMS"]
    if len(raw) != sums["size"]:
        raise ValueError("SHA256SUMS size does not match GitHub release metadata")
    if _hash(raw) != sums_digest:
        raise ValueError("Checksum file does not match GitHub release metadata")

    declared = _parse_checksums(raw, tag)
    for name in files:
        _, release_digest = verified[name]
        if declared[name] != release_digest:
            raise ValueError(f"SHA256SUMS does not match GitHub metadata for {name}")
    return declared


def preview_version(local, stable):
    patch = max(patch_number(local, ""), patch_number(stable, "v") + 1)
    return f"0.2.{patch}"


def main():
    pin = Path("native-version.txt").read_text(encoding="utf-8").strip()
    spec = Path("pubspec.yaml").read_text(encoding="utf-8")
    refs = re.findall(r"url: https://github\.com/Quirewise/quirewise-pdf-sdk\.git\n +ref: (\S+)\n +path: bindings/dart\n", spec)
    if refs != [pin]:
        raise ValueError("Dart binding does not match native-version.txt")
    native = latest_native()
    tag = native["tag_name"]
    changed = select(pin, tag)
    print(f"{pin} -> {tag}, changed={changed}")
    if not changed and os.getenv("REBUILD") != "true":
        return
    sums = subprocess.check_output([
        "gh", "release", "download", tag, "-R", SDK,
        "-p", "SHA256SUMS", "-O", "-",
    ])
    verify_native(native, sums)
    reader = latest_reader()
    stable = reader["tag_name"]
    local = re.search(r"(?m)^version: (\S+)$", spec).group(1)
    number = preview_version(local, stable)
    archive = f"lumaleaf-reader-{stable}-win-x64.zip"
    notices = digest(native, "NOTICES.txt") if "NOTICES.txt" in NATIVE_FORMATS[tag] else ""
    fields = dict(build="true", changed=str(changed).lower(), tag=tag,
                  dll=digest(native, "quirewise.dll"), notices=notices,
                  version=number, stable=stable, archive=archive,
                  baseline=digest(reader, archive))
    results = "".join(f"{key}={value}\n" for key, value in fields.items())
    print(results)
    if "GITHUB_OUTPUT" in os.environ:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write(results)


if __name__ == "__main__":
    main()
