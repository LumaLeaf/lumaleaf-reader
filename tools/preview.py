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


def latest(repo):
    data = json.loads(subprocess.check_output(
        ["gh", "api", f"repos/LumaLeaf/lumaleaf-{repo}/releases/latest"]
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


def verify_native(release, raw):
    if hashlib.sha256(raw).hexdigest() != digest(release, "SHA256SUMS"):
        raise ValueError("Checksum file does not match GitHub release metadata")
    lines = raw.decode("ascii").splitlines()
    expected = [f"{digest(release, name)}  {name}" for name in ("quirewise.dll", "libquirewise.so")]
    if sorted(lines) != sorted(expected):
        raise ValueError("Native assets do not match SHA256SUMS")


def preview_version(local, stable):
    patch = max(patch_number(local, ""), patch_number(stable, "v") + 1)
    return f"0.2.{patch}"


def main():
    pin = Path("native-version.txt").read_text(encoding="utf-8").strip()
    spec = Path("pubspec.yaml").read_text(encoding="utf-8")
    refs = re.findall(r"url: https://github\.com/LumaLeaf/lumaleaf-engine\.git\n +ref: (\S+)", spec)
    if refs != [pin, pin]:
        raise ValueError("Dart refs do not match native-version.txt")
    native = latest("engine")
    tag = native["tag_name"]
    changed = select(pin, tag)
    print(f"{pin} -> {tag}, changed={changed}")
    if not changed and os.getenv("REBUILD") != "true":
        return
    sums = subprocess.check_output([
        "gh", "release", "download", tag, "-R", "LumaLeaf/lumaleaf-engine",
        "-p", "SHA256SUMS", "-O", "-",
    ])
    verify_native(native, sums)
    reader = latest("reader")
    stable = reader["tag_name"]
    local = re.search(r"(?m)^version: (\S+)$", spec).group(1)
    number = preview_version(local, stable)
    archive = f"lumaleaf-reader-{stable}-win-x64.zip"
    fields = dict(build="true", changed=str(changed).lower(), tag=tag,
                  dll=digest(native, "quirewise.dll"), version=number,
                  stable=stable, archive=archive, baseline=digest(reader, archive))
    results = "".join(f"{key}={value}\n" for key, value in fields.items())
    print(results)
    if "GITHUB_OUTPUT" in os.environ:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write(results)


if __name__ == "__main__":
    main()
