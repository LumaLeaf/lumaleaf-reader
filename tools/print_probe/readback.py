"""Verify the synthetic print probe output through the locked ABI 3 DLL.

Standard library only; the ctypes ABI 3 layouts are shared with
check_document_bytes.py via qwv_abi3.py. Usage (from the reader repository
root):

    python -B tools/print_probe/readback.py --root <fresh probe dir> --dll <quirewise.dll>

The manifest written by print_probe records the run id, start/finish times, the
DLL SHA-256 that was actually loaded, the ABI check results and the SHA-256 of
every artifact. This script refuses a manifest from another run, a DLL that
does not match the manifest, stale or altered PDFs, and any zero-page cancel
output, before reading the PDFs with qwv_open_document / qwv_page_geometry /
qwv_raster.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from qwv_abi3 import (  # noqa: E402
    RASTER_PURPOSE_VIEW,
    STATUS_OK,
    AbiMismatchError,
    QwvError,
    QwvLibrary,
    read_rgba,
    sha256_file,
)

RASTER_MAX_PIXELS = 4 * 1024 * 1024
MTIME_TOLERANCE = 2.0


def require(condition: bool, message: str) -> None:
    if not condition:
        raise QwvError(message)


def check_artifact(name: str, path: Path, record: dict, started: float,
                   finished: float) -> None:
    require(isinstance(record, dict), f"manifest artifact {name} is missing")
    require(record.get("exists") is True, f"manifest says {name} does not exist")
    require(path.is_file(), f"{name} is missing: {path}")
    stat = path.stat()
    require(stat.st_size > 0, f"{name} is empty")
    require(
        stat.st_size == record.get("size"),
        f"{name} size {stat.st_size} != manifest size {record.get('size')}",
    )
    actual = sha256_file(path)
    require(
        actual.lower() == str(record.get("sha256", "")).lower(),
        f"{name} SHA-256 {actual} != manifest {record.get('sha256')}",
    )
    require(
        started - MTIME_TOLERANCE <= stat.st_mtime <= finished + MTIME_TOLERANCE,
        f"{name} mtime {stat.st_mtime} is outside this run "
        f"[{started}, {finished}]",
    )
    print(
        f"fresh {name}: size={stat.st_size} mtime={stat.st_mtime:.3f} "
        f"sha256={actual}"
    )


def validate_run(root: Path, dll_path: Path, expect_sha256: str | None) -> dict:
    manifest_path = root / "out.pdf.json"
    require(manifest_path.is_file(), f"probe manifest is missing: {manifest_path}")
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise QwvError(f"cannot read probe manifest {manifest_path}: {error}") from error
    require(isinstance(manifest, dict), "probe manifest is not a JSON object")
    require(
        manifest.get("schema") == 2,
        f"unsupported probe manifest schema {manifest.get('schema')!r}; "
        "rerun the ABI 3 print_probe",
    )
    run_id = manifest.get("run_id")
    require(isinstance(run_id, str) and run_id, "manifest run_id is missing")
    started = manifest.get("started_unix")
    finished = manifest.get("finished_unix")
    require(
        isinstance(started, (int, float)) and isinstance(finished, (int, float)),
        "manifest start/finish timestamps are missing",
    )
    now = time.time()
    require(finished >= started, "manifest finish time precedes its start time")
    require(finished <= now + 5.0, "manifest finish time is in the future")
    manifest_mtime = manifest_path.stat().st_mtime
    require(
        manifest_mtime >= started - MTIME_TOLERANCE,
        f"manifest mtime {manifest_mtime} predates this run ({started})",
    )

    require(manifest.get("exit_code") == 0, "probe recorded a failing exit code")
    abi = manifest.get("abi")
    require(isinstance(abi, dict), "manifest has no ABI results")
    for key in (
        "ok",
        "gate_ok",
        "document_ok",
        "permission_ok",
        "cancel_ok",
        "raster_ok",
    ):
        require(abi.get(key) is True, f"manifest ABI result {key} is not true")
    require(
        abi.get("failures") == 0 and abi.get("checks", 0) > 0,
        "manifest records ABI check failures",
    )
    require(abi.get("missing_exports") == 0, "manifest records missing exports")
    require(
        abi.get("removed_exports_present") == 0,
        "manifest records removed ABI 2 exports",
    )

    results = manifest.get("results")
    require(isinstance(results, dict), "manifest has no print results")
    main = results.get("main", {})
    require(
        main.get("ok") is True
        and main.get("state") == "committed"
        and main.get("placements") == 2
        and main.get("printed_pages") == 2,
        f"main print job did not commit two pages: {main}",
    )
    partial = results.get("cancel_partial", {})
    require(
        partial.get("ok") is True
        and partial.get("state") == "canceled"
        and partial.get("placements") == 1,
        f"partial cancellation did not stop after one submitted page: {partial}",
    )
    zero = results.get("cancel_zero", {})
    require(
        zero.get("ok") is True
        and zero.get("before_exists") is False
        and zero.get("after_exists") is False
        and zero.get("state") == "canceled"
        and zero.get("placements") == 0,
        f"zero-page cancellation contract failed: {zero}",
    )
    missing = results.get("missing_device", {})
    require(
        missing.get("ok") is True and missing.get("state") == "failed",
        f"missing-device diagnostic did not fail cleanly: {missing}",
    )
    cycles = results.get("cycles", {})
    require(
        cycles.get("expected", 0) > 0
        and cycles.get("success") == cycles.get("expected"),
        f"print lifecycle cycles did not all succeed: {cycles}",
    )

    dll = manifest.get("dll")
    require(isinstance(dll, dict), "manifest has no DLL identity")
    actual_sha = sha256_file(dll_path)
    actual_size = dll_path.stat().st_size
    require(dll.get("abi") == 3, "manifest DLL ABI is not 3")
    require(
        str(dll.get("sha256", "")).lower() == actual_sha.lower(),
        f"readback DLL SHA-256 {actual_sha} != probe manifest {dll.get('sha256')}",
    )
    require(
        dll.get("size") == actual_size,
        f"readback DLL size {actual_size} != probe manifest {dll.get('size')}",
    )
    manifest_dll = Path(str(dll.get("path", "")))
    require(
        manifest_dll.is_file()
        and os.path.normcase(str(manifest_dll.resolve()))
        == os.path.normcase(str(dll_path.resolve())),
        f"readback DLL {dll_path} is not the DLL the probe loaded ({manifest_dll})",
    )
    require(
        isinstance(dll.get("library_version"), str) and dll["library_version"],
        "manifest DLL version string is missing",
    )
    require(abi.get("required_exports") == 18, "unexpected probe export count")
    if expect_sha256:
        require(
            actual_sha.lower() == expect_sha256.lower(),
            f"readback DLL SHA-256 {actual_sha} != expected {expect_sha256}",
        )

    artifacts = manifest.get("artifacts")
    require(isinstance(artifacts, dict), "manifest has no artifact digests")
    out_path = root / "out.pdf"
    partial_path = root / "out.pdf.cancel-partial.pdf"
    zero_path = root / "out.pdf.cancel-zero.pdf"
    check_artifact("out.pdf", out_path, artifacts.get("out_pdf", {}), started, finished)
    check_artifact(
        "out.pdf.cancel-partial.pdf",
        partial_path,
        artifacts.get("cancel_partial_pdf", {}),
        started,
        finished,
    )
    zero_record = artifacts.get("cancel_zero_pdf", {})
    require(
        isinstance(zero_record, dict) and zero_record.get("exists") is False,
        f"manifest records a zero-page cancel artifact: {zero_record}",
    )
    require(
        not zero_path.exists(),
        f"zero-page cancellation left an output file: {zero_path}",
    )
    print(
        f"freshness run_id={run_id} started={started} finished={finished} "
        f"manifest_mtime={manifest_mtime:.3f} artifacts_match=1"
    )
    return manifest


def raster(lib: QwvLibrary, doc, page: int):
    """Render one page through qwv_raster and copy the whole RGBA buffer."""
    code, report = lib.raster(
        doc,
        page,
        purpose=RASTER_PURPOSE_VIEW,
        scale=1.0,
        max_pixels=RASTER_MAX_PIXELS,
    )
    try:
        if code != STATUS_OK:
            raise lib.error(f"qwv_raster(page {page + 1})", code)
        if report.purpose != RASTER_PURPOSE_VIEW:
            raise QwvError(f"raster purpose {report.purpose} != VIEW")
        if report.flags != 0:
            raise QwvError(f"raster report flags 0x{report.flags:x} (truncated)")
        if report.ops_skipped != 0:
            raise QwvError(f"raster skipped {report.ops_skipped} operations")
        rgba = read_rgba(report)
        opaque = rgba[3::4].count(255)
        if opaque != report.width * report.height:
            raise QwvError(
                f"raster RGBA alpha is not opaque ({opaque} of "
                f"{report.width * report.height})"
            )
        return rgba, report.width, report.height, report.ops_skipped
    finally:
        lib.raster_free(report)
        if report.pixels or report.bytes != 0:
            raise QwvError("qwv_raster_free did not clear the report")


def close(actual, expected, tolerance=25):
    return all(abs(a - b) <= tolerance for a, b in zip(actual, expected))


def inspect(lib: QwvLibrary, pdf: Path, manifest: dict, expected_pages: int, patterns):
    doc = lib.open_document(pdf, repair_level=0)
    try:
        count = lib.page_count(doc)
        if count != expected_pages:
            raise QwvError(f"expected {expected_pages} pages, got {count}")
        print(f"{pdf.name}: pages={count}")
        for index in range(count):
            info = lib.page_geometry(doc, index)
            if info.index != index or info.rotation not in (0, 90, 180, 270):
                raise QwvError(
                    f"unexpected geometry index={info.index} rotation={info.rotation}"
                )
            if info.width <= 0 or info.height <= 0:
                raise QwvError(f"page geometry {info.width}x{info.height} is invalid")
            rgba, pixel_width, pixel_height, skipped = raster(lib, doc, index)
            ink = None
            for y in range(pixel_height):
                for x in range(pixel_width):
                    offset = (y * pixel_width + x) * 4
                    red, green, blue = rgba[offset : offset + 3]
                    if max(255 - red, 255 - green, 255 - blue) > 10:
                        if ink is None:
                            ink = [x, y, x + 1, y + 1]
                        else:
                            ink[0] = min(ink[0], x)
                            ink[1] = min(ink[1], y)
                            ink[2] = max(ink[2], x + 1)
                            ink[3] = max(ink[3], y + 1)
            page = manifest["pages"][index]
            dpi_x, dpi_y = manifest["dpi_x"], manifest["dpi_y"]
            left_pt = page["x_px"] / dpi_x * 72.0
            top_pt = page["y_px"] / dpi_y * 72.0
            page_w = page["width_px"] / dpi_x * 72.0
            page_h = page["height_px"] / dpi_y * 72.0
            scale_x = pixel_width / info.width
            scale_y = pixel_height / info.height
            expected_box = [
                round(left_pt * scale_x),
                round(top_pt * scale_y),
                round((left_pt + page_w) * scale_x),
                round((top_pt + page_h) * scale_y),
            ]
            if ink is None or max(abs(a - b) for a, b in zip(ink, expected_box)) > 4:
                raise QwvError(
                    f"page {index + 1} ink bbox {ink} != expected {expected_box}"
                )
            left, top, right, bottom = expected_box
            box_w, box_h = right - left, bottom - top

            def sample(fx, fy):
                x = left + int(box_w * fx)
                y = top + int(box_h * fy)
                offset = (y * pixel_width + x) * 4
                return tuple(rgba[offset : offset + 3])

            samples = [
                sample(0.25, 0.25),
                sample(0.75, 0.25),
                sample(0.25, 0.75),
                sample(0.75, 0.75),
            ]
            pattern = patterns[index]
            for actual, wanted in zip(samples, pattern["quadrants"]):
                if not close(actual, wanted):
                    raise QwvError(f"page {index + 1} quadrant {actual} != {wanted}")
            alpha_text = ""
            if "alpha" in pattern:
                actual = sample(0.5, 0.5)
                if not close(actual, pattern["alpha"], tolerance=30):
                    raise QwvError(
                        f"page {index + 1} alpha sample {actual} != {pattern['alpha']}"
                    )
                alpha_text = f" alpha={actual}"
            print(
                f"  page {index + 1}: {info.width:.2f}x{info.height:.2f}pt "
                f"rotation={info.rotation} size={pixel_width}x{pixel_height} "
                f"skipped={skipped} rgba_bytes={len(rgba)} opaque=1 "
                f"ink={ink} expected={expected_box} quadrants={samples}{alpha_text}"
            )
    finally:
        lib.close(doc)


def main() -> int:
    repo = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--dll",
        type=Path,
        default=None,
        help="Quirewise DLL (default: QUIREWISE_DLL or third_party/quirewise/quirewise.dll)",
    )
    parser.add_argument(
        "--root", type=Path, default=repo / "build" / "print_probe"
    )
    parser.add_argument(
        "--expect-sha256",
        default=None,
        help="optional SHA-256 the readback DLL and probe manifest must match",
    )
    args = parser.parse_args()
    dll_path = args.dll
    if dll_path is None:
        env_dll = os.environ.get("QUIREWISE_DLL")
        dll_path = Path(env_dll) if env_dll else repo / "third_party" / "quirewise" / "quirewise.dll"
    try:
        dll_path = dll_path.expanduser().resolve(strict=True)
        root = args.root.expanduser().resolve(strict=True)
    except OSError as error:
        print(f"readback: error: {error}", file=sys.stderr)
        return 2
    try:
        library = QwvLibrary(dll_path)
    except (AbiMismatchError, QwvError, OSError) as error:
        print(f"readback: error: {error}", file=sys.stderr)
        return 2
    info = library.describe()
    print(
        f"dll path={info['path']} loaded={info['loaded_path']} "
        f"size={info['size']} sha256={info['sha256']} abi={info['abi']} "
        f"version={info['version']} capabilities=0x{info['capabilities']:X}"
    )
    try:
        manifest = validate_run(root, dll_path, args.expect_sha256)
        patterns = [
            {
                "quadrants": [
                    (255, 0, 0),
                    (0, 255, 0),
                    (0, 0, 255),
                    (255, 255, 0),
                ],
                "alpha": (255, 127, 127),
            },
            {
                "quadrants": [
                    (0, 255, 255),
                    (255, 0, 255),
                    (0, 0, 0),
                    (255, 128, 0),
                ],
            },
        ]
        inspect(library, root / "out.pdf", manifest, 2, patterns)
        inspect(library, root / "out.pdf.cancel-partial.pdf", manifest, 1, patterns)
        zero = root / "out.pdf.cancel-zero.pdf"
        if zero.exists() and zero.stat().st_size > 0:
            raise QwvError("zero-page cancellation left a non-empty output file")
        print(f"zero-cancel output exists={zero.exists()}")
        print("PASS")
        return 0
    except (QwvError, OSError, ValueError, KeyError) as error:
        print(f"readback: error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
