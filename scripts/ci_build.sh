#!/usr/bin/env bash
# Main CI pipeline for the OHOS (aarch64-linux-ohos, musl) Fortran toolchain.
# Usage: scripts/ci_build.sh <stage>
# Stages: sdk | llvm | flangrt | openblas | tests | package
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$HERE/common.sh"

STAGE="${1:?stage required}"

stage_sdk() {
  python3 "$ROOT/scripts/setup_ohos_toolchain.py" --root "$OHOS_ROOT"
  echo "== sizes before trim =="
  du -sh "$OHOS_ROOT"/* 2>/dev/null || true
  # Only native NDK is needed for Fortran; drop the rest to keep actions/cache small.
  rm -rf "$OHOS_ROOT/downloads" "$OHOS_ROOT/linux-packages" "$OHOS_ROOT/clt-extract" "$OHOS_ROOT/command-line-tools"
  for c in ets js toolchains previewer; do
    rm -rf "$OHOS_ROOT/unpacked/$c" "$OHOS_ROOT/ohos-sdk/12/$c"
  done
  echo "== sizes after trim =="
  du -sh "$OHOS_ROOT" "$OHOS_ROOT/ohos-sdk" "$OHOS_ROOT/unpacked" 2>/dev/null || true
  test -x "$OHOS_CC"
  "$OHOS_CC" --version | head -2
}

stage_llvm() {
  mkdir -p "$WORK/llvm"
  cd "$WORK/llvm"
  if [ ! -x "$FLANG" ]; then
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 900 -o "$LLVM_TARBALL" "$LLVM_URL"
    echo "$LLVM_SHA256  $LLVM_TARBALL" | sha256sum -c -
    # Full extraction: LLVMExports.cmake validates every imported target file
    # (libLTO, libLLVM, clang resource dir, cmake configs, headers...).
    tar -xf "$LLVM_TARBALL"
    rm -f "$LLVM_TARBALL"
  fi
  if [ ! -d "$LLVM_SRC/flang-rt" ]; then
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 600 -o src.tar.xz "$SRC_URL"
    sha256sum src.tar.xz | cut -d' ' -f1 | tee "$WORK/llvm-project-src.sha256"
    echo "llvm-project src sha256: $(cat "$WORK/llvm-project-src.sha256")"
    P="llvm-project-${LLVM_VER}.src"
    tar -xf src.tar.xz --wildcards \
      "$P/cmake/*" \
      "$P/runtimes/*" \
      "$P/flang-rt/*" \
      "$P/flang/CMakeLists.txt" \
      "$P/flang/cmake/*" \
      "$P/flang/include/*" \
      "$P/flang/lib/*" \
      "$P/flang/module/*" \
      "$P/llvm/CMakeLists.txt" \
      "$P/llvm/cmake/*" \
      "$P/llvm/include/*" \
      "$P/llvm/utils/llvm-lit/*" \
      "$P/third-party/*"
    rm -f src.tar.xz
  fi
  # Cross Fortran compiler wrapper used for OpenBLAS + tests.
  cat > "$BIN/flang-ohos" <<EOF
#!/usr/bin/env bash
exec "$FLANG" --target=aarch64-unknown-linux-ohos "\$@"
EOF
  chmod +x "$BIN/flang-ohos"
  "$FLANG" --version | head -2
  echo "LLVM_DIR=$LLVM_DIR"
}

stage_flangrt() {
  mkdir -p "$WORK/overlay/lib"
  # OHOS sysroot has an empty libm.a (musl puts libm in libc.so); provide a linker
  # alias so CMake's check_library_exists(m sinl) succeeds without touching the SDK.
  ln -sf "$OHOS_SYSROOT/usr/lib/aarch64-linux-ohos/libc.so" "$WORK/overlay/lib/libm.so"
  rm -rf "$FLANG_RT_BUILD"
  cmake -G Ninja -S "$LLVM_SRC/runtimes" -B "$FLANG_RT_BUILD" \
    -DLLVM_ENABLE_RUNTIMES=flang-rt \
    -DLLVM_BINARY_DIR="$LLVM_DIR" \
    -DLLVM_CONFIG_PATH="$LLVM_DIR/bin/llvm-config" \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_DOCS=OFF \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
    -DCMAKE_C_COMPILER="$OHOS_CC" \
    -DCMAKE_CXX_COMPILER="$OHOS_CXX" \
    -DCMAKE_Fortran_COMPILER="$FLANG" \
    -DCMAKE_C_COMPILER_TARGET=aarch64-linux-ohos \
    -DCMAKE_CXX_COMPILER_TARGET=aarch64-linux-ohos \
    -DCMAKE_Fortran_COMPILER_TARGET=aarch64-linux-ohos \
    -DCMAKE_C_FLAGS="-fPIC -O2" \
    -DCMAKE_CXX_FLAGS="-fPIC -O2" \
    -DCMAKE_Fortran_FLAGS="-fPIC -O2" \
    -DCMAKE_EXE_LINKER_FLAGS="-L$WORK/overlay/lib -Wl,-rpath-link,$OHOS_SYSROOT/usr/lib/aarch64-linux-ohos" \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DFOUND_LIBM=TRUE \
    -DFLANG_RT_ENABLE_STATIC=ON -DFLANG_RT_ENABLE_SHARED=OFF \
    -DFLANG_RT_INCLUDE_TESTS=OFF \
    -DLLVM_ENABLE_ASSERTIONS=OFF | tee "$WORK/flangrt-configure.log"
  cmake --build "$FLANG_RT_BUILD" -j"$(nproc)" 2>&1 | tee "$WORK/flangrt-build.log"
  echo "== built runtime archives =="
  find "$FLANG_RT_BUILD" -name '*.a' -printf '%p %s bytes\n' | sort
}

stage_openblas() {
  mkdir -p "$WORK/openblas"
  cd "$WORK/openblas"
  if [ ! -d "$OPENBLAS_DIR" ]; then
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 300 -o ob.tar.gz "$OPENBLAS_URL"
    sha256sum ob.tar.gz | cut -d' ' -f1 | tee "$WORK/openblas-tarball.sha256"
    echo "OpenBLAS tarball sha256: $(cat "$WORK/openblas-tarball.sha256")"
    tar -xzf ob.tar.gz
    rm -f ob.tar.gz
  fi
  cd "$OPENBLAS_DIR"
  echo "== OpenBLAS build (C + Fortran/LAPACK via Flang 21.1.8) =="
  env CC="$OHOS_CC" HOSTCC=gcc FC="$BIN/flang-ohos" \
      AR="$OHOS_LLVM/llvm-ar" RANLIB="$OHOS_LLVM/llvm-ranlib" \
      STRIP="$OHOS_LLVM/llvm-strip" NM="$OHOS_LLVM/llvm-nm" \
      OBJDUMP="$OHOS_LLVM/llvm-objdump" LD="$OHOS_LLVM/ld.lld" \
      make -j"$(nproc)" CROSS=1 TARGET=ARMV8 NO_FORTRAN=0 USE_THREAD=0 NO_SHARED=1 libs \
      > "$WORK/openblas-make.log" 2>&1 || { tail -120 "$WORK/openblas-make.log"; exit 1; }
  grep -E "Fortran compiler|C compiler|OpenBLAS.*(build|complete)|LAPACK" "$WORK/openblas-make.log" | head -20 || true
  echo "== OpenBLAS products =="
  find . -maxdepth 2 -name 'libopenblas*.a' -printf '%p %s bytes\n'
  A=$(find . -maxdepth 2 -name 'libopenblas*.a' | head -1)
  test -n "$A"
  echo "archive members: $(ar t "$A" | wc -l)"
  ar t "$A" | grep -E "dgesv|dgetrf|dgetrs" | head -5
}

stage_tests() {
  cd "$ROOT"
  rm -rf "$OBJ"; mkdir -p "$OBJ/mod"
  OBJA=$(find "$OPENBLAS_DIR" -maxdepth 2 -name 'libopenblas*.a' -printf '%s %p\n' | sort -nr | head -1 | cut -d' ' -f2-)
  test -n "$OBJA"
  mapfile -t RT_ARRAYS < <(find "$FLANG_RT_BUILD" -name '*.a' | sort)
  echo "OpenBLAS archive: $OBJA"
  printf 'flang runtime archives:\n'; printf '  %s\n' "${RT_ARRAYS[@]}"

  echo "== compile Fortran 77 / Fortran 90 / C =="
  "$BIN/flang-ohos" -O2 -fPIC -c tests/f77_lapack.f -o "$OBJ/f77_lapack.o"
  "$BIN/flang-ohos" -O2 -fPIC -J "$OBJ/mod" -I "$OBJ/mod" -c tests/f90_module.f90 -o "$OBJ/f90_module.o"
  "$BIN/flang-ohos" -O2 -fPIC -J "$OBJ/mod" -I "$OBJ/mod" -c tests/fortran_main.f90 -o "$OBJ/fortran_main.o"
  "$OHOS_CC" -O2 -fPIC -c tests/c_main.c -o "$OBJ/c_main.o"
  echo "generated .mod files:"; ls -la "$OBJ/mod"
  for o in "$OBJ"/*.o; do echo "$o: $(readelf -h "$o" | grep -E 'Class:|Machine:|Type:' | tr '\n' ' ')"; done

  echo "== link libfortran_lapack_probe.so (OHOS clang++/ld.lld, static libc++ + static flang-rt + OpenBLAS LAPACK) =="
  "$OHOS_CXX" -shared -fPIC -static-libstdc++ -Wl,-z,defs -Wl,--exclude-libs,ALL \
    -o "$OUT/libfortran_lapack_probe.so" \
    "$OBJ/f90_module.o" "$OBJ/f77_lapack.o" \
    -Wl,--start-group "$OBJA" "${RT_ARRAYS[@]}" -Wl,--end-group \
    -lm -lpthread -ldl

  echo "== link static executable (for qemu-aarch64 runtime test) =="
  "$OHOS_CXX" -static -O2 -Wl,-z,defs \
    -o "$OUT/fortran_lapack_probe_static" \
    "$OBJ/fortran_main.o" "$OBJ/f90_module.o" "$OBJ/f77_lapack.o" \
    -Wl,--start-group "$OBJA" "${RT_ARRAYS[@]}" -Wl,--end-group \
    -lm -lpthread -ldl

  echo "== link dynamic OHOS executable against the .so =="
  "$OHOS_CXX" -O2 -static-libstdc++ -o "$OUT/fortran_lapack_probe_dyn" \
    "$OBJ/c_main.o" -L"$OUT" -lfortran_lapack_probe -Wl,-rpath,'$ORIGIN'
  "$OHOS_CXX" -O2 -static-libstdc++ -o "$OUT/fortran_lapack_probe_dyn_fortran" \
    "$OBJ/fortran_main.o" -L"$OUT" -lfortran_lapack_probe -Wl,-rpath,'$ORIGIN' \
    -Wl,--start-group "${RT_ARRAYS[@]}" -Wl,--end-group -lm -lpthread -ldl

  echo "== ELF headers =="
  {
    for f in "$OUT/libfortran_lapack_probe.so" "$OUT/fortran_lapack_probe_static" "$OUT/fortran_lapack_probe_dyn" "$OUT/fortran_lapack_probe_dyn_fortran"; do
      echo "--- $(basename "$f")"
      file "$f"
      readelf -h "$f" | grep -E "Class:|Type:|Machine:"
      readelf -d "$f" 2>/dev/null | grep -E "NEEDED|SONAME|RPATH|RUNPATH" || true
      readelf -l "$f" 2>/dev/null | grep -E "Requesting program interpreter" || true
    done
    echo "--- OpenBLAS archive member dgesv.o"
    TD=$(mktemp -d); ( cd "$TD" && ar x "$OBJA" dgesv.o && file dgesv.o && readelf -h dgesv.o | grep -E "Class:|Type:|Machine:" ); rm -rf "$TD"
    echo "--- flang runtime archive member"
    TD=$(mktemp -d); ( cd "$TD" && m=$(ar t "${RT_ARRAYS[0]}" | head -1) && ar x "${RT_ARRAYS[0]}" "$m" && file "$m" && readelf -h "$m" | grep -E "Machine:|Class:" ); rm -rf "$TD"
  } | tee "$OUT/elf-report.txt"

  echo "== runtime test under qemu-aarch64 =="
  if ! command -v qemu-aarch64-static >/dev/null 2>&1 && ! command -v qemu-aarch64 >/dev/null 2>&1; then
    sudo apt-get update -qq || true
    sudo apt-get install -y -qq qemu-user || sudo apt-get install -y -qq qemu-user-static || true
  fi
  if command -v qemu-aarch64-static >/dev/null 2>&1; then
    QEMU_BIN=qemu-aarch64-static
  elif command -v qemu-aarch64 >/dev/null 2>&1; then
    QEMU_BIN=qemu-aarch64
  else
    echo "installing static qemu from multiarch/qemu-user-static release"
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 180 -o "$BIN/qemu-aarch64-static" \
      https://github.com/multiarch/qemu-user-static/releases/download/v7.2.0-1/qemu-aarch64-static
    chmod +x "$BIN/qemu-aarch64-static"
    QEMU_BIN="$BIN/qemu-aarch64-static"
  fi
  echo "qemu binary: $QEMU_BIN"
  # Expose as qemu-aarch64-static on PATH for build-test-with-wrapper.sh as well.
  ln -sf "$(command -v "$QEMU_BIN")" "$BIN/qemu-aarch64-static"
  export PATH="$BIN:$PATH"
  set +e
  qemu-aarch64-static "$OUT/fortran_lapack_probe_static" > "$OUT/qemu_static_run.log" 2>&1
  QRC=$?
  set -e
  cat "$OUT/qemu_static_run.log"
  echo "qemu static exit code: $QRC"
  if [ "$QRC" -ne 0 ]; then echo "STATIC RUNTIME TEST FAILED"; exit 1; fi
  grep -q "PROBE_OK" "$OUT/qemu_static_run.log"

  echo "== symbol audit =="
  NM="$OHOS_LLVM/llvm-nm"
  LIBC="$OHOS_SYSROOT/usr/lib/aarch64-linux-ohos/libc.so"
  python3 scripts/check_symbols.py --nm "$NM" --label "libfortran_lapack_probe.so" \
    --binary "$OUT/libfortran_lapack_probe.so" --libs "$LIBC" \
    --require "probe_solve,probe_f90_features,dgesv_" \
    --json "$OUT/audit_so.json" | tee "$OUT/audit_so.log"
  python3 scripts/check_symbols.py --nm "$NM" --label "fortran_lapack_probe_dyn" \
    --binary "$OUT/fortran_lapack_probe_dyn" --libs "$LIBC,$OUT/libfortran_lapack_probe.so" \
    --json "$OUT/audit_dyn.json" | tee "$OUT/audit_dyn.log"
  echo "== static executable undefined symbols (non-weak must be none) =="
  # Static executables may legitimately carry weak undefined symbols resolved to 0
  # (libunwind/libc++abi EH registration) and the linker-defined _DYNAMIC symbol.
  STATIC_UND=$("$NM" -u "$OUT/fortran_lapack_probe_static")
  echo "$STATIC_UND" | head -20
  UND=$(echo "$STATIC_UND" | awk '$1=="U" && $2!="_DYNAMIC" {print $2}')
  if [ -n "$UND" ]; then echo "STATIC EXE HAS UNDEFINED SYMBOLS:"; echo "$UND" | head -20; exit 1; fi
  echo "static executable: 0 non-weak undefined symbols (weak=$(echo "$STATIC_UND" | awk '$1=="w"' | wc -l))"
  echo "== key symbols =="
  "$NM" -D --defined-only "$OUT/libfortran_lapack_probe.so" | grep -E " (T|t) (probe_solve|probe_f90_features|dgesv_|dgetrf_|dgetrs_)$" | head -10

  echo "== wrappers: build a program with scripts/ohos-fc =="
  chmod +x scripts/ohos-fc
  OHOS_NATIVE="$SDK" OHOS_FLANG="$FLANG" OHOS_FORT_LIB="$OUT/ohos-flib" \
    scripts/build-test-with-wrapper.sh

  echo "== stage tests OK =="
}

stage_package() {
  PKG="$DIST/$PKGNAME"
  rm -rf "$PKG"; mkdir -p "$PKG"/{bin,lib,include,tests,licenses,logs}
  OBJA=$(find "$OPENBLAS_DIR" -maxdepth 2 -name 'libopenblas*.a' -printf '%s %p\n' | sort -nr | head -1 | cut -d' ' -f2-)
  cp "$OBJA" "$PKG/lib/libopenblas_lapack.a"
  for a in $(find "$FLANG_RT_BUILD" -name '*.a' | sort); do cp "$a" "$PKG/lib/"; done
  cp "$OHOS_SYSROOT/usr/include/flang/ISO_Fortran_binding.h" "$PKG/include/" 2>/dev/null || true
  cp "$OHOS_SYSROOT/usr/lib/aarch64-linux-ohos/libc.so" "$PKG/lib/libc.so.ohos-stub" 2>/dev/null || true
  cp scripts/ohos-fc scripts/build-test-with-wrapper.sh scripts/check_symbols.py "$PKG/bin/"
  cat > "$PKG/bin/ohos-fc-wrapper" <<'EOF'
#!/usr/bin/env bash
# Convenience wrapper: sets OHOS_FORT_LIB next to this script's ../lib and execs ohos-fc.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export OHOS_FORT_LIB="${OHOS_FORT_LIB:-$HERE/../lib}"
exec "$HERE/ohos-fc" "$@"
EOF
  chmod +x "$PKG/bin/"*
  cp "$OUT"/libfortran_lapack_probe.so "$OUT"/fortran_lapack_probe_static "$OUT"/fortran_lapack_probe_dyn "$PKG/tests/"
  cp "$OUT"/qemu_static_run.log "$OUT"/audit_so.log "$OUT"/audit_dyn.log "$PKG/logs/" 2>/dev/null || true
  cp "$WORK"/flangrt-build.log "$WORK"/openblas-make.log "$PKG/logs/" 2>/dev/null || true
  cp "$ROOT"/tests/* "$PKG/tests/" 2>/dev/null || true

  cat > "$PKG/README.txt" <<'EOF'
OHOS (aarch64-linux-ohos, musl) Fortran toolchain runtime bundle - flang-ohos-musl-v1
=====================================================================================
Host compiler : LLVM/Flang 21.1.8 prebuilt (x86_64 Linux), --target=aarch64-unknown-linux-ohos
Runtime       : flang-rt (libflang_rt.runtime.a) cross-built from llvm-project 21.1.8 sources
                with OpenHarmony 5.0 NDK clang 15.0.4 + OHOS libc++ (static)
BLAS/LAPACK   : OpenBLAS 0.3.34 (ARMV8, static, LAPACK built with Flang 21.1.8)
Linker        : OpenHarmony 5.0 NDK ld.lld + OHOS musl sysroot (stubs libc.so)

Usage (after extracting this bundle and downloading LLVM 21.1.8 + OHOS SDK):
  export OHOS_NATIVE=<ohos-sdk>/12/native      # contains llvm/bin + sysroot
  export OHOS_FLANG=<LLVM-21.1.8-Linux-X64>/bin/flang
  export OHOS_FORT_LIB=<this bundle>/lib
  <this bundle>/bin/ohos-fc -O2 -fPIC -shared -lopenblas -o libfoo.so foo.f90 bar.f
  <this bundle>/bin/ohos-fc -O2 -static -lopenblas -o prog prog.f90

See the repository README for exact flags and verified symbol-audit results.
EOF
  cp "$PKG/README.txt" "$PKG/README.md"

  # Human-readable build summary used as the GitHub Release notes.
  {
    echo "# flang-ohos-musl-v1 - Fortran + LAPACK cross-toolchain for OpenHarmony (aarch64-linux-ohos / musl)"
    echo
    echo "Built by GitHub Actions run ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-tzhazuma/ohos-fortran-toolchain}/actions/runs/${GITHUB_RUN_ID:-0}"
    echo
    echo "## Components"
    echo
    echo "- Host Fortran compiler: LLVM/Flang ${LLVM_VER} official prebuilt, \`LLVM-${LLVM_VER}-Linux-X64.tar.xz\`"
    echo "  - URL: ${LLVM_URL}"
    echo "  - sha256: ${LLVM_SHA256}"
    echo "  - flang target: \`--target=aarch64-unknown-linux-ohos\`"
    echo "- llvm-project ${LLVM_VER} sources (for flang-rt runtime): \`llvm-project-${LLVM_VER}.src.tar.xz\`"
    echo "  - URL: ${SRC_URL}"
    echo "  - sha256: $(cat "$WORK/llvm-project-src.sha256" 2>/dev/null || echo n/a)"
    echo "- Flang runtime: flang-rt cross-built for aarch64-linux-ohos with OpenHarmony 5.0 NDK clang 15.0.4 + OHOS libc++ (static): \`libflang_rt.runtime.a\`"
    echo "- BLAS/LAPACK: OpenBLAS ${OPENBLAS_VER}, \`CROSS=1 TARGET=ARMV8 NO_FORTRAN=0 NO_SHARED=1\`, LAPACK compiled with Flang ${LLVM_VER}"
    echo "  - URL: ${OPENBLAS_URL}"
    echo "  - sha256: $(cat "$WORK/openblas-tarball.sha256" 2>/dev/null || echo n/a)"
    echo "- Linker: OpenHarmony 5.0.0.71 (API 12) NDK ld.lld 15.0.4 + OHOS musl sysroot"
    echo "- OHOS SDK archive sha256 (from setup_ohos_toolchain.py): f06a2a8ae38a3cf01c583557f5a4bb1e6e3626df975599aa71f4a59e9af70ecc"
    echo
    echo "## ELF verification (\`readelf\`)"
    echo '```'
    cat "$OUT/elf-report.txt" 2>/dev/null || true
    echo '```'
    echo
    echo "## Runtime test on AArch64 under qemu-user (\`fortran_lapack_probe_static\`)"
    echo '```'
    cat "$OUT/qemu_static_run.log" 2>/dev/null || true
    echo '```'
    echo
    echo "## Undefined-symbol audit against OHOS sysroot \`libc.so\`"
    echo '```'
    cat "$OUT/audit_so.log" 2>/dev/null || true
    echo '```'
    echo
    echo "## Wrapper (\`scripts/ohos-fc\`) self-test"
    echo '```'
    cat "$OUT"/wrapper/wrapper_static_run.log 2>/dev/null || true
    echo '```'
    echo
    echo "## Symbols defined in \`libfortran_lapack_probe.so\`"
    echo '```'
    "$OHOS_LLVM/llvm-nm" -D --defined-only "$OUT/libfortran_lapack_probe.so" | grep -E " (T|t) (probe_solve|probe_f90_features|dgesv_|dgetrf_|dgetrs_|dgesv|dgetrf)" | head -20 || true
    echo '```'
  } > "$DIST/build-summary.md"

  cd "$DIST"
  tar --zstd -cf "$PKGNAME-runtime.tar.zst" "$PKGNAME"
  rm -f SHA256SUMS.txt
  sha256sum "$PKGNAME-runtime.tar.zst" > SHA256SUMS.txt
  for f in libfortran_lapack_probe.so fortran_lapack_probe_static fortran_lapack_probe_dyn; do
    cp "$OUT/$f" "dist-$f" && mv "dist-$f" "./$f"
    sha256sum "./$f" >> SHA256SUMS.txt
  done
  ls -la "$DIST"
  cat SHA256SUMS.txt
}

case "$STAGE" in
  sdk) stage_sdk ;;
  llvm) stage_llvm ;;
  flangrt) stage_flangrt ;;
  openblas) stage_openblas ;;
  tests) stage_tests ;;
  package) stage_package ;;
  *) echo "unknown stage $STAGE" >&2; exit 2 ;;
esac
