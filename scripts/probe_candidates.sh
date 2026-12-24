#!/usr/bin/env bash
# Phase A research probe: which prebuilt aarch64 musl toolchains ship gfortran,
# and does the official LLVM prebuilt ship flang?
set -uo pipefail
mkdir -p "${RUNNER_TEMP:-/tmp}/cand"
cd "${RUNNER_TEMP:-/tmp}/cand"

probe_tarball() {
  local name="$1" url="$2"
  echo "===== $name ====="
  echo "URL: $url"
  local code
  code=$(curl -sIL -o /dev/null -w '%{http_code} %{size_download}' "$url" || true)
  echo "HEAD: $code"
  local f="$name.$(basename "$url")"
  if ! curl -fsSL --retry 2 --connect-timeout 20 --max-time 300 -o "$f" "$url"; then
    echo "DOWNLOAD FAILED"; return
  fi
  echo "sha256: $(sha256sum "$f" | cut -d' ' -f1)  size: $(stat -c%s "$f")"
  local list
  list=$(tar -tJf "$f" 2>/dev/null || tar -tzf "$f" 2>/dev/null)
  echo "gfortran binaries:"
  echo "$list" | grep -E 'bin/.*(gfortran|f95)$' | head -10
  echo "libgfortran:"
  echo "$list" | grep -E 'libgfortran[^/]*$' | head -10
  echo "finclude/mod:"
  echo "$list" | grep -E '(finclude/.*\.mod|f951)$' | head -10
  rm -f "$f"
}

probe_tarball bootlin-2024.05 https://toolchains.bootlin.com/downloads/releases/toolchains/aarch64/tarballs/aarch64--musl--stable-2024.05-1.tar.xz
probe_tarball bootlin-2023.08 https://toolchains.bootlin.com/downloads/releases/toolchains/aarch64/tarballs/aarch64--musl--stable-2023.08-1.tar.xz
probe_tarball bootlin-2021.11 https://toolchains.bootlin.com/downloads/releases/toolchains/aarch64/tarballs/aarch64--musl--stable-2021.11-1.tar.xz
probe_tarball musl.cc-aarch64 https://musl.cc/aarch64-linux-musl-cross.tgz
probe_tarball bootlin-2026.08 https://toolchains.bootlin.com/downloads/releases/toolchains/aarch64/tarballs/aarch64--musl--stable-2026.08-1.tar.xz

echo "===== LLVM official prebuilt flang ====="
for rel in 21.1.8 20.1.8 19.1.7 18.1.8; do
  for asset in "clang+llvm-${rel}-x86_64-linux-gnu-ubuntu-22.04.tar.xz" "clang+llvm-${rel}-x86_64-linux-gnu-ubuntu-24.04.tar.xz"; do
    url="https://github.com/llvm/llvm-project/releases/download/llvmorg-${rel}/${asset}"
    code=$(curl -sIL -o /dev/null -w '%{http_code}' "$url" || true)
    echo "$code $url"
  done
done
echo "===== GH API release assets matching x86_64-linux ====="
curl -s https://api.github.com/repos/llvm/llvm-project/releases/tags/llvmorg-21.1.8 | grep -oE '"name": "clang\+llvm[^"]*x86_64[^"]*"' | head -10
curl -s https://api.github.com/repos/llvm/llvm-project/releases/tags/llvmorg-20.1.8 | grep -oE '"name": "clang\+llvm[^"]*x86_64[^"]*"' | head -10
echo DONE
