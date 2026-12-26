cmake_minimum_required(VERSION 3.15)
project(print_probe LANGUAGES CXX)

add_executable(print_probe
  "print_probe.cpp"
  "qwv_probe.cpp"
  "../../windows/runner/printing/print_job.cpp"
)

target_compile_features(print_probe PRIVATE cxx_std_17)
target_include_directories(print_probe PRIVATE
  "${CMAKE_CURRENT_LIST_DIR}/../../windows/runner"
)
# The Quirewise DLL is loaded with LoadLibraryW/GetProcAddress by qwv_probe.cpp
# (pure C ABI 3, no static SDK library). bcrypt only hashes the DLL file.
target_compile_definitions(print_probe PRIVATE
  PRINT_PROBE_FIXTURE_DIR="${CMAKE_CURRENT_LIST_DIR}/fixtures"
)
target_link_libraries(print_probe PRIVATE bcrypt psapi user32 gdi32 winspool)

if(MSVC)
  # The standalone probe runs outside the Reader bundle and its local CRT.
  set_property(TARGET print_probe PROPERTY MSVC_RUNTIME_LIBRARY
    "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

if(MINGW)
  target_link_options(print_probe PRIVATE -municode)
endif()
