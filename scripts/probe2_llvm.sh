#!/usr/bin/env bash
# Probe 2b: official LLVM-21.1.8-Linux-X64 tarball: does it ship flang + runtime libs?
set -uo pipefail
mkdir -p "${RUNNER_TEMP:-/tmp}/llvm"
cd "${RUNNER_TEMP:-/tmp}/llvm"
URL=https://github.com/llvm/llvm-project/releases/download/llvmorg-21.1.8/LLVM-21.1.8-Linux-X64.tar.xz
echo "== download $URL =="
time curl -fsSL --retry 3 --connect-timeout 20 --max-time 600 -o llvm.tar.xz "$URL"
echo "sha256: $(sha256sum llvm.tar.xz | cut -d' ' -f1) size: $(stat -c%s llvm.tar.xz)"
tar -tJf llvm.tar.xz | grep -E 'bin/(flang|flang-new|flang-to-external-fc|bbc|flang-scan-deps)$|flang_rt|libFortranRuntime|libFortranDecimal|flang-rt' | head -40
echo "== extract only bin/flang* + lib/clang/*/lib/* =="
tar -xf llvm.tar.xz --wildcards '*/bin/flang*' '*/bin/clang-*' '*/bin/clang' '*/bin/lld' '*/bin/ld.lld' '*/bin/llvm-*' '*/lib/clang/*/lib/*' '*/lib/libLLVM*' '*/lib/libMLIR*' '*/lib/libFortran*' '*/lib/libflang*' '*/include/flang*' 2>/dev/null || tar -xJf llvm.tar.xz
D=$(ls -d LLVM-* 2>/dev/null | head -1)
echo "extracted dir: $D"
ls "$D/bin" 2>/dev/null | grep -iE 'flang|clang$|lld$' | head
"$D/bin/flang" --version 2>&1 | head -5 || "$D/bin/flang-new" --version 2>&1 | head -5
echo "== lib/clang resource dir =="
ls -la "$D/lib/clang/"*/lib/*/ 2>/dev/null | head -30
echo "== flang runtime libs =="
find "$D/lib" -iname '*flang*' -o -iname '*Fortran*' | head -30
echo DONE
