cmake_minimum_required(VERSION 3.15)
project(VController VERSION 1.0)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_WIN32_EXECUTABLE ON) # Hide console window natively

# Add include directories
include_directories(
    ${CMAKE_SOURCE_DIR}/include
    ${CMAKE_SOURCE_DIR}/node_modules/vigemclient/include
)

# Source files
set(SOURCES
    src/main.cpp
    src/mongoose.c
)

# Create executable
add_executable(${PROJECT_NAME} ${SOURCES})

# Disable mongoose warnings and configure headless entry
if(MSVC)
    set_source_files_properties(src/mongoose.c PROPERTIES COMPILE_FLAGS "/W0 /wd4018 /wd4267")
    set_target_properties(${PROJECT_NAME} PROPERTIES LINK_FLAGS "/ENTRY:\"mainCRTStartup\"")
endif()

# Link directories & libraries (x64)
link_directories(${CMAKE_SOURCE_DIR}/node_modules/vigemclient/native/x64)

# Explicitly link required networking, math, and ViGEm libraries
target_link_libraries(${PROJECT_NAME} PRIVATE
    ws2_32
    "${CMAKE_SOURCE_DIR}/node_modules/vigemclient/native/x64/ViGEmClient.lib"
    setupapi
)

# Copy the ViGEm DLL to the build output directory so it runs properly
add_custom_command(TARGET ${PROJECT_NAME} POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${CMAKE_SOURCE_DIR}/node_modules/vigemclient/native/x64/ViGEmClient.dll"
    $<TARGET_FILE_DIR:${PROJECT_NAME}>
)
