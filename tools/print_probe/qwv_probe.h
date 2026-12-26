// ABI 3 contract checks for the print probe (dynamically loaded DLL only).
#ifndef LUMALEAF_PRINT_PROBE_QWV_PROBE_H_
#define LUMALEAF_PRINT_PROBE_QWV_PROBE_H_

#include <cstdint>
#include <string>

namespace probe {

// Result of the ABI 3 gate, export and C ABI contract checks.
struct QwvProbeResult {
  bool ok = false;
  int checks = 0;
  int failures = 0;

  int abi_version = 0;
  std::string library_version;
  unsigned capabilities = 0;
  std::string dll_path;     // resolved path passed to LoadLibraryW (UTF-8)
  std::string loaded_path;  // path reported by GetModuleFileNameW (UTF-8)
  uint64_t dll_size = 0;
  std::string dll_sha256;

  int required_exports = 0;
  int missing_exports = 0;
  int removed_exports_present = 0;

  bool gate_ok = false;
  bool document_ok = false;
  bool permission_ok = false;
  bool cancel_ok = false;
bool raster_ok = false;
};

// Lowercase SHA-256 of a file; empty on failure. Also returns the byte size.
// The print probe records artifact digests in out.pdf.json so readback can
// prove it inspected the bytes produced by this run.
std::string Sha256FileHex(const std::wstring& path, uint64_t* size_out);

// Loads dll_path with LoadLibraryW, checks qwv_abi_version() == 3 before
// resolving any structure-taking entry, verifies the ABI 3 export surface and
// runs the structure-gate, geometry, raster, report, release, permission and
// operation-cancellation contracts against the synthetic PDFs in
// fixtures_dir. Never links the shared library; all calls go through the C ABI.
QwvProbeResult RunQwvProbe(const std::wstring& dll_path,
                           const std::wstring& fixtures_dir);

}  // namespace probe

#endif  // LUMALEAF_PRINT_PROBE_QWV_PROBE_H_
