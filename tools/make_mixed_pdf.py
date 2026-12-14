"""Generate a small mixed-page-size PDF for QA (no third-party deps).

Pages: A4 portrait, A5 landscape, A3 portrait -- each with a distinct colored
rectangle so the reader's per-page metrics can be verified by eye.
"""

import os
import sys
import zlib

PAGES = [
    (595, 842, "0.85 0.2 0.2", (40, 60, 200, 120)),
    (842, 595, "0.2 0.55 0.35", (80, 80, 300, 160)),
    (1191, 842, "0.2 0.35 0.75", (120, 140, 500, 220)),
]


def build(scan=False):
    objects = []
    # 1 catalog, 2 pages, then per page: page obj + content obj
    kids = []
    page_objs = []
    pages = [PAGES[0]] * 24 if scan else PAGES
    for index, (w, h, color, rect) in enumerate(pages):
        x0, y0, x1, y1 = rect
        stream = (
            f"{color} rg\n{x0} {y0} {x1 - x0} {y1 - y0} re f\n"
            "0.1 0.1 0.1 RG 4 w\n20 20 %d %d re S\n" % (w - 40, h - 40)
        ).encode()
        image = None
        if scan:
            # Grayscale scan with a different line pattern per page.
            pixels = bytes(
                32 if 10 < x < 105 and 15 < y < 145 and (y + index) % 9 < 3 else 248
                for y in range(168) for x in range(119)
            )
            image = zlib.compress(pixels)
            stream = b"q 595 0 0 842 0 0 cm /Scan Do Q\n"
        page_objs.append((w, h, stream, image))

    def add(obj_bytes):
        objects.append(obj_bytes)
        return len(objects)

    catalog_id = add(b"")  # placeholder
    pages_id = add(b"")
    page_ids = []
    for w, h, stream, image in page_objs:
        resources = b""
        if image is not None:
            image_id = add(
                b"<< /Type /XObject /Subtype /Image /Width 119 /Height 168 "
                b"/BitsPerComponent 8 /ColorSpace /DeviceGray /Filter /FlateDecode "
                b"/Length %d >>\nstream\n" % len(image) + image + b"\nendstream"
            )
            resources = b"/Resources << /XObject << /Scan %d 0 R >> >> " % image_id
        # content first so we know its id? build ids sequentially
        content_id = len(objects) + 2
        page_id = len(objects) + 1
        page_ids.append(page_id)
        objects.append(
            b"<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %d %d] "
            b"%s/Contents %d 0 R >>" % (pages_id, w, h, resources, content_id)
        )
        objects.append(
            b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"endstream"
        )

    objects[catalog_id - 1] = b"<< /Type /Catalog /Pages %d 0 R >>" % pages_id
    kids = b" ".join(b"%d 0 R" % i for i in page_ids)
    objects[pages_id - 1] = (
        b"<< /Type /Pages /Kids [" + kids + b"] /Count %d >>" % len(page_ids)
    )

    out = bytearray(b"%PDF-1.5\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for i, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % i + body + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n" % (len(objects) + 1)
    out += b"0000000000 65535 f \n"
    for off in offsets[1:]:
        out += b"%010d 00000 n \n" % off
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (
        len(objects) + 1,
        xref,
    )
    return bytes(out)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--scan":
        with open(sys.argv[2], "wb") as fh:
            fh.write(build(scan=True))
        sys.exit(0)
    target = os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        "testdata",
        "mixed-sizes.pdf",
    )
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "wb") as fh:
        fh.write(build())
    print("wrote", target, os.path.getsize(target), "bytes")
