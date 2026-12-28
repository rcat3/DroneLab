# Cross-compile the virtual unit for Windows (x64) on Linux, with MinGW-w64:
#   sudo apt install gcc-mingw-w64-x86-64-posix g++-mingw-w64-x86-64-posix
#   cmake -S platforms/host -B build-host-win -DCMAKE_TOOLCHAIN_FILE=platforms/host/toolchain-mingw.cmake
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR AMD64)
set(CMAKE_C_COMPILER x86_64-w64-mingw32-gcc-posix)
set(CMAKE_CXX_COMPILER x86_64-w64-mingw32-g++-posix)
set(CMAKE_RC_COMPILER x86_64-w64-mingw32-windres)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
