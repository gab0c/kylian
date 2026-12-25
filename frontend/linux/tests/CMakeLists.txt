find_package(Fcitx5Module REQUIRED COMPONENTS TestFrontend)

# The addon exactly as shipped, except that it starts a scripted helper.
add_kylian_addon(kylian-under-test "${CMAKE_CURRENT_SOURCE_DIR}/fake-helper.sh")
set(KYLIAN_LIBRARY "${CMAKE_CURRENT_BINARY_DIR}/libkylian-under-test")
configure_file(../addon/kylian.conf.in data/addon/kylian.conf @ONLY)

add_executable(addon-test addon_test.cpp)
target_link_libraries(addon-test PRIVATE Fcitx5::Core Fcitx5::Module::TestFrontend)
target_compile_definitions(addon-test PRIVATE TEST_DIR="${CMAKE_CURRENT_BINARY_DIR}"
  FCITX_INSTALL_ADDONDIR="${FCITX_INSTALL_ADDONDIR}")
add_dependencies(addon-test kylian-under-test)
add_test(NAME addon COMMAND addon-test)
set_tests_properties(addon PROPERTIES TIMEOUT 60)

add_test(NAME helper
  COMMAND ${CARGO} test --locked --target-dir "${CARGO_DIR}"
  WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../helper")
