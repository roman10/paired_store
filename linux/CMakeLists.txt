cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "paired_store")
project(${PROJECT_NAME} LANGUAGES CXX)

# Flutter's tool uses this name, so don't change it.
set(PLUGIN_NAME "paired_store_plugin")

add_library(${PLUGIN_NAME} SHARED
  "announcer.cc"
  "local_addresses.cc"
  "paired_store_plugin.cc"
)

apply_standard_settings(${PLUGIN_NAME})

# Only what the header exports can be seen from outside.
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter PkgConfig::GTK)

set(paired_store_bundled_libraries "" PARENT_SCOPE)
