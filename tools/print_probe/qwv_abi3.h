// Minimal copy of the ABI 3 subset used by the Reader print probe.
//
// Source of truth: Quirewise PDF SDK 0.66.0
// (native/include/quirewise/qwv.h, tag v0.66.0, commit b4eaf90).
// SPDX-License-Identifier: Apache-2.0
//
// The declarations below are the public C ABI of the dynamically loaded
// quirewise.dll. Nothing here is linked statically: the probe resolves every
// function with GetProcAddress after the scalar qwv_abi_version() gate. Sizes,
// alignment and offsets are asserted against the frozen x64 ABI 3 layout.
#ifndef LUMALEAF_PRINT_PROBE_QWV_ABI3_H_
#define LUMALEAF_PRINT_PROBE_QWV_ABI3_H_

#include <stddef.h>
#include <stdint.h>

#define QWV_ABI_VERSION 3
#define QWV_VERSION_STRING "0.66.0"

typedef enum QwvStatus {
  QWV_STATUS_OK = 0,
  QWV_STATUS_ERR_INVALID_ARGUMENT = -1,
  QWV_STATUS_ERR_OUT_OF_MEMORY = -2,
  QWV_STATUS_ERR_IO = -3,
  QWV_STATUS_ERR_FORMAT = -4,
  QWV_STATUS_ERR_UNSUPPORTED = -5,
  QWV_STATUS_ERR_DECODE = -6,
  QWV_STATUS_ERR_EMPTY = -8,
  QWV_STATUS_ERR_EXTERNAL_DECODER_REQUIRED = -9,
  QWV_STATUS_ERR_RESOURCE_LIMIT = -11,
  QWV_STATUS_ERR_CANCELLED = -12,
  QWV_STATUS_ERR_SECURITY = -13,
  QWV_STATUS_ERR_INTERNAL = -14,
  QWV_STATUS_ERR_ABI_MISMATCH = -15,
  QWV_STATUS_ERR_STRUCT_SIZE = -16
} QwvStatus;

#define QWV_CAP_RASTER_VIEW (1u << 0)
#define QWV_CAP_RASTER_PRINT (1u << 1)
#define QWV_CAP_RASTER_REGION (1u << 2)
#define QWV_CAP_RASTER_TRUNCATE (1u << 3)
#define QWV_CAP_CANCEL_IN_PROGRESS (1u << 4)
#define QWV_CAP_CANCEL_PRE_START (1u << 5)
#define QWV_CAP_CANCEL_IDEMPOTENT (1u << 6)
#define QWV_CAP_CANCEL_STATE_QUERY (1u << 7)
#define QWV_CAP_FONT_CONFIG (1u << 8)
#define QWV_CAP_FONT_DIAGNOSTICS (1u << 9)
#define QWV_CAP_TEXT_SNAPSHOT (1u << 10)
#define QWV_CAP_TEXT_INTERACTION (1u << 11)
#define QWV_CAP_READING_ORDER (1u << 12)
#define QWV_CAP_PAGE_ANALYSIS (1u << 13)
#define QWV_CAPABILITIES_ABI3 0x3FFFu

// QwvEncryption
#define QWV_ENCRYPTION_UNKNOWN 0
#define QWV_ENCRYPTION_NONE 1
#define QWV_ENCRYPTION_ENCRYPTED 2
// QwvLockState
#define QWV_LOCK_UNLOCKED 0
#define QWV_LOCK_LOCKED 1
#define QWV_LOCK_WRONG_PASSWORD 2
// QwvPrintPermission
#define QWV_PRINT_UNKNOWN 0
#define QWV_PRINT_ALLOWED 1
#define QWV_PRINT_REDUCED_QUALITY 2
#define QWV_PRINT_DENIED 3
// QwvSession
#define QWV_SESSION_UNKNOWN 0
#define QWV_SESSION_NONE 1
#define QWV_SESSION_USER 2
#define QWV_SESSION_OWNER 3

// QwvRasterPurpose (ABI 3 has no legacy purpose).
#define QWV_RASTER_PURPOSE_VIEW 0
#define QWV_RASTER_PURPOSE_PRINT 1
#define QWV_RASTER_FLAG_ALLOW_TRUNCATED (1u << 0)
#define QWV_RASTER_REPORT_FLAG_TRUNCATED (1u << 0)

// qwv_operation_* results.
#define QWV_CANCEL_ACCEPTED 0
#define QWV_CANCEL_ALREADY_REQUESTED 1
#define QWV_CANCEL_TOO_LATE 2
#define QWV_CANCEL_UNKNOWN_OP 3
#define QWV_OPERATION_UNKNOWN 0
#define QWV_OPERATION_QUEUED 1
#define QWV_OPERATION_RUNNING 2
#define QWV_OPERATION_COMPLETED 3
#define QWV_OPERATION_CANCELLED 4
#define QWV_OPERATION_FAILED 5
#define QWV_RELEASE_DONE 0
#define QWV_RELEASE_UNKNOWN 1
#define QWV_RELEASE_BUSY 2

// Held by value in QwvOpenOptions; never constructed by this probe (NULL uses
// the library's deterministic default policy).
typedef struct QwvFontOptions QwvFontOptions;

typedef struct QwvOpenOptions {
  size_t struct_size;
  uint32_t abi_version;
  uint32_t reserved;
  const char *password;
  int repair_level;
  uint32_t flags;
  const QwvFontOptions *fonts;
} QwvOpenOptions;

typedef struct QwvSecurityInfo {
  size_t struct_size;
  uint32_t abi_version;
  uint32_t reserved;
  int encryption;
  int lock_state;
  int print_permission;
  int session;
} QwvSecurityInfo;

typedef struct QwvViewPreferences {
  size_t struct_size;
  uint32_t abi_version;
  uint32_t reserved;
  int hide_toolbar;
  int hide_menubar;
  int hide_window_ui;
  int fit_window;
  int display_doc_title;
  int direction;
  int print_scaling_none;
} QwvViewPreferences;

typedef struct QwvPageInfo {
  size_t struct_size;
  uint32_t abi_version;
  uint32_t reserved;
  size_t index;
  double media_x0;
  double media_y0;
  double media_x1;
  double media_y1;
  double crop_x0;
  double crop_y0;
  double crop_x1;
  double crop_y1;
  int has_crop_box;
  int rotation;
  double width;
  double height;
  double user_unit;
} QwvPageInfo;

typedef struct QwvRasterRequest {
  size_t struct_size;
  uint32_t abi_version;
  uint32_t reserved;
  int purpose;
  uint32_t flags;
  double scale;
  size_t max_pixels;
  int has_region;
  uint32_t reserved2;
  double region_x;
  double region_y;
  double region_width;
  double region_height;
  uint64_t operation_id;
} QwvRasterRequest;

typedef struct QwvRasterReport {
  size_t struct_size;
  uint32_t abi_version;
  uint32_t reserved;
  int purpose;
  uint32_t flags;
  unsigned char *pixels;
  int width;
  int height;
  size_t bytes;
  size_t ops_applied;
  size_t ops_skipped;
  uint32_t coverage;
  uint32_t reserved2;
  size_t annotations_missing_appearance;
  size_t widgets_missing_appearance;
  int needs_appearances;
  int reserved3;
} QwvRasterReport;

// Function-pointer types for the entries resolved dynamically from the DLL.
typedef int (*qwv_abi_version_fn)(void);
typedef const char *(*qwv_version_string_fn)(void);
typedef int (*qwv_abi_check_fn)(unsigned expected_abi);
typedef const char *(*qwv_status_name_fn)(int status);
typedef unsigned (*qwv_capabilities_fn)(void);
typedef int (*qwv_open_document_fn)(const char *utf8_path,
                                    const QwvOpenOptions *options,
                                    void **out_doc);
typedef void (*qwv_close_fn)(void *doc);
typedef int (*qwv_page_count_fn)(void *doc, size_t *out_count);
typedef int (*qwv_page_geometry_fn)(const void *doc, size_t index,
                                    QwvPageInfo *out_info);
typedef int (*qwv_security_info_fn)(void *doc, QwvSecurityInfo *out_info);
typedef int (*qwv_unlock_fn)(void *doc, const char *password);
typedef int (*qwv_view_preferences_fn)(void *doc,
                                       QwvViewPreferences *out_prefs);
typedef int (*qwv_raster_fn)(void *doc, size_t page_index,
                             const QwvRasterRequest *request,
                             QwvRasterReport *out_report);
typedef void (*qwv_raster_free_fn)(QwvRasterReport *report);
typedef int (*qwv_operation_open_fn)(uint64_t *out_operation_id);
typedef int (*qwv_operation_cancel_fn)(uint64_t operation_id);
typedef int (*qwv_operation_state_fn)(uint64_t operation_id, int *out_state,
                                      int *out_status);
typedef int (*qwv_operation_release_fn)(uint64_t operation_id);

#ifdef __cplusplus
static_assert(sizeof(QwvOpenOptions) == 40, "QwvOpenOptions size");
static_assert(alignof(QwvOpenOptions) == 8, "QwvOpenOptions align");
static_assert(offsetof(QwvOpenOptions, password) == 16, "OpenOptions.password");
static_assert(offsetof(QwvOpenOptions, repair_level) == 24,
              "OpenOptions.repair_level");
static_assert(offsetof(QwvOpenOptions, flags) == 28, "OpenOptions.flags");
static_assert(offsetof(QwvOpenOptions, fonts) == 32, "OpenOptions.fonts");

static_assert(sizeof(QwvSecurityInfo) == 32, "QwvSecurityInfo size");
static_assert(alignof(QwvSecurityInfo) == 8, "QwvSecurityInfo align");
static_assert(offsetof(QwvSecurityInfo, encryption) == 16,
              "SecurityInfo.encryption");
static_assert(offsetof(QwvSecurityInfo, print_permission) == 24,
              "SecurityInfo.print_permission");
static_assert(offsetof(QwvSecurityInfo, session) == 28,
              "SecurityInfo.session");

static_assert(sizeof(QwvViewPreferences) == 48, "QwvViewPreferences size");
static_assert(alignof(QwvViewPreferences) == 8, "QwvViewPreferences align");
static_assert(offsetof(QwvViewPreferences, print_scaling_none) == 40,
              "ViewPreferences.print_scaling_none");

static_assert(sizeof(QwvPageInfo) == 120, "QwvPageInfo size");
static_assert(alignof(QwvPageInfo) == 8, "QwvPageInfo align");
static_assert(offsetof(QwvPageInfo, index) == 16, "PageInfo.index");
static_assert(offsetof(QwvPageInfo, crop_x0) == 56, "PageInfo.crop_x0");
static_assert(offsetof(QwvPageInfo, has_crop_box) == 88,
              "PageInfo.has_crop_box");
static_assert(offsetof(QwvPageInfo, rotation) == 92, "PageInfo.rotation");
static_assert(offsetof(QwvPageInfo, width) == 96, "PageInfo.width");
static_assert(offsetof(QwvPageInfo, height) == 104, "PageInfo.height");
static_assert(offsetof(QwvPageInfo, user_unit) == 112, "PageInfo.user_unit");

static_assert(sizeof(QwvRasterRequest) == 88, "QwvRasterRequest size");
static_assert(alignof(QwvRasterRequest) == 8, "QwvRasterRequest align");
static_assert(offsetof(QwvRasterRequest, purpose) == 16,
              "RasterRequest.purpose");
static_assert(offsetof(QwvRasterRequest, flags) == 20, "RasterRequest.flags");
static_assert(offsetof(QwvRasterRequest, scale) == 24, "RasterRequest.scale");
static_assert(offsetof(QwvRasterRequest, max_pixels) == 32,
              "RasterRequest.max_pixels");
static_assert(offsetof(QwvRasterRequest, has_region) == 40,
              "RasterRequest.has_region");
static_assert(offsetof(QwvRasterRequest, reserved2) == 44,
              "RasterRequest.reserved2");
static_assert(offsetof(QwvRasterRequest, region_x) == 48,
              "RasterRequest.region_x");
static_assert(offsetof(QwvRasterRequest, operation_id) == 80,
              "RasterRequest.operation_id");

static_assert(sizeof(QwvRasterReport) == 96, "QwvRasterReport size");
static_assert(alignof(QwvRasterReport) == 8, "QwvRasterReport align");
static_assert(offsetof(QwvRasterReport, purpose) == 16, "RasterReport.purpose");
static_assert(offsetof(QwvRasterReport, flags) == 20, "RasterReport.flags");
static_assert(offsetof(QwvRasterReport, pixels) == 24, "RasterReport.pixels");
static_assert(offsetof(QwvRasterReport, width) == 32, "RasterReport.width");
static_assert(offsetof(QwvRasterReport, height) == 36, "RasterReport.height");
static_assert(offsetof(QwvRasterReport, bytes) == 40, "RasterReport.bytes");
static_assert(offsetof(QwvRasterReport, ops_applied) == 48,
              "RasterReport.ops_applied");
static_assert(offsetof(QwvRasterReport, ops_skipped) == 56,
              "RasterReport.ops_skipped");
static_assert(offsetof(QwvRasterReport, coverage) == 64,
              "RasterReport.coverage");
static_assert(offsetof(QwvRasterReport, annotations_missing_appearance) == 72,
              "RasterReport.annotations_missing_appearance");
static_assert(offsetof(QwvRasterReport, needs_appearances) == 88,
              "RasterReport.needs_appearances");
#endif

#endif  // LUMALEAF_PRINT_PROBE_QWV_ABI3_H_
