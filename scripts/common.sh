#!/usr/bin/env bash
# Shared environment for all CI stages.
set -euo pipefail

export ROOT="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
export WORK="${WORK:-$ROOT/work}"
export OHOS_ROOT="${OHOS_ROOT:-${RUNNER_TEMP:-/tmp}/ohos}"
export SDK="$OHOS_ROOT/ohos-sdk/12/native"
export OHOS_LLVM="$SDK/llvm/bin"
export OHOS_SYSROOT="$SDK/sysroot"
export OHOS_CC="$OHOS_LLVM/aarch64-unknown-linux-ohos-clang"
export OHOS_CXX="$OHOS_LLVM/aarch64-unknown-linux-ohos-clang++"

export LLVM_VER="${LLVM_VER:-21.1.8}"
export LLVM_TARBALL="LLVM-${LLVM_VER}-Linux-X64.tar.xz"
export LLVM_URL="https://github.com/llvm/llvm-project/releases/download/llvmorg-${LLVM_VER}/${LLVM_TARBALL}"
export LLVM_SHA256="${LLVM_SHA256:-b3b7f2801d15d50736acea3c73982994d025b01c2f035b91ae3b49d1b575732b}"
export SRC_URL="https://github.com/llvm/llvm-project/releases/download/llvmorg-${LLVM_VER}/llvm-project-${LLVM_VER}.src.tar.xz"
export LLVM_DIR="$WORK/llvm/LLVM-${LLVM_VER}-Linux-X64"
export LLVM_SRC="$WORK/llvm/llvm-project-${LLVM_VER}.src"
export FLANG="$LLVM_DIR/bin/flang"

export OPENBLAS_VER="${OPENBLAS_VER:-0.3.34}"
export OPENBLAS_URL="https://github.com/OpenMathLib/OpenBLAS/archive/refs/tags/v${OPENBLAS_VER}.tar.gz"
export OPENBLAS_DIR="$WORK/openblas/OpenBLAS-${OPENBLAS_VER}"

export FLANG_RT_BUILD="$WORK/flang-rt-build"
export OBJ="$WORK/obj"
export OUT="$WORK/out"
export BIN="$WORK/bin"
export DIST="$WORK/dist"
export PKGNAME="flang-ohos-musl-v1"
export TAG="${TAG:-flang-ohos-musl-v1}"

mkdir -p "$WORK" "$BIN" "$OUT" "$OBJ"
