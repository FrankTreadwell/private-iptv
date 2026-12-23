# media_kit bundles a libmpv from 2023, which shows Dolby Vision profile 5
# ("4K-NF" titles) in green and purple. Ship a current one instead: its gpu-next
# renderer applies the per-scene Dolby Vision data. media_kit still links
# against its own import library; only the DLL is replaced.
set(APP_LIBMPV "mpv-dev-x86_64-20261210-git-afd386480c.7z")
set(APP_LIBMPV_URL "https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/${APP_LIBMPV}")
set(APP_LIBMPV_SHA256 "9f7cb0c52e4e1297aa5ab2e33fe59273b81646a8d93b9361042d8d4c875d3af5")
set(APP_LIBMPV_ARCHIVE "${CMAKE_BINARY_DIR}/${APP_LIBMPV}")
set(APP_LIBMPV_DIR "${CMAKE_BINARY_DIR}/libmpv-afd386480c")

if(NOT EXISTS "${APP_LIBMPV_DIR}/libmpv-2.dll")
  # Skips the download if the archive is already there with the right hash.
  file(DOWNLOAD "${APP_LIBMPV_URL}" "${APP_LIBMPV_ARCHIVE}" EXPECTED_HASH SHA256=${APP_LIBMPV_SHA256} TLS_VERIFY ON)
  file(ARCHIVE_EXTRACT INPUT "${APP_LIBMPV_ARCHIVE}" DESTINATION "${APP_LIBMPV_DIR}" PATTERNS "libmpv-2.dll")
endif()

list(FILTER PLUGIN_BUNDLED_LIBRARIES EXCLUDE REGEX "libmpv-2\\.dll$")
list(APPEND PLUGIN_BUNDLED_LIBRARIES "${APP_LIBMPV_DIR}/libmpv-2.dll")
