"""Verify the synthetic print probe output through the locked PDF DLL.

Standard library only. Usage (from the reader repository root):

    python tools/print_probe/readback.py
"""
from __future__ import annotations

import argparse
import ctypes as c
import json
from pathlib import Path


def bind(path: Path):
    lib = c.CDLL(str(path))
    ptr, number, size, real = c.c_void_p, c.c_int, c.c_size_t, c.c_double
    ref = c.POINTER

    def api(name, result, *args):
        func = getattr(lib, "qwv_" + name)
        func.argtypes = args
        func.restype = result
        return func

    api("open_file", number, c.c_char_p, c.c_char_p, ref(ptr))
    api("page_count", number, ptr, ref(size))
    api("page_info", number, ptr, size, ref(real), ref(real), ref(number))
    api(
        "raster_page",
        number,
        ptr,
        size,
        real,
        size,
        ref(ptr),
        ref(number),
        ref(number),
        ref(size),
        ref(size),
    )
    api("free_pixels", None, ptr)
    api("close", None, ptr)
    return lib


def raster(lib, doc, page):
    pointer, width, height = c.c_void_p(), c.c_int(), c.c_int()
    length, skipped = c.c_size_t(), c.c_size_t()
    code = lib.qwv_raster_page(
        doc,
        page,
        1.0,
        4 * 1024 * 1024,
        c.byref(pointer),
        c.byref(width),
        c.byref(height),
        c.byref(length),
        c.byref(skipped),
    )
    if code != 0 or not pointer.value:
        raise RuntimeError(f"raster failed on page {page + 1} ({code})")
    try:
        if length.value != width.value * height.value * 4:
            raise RuntimeError("incomplete raster")
        return bytes(c.string_at(pointer, length.value)), width.value, height.value, skipped.value
    finally:
        lib.qwv_free_pixels(pointer)


def close(actual, expected, tolerance=25):
    return all(abs(a - b) <= tolerance for a, b in zip(actual, expected))


def inspect(lib, pdf: Path, manifest: dict, expected_pages: int, patterns):
    doc = c.c_void_p()
    code = lib.qwv_open_file(str(pdf).encode("utf-8"), None, c.byref(doc))
    if code != 0 or not doc.value:
        raise RuntimeError(f"open failed ({code})")
    try:
        count = c.c_size_t()
        if lib.qwv_page_count(doc, c.byref(count)) != 0:
            raise RuntimeError("page count failed")
        if count.value != expected_pages:
            raise RuntimeError(f"expected {expected_pages} pages, got {count.value}")
        print(f"{pdf.name}: pages={count.value}")
        for index in range(count.value):
            width, height, rotation = c.c_double(), c.c_double(), c.c_int()
            if lib.qwv_page_info(
                doc, index, c.byref(width), c.byref(height), c.byref(rotation)
            ) != 0:
                raise RuntimeError(f"page info failed on {index}")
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
            scale_x = pixel_width / width.value
            scale_y = pixel_height / height.value
            expected_box = [
                round(left_pt * scale_x),
                round(top_pt * scale_y),
                round((left_pt + page_w) * scale_x),
                round((top_pt + page_h) * scale_y),
            ]
            if ink is None or max(abs(a - b) for a, b in zip(ink, expected_box)) > 4:
                raise RuntimeError(
                    f"page {index + 1} ink bbox {ink} != expected {expected_box}"
                )
            left, top, right, bottom = expected_box
            box_w, box_h = right - left, bottom - top

            def sample(fx, fy):
                x = left + int(box_w * fx)
                y = top + int(box_h * fy)
                offset = (y * pixel_width + x) * 4
                return tuple(rgba[offset : offset + 3])

            samples = [sample(0.25, 0.25), sample(0.75, 0.25), sample(0.25, 0.75), sample(0.75, 0.75)]
            pattern = patterns[index]
            for actual, wanted in zip(samples, pattern["quadrants"]):
                if not close(actual, wanted):
                    raise RuntimeError(
                        f"page {index + 1} quadrant {actual} != {wanted}"
                    )
            alpha_text = ""
            if "alpha" in pattern:
                actual = sample(0.5, 0.5)
                if not close(actual, pattern["alpha"], tolerance=30):
                    raise RuntimeError(
                        f"page {index + 1} alpha sample {actual} != {pattern['alpha']}"
                    )
                alpha_text = f" alpha={actual}"
            print(
                f"  page {index + 1}: {width.value:.2f}x{height.value:.2f}pt "
                f"rotation={rotation.value} size={pixel_width}x{pixel_height} "
                f"skipped={skipped} ink={ink} expected={expected_box} "
                f"quadrants={samples}{alpha_text}"
            )
    finally:
        lib.qwv_close(doc)


def main():
    repo = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--dll",
        type=Path,
        default=repo / "third_party" / "quirewise" / "quirewise.dll",
    )
    parser.add_argument(
        "--root", type=Path, default=repo / "build" / "print_probe"
    )
    args = parser.parse_args()
    manifest_path = args.root / "out.pdf.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    patterns = [
        {
            "quadrants": [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0)],
            "alpha": (255, 127, 127),
        },
        {
            "quadrants": [(0, 255, 255), (255, 0, 255), (0, 0, 0), (255, 128, 0)],
        },
    ]
    lib = bind(args.dll)
    inspect(lib, args.root / "out.pdf", manifest, 2, patterns)
    partial = args.root / "out.pdf.cancel-partial.pdf"
    if not partial.exists():
        raise RuntimeError("partial-cancel output is missing")
    inspect(lib, partial, manifest, 1, patterns)
    zero = args.root / "out.pdf.cancel-zero.pdf"
    if zero.exists() and zero.stat().st_size > 0:
        raise RuntimeError("zero-page cancellation left a non-empty output file")
    print(f"zero-cancel output exists={zero.exists()}")
    print("PASS")


if __name__ == "__main__":
    main()
