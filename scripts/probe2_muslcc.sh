#!/usr/bin/env bash
# Probe 2a: is musl.cc reachable from GitHub runners and does it ship gfortran?
set -uo pipefail
echo "== DNS =="; getent ahosts musl.cc | head -4
echo "== curl -4 HEAD =="
curl -4 -sS -v --connect-timeout 15 --max-time 60 -I https://musl.cc/aarch64-linux-musl-cross.tgz 2>&1 | tail -20
echo "== curl -4 GET range =="
curl -4 -sS --connect-timeout 15 --max-time 120 --range 0-1023 -o /tmp/head.bin -w "code=%{http_code} size=%{size_download}\n" https://musl.cc/aarch64-linux-musl-cross.tgz
if [ -s /tmp/head.bin ]; then
  echo "== full download + listing =="
  curl -4 -fsSL --retry 3 --connect-timeout 20 --max-time 400 -o /tmp/muslcc.tgz https://musl.cc/aarch64-linux-musl-cross.tgz && {
    echo "sha256: $(sha256sum /tmp/muslcc.tgz | cut -d' ' -f1) size: $(stat -c%s /tmp/muslcc.tgz)"
    tar -tzf /tmp/muslcc.tgz | grep -E 'bin/.*(gfortran|f95)$|libgfortran[^/]*$|finclude/.*\.mod$|f951$' | head -20
  }
fi
echo "== apt flang =="
apt-cache search '^flang' | head -10
apt-cache policy flang-19 flang-20 flang-21 2>/dev/null | head -20
echo DONE
