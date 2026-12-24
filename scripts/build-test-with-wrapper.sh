#!/usr/bin/env bash
# End-to-end test of scripts/ohos-fc (the user-facing wrapper) on the real tests.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/common.sh"
WOUT="$OUT/wrapper"; rm -rf "$WOUT"; mkdir -p "$WOUT/flib"
OBJA=$(find "$OPENBLAS_DIR" -maxdepth 2 -name 'libopenblas*.a' -printf '%s %p\n' | sort -nr | head -1 | cut -d' ' -f2-)
cp "$OBJA" "$WOUT/flib/libopenblas_lapack.a"
for a in $(find "$FLANG_RT_BUILD" -name '*.a' | sort); do cp "$a" "$WOUT/flib/"; done

export OHOS_NATIVE="$SDK"
export OHOS_FLANG="$FLANG"
export OHOS_FORT_LIB="$WOUT/flib"
export OHOS_NULL="${OHOS_NULL:-}"
OHOS_FC="$ROOT/scripts/ohos-fc"
chmod +x "$OHOS_FC"

echo "-- wrapper: compile-only Fortran 90 (module .mod output) --"
mkdir -p "$WOUT/mod"
"$OHOS_FC" -O2 -fPIC -J "$WOUT/mod" -I "$WOUT/mod" -c "$ROOT/tests/f90_module.f90" -o "$WOUT/f90_module.o"
ls -la "$WOUT/mod"

echo "-- wrapper: link static executable with -lopenblas (Fortran 90 main + F77 + LAPACK) --"
"$OHOS_FC" -O2 -static -lopenblas -I "$WOUT/mod" \
  -o "$WOUT/wrapper_static" \
  "$ROOT/tests/f90_module.f90" "$ROOT/tests/fortran_main.f90" "$ROOT/tests/f77_lapack.f"
file "$WOUT/wrapper_static"
readelf -h "$WOUT/wrapper_static" | grep -E "Class:|Type:|Machine:"
echo "-- wrapper static exe under qemu-aarch64-static --"
qemu-aarch64-static "$WOUT/wrapper_static" | tee "$WOUT/wrapper_static_run.log"
grep -q PROBE_OK "$WOUT/wrapper_static_run.log"

echo "-- wrapper: shared library with -shared -lopenblas --"
"$OHOS_FC" -O2 -fPIC -shared -lopenblas \
  -o "$WOUT/libwrap_probe.so" "$ROOT/tests/f90_module.f90" "$ROOT/tests/f77_lapack.f"
readelf -h "$WOUT/libwrap_probe.so" | grep -E "Class:|Type:|Machine:"
readelf -d "$WOUT/libwrap_probe.so" | grep NEEDED
python3 "$ROOT/scripts/check_symbols.py" --nm "$OHOS_LLVM/llvm-nm" \
  --label "libwrap_probe.so (ohos-fc)" --binary "$WOUT/libwrap_probe.so" \
  --libs "$OHOS_SYSROOT/usr/lib/aarch64-linux-ohos/libc.so" \
  --require "probe_solve,probe_f90_features,dgesv_"

echo "-- wrapper: mixed C + Fortran shared library --"
cat > "$WOUT/mixed_c.c" <<'EOF'
extern double probe_f90_features(void);
double mixed_entry(void) { return probe_f90_features() + 1.0; }
EOF
"$OHOS_FC" -O2 -fPIC -shared -lopenblas -o "$WOUT/libmixed_probe.so" \
  "$WOUT/mixed_c.c" "$ROOT/tests/f90_module.f90" "$ROOT/tests/f77_lapack.f"
nm -D "$WOUT/libmixed_probe.so" 2>/dev/null | grep -E "mixed_entry|probe_solve" || "$OHOS_LLVM/llvm-nm" -D --defined-only "$WOUT/libmixed_probe.so" | grep -E "mixed_entry|probe_solve"
echo "-- wrapper tests OK --"
