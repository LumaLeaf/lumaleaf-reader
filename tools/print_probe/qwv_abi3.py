"""Shared ABI 3 (Quirewise PDF SDK 0.66.0) ctypes definitions and loader.

Standard library only. The layouts mirror the public shared-library header
``native/include/quirewise/qwv.h`` for 64-bit targets. Only the structures the
Reader probes actually pass across the C ABI are declared here; every one of
them is a full-gate structure (``struct_size`` exact, ``abi_version`` 3,
``reserved`` 0).

The loader calls the scalar-only version gate first and refuses a library that
does not report ABI 3 before resolving any structure-taking entry point or any
removed ABI 2 symbol. It never falls back to the old ``qwv_open_file`` /
``qwv_page_info`` / ``qwv_raster_page`` / ``qwv_free_pixels`` calls.
"""
from __future__ import annotations

import ctypes as c
import hashlib
import os
from pathlib import Path

ABI_VERSION = 3
EXPECTED_LIBRARY_VERSION = "0.66.0"

# QwvStatus (qwv.h: 0..-14 mirror the core taxonomy, -15/-16 are layout gates).
STATUS_OK = 0
STATUS_ERR_INVALID_ARGUMENT = -1
STATUS_ERR_OUT_OF_MEMORY = -2
STATUS_ERR_IO = -3
STATUS_ERR_FORMAT = -4
STATUS_ERR_UNSUPPORTED = -5
STATUS_ERR_DECODE = -6
STATUS_ERR_EMPTY = -8
STATUS_ERR_EXTERNAL_DECODER_REQUIRED = -9
STATUS_ERR_RESOURCE_LIMIT = -11
STATUS_ERR_CANCELLED = -12
STATUS_ERR_SECURITY = -13
STATUS_ERR_INTERNAL = -14
STATUS_ERR_ABI_MISMATCH = -15
STATUS_ERR_STRUCT_SIZE = -16

# QwvRasterPurpose (ABI 3 has no legacy purpose).
RASTER_PURPOSE_VIEW = 0
RASTER_PURPOSE_PRINT = 1
RASTER_FLAG_ALLOW_TRUNCATED = 1 << 0
RASTER_REPORT_FLAG_TRUNCATED = 1 << 0

# qwv_operation_* results.
CANCEL_ACCEPTED = 0
CANCEL_ALREADY_REQUESTED = 1
CANCEL_TOO_LATE = 2
CANCEL_UNKNOWN_OP = 3
OPERATION_UNKNOWN = 0
OPERATION_QUEUED = 1
OPERATION_RUNNING = 2
OPERATION_COMPLETED = 3
OPERATION_CANCELLED = 4
OPERATION_FAILED = 5
RELEASE_DONE = 0
RELEASE_UNKNOWN = 1
RELEASE_BUSY = 2

# qwv_capabilities() bits used by these probes.
CAP_RASTER_VIEW = 1 << 0
CAP_RASTER_PRINT = 1 << 1
CAP_RASTER_REGION = 1 << 2
CAP_RASTER_TRUNCATE = 1 << 3
CAP_CANCEL_IN_PROGRESS = 1 << 4
CAP_CANCEL_PRE_START = 1 << 5
CAP_CANCEL_IDEMPOTENT = 1 << 6
CAP_CANCEL_STATE_QUERY = 1 << 7
CAP_FONT_CONFIG = 1 << 8
CAP_FONT_DIAGNOSTICS = 1 << 9
CAP_TEXT_SNAPSHOT = 1 << 10
CAP_TEXT_INTERACTION = 1 << 11
CAP_READING_ORDER = 1 << 12
CAP_PAGE_ANALYSIS = 1 << 13

# All ABI 3 capability bits documented for 0.66.0. The probes rely on the
# raster/cancel bits; the full mask is checked like upstream verify_abi.py so a
# library with a reduced surface is rejected before any structure is passed.
REQUIRED_CAPABILITIES = (
    CAP_RASTER_VIEW
    | CAP_RASTER_PRINT
    | CAP_RASTER_REGION
    | CAP_RASTER_TRUNCATE
    | CAP_CANCEL_IN_PROGRESS
    | CAP_CANCEL_PRE_START
    | CAP_CANCEL_IDEMPOTENT
    | CAP_CANCEL_STATE_QUERY
    | CAP_FONT_CONFIG
    | CAP_FONT_DIAGNOSTICS
    | CAP_TEXT_SNAPSHOT
    | CAP_TEXT_INTERACTION
    | CAP_READING_ORDER
    | CAP_PAGE_ANALYSIS
)


class QwvError(RuntimeError):
    """A qwv_* call failed or a probe contract was not met."""


class AbiMismatchError(QwvError):
    """The loaded library is not ABI 3; no structure may be passed to it."""


class LayoutMismatchError(QwvError):
    """The ctypes layout differs from the frozen x64 ABI 3 layout."""


class QwvOpenOptions(c.Structure):
    _fields_ = [
        ("struct_size", c.c_size_t),
        ("abi_version", c.c_uint32),
        ("reserved", c.c_uint32),
        ("password", c.c_char_p),
        ("repair_level", c.c_int),
        ("flags", c.c_uint32),
        ("fonts", c.c_void_p),
    ]


class QwvPageInfo(c.Structure):
    _fields_ = [
        ("struct_size", c.c_size_t),
        ("abi_version", c.c_uint32),
        ("reserved", c.c_uint32),
        ("index", c.c_size_t),
        ("media_x0", c.c_double),
        ("media_y0", c.c_double),
        ("media_x1", c.c_double),
        ("media_y1", c.c_double),
        ("crop_x0", c.c_double),
        ("crop_y0", c.c_double),
        ("crop_x1", c.c_double),
        ("crop_y1", c.c_double),
        ("has_crop_box", c.c_int),
        ("rotation", c.c_int),
        ("width", c.c_double),
        ("height", c.c_double),
        ("user_unit", c.c_double),
    ]


class QwvRasterRequest(c.Structure):
    _fields_ = [
        ("struct_size", c.c_size_t),
        ("abi_version", c.c_uint32),
        ("reserved", c.c_uint32),
        ("purpose", c.c_int),
        ("flags", c.c_uint32),
        ("scale", c.c_double),
        ("max_pixels", c.c_size_t),
        ("has_region", c.c_int),
        ("reserved2", c.c_uint32),
        ("region_x", c.c_double),
        ("region_y", c.c_double),
        ("region_width", c.c_double),
        ("region_height", c.c_double),
        ("operation_id", c.c_uint64),
    ]


class QwvRasterReport(c.Structure):
    _fields_ = [
        ("struct_size", c.c_size_t),
        ("abi_version", c.c_uint32),
        ("reserved", c.c_uint32),
        ("purpose", c.c_int),
        ("flags", c.c_uint32),
        ("pixels", c.c_void_p),
        ("width", c.c_int),
        ("height", c.c_int),
        ("bytes", c.c_size_t),
        ("ops_applied", c.c_size_t),
        ("ops_skipped", c.c_size_t),
        ("coverage", c.c_uint32),
        ("reserved2", c.c_uint32),
        ("annotations_missing_appearance", c.c_size_t),
        ("widgets_missing_appearance", c.c_size_t),
        ("needs_appearances", c.c_int),
        ("reserved3", c.c_int),
    ]


# sizeof / alignof / field offsets asserted by native/tests/qwv_layout_exact.h.
EXPECTED_LAYOUT = {
    "QwvOpenOptions": (
        QwvOpenOptions,
        40,
        {
            "struct_size": 0,
            "abi_version": 8,
            "reserved": 12,
            "password": 16,
            "repair_level": 24,
            "flags": 28,
            "fonts": 32,
        },
    ),
    "QwvPageInfo": (
        QwvPageInfo,
        120,
        {
            "struct_size": 0,
            "abi_version": 8,
            "reserved": 12,
            "index": 16,
            "media_x0": 24,
            "media_y0": 32,
            "media_x1": 40,
            "media_y1": 48,
            "crop_x0": 56,
            "crop_y0": 64,
            "crop_x1": 72,
            "crop_y1": 80,
            "has_crop_box": 88,
            "rotation": 92,
            "width": 96,
            "height": 104,
            "user_unit": 112,
        },
    ),
    "QwvRasterRequest": (
        QwvRasterRequest,
        88,
        {
            "struct_size": 0,
            "abi_version": 8,
            "reserved": 12,
            "purpose": 16,
            "flags": 20,
            "scale": 24,
            "max_pixels": 32,
            "has_region": 40,
            "reserved2": 44,
            "region_x": 48,
            "region_y": 56,
            "region_width": 64,
            "region_height": 72,
            "operation_id": 80,
        },
    ),
    "QwvRasterReport": (
        QwvRasterReport,
        96,
        {
            "struct_size": 0,
            "abi_version": 8,
            "reserved": 12,
            "purpose": 16,
            "flags": 20,
            "pixels": 24,
            "width": 32,
            "height": 36,
            "bytes": 40,
            "ops_applied": 48,
            "ops_skipped": 56,
            "coverage": 64,
            "reserved2": 68,
            "annotations_missing_appearance": 72,
            "widgets_missing_appearance": 80,
            "needs_appearances": 88,
            "reserved3": 92,
        },
    ),
}


def verify_layout() -> dict[str, int]:
    """Check sizeof/alignof/field offsets against the frozen ABI 3 x64 layout."""
    pointer_bytes = c.sizeof(c.c_void_p)
    if pointer_bytes != 8:
        raise LayoutMismatchError(
            f"ABI 3 requires a 64-bit process (pointers are {pointer_bytes} bytes)"
        )
    actual: dict[str, int] = {}
    problems: list[str] = []
    for name, (structure, size, offsets) in EXPECTED_LAYOUT.items():
        actual[name] = c.sizeof(structure)
        if actual[name] != size:
            problems.append(f"{name}: expected sizeof {size}, got {actual[name]}")
        alignof = getattr(c, "alignment", None)
        if alignof is not None:
            alignment = alignof(structure)
            if alignment != 8:
                problems.append(f"{name}: expected alignof 8, got {alignment}")
        for field, expected in offsets.items():
            found = getattr(structure, field).offset
            if found != expected:
                problems.append(
                    f"{name}.{field}: expected offset {expected}, got {found}"
                )
    if problems:
        raise LayoutMismatchError("; ".join(problems))
    return actual


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _zeroed(structure):
    instance = structure()
    c.memset(c.byref(instance), 0, c.sizeof(structure))
    return instance


def new_open_options(repair_level: int = 0) -> QwvOpenOptions:
    if repair_level not in (0, 1, 2, 3):
        raise ValueError("repair_level must be 0, 1, 2 or 3")
    options = _zeroed(QwvOpenOptions)
    options.struct_size = c.sizeof(QwvOpenOptions)
    options.abi_version = ABI_VERSION
    options.reserved = 0
    options.password = None
    options.repair_level = repair_level
    options.flags = 0
    options.fonts = None
    return options


def new_page_info() -> QwvPageInfo:
    info = _zeroed(QwvPageInfo)
    info.struct_size = c.sizeof(QwvPageInfo)
    info.abi_version = ABI_VERSION
    info.reserved = 0
    return info


def new_raster_request(
    *,
    purpose: int = RASTER_PURPOSE_VIEW,
    scale: float = 1.0,
    max_pixels: int = 0,
    allow_truncated: bool = False,
    region: tuple[float, float, float, float] | None = None,
    operation_id: int = 0,
) -> QwvRasterRequest:
    request = _zeroed(QwvRasterRequest)
    request.struct_size = c.sizeof(QwvRasterRequest)
    request.abi_version = ABI_VERSION
    request.reserved = 0
    request.purpose = purpose
    request.flags = RASTER_FLAG_ALLOW_TRUNCATED if allow_truncated else 0
    request.scale = float(scale)
    request.max_pixels = int(max_pixels)
    if region is not None:
        request.has_region = 1
        request.region_x, request.region_y, request.region_width, request.region_height = (
            float(value) for value in region
        )
    request.reserved2 = 0
    request.operation_id = int(operation_id)
    return request


def new_raster_report() -> QwvRasterReport:
    report = _zeroed(QwvRasterReport)
    report.struct_size = c.sizeof(QwvRasterReport)
    report.abi_version = ABI_VERSION
    report.reserved = 0
    report.reserved2 = 0
    report.reserved3 = 0
    return report


def read_rgba(report: QwvRasterReport) -> bytes:
    """Validate the report and copy the whole RGBA8 buffer out.

    qwv_raster reports RGBA8, top-down, no row padding: bytes must be exactly
    width * height * 4 and the pointer must be non-NULL when bytes > 0. The
    copy is taken before qwv_raster_free(), which releases and zeroes it.
    """
    if report.width <= 0 or report.height <= 0:
        raise QwvError(f"raster report has invalid size {report.width}x{report.height}")
    expected = report.width * report.height * 4
    if report.bytes != expected:
        raise QwvError(
            f"raster report bytes {report.bytes} != {report.width} * {report.height} * 4"
        )
    if not report.pixels:
        raise QwvError(f"raster report owns no pixels for {report.bytes} bytes")
    data = c.string_at(report.pixels, report.bytes)
    if len(data) != expected:
        raise QwvError(f"full RGBA read returned {len(data)} of {expected} bytes")
    return data


def _loaded_module_path(path: Path) -> Path | None:
    """Return the Windows loader path for an already loaded module, if any."""
    if os.name != "nt":
        return None
    try:
        kernel32 = c.WinDLL("kernel32", use_last_error=True)
    except OSError:
        return None
    kernel32.GetModuleHandleW.argtypes = [c.c_wchar_p]
    kernel32.GetModuleHandleW.restype = c.c_void_p
    handle = kernel32.GetModuleHandleW(str(path))
    if not handle:
        return None
    buffer = c.create_unicode_buffer(32768)
    kernel32.GetModuleFileNameW.argtypes = [c.c_void_p, c.c_wchar_p, c.c_uint32]
    kernel32.GetModuleFileNameW.restype = c.c_uint32
    if not kernel32.GetModuleFileNameW(handle, buffer, len(buffer)):
        return None
    return Path(buffer.value)


class QwvLibrary:
    """A version-gated ABI 3 library handle with bound qwv_* functions."""

    def __init__(self, path: Path | str):
        self.path = Path(path).expanduser().resolve(strict=True)
        if not self.path.is_file():
            raise FileNotFoundError(f"library is not a file: {self.path}")
        verify_layout()
        self.lib = c.CDLL(str(self.path))

        # Scalar-only gate, resolved before any structure or other symbol.
        try:
            abi_version = self.lib.qwv_abi_version
        except AttributeError as error:
            raise QwvError(
                f"{self.path} does not export qwv_abi_version; refusing this "
                "library without probing any structure or ABI 2 entry"
            ) from error
        abi_version.argtypes = []
        abi_version.restype = c.c_int
        reported = abi_version()
        if reported != ABI_VERSION:
            raise AbiMismatchError(
                f"{self.path} reports qwv_abi_version()={reported}; this probe "
                f"requires ABI {ABI_VERSION} (Quirewise PDF SDK 0.66.0 / "
                "native-v0.2.8). Refusing to resolve ABI 3 structures or fall "
                "back to ABI 2."
            )
        abi_check = self.lib.qwv_abi_check
        abi_check.argtypes = [c.c_uint]
        abi_check.restype = c.c_int
        check = abi_check(ABI_VERSION)
        if check != STATUS_OK:
            raise AbiMismatchError(
                f"qwv_abi_check({ABI_VERSION}) failed with status {check}"
            )

        version_string = self.lib.qwv_version_string
        version_string.argtypes = []
        version_string.restype = c.c_char_p
        raw_version = version_string()
        if not raw_version:
            raise QwvError("qwv_version_string() returned NULL")
        self.version = raw_version.decode("utf-8")

        status_name = self.lib.qwv_status_name
        status_name.argtypes = [c.c_int]
        status_name.restype = c.c_char_p
        self._status_name = status_name

        capabilities = self.lib.qwv_capabilities
        capabilities.argtypes = []
        capabilities.restype = c.c_uint
        self.capabilities = capabilities()
        missing = REQUIRED_CAPABILITIES & ~self.capabilities
        if missing:
            raise QwvError(
                f"library lacks required ABI 3 capabilities 0x{missing:x} "
                f"(reported 0x{self.capabilities:x})"
            )

        loaded = _loaded_module_path(self.path)
        self.loaded_path = loaded.resolve() if loaded is not None else None
        if loaded is not None and os.path.normcase(str(self.loaded_path)) != os.path.normcase(
            str(self.path)
        ):
            raise QwvError(
                f"loaded module path {self.loaded_path} does not match requested {self.path}"
            )

        self._bind()

    def _func(self, name: str, result, *arguments):
        function = getattr(self.lib, name)
        function.argtypes = list(arguments)
        function.restype = result
        return function

    def _bind(self) -> None:
        p = c.POINTER
        self._open_document = self._func(
            "qwv_open_document", c.c_int, c.c_char_p, p(QwvOpenOptions), p(c.c_void_p)
        )
        self._close = self._func("qwv_close", None, c.c_void_p)
        self._document_bytes = self._func(
            "qwv_document_bytes", c.c_size_t, c.c_void_p
        )
        self._page_count = self._func(
            "qwv_page_count", c.c_int, c.c_void_p, p(c.c_size_t)
        )
        self._page_geometry = self._func(
            "qwv_page_geometry", c.c_int, c.c_void_p, c.c_size_t, p(QwvPageInfo)
        )
        self._raster = self._func(
            "qwv_raster",
            c.c_int,
            c.c_void_p,
            c.c_size_t,
            p(QwvRasterRequest),
            p(QwvRasterReport),
        )
        self._raster_free = self._func(
            "qwv_raster_free", None, p(QwvRasterReport)
        )
        self._operation_open = self._func(
            "qwv_operation_open", c.c_int, p(c.c_uint64)
        )
        self._operation_cancel = self._func(
            "qwv_operation_cancel", c.c_int, c.c_uint64
        )
        self._operation_state = self._func(
            "qwv_operation_state", c.c_int, c.c_uint64, p(c.c_int), p(c.c_int)
        )
        self._operation_release = self._func(
            "qwv_operation_release", c.c_int, c.c_uint64
        )

    def status_name(self, code: int) -> str:
        raw = self._status_name(int(code))
        return raw.decode("utf-8") if raw else "unknown"

    def describe(self) -> dict[str, object]:
        return {
            "path": str(self.path),
            "size": self.path.stat().st_size,
            "sha256": sha256_file(self.path),
            "loaded_path": str(self.loaded_path) if self.loaded_path else None,
            "abi": ABI_VERSION,
            "version": self.version,
            "capabilities": self.capabilities,
        }

    def error(self, operation: str, code: int) -> QwvError:
        return QwvError(
            f"{operation} failed: status {code} ({self.status_name(code)})"
        )

    def check(self, code: int, operation: str) -> None:
        if code != STATUS_OK:
            raise self.error(operation, code)

    # -- document lifetime -------------------------------------------------
    def open_document(self, pdf_path: Path | str, repair_level: int = 0):
        path = Path(pdf_path).expanduser().resolve(strict=True)
        options = new_open_options(repair_level)
        document = c.c_void_p()
        code = self._open_document(str(path).encode("utf-8"), c.byref(options), c.byref(document))
        name = f"qwv_open_document({path.name}, repair_level={repair_level})"
        if code != STATUS_OK:
            raise self.error(name, code)
        if not document.value:
            raise QwvError(f"{name} succeeded but returned a NULL document")
        return document.value

    def close(self, document) -> None:
        self._close(c.c_void_p(document))

    def document_bytes(self, document) -> int:
        return int(self._document_bytes(c.c_void_p(document)))

    # -- geometry ----------------------------------------------------------
    def page_count(self, document) -> int:
        count = c.c_size_t()
        self.check(self._page_count(c.c_void_p(document), c.byref(count)), "qwv_page_count")
        return int(count.value)

    def page_geometry(self, document, index: int) -> QwvPageInfo:
        info = new_page_info()
        code = self._page_geometry(c.c_void_p(document), index, c.byref(info))
        if code != STATUS_OK:
            raise self.error(f"qwv_page_geometry(page {index})", code)
        return info

    # -- raster and pixels -------------------------------------------------
    def raster(
        self,
        document,
        index: int,
        *,
        purpose: int = RASTER_PURPOSE_VIEW,
        scale: float = 1.0,
        max_pixels: int = 0,
        allow_truncated: bool = False,
        region: tuple[float, float, float, float] | None = None,
        operation_id: int = 0,
    ) -> tuple[int, QwvRasterReport]:
        request = new_raster_request(
            purpose=purpose,
            scale=scale,
            max_pixels=max_pixels,
            allow_truncated=allow_truncated,
            region=region,
            operation_id=operation_id,
        )
        report = new_raster_report()
        code = self._raster(
            c.c_void_p(document), index, c.byref(request), c.byref(report)
        )
        return code, report

    def raster_free(self, report: QwvRasterReport) -> None:
        self._raster_free(c.byref(report))

    # -- operation lifecycle ----------------------------------------------
    def operation_open(self) -> int:
        operation = c.c_uint64()
        self.check(self._operation_open(c.byref(operation)), "qwv_operation_open")
        if operation.value == 0:
            raise QwvError("qwv_operation_open returned operation id 0")
        return int(operation.value)

    def operation_cancel(self, operation: int) -> int:
        return int(self._operation_cancel(operation))

    def operation_state(self, operation: int) -> tuple[int, int, int]:
        state, status = c.c_int(), c.c_int()
        code = self._operation_state(operation, c.byref(state), c.byref(status))
        return int(code), int(state.value), int(status.value)

    def operation_release(self, operation: int) -> int:
        return int(self._operation_release(operation))
