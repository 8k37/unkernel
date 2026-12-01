@echo off
setlocal enabledelayedexpansion
REM SPDX-License-Identifier: GPL-2.0-or-later
REM ===========================================================================
REM Standalone aapt2 build for Android (bionic, arm64-v8a).
REM
REM Self-contained: clones the AOSP sources (termux/android-build-tools and
REM dependencies), downloads host protoc, applies the upstream and the local
REM patches (local-patches\), builds every dependency statically and links
REM aapt2. See aapt2\README.md for details and the rework list.
REM
REM Requirements: git, Android NDK + SDK cmake (paths below, override via env).
REM The workspace MUST live on an ASCII-only path (protoc cannot handle
REM non-ASCII paths, e.g. C:\Users\<cyrillic-name>\...).
REM ===========================================================================

REM ---- workspace (override: set AAPT2_ROOT=D:\somewhere before running) ----
if "%AAPT2_ROOT%"=="" set "AAPT2_ROOT=C:\aapt2-build"
REM Target ABI: arm64-v8a (default) or x86_64
if "%AAPT2_ABI%"=="" set "AAPT2_ABI=arm64-v8a"

REM ---- toolchain (override via env if needed) ----
if "%AAPT2_SDK%"=="" set "AAPT2_SDK=C:\Android\Sdk"
set "NDK=%AAPT2_SDK%\ndk\28.2.13676358"
set "SDKCMAKE=%AAPT2_SDK%\cmake\3.31.6\bin"
set "PATH=%SDKCMAKE%;%PATH%"
set "CMAKE=%SDKCMAKE%\cmake.exe"

set "ROOT=%AAPT2_ROOT%"
set "PROTOC=%ROOT%\protoc\bin\protoc.exe"
set "PREFIX=%ROOT%\deps-%AAPT2_ABI%"
set "TC=%NDK%\build\cmake\android.toolchain.cmake"
set "STRIP=%NDK%\toolchains\llvm\prebuilt\windows-x86_64\bin\llvm-strip.exe"

if not exist "%TC%" (echo ERROR: NDK not found at %NDK% & exit /b 1)
if not exist "%CMAKE%" (echo ERROR: SDK cmake not found at %CMAKE% & exit /b 1)

REM Script's own directory = this repo's aapt2\ folder (local patches live here)
set "HERE=%~dp0"
if "%HERE:~-1%"=="\" set "HERE=%HERE:~0,-1%"

mkdir "%ROOT%" 2>nul
cd /d "%ROOT%"

REM ===========================================================================
echo === [1/7] host protoc 25.3 ===
if not exist "%PROTOC%" (
    curl.exe -sSL --retry 10 --retry-delay 3 --retry-all-errors -o "%ROOT%\protoc.zip" "https://github.com/protocolbuffers/protobuf/releases/download/v25.3/protoc-25.3-win64.zip" || exit /b 1
    powershell -NoProfile -Command "Expand-Archive -Force '%ROOT%\protoc.zip' '%ROOT%\protoc'" || exit /b 1
    del "%ROOT%\protoc.zip"
)
"%PROTOC%" --version || exit /b 1

REM ===========================================================================
echo === [2/7] android-build-tools (termux fork, AOSP android-16.0.0_r4) ===
set "ABT=%ROOT%\abt"
if not exist "%ABT%\CMakeLists.txt" (
    git clone --quiet --recurse-submodules --depth 1 --branch 16.0.0.4 https://github.com/termux/android-build-tools.git "%ABT%" || exit /b 1
)
pushd "%ABT%"
git config user.email "build@local"
git config user.name "builder"
REM Upstream (termux) patches for the vendored AOSP trees; skipped when the
REM workspace is reused and they are already applied (reverse check).
for /d %%v in ("%ABT%\patches\*") do (
    for %%p in ("%%v\*.patch") do (
        git -C "%ABT%\vendor\%%~nxv" apply --reverse --check --quiet "%%p" 2>nul
        if errorlevel 1 git -C "%ABT%\vendor\%%~nxv" am -q "%%p" || (echo FAILED: %%p & popd & exit /b 1)
    )
)
REM Our standalone-build patches: local-patches\<repo>\*.patch, where "abt"
REM applies to the android-build-tools repo itself and the rest to its
REM submodules vendor\<repo>. Same idempotence trick.
for /d %%r in ("%HERE%\local-patches\*") do (
    if /i "%%~nxr"=="abt" (set "TARGET=%ABT%") else (set "TARGET=%ABT%\vendor\%%~nxr")
    for %%p in ("%%r\*.patch") do (
        git -C "!TARGET!" apply --reverse --check --quiet "%%p" 2>nul
        if errorlevel 1 (
            echo applying %%~nxr\%%~nxp
            git -C "!TARGET!" apply "%%p" || (echo FAILED: %%p & popd & exit /b 1)
        )
    )
)
popd

REM ===========================================================================
echo === [3/7] dependency sources ===
call :clone zlib-src     https://github.com/madler/zlib.git                 v1.3.1  ""
call :clone libpng-src   https://github.com/pnggroup/libpng.git             v1.6.45 ""
call :clone expat-src    https://github.com/libexpat/libexpat.git           R_2_6_4 "expat"
call :clone fmt-src      https://github.com/fmtlib/fmt.git                  11.1.4  ""
call :clone gtest-src    https://github.com/google/googletest.git           v1.15.2 ""
call :clone protobuf-src https://github.com/protocolbuffers/protobuf.git    v25.3   ""
if not exist "%ROOT%\protobuf-src\third_party\abseil-cpp\CMakeLists.txt" (
    git -C "%ROOT%\protobuf-src" submodule update --init --depth 1 third_party/abseil-cpp third_party/utf8_range || exit /b 1
)

set "COMMON=-DCMAKE_TOOLCHAIN_FILE=%TC% -DANDROID_ABI=%AAPT2_ABI% -DANDROID_PLATFORM=android-30 -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_PREFIX=%PREFIX% -DCMAKE_FIND_ROOT_PATH=%PREFIX% -DCMAKE_PREFIX_PATH=%PREFIX% -G Ninja"

REM ===========================================================================
echo === [4/7] zlib ===
if not exist "%ROOT%\build-zlib\build.ninja" cmake -S "%ROOT%\zlib-src" -B "%ROOT%\build-zlib" %COMMON% -DCMAKE_INSTALL_LIBDIR=lib || exit /b 1
cmake --build "%ROOT%\build-zlib" --target install || exit /b 1
del /q "%PREFIX%\lib\libz*.so" 2>nul

echo === [5/7] expat, libpng, fmt, gtest ===
if not exist "%ROOT%\build-expat\build.ninja" cmake -S "%ROOT%\expat-src\expat\expat" -B "%ROOT%\build-expat" %COMMON% -DEXPAT_BUILD_TESTS=OFF -DEXPAT_BUILD_DOCS=OFF -DEXPAT_BUILD_TOOLS=OFF || exit /b 1
cmake --build "%ROOT%\build-expat" --target install || exit /b 1

if not exist "%ROOT%\build-libpng\build.ninja" cmake -S "%ROOT%\libpng-src" -B "%ROOT%\build-libpng" %COMMON% -DPNG_TESTS=OFF -DPNG_TOOLS=OFF -DPNG_EXECUTABLES=OFF -DZLIB_ROOT=%PREFIX% || exit /b 1
cmake --build "%ROOT%\build-libpng" --target install || exit /b 1
del /q "%PREFIX%\lib\libpng*.so" 2>nul

if not exist "%ROOT%\build-fmt\build.ninja" cmake -S "%ROOT%\fmt-src" -B "%ROOT%\build-fmt" %COMMON% -DFMT_TEST=OFF -DFMT_DOC=OFF || exit /b 1
cmake --build "%ROOT%\build-fmt" --target install || exit /b 1

if not exist "%ROOT%\build-gtest\build.ninja" cmake -S "%ROOT%\gtest-src" -B "%ROOT%\build-gtest" %COMMON% -DINSTALL_GTEST=ON || exit /b 1
cmake --build "%ROOT%\build-gtest" --target install || exit /b 1

echo === [6/7] libprotobuf (protoc is host-side) ===
if not exist "%ROOT%\build-protobuf\build.ninja" cmake -S "%ROOT%\protobuf-src" -B "%ROOT%\build-protobuf" %COMMON% -Dprotobuf_BUILD_PROTOC_BINARIES=OFF -Dprotobuf_BUILD_TESTS=OFF -Dprotobuf_BUILD_SHARED_LIBS=OFF -DUTF8_RANGE_BUILD_TOOLS=OFF || exit /b 1
cmake --build "%ROOT%\build-protobuf" --target install || exit /b 1

REM ===========================================================================
echo === [7/7] aapt2 ===
set "ABTFLAGS=-DCMAKE_TOOLCHAIN_FILE=%TC% -DANDROID_ABI=%AAPT2_ABI% -DANDROID_PLATFORM=android-30 -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS=-DKW_STANDALONE_NO_VNDKSUPPORT -DCMAKE_CXX_FLAGS=-DKW_STANDALONE_NO_VNDKSUPPORT -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_PREFIX=%PREFIX% -DCMAKE_FIND_ROOT_PATH=%PREFIX% -DCMAKE_PREFIX_PATH=%PREFIX% -G Ninja"
if not exist "%ROOT%\build-abt\build.ninja" cmake -S "%ABT%" -B "%ROOT%\build-abt" %ABTFLAGS% -DANDROID_BUILD_TOOLS_DEV_MODE=ON -DANDROID_BUILD_TOOLS_PATCH_VENDOR=OFF -DProtobuf_INCLUDE_DIR=%PREFIX%\include -DProtobuf_LIBRARY=%PREFIX%\lib\libprotobuf.a -DProtobuf_PROTOC_EXECUTABLE=%PROTOC% || exit /b 1
cmake --build "%ROOT%\build-abt" --target aapt2 || exit /b 1

if not exist "%ROOT%\out\%AAPT2_ABI%" mkdir "%ROOT%\out\%AAPT2_ABI%"
copy /y "%ROOT%\build-abt\vendor\aapt2" "%ROOT%\out\%AAPT2_ABI%\aapt2" || exit /b 1
"%STRIP%" "%ROOT%\out\%AAPT2_ABI%\aapt2" || exit /b 1

echo.
echo === DONE: %ROOT%\out\%AAPT2_ABI%\aapt2 ===
exit /b 0

REM ---------------------------------------------------------------------------
:clone  name url tag subdir
if "%~4"=="" (set "DST=%ROOT%\%~1") else (set "DST=%ROOT%\%~1\%~4")
if not exist "%DST%\.git" (
    if "%~3"=="" (git clone --quiet --depth 1 "%~2" "%DST%") else (git clone --quiet --depth 1 --branch "%~3" "%~2" "%DST%")
    if errorlevel 1 exit /b 1
)
exit /b 0
