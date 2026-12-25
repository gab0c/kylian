cmake_minimum_required(VERSION 3.21)
project(kylian-linux LANGUAGES CXX)

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

include(GNUInstallDirs)
include(CTest)
find_package(Fcitx5Core 5.1 REQUIRED)
find_package(Fcitx5Module REQUIRED COMPONENTS Notifications)
find_program(CARGO cargo REQUIRED HINTS $ENV{HOME}/.cargo/bin)

function(add_kylian_addon target helper)
  add_library(${target} MODULE "${PROJECT_SOURCE_DIR}/addon/kylian.cpp")
  target_link_libraries(${target} PRIVATE Fcitx5::Core Fcitx5::Module::Notifications)
  target_compile_definitions(${target} PRIVATE KYLIAN_HELPER="${helper}")
  target_compile_options(${target} PRIVATE -Wall -Wextra)
endfunction()

# Absolute paths let the addon work from any prefix, including ~/.local.
set(KYLIAN_LIBRARY "${CMAKE_INSTALL_FULL_LIBDIR}/kylian/libkylian")
configure_file(addon/kylian.conf.in kylian.conf @ONLY)
add_kylian_addon(kylian "${CMAKE_INSTALL_FULL_LIBEXECDIR}/kylian-dictate")

set(CARGO_DIR "${CMAKE_CURRENT_BINARY_DIR}/cargo")
add_custom_target(helper ALL
  COMMAND ${CARGO} build --release --locked --target-dir "${CARGO_DIR}"
  WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/helper"
  USES_TERMINAL)

install(TARGETS kylian LIBRARY DESTINATION "${CMAKE_INSTALL_LIBDIR}/kylian")
install(PROGRAMS "${CARGO_DIR}/release/kylian-dictate" DESTINATION "${CMAKE_INSTALL_LIBEXECDIR}")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/kylian.conf" DESTINATION "${CMAKE_INSTALL_DATADIR}/fcitx5/addon")

if(BUILD_TESTING)
  add_subdirectory(tests)
endif()
