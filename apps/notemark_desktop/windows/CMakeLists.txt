# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(notemark_desktop LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "notemark_desktop")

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

# MSVC 默认按系统代码页（中文环境为 CP936）解析源文件，UTF-8 源码中的非本地
# 字符会触发 C4819，而插件模板启用了 /WX（警告即错误）。统一按 UTF-8 解析。
if(MSVC)
  add_compile_options(/utf-8)
endif()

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

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# 桌面程序与部分插件使用动态 CRT；目标机未安装 VC++ 运行库时应用无法启动。
# 由 CMake 按当前 VS 工具集把对应的运行库 DLL 一并放进发布目录。
set(CMAKE_INSTALL_SYSTEM_RUNTIME_DESTINATION "${INSTALL_BUNDLE_LIB_DIR}")
include(InstallRequiredSystemLibraries)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
# The directory only exists when a dependency ships native assets, so skip it otherwise.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
if(EXISTS "${NATIVE_ASSETS_DIR}")
  install(DIRECTORY "${NATIVE_ASSETS_DIR}"
     DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
     COMPONENT Runtime)
endif()

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Pi worker 以单一可执行文件随桌面程序发布：Node 运行时与 worker bundle 收在
# 同一个 exe 内，不依赖用户机器上的 npm，也不把 worker 源码作为明文文件落盘。
set(NOTEMARK_PI_WORKER_EXE "${CMAKE_CURRENT_SOURCE_DIR}/../../../packages/notemark_pi_worker/dist/notemark_pi_worker.exe")
if(EXISTS "${NOTEMARK_PI_WORKER_EXE}")
  install(FILES "${NOTEMARK_PI_WORKER_EXE}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/notemark_pi_worker"
    COMPONENT Runtime)
else()
  message(FATAL_ERROR "Pi worker executable is missing: ${NOTEMARK_PI_WORKER_EXE}")
endif()

install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# 项目认知随应用离线分发，解包不执行上游的安装脚本。
set(CBM_ARCHIVE "${CMAKE_CURRENT_SOURCE_DIR}/../../../third_party/codebase-memory/codebase-memory-mcp-windows-amd64.zip")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${CBM_ARCHIVE}")
file(SHA256 "${CBM_ARCHIVE}" CBM_DIGEST)
if(NOT CBM_DIGEST STREQUAL "4e4e0f16b45233af5c757a1fcbe3c3b16e9056375b1fbe2ce020b6de75dedcc0")
  message(FATAL_ERROR "Codebase Memory archive checksum mismatch")
endif()
set(CBM_DIR "${CMAKE_CURRENT_BINARY_DIR}/codebase-memory")
file(MAKE_DIRECTORY "${CBM_DIR}")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar xf "${CBM_ARCHIVE}"
  WORKING_DIRECTORY "${CBM_DIR}" RESULT_VARIABLE CBM_EXTRACT_RESULT)
if(NOT CBM_EXTRACT_RESULT EQUAL 0)
  message(FATAL_ERROR "Codebase Memory extraction failed")
endif()
install(FILES "${CBM_DIR}/codebase-memory-mcp.exe" "${CBM_DIR}/LICENSE"
  "${CBM_DIR}/THIRD_PARTY_NOTICES.md"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/notemark_codebase" COMPONENT Runtime)
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../assets/skills/codebase-memory/SKILL.md"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/notemark_codebase/skills/codebase-memory" COMPONENT Runtime)
