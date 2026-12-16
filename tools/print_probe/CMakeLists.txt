cmake_minimum_required(VERSION 3.15)
project(print_probe LANGUAGES CXX)

add_executable(print_probe
  "print_probe.cpp"
  "../../windows/runner/printing/print_job.cpp"
)

target_compile_features(print_probe PRIVATE cxx_std_17)
target_include_directories(print_probe PRIVATE
  "${CMAKE_CURRENT_LIST_DIR}/../../windows/runner"
)
target_link_libraries(print_probe PRIVATE psapi user32 gdi32 winspool)

if(MSVC)
  # The standalone probe runs outside the Reader bundle and its local CRT.
  set_property(TARGET print_probe PROPERTY MSVC_RUNTIME_LIBRARY
    "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

if(MINGW)
  target_link_options(print_probe PRIVATE -municode)
endif()
