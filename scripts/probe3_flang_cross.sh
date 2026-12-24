#!/usr/bin/env bash
# Probe 3: can LLVM 21.1.8 prebuilt flang emit aarch64-ohos objects? What resource dir/layout?
set -uo pipefail
DL="${RUNNER_TEMP:-/tmp}/llvm21"
mkdir -p "$DL"
cd "$DL"
if [ ! -d LLVM-21.1.8-Linux-X64 ]; then
  curl -fsSL --retry 3 --connect-timeout 20 --max-time 600 -o llvm.tar.xz \
    https://github.com/llvm/llvm-project/releases/download/llvmorg-21.1.8/LLVM-21.1.8-Linux-X64.tar.xz
  echo "llvm sha256: $(sha256sum llvm.tar.xz | cut -d' ' -f1)"
  # extract everything except the huge static libs we don't need for compile test? just extract all with wildcards
  tar -xf llvm.tar.xz --wildcards 'LLVM-21.1.8-Linux-X64/bin/flang*' 'LLVM-21.1.8-Linux-X64/bin/clang*' 'LLVM-21.1.8-Linux-X64/bin/llvm-*' 'LLVM-21.1.8-Linux-X64/bin/bbc' 'LLVM-21.1.8-Linux-X64/bin/not' 'LLVM-21.1.8-Linux-X64/bin/lld' 'LLVM-21.1.8-Linux-X64/bin/ld.lld' 'LLVM-21.1.8-Linux-X64/lib/libLLVM*' 'LLVM-21.1.8-Linux-X64/lib/libMLIR*' 'LLVM-21.1.8-Linux-X64/lib/libFortran*' 'LLVM-21.1.8-Linux-X64/lib/libflang*' 'LLVM-21.1.8-Linux-X64/lib/clang/*' 'LLVM-21.1.8-Linux-X64/include/*' 'LLVM-21.1.8-Linux-X64/lib/cmake/*'
fi
P="$DL/LLVM-21.1.8-Linux-X64"
export LD_LIBRARY_PATH="$P/lib:${LD_LIBRARY_PATH:-}"
echo "== flang version =="; "$P/bin/flang" --version
echo "== resource dir =="; "$P/bin/flang" -resource-dir 2>&1 | head -2; "$P/bin/flang" -print-resource-dir
ls -R "$P/lib/clang/21/include" 2>/dev/null | head -20
echo "== flang module dir =="; find "$P" -iname '*.mod' | head; find "$P/include" -maxdepth 2 | head -20
mkdir -p src
cat > src/t90.f90 <<'EOF'
module m_test
  implicit none
  integer, parameter :: dp = kind(1.0d0)
contains
  pure function sq(x) result(y)
    real(dp), intent(in) :: x
    real(dp) :: y
    y = x * x
  end function
end module
program t90
  use m_test
  implicit none
  real(dp) :: v
  v = sq(3.0_dp)
  print '(A,F6.1)', 'sq=', v
end program
EOF
cat > src/t77.f <<'EOF'
      SUBROUTINE AXPY_F77(N, A, X, Y)
      INTEGER N, I
      DOUBLE PRECISION A, X(*), Y(*)
      DO 10 I = 1, N
         Y(I) = Y(I) + A * X(I)
   10 CONTINUE
      RETURN
      END
EOF
for tgt in aarch64-unknown-linux-ohos aarch64-linux-ohos; do
  echo "===== target=$tgt ====="
  "$P/bin/flang" --target="$tgt" -O2 -fPIC -c src/t90.f90 -o "t90-$tgt.o" 2>&1 | head -20
  rc=$?; echo "t90 rc=$rc"; ls -la "t90-$tgt.o" 2>/dev/null && file "t90-$tgt.o" && readelf -h "t90-$tgt.o" | grep -E "Machine|Class"
  "$P/bin/flang" --target="$tgt" -O2 -fPIC -ffixed-form -c src/t77.f -o "t77-$tgt.o" 2>&1 | head -20
  ls -la "t77-$tgt.o" 2>/dev/null && readelf -h "t77-$tgt.o" | grep -E "Machine|Class"
  echo "-- undefined symbols --"
  "$P/bin/llvm-nm" -u "t90-$tgt.o" 2>/dev/null | head -20
done
echo "===== non-ohos triple control (aarch64-unknown-linux-musl) ====="
"$P/bin/flang" --target=aarch64-unknown-linux-musl -O2 -fPIC -c src/t90.f90 -o t90-musl.o 2>&1 | head -10; ls -la t90-musl.o 2>/dev/null
echo "===== -v compile command debug ====="
"$P/bin/flang" --target=aarch64-unknown-linux-ohos -O2 -fPIC -c src/t90.f90 -o /dev/null -v 2>&1 | head -30
echo "===== list lib/clang/21/lib dirs ====="
ls "$P/lib/clang/21/lib/"
echo "===== llvm-config =="
"$P/bin/llvm-config" --version --prefix --libdir 2>&1 | head -5
echo "===== source tarball size ====="
curl -sIL --max-time 30 https://github.com/llvm/llvm-project/releases/download/llvmorg-21.1.8/llvm-project-21.1.8.src.tar.xz | grep -iE '^content-length' | tail -1
echo DONE
