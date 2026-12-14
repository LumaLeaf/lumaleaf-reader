"""Measure document arena growth through qwv_* without Flutter or a bitmap cache."""
import argparse
import ctypes as c
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('library', type=Path)
    parser.add_argument('pdf', type=Path)
    parser.add_argument('--page', type=int, default=1, help='one-based page')
    parser.add_argument('--width', type=int, default=640)
    parser.add_argument('--repeat', type=int, default=50)
    parser.add_argument('--check', action='store_true', help='fail if arena grows after warm-up')
    args = parser.parse_args()
    if min(args.page, args.width, args.repeat) < 1:
        parser.error('page, width and repeat must be positive')

    lib = c.CDLL(str(args.library.resolve(strict=True)))
    ptr, integer, size, real = c.c_void_p, c.c_int, c.c_size_t, c.c_double

    def api(name, result, *types):
        func = getattr(lib, 'qwv_' + name)
        func.argtypes = types
        func.restype = result
        return func

    open_file = api('open_file', integer, c.c_char_p, c.c_char_p, c.POINTER(ptr))
    arena = api('document_bytes', size, ptr)
    close = api('close', None, ptr)
    free = api('free_pixels', None, ptr)
    geometry = api('page_info', integer, ptr, size, c.POINTER(real),
                   c.POINTER(real), c.POINTER(integer))
    render = api('raster_page', integer, ptr, size, real, size, c.POINTER(ptr),
                 c.POINTER(integer), c.POINTER(integer), c.POINTER(size), c.POINTER(size))
    doc = ptr()
    status = open_file(str(args.pdf.resolve(strict=True)).encode('utf-8'), None, c.byref(doc))
    if status:
        raise RuntimeError(f'open failed ({status})')
    try:
        index = args.page - 1
        width, height, rotation = real(), real(), integer()
        status = geometry(doc, index, c.byref(width), c.byref(height), c.byref(rotation))
        if status or width.value <= 0:
            raise RuntimeError(f'page_info failed ({status})')
        counts = []
        for _ in range(args.repeat + 1):
            pixels, w, h, length, skipped = ptr(), integer(), integer(), size(), size()
            status = render(doc, index, args.width / width.value, 2**26, c.byref(pixels),
                            c.byref(w), c.byref(h), c.byref(length), c.byref(skipped))
            if status:
                raise RuntimeError(f'render failed ({status})')
            free(pixels)
            if skipped.value or not length.value or length.value != w.value * h.value * 4:
                raise RuntimeError('incomplete render')
            counts.append(arena(doc))
        delta = counts[-1] - counts[0]
        steps = sorted({b - a for a, b in zip(counts, counts[1:])})
        print(f'page={args.page} width={args.width} repeats={args.repeat} '
              f'warm={counts[0]} after={counts[-1]} delta={delta} steps={steps}')
        return 1 if args.check and delta > 0 else 0
    finally:
        close(doc)


if __name__ == '__main__':
    raise SystemExit(main())
