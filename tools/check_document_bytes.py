"""Measure ABI 3 document-arena growth and exercise raster/cancel basics.

Uses the Quirewise PDF SDK 0.66.0 shared library through its C ABI 3 only:
version gate first, then gated QwvOpenOptions / QwvPageInfo / QwvRasterRequest /
QwvRasterReport structures, qwv_raster() and qwv_raster_free(). No Flutter or
bitmap cache is involved.

Example (from the reader repository root):

    python -B tools/check_document_bytes.py <quirewise.dll> <scan.pdf> \
        --page 1 --width 640 --repeat 50 --check
"""
from __future__ import annotations

import argparse
import ctypes as c
import hashlib
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from print_probe.qwv_abi3 import (  # noqa: E402
    AbiMismatchError,
    CANCEL_ACCEPTED,
    CANCEL_ALREADY_REQUESTED,
    CANCEL_UNKNOWN_OP,
    OPERATION_CANCELLED,
    RASTER_PURPOSE_VIEW,
    RELEASE_DONE,
    RELEASE_UNKNOWN,
    STATUS_ERR_CANCELLED,
    STATUS_OK,
    QwvError,
    QwvLibrary,
    read_rgba,
)

# The old ABI 2 tool passed 2**26 as the pixel budget; keep the same bound.
MAX_PIXELS = 2**26


class ProcessMemoryCountersEx(c.Structure):
    """PROCESS_MEMORY_COUNTERS_EX (psapi.h) for process-wide context only."""

    _fields_ = [
        ("cb", c.c_uint32),
        ("PageFaultCount", c.c_uint32),
        ("PeakWorkingSetSize", c.c_size_t),
        ("WorkingSetSize", c.c_size_t),
        ("QuotaPeakPagedPoolUsage", c.c_size_t),
        ("QuotaPagedPoolUsage", c.c_size_t),
        ("QuotaPeakNonPagedPoolUsage", c.c_size_t),
        ("QuotaNonPagedPoolUsage", c.c_size_t),
        ("PagefileUsage", c.c_size_t),
        ("PeakPagefileUsage", c.c_size_t),
        ("PrivateUsage", c.c_size_t),
    ]


def process_memory() -> dict[str, int] | None:
    """Current working set/private bytes and process peak working set.

    These numbers are process-wide context only; they are not the document
    arena measured by qwv_document_bytes().
    """
    if os.name != "nt":
        return None
    try:
        kernel32 = c.WinDLL("kernel32", use_last_error=True)
        kernel32.GetCurrentProcess.argtypes = []
        kernel32.GetCurrentProcess.restype = c.c_void_p
        psapi = c.WinDLL("psapi", use_last_error=True)
        psapi.GetProcessMemoryInfo.argtypes = [
            c.c_void_p,
            c.POINTER(ProcessMemoryCountersEx),
            c.c_uint32,
        ]
        psapi.GetProcessMemoryInfo.restype = c.c_int
        counters = ProcessMemoryCountersEx()
        counters.cb = c.sizeof(ProcessMemoryCountersEx)
        if not psapi.GetProcessMemoryInfo(
            kernel32.GetCurrentProcess(), c.byref(counters), counters.cb
        ):
            return None
    except OSError:
        return None
    return {
        "working_set": int(counters.WorkingSetSize),
        "peak_working_set": int(counters.PeakWorkingSetSize),
        "private": int(counters.PrivateUsage),
    }


def process_text(sample: dict[str, int] | None, prefix: str) -> str:
    if sample is None:
        return f"process {prefix} unavailable"
    return (
        f"process {prefix} working_set={sample['working_set']} "
        f"peak_working_set={sample['peak_working_set']} private={sample['private']}"
    )


def require(condition: bool, message: str) -> None:
    if not condition:
        raise QwvError(message)


def pre_cancel_check(library: QwvLibrary, document, index: int, scale: float) -> None:
    """Assert pre-start cancellation, idempotence, release and handle reuse."""
    operation = library.operation_open()
    first = library.operation_cancel(operation)
    second = library.operation_cancel(operation)
    code, state, _ = library.operation_state(operation)
    require(first == CANCEL_ACCEPTED, f"first cancel returned {first}")
    require(second == CANCEL_ALREADY_REQUESTED, f"second cancel returned {second}")
    require(
        code == STATUS_OK and state == OPERATION_CANCELLED,
        f"pre-cancelled operation state {state} (query status {code})",
    )
    raster_code, report = library.raster(
        document,
        index,
        purpose=RASTER_PURPOSE_VIEW,
        scale=scale,
        max_pixels=MAX_PIXELS,
        operation_id=operation,
    )
    try:
        require(
            raster_code == STATUS_ERR_CANCELLED,
            "pre-cancelled raster returned "
            f"{raster_code} ({library.status_name(raster_code)}), expected cancelled",
        )
        require(
            not report.pixels and report.bytes == 0,
            "pre-cancelled raster allocated pixels",
        )
        require(
            report.width == 0 and report.height == 0,
            "pre-cancelled raster reported a size",
        )
        require(
            report.struct_size == c.sizeof(type(report)) and report.abi_version == 3,
            "pre-cancelled raster did not preserve the report gate",
        )
    finally:
        library.raster_free(report)
    release = library.operation_release(operation)
    double_release = library.operation_release(operation)
    after_code, _, _ = library.operation_state(operation)
    unknown_cancel = library.operation_cancel(0xFFFFFFFFFFFFFFFE)
    require(release == RELEASE_DONE, f"operation release returned {release}")
    require(
        double_release == RELEASE_UNKNOWN,
        f"double operation release returned {double_release}",
    )
    require(after_code == RELEASE_UNKNOWN, f"released operation still known ({after_code})")
    require(
        unknown_cancel == CANCEL_UNKNOWN_OP,
        f"cancel of unknown operation returned {unknown_cancel}",
    )
    # Cancellation never invalidates the handle.
    library.page_geometry(document, index)
    print(
        "cancel pre_start=accepted idempotent=already_requested "
        "state=cancelled raster=-12/cancelled pixels=0 bytes=0 "
        "release=done double_release=unknown unknown_cancel=unknown_op "
        "handle_usable=1"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("library", type=Path)
    parser.add_argument("pdf", type=Path)
    parser.add_argument("--page", type=int, default=1, help="one-based page")
    parser.add_argument("--width", type=int, default=640)
    parser.add_argument("--repeat", type=int, default=50)
    parser.add_argument(
        "--check",
        action="store_true",
        help="fail if the document arena grows after warm-up",
    )
    parser.add_argument(
        "--repair-level",
        type=int,
        choices=(0, 1, 2, 3),
        default=0,
        help="QwvOpenOptions.repair_level (0 none; default matches the old tool)",
    )
    parser.add_argument(
        "--expect-sha256",
        default=None,
        help="optional SHA-256 the loaded DLL must match (case-insensitive)",
    )
    args = parser.parse_args()
    if min(args.page, args.width, args.repeat) < 1:
        parser.error("page, width and repeat must be positive")

    try:
        library = QwvLibrary(args.library)
    except (AbiMismatchError, QwvError, OSError) as error:
        print(f"check_document_bytes: error: {error}", file=sys.stderr)
        return 2

    try:
        info = library.describe()
        if args.expect_sha256 and info["sha256"].lower() != args.expect_sha256.lower():
            raise QwvError(
                f"loaded DLL SHA-256 {info['sha256']} does not match "
                f"expected {args.expect_sha256}"
            )
        print(
            f"library path={info['path']} loaded={info['loaded_path']} "
            f"size={info['size']} sha256={info['sha256']} abi={info['abi']} "
            f"version={info['version']} capabilities=0x{info['capabilities']:X}"
        )

        try:
            document = library.open_document(args.pdf, repair_level=args.repair_level)
        except OSError as error:
            raise QwvError(f"cannot read PDF {args.pdf}: {error}") from error
        try:
            page_count = library.page_count(document)
            require(
                args.page <= page_count,
                f"page {args.page} out of range (document has {page_count} pages)",
            )
            index = args.page - 1
            geometry = library.page_geometry(document, index)
            require(
                geometry.width > 0 and geometry.height > 0,
                f"page geometry is not usable: {geometry.width}x{geometry.height}",
            )
            require(
                geometry.index == index and geometry.rotation in (0, 90, 180, 270),
                f"unexpected page geometry index={geometry.index} "
                f"rotation={geometry.rotation}",
            )
            require(geometry.user_unit > 0, "page user_unit is not positive")
            scale = args.width / geometry.width
            require(scale > 0, "computed raster scale is not positive")
            print(
                f"open repair_level={args.repair_level} pages={page_count} "
                f"page={args.page} size_pt={geometry.width:.3f}x{geometry.height:.3f} "
                f"rotation={geometry.rotation} user_unit={geometry.user_unit:.3f}"
            )

            pre_cancel_check(library, document, index, scale)

            counts: list[int] = []
            widths: list[int] = []
            heights: list[int] = []
            digests: set[str] = set()
            before_process = process_memory()
            for _ in range(args.repeat + 1):
                code, report = library.raster(
                    document,
                    index,
                    purpose=RASTER_PURPOSE_VIEW,
                    scale=scale,
                    max_pixels=MAX_PIXELS,
                    operation_id=0,
                )
                if code != STATUS_OK:
                    library.raster_free(report)
                    raise library.error(f"qwv_raster(page {args.page})", code)
                try:
                    require(
                        report.purpose == RASTER_PURPOSE_VIEW,
                        f"raster report purpose {report.purpose} != VIEW",
                    )
                    require(
                        report.flags == 0,
                        f"raster report truncated/flags 0x{report.flags:x}",
                    )
                    require(
                        report.ops_skipped == 0,
                        f"raster skipped {report.ops_skipped} operations",
                    )
                    rgba = read_rgba(report)
                    opaque = rgba[3::4].count(255)
                    require(
                        opaque == report.width * report.height,
                        f"RGBA alpha was not opaque ({opaque} of "
                        f"{report.width * report.height} pixels are 255)",
                    )
                    digest = hashlib.sha256(rgba).hexdigest()
                    digests.add(digest)
                    widths.append(report.width)
                    heights.append(report.height)
                    counts.append(library.document_bytes(document))
                finally:
                    library.raster_free(report)
                    require(
                        not report.pixels and report.bytes == 0,
                        "qwv_raster_free did not clear the report pixels",
                    )
                    require(
                        report.struct_size == c.sizeof(type(report))
                        and report.abi_version == 3
                        and report.reserved == 0,
                        "qwv_raster_free did not preserve the report gate",
                    )
            after_process = process_memory()

            delta = counts[-1] - counts[0]
            steps = sorted({later - earlier for earlier, later in zip(counts, counts[1:])})
            require(
                len(set(widths)) == 1 and len(set(heights)) == 1,
                f"raster dimensions changed across repeats: {sorted(set(widths))}x"
                f"{sorted(set(heights))}",
            )
            print(
                f"raster w={widths[0]} h={heights[0]} bytes={widths[0] * heights[0] * 4} "
                f"purpose=view full_rgba=1 alpha=opaque "
                f"sha256_variants={len(digests)} sha256={sorted(digests)[0]}"
            )
            print(
                f"page={args.page} width={args.width} repeats={args.repeat} "
                f"warm={counts[0]} after={counts[-1]} delta={delta} steps={steps}"
            )
            print("pool=document_pool (qwv_document_bytes; excludes process/heap)")
            print(process_text(before_process, "before"))
            print(process_text(after_process, "after"))
            if args.check:
                print(f"check={'ok' if delta <= 0 else 'failed'} delta={delta}")
                return 0 if delta <= 0 else 1
            return 0
        finally:
            library.close(document)
    except (QwvError, OSError) as error:
        print(f"check_document_bytes: error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
