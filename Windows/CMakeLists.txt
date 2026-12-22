cmake_minimum_required(VERSION 3.20)
project(PureMusic LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(MSVC)
  add_compile_options(/utf-8 /W3 /permissive- /EHsc)
  add_compile_options($<$<CONFIG:Release>:/O2> $<$<CONFIG:Release>:/GL>)
  add_link_options($<$<CONFIG:Release>:/LTCG> $<$<CONFIG:Release>:/OPT:REF> $<$<CONFIG:Release>:/OPT:ICF>)
  set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

add_compile_definitions(
  WIN32_LEAN_AND_MEAN
  NOMINMAX
  UNICODE
  _UNICODE
  _WIN32_WINNT=0x0A00
  NTDDI_VERSION=0x0A000006
)

set(SHARED_SOURCES
  Sources/Shared/IPCProtocol.cpp
)

set(CORE_SOURCES
  Sources/Core/NeteaseCrypto.cpp
  Sources/Core/NeteaseAPI.cpp
  Sources/Core/PlayerEngine.cpp
  Sources/Core/CoreMain.cpp
  Resources/app.manifest
)

add_executable(PureMusic WIN32 ${SHARED_SOURCES} ${CORE_SOURCES})
target_include_directories(PureMusic PRIVATE Sources)
target_link_libraries(PureMusic PRIVATE
  advapi32
  bcrypt
  mfplat
  mfuuid
  ole32
  oleaut32
  runtimeobject
  shell32
  shlwapi
  user32
  winhttp
)
