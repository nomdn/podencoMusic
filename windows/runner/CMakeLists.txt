cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "bili_login_client.cpp"
  "bili_login_window.cpp"
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# 源码里有中文字面量（窗口标题、错误提示）。MSVC 默认按系统代码页读源文件，
# 不指定的话中文会变成乱码甚至编译失败。
target_compile_options(${BINARY_NAME} PRIVATE "/utf-8")

# === WebView2 SDK ===
#
# 应用内的 B站登录窗口用 WebView2 渲染官方登录页。运行时本身 Windows 10
# 1803+ / 11 都随系统预装，但 SDK 的头文件和 Loader 静态库得自己带 —— 这
# 两样只存在于 nuget 包里。构建时拉一次，解开后缓存在 build 目录，重复
# configure 不会重复下载。
#
# 用 WebView2LoaderStatic.lib 而不是 WebView2Loader.dll：少一个要跟着 exe
# 分发的文件，代价是 exe 大几百 KB。
set(WEBVIEW2_SDK_VERSION "1.0.2903.40")
set(WEBVIEW2_CACHE_DIR "${CMAKE_BINARY_DIR}/webview2")
set(WEBVIEW2_PACKAGE "${WEBVIEW2_CACHE_DIR}/Microsoft.Web.WebView2.${WEBVIEW2_SDK_VERSION}.nupkg")
set(WEBVIEW2_SDK_DIR "${WEBVIEW2_CACHE_DIR}/sdk")

if(NOT EXISTS "${WEBVIEW2_PACKAGE}")
  file(MAKE_DIRECTORY "${WEBVIEW2_CACHE_DIR}")
  message(STATUS "Downloading WebView2 SDK ${WEBVIEW2_SDK_VERSION} ...")
  set(WEBVIEW2_DOWNLOAD_OPTIONS)
  if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.19")
    # nuget.org 会 302 到 CDN，3.19 之前的 file(DOWNLOAD) 不跟重定向
    list(APPEND WEBVIEW2_DOWNLOAD_OPTIONS FOLLOW_REDIRECTS ON)
  endif()
  file(DOWNLOAD
    "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/${WEBVIEW2_SDK_VERSION}"
    "${WEBVIEW2_PACKAGE}"
    ${WEBVIEW2_DOWNLOAD_OPTIONS}
    STATUS WEBVIEW2_DOWNLOAD_STATUS)
  list(GET WEBVIEW2_DOWNLOAD_STATUS 0 WEBVIEW2_DOWNLOAD_CODE)
  if(NOT WEBVIEW2_DOWNLOAD_CODE EQUAL 0)
    list(GET WEBVIEW2_DOWNLOAD_STATUS 1 WEBVIEW2_DOWNLOAD_MESSAGE)
    message(FATAL_ERROR
      "下载 WebView2 SDK 失败：${WEBVIEW2_DOWNLOAD_MESSAGE}\n"
      "官网 https://developer.microsoft.com/microsoft-edge/webview2/ 可手动下载，"
      "解压后放到 ${WEBVIEW2_SDK_DIR}")
  endif()
endif()

if(NOT EXISTS "${WEBVIEW2_SDK_DIR}/build/native/include/WebView2.h")
  message(STATUS "Extracting WebView2 SDK ...")
  file(ARCHIVE_EXTRACT INPUT "${WEBVIEW2_PACKAGE}" DESTINATION "${WEBVIEW2_SDK_DIR}")
endif()

if(CMAKE_SYSTEM_PROCESSOR MATCHES "ARM64|arm64")
  set(WEBVIEW2_ARCH "arm64")
else()
  set(WEBVIEW2_ARCH "x64")
endif()

target_include_directories(${BINARY_NAME} PRIVATE
  "${WEBVIEW2_SDK_DIR}/build/native/include")
target_link_libraries(${BINARY_NAME} PRIVATE
  "${WEBVIEW2_SDK_DIR}/build/native/${WEBVIEW2_ARCH}/WebView2LoaderStatic.lib")
# WebView2LoaderStatic 和 WebView2 的 COM 实现要用到这几个系统库
target_link_libraries(${BINARY_NAME} PRIVATE
  "ole32.lib" "oleaut32.lib" "version.lib" "shell32.lib" "advapi32.lib")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
