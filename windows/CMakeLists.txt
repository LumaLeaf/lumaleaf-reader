# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(lumaleaf_reader LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "lumaleaf_reader")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

# The Windows payload is built only from a reviewed Quirewise PDF Native
# release. Keep this version table in step with tools/preview.py,
# tools/fetch_native.ps1 and tools/package_release.ps1. native-v0.2.5/6 (ABI 2)
# publish no NOTICES.txt; native-v0.2.7/8 (ABI 3) do. A tag outside this table
# stops the build until its published layout has been reviewed.
set(QUIREWISE_ASSET_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/quirewise")
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/../native-version.txt" QUIREWISE_NATIVE_TAG LIMIT_COUNT 1)
string(STRIP "${QUIREWISE_NATIVE_TAG}" QUIREWISE_NATIVE_TAG)
if(NOT QUIREWISE_NATIVE_TAG MATCHES "^native-v0\\.2\\.(0|[1-9][0-9]*)$")
  message(FATAL_ERROR "Unsupported Quirewise PDF Native tag: ${QUIREWISE_NATIVE_TAG}")
endif()
set(QUIREWISE_NATIVE_PATCH "${CMAKE_MATCH_1}")
if(QUIREWISE_NATIVE_PATCH LESS 5 OR QUIREWISE_NATIVE_PATCH GREATER 8)
  message(FATAL_ERROR "Unreviewed Quirewise PDF Native release: ${QUIREWISE_NATIVE_TAG}")
endif()

# An SDK-only upgrade does not relink the runner. Stage the DLL on install.
# The DLL is required: a missing verified library must fail the build.
install(FILES "${QUIREWISE_ASSET_DIR}/quirewise.dll"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)

# The upstream NOTICES.txt is redistributed byte for byte next to the other
# license texts. native-v0.2.7 and later do not build without it.
if(QUIREWISE_NATIVE_PATCH GREATER_EQUAL 7)
  install(FILES "${QUIREWISE_ASSET_DIR}/NOTICES.txt"
    DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/licenses/quirewise" COMPONENT Runtime)
else()
  # Drop a stale copy when a previous build used a NOTICES-bearing release.
  install(CODE "
    file(REMOVE \"${INSTALL_BUNDLE_DATA_DIR}/licenses/quirewise/NOTICES.txt\")
    " COMPONENT Runtime)
endif()

# Keep the update checker on the same version as the Windows executable,
# including builds that override pubspec.yaml with --build-name.
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/reader-version.txt"
  "${FLUTTER_VERSION_MAJOR}.${FLUTTER_VERSION_MINOR}.${FLUTTER_VERSION_PATCH}\n")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/reader-version.txt"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE"
              "${CMAKE_CURRENT_SOURCE_DIR}/../NOTICE"
              "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSES/MIT.txt"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/licenses" COMPONENT Runtime)
