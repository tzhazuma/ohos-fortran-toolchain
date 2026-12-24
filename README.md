# ohos-fortran-toolchain

A reproducible cross-compilation toolchain for **Fortran → OpenHarmony (`aarch64-linux-ohos`, musl)**.

It compiles Fortran 77/90/95 source with LLVM **Flang 21.1.8** (host x86_64), embeds a cross-built **flang-rt** runtime for `aarch64-linux-ohos`, links with the OpenHarmony 5.0 NDK **ld.lld / clang 15** against the OHOS musl sysroot, and was validated by cross-building **OpenBLAS 0.3.34 with LAPACK enabled** (netlib LAPACK compiled by Flang) and running a real LAPACK `DGESV` 4×4 solve on AArch64 under `qemu-user`.

Release: [`flang-ohos-musl-v1`](https://github.com/tzhazuma/ohos-fortran-toolchain/releases/tag/flang-ohos-musl-v1) — runtime bundle + probe `.so`/executables + `SHA256SUMS.txt` + full build/test summary (release notes = the CI-generated `build-summary.md`).

Verified CI runs: build+tests [run 51527446749](https://github.com/tzhazuma/ohos-fortran-toolchain/actions/runs/51527446749) (push, success, 8m0s); publish [run 51529668701](https://github.com/tzhazuma/ohos-fortran-toolchain/actions/runs/51529668701) (`workflow_dispatch`, success, created the release).

---

## TL;DR — how to compile Fortran for OpenHarmony

```bash
export OHOS_NATIVE=<ohos-sdk>/12/native            # contains llvm/bin + sysroot (OHOS 5.0.0.71, API 12)
export OHOS_FLANG=<LLVM-21.1.8-Linux-X64>/bin/flang
export OHOS_FORT_LIB=<unpacked flang-ohos-musl-v1-runtime>/lib   # libflang_rt.runtime.a + libopenblas_lapack.a

# compile + link a shared library (C-callable or plain Fortran)
scripts/ohos-fc -O2 -fPIC -shared -lopenblas -o libfoo.so foo.f90 bar.f

# compile + link a (static) executable, runnable on AArch64
scripts/ohos-fc -O2 -static -lopenblas -o foo foo.f90 bar.f

# compile only (produces .mod next to -J/-module-dir)
scripts/ohos-fc -O2 -fPIC -J moddir -I moddir -c foo.f90 -o foo.o
```

The raw commands the wrapper expands to:

```bash
# 1) Fortran → AArch64 object (Flang 21.1.8 host binary, cross target)
flang --target=aarch64-unknown-linux-ohos -O2 -fPIC -c foo.f90 -o foo.o
flang --target=aarch64-unknown-linux-ohos -O2 -fPIC -c bar.f   -o bar.o

# 2) Link with the OHOS NDK driver + sysroot, embedding Flang runtime, libc++, OpenBLAS/LAPACK
$aarch64-unknown-linux-ohos-clang++ -shared -fPIC -static-libstdc++ \
  -Wl,-z,defs -Wl,--exclude-libs,ALL -o libfoo.so foo.o bar.o \
  -Wl,--start-group libopenblas_armv8-r0.3.34.a libflang_rt.runtime.a -Wl,--end-group \
  -lm -lpthread -ldl
```

* `--target=aarch64-unknown-linux-ohos` (or `aarch64-linux-ohos`): Flang accepts the OHOS triple and emits ELF64 AArch64 objects; the driver adds `-resource-dir .../lib/clang/21` automatically so `iso_fortran_env` / `iso_c_binding` / `ieee_*` `.mod` files are found.
* Linking goes through the **OpenHarmony clang 15** driver (`aarch64-unknown-linux-ohos-clang++`), which uses `$OHOS_NATIVE/sysroot` and `ld.lld`, producing `NEEDED: libc.so` and interpreter `/lib/ld-musl-aarch64.so.1` — identical to C/C++ binaries built by the OHOS NDK.
* `-static-libstdc++` + `--exclude-libs,ALL` statically embed the flang runtime and OHOS libc++ into the `.so`, so the result only depends on OHOS `libc.so` (no `libc++_shared.so` dependency). Remove `-static-libstdc++` if you prefer the system `libc++_shared.so`.
* OHOS sysroot ships **empty `libm.a`/`libdl.a`/`libpthread.a`** — musl folds those into `libc.so`; keep `-lm -lpthread -ldl` (harmless) or drop them.

### For Octave / autoconf projects

Point autoconf at the wrapper:

```bash
export OHOS_NATIVE=... OHOS_FLANG=... OHOS_FORT_LIB=...
./configure --host=aarch64-linux-ohos --build=x86_64-linux-gnu \
  CC=$OHOS_NATIVE/llvm/bin/aarch64-unknown-linux-ohos-clang \
  CXX=$OHOS_NATIVE/llvm/bin/aarch64-unknown-linux-ohos-clang++ \
  FC=$PWD/scripts/ohos-fc F77=$PWD/scripts/ohos-fc \
  FFLAGS="-O2 -fPIC" FCFLAGS="-O2 -fPIC" LDFLAGS="-lopenblas"
```

Caveats for Octave specifically (see [Honest limitations](#honest-limitations)):

* Flang reports itself as `LLVMFlang`, not GNU Fortran. Old autoconf macros (`AC_PROG_F77`, Octave's `m4/f77*.m4`) doing `f77 -v` / `-ff2c` / `-fsecond-underscore` checks may guess wrong; supply cache variables (`ac_cv_f77_compiler_gnu=no`, `ac_cv_f77_uses_integer_type=no`, `ac_cv_f77_uses_bit_xor=no`, `ac_cv_f77_uses_logical_ops=no`, `ac_cv_f77_uses_pointers=no`) and, if needed, `FLIBS="-Wl,--start-group libopenblas_armv8-r0.3.34.a libflang_rt.runtime.a -Wl,--end-group"` or pass `-lopenblas` in `LDFLAGS`.
* Octave's Fortran sources are F77 with `-ffixed-form` implicit via `.f` suffix; `scripts/ohos-fc` forwards `.f` to Flang, which handles fixed form. Old code using `%VAL`/extensions may still fail — this has **not** been tested on the full Octave build, only on LAPACK + OpenBLAS + probe programs.
* `ohos-fc` is a convenience compile+link driver; it does not implement GCC-specific flags (`-ff2c`, `-fdefault-real-8` is forwarded, `-Wl,*`, `-L/-l`, `-static`, `-shared` supported). For configure probes that link a tiny test program, it works because the link path is complete.

---

## Phase A — survey of existing Fortran-for-OHOS/musl options

All checks were executed on GitHub Actions `ubuntu-latest` runners or locally; evidence is quoted from the CI logs of the probe workflows in this repo (`scripts/probe_candidates.sh`, `scripts/probe2_*.sh`, `scripts/probe3_flang_cross.sh`).

| Candidate | Result | Evidence |
|---|---|---|
| **Bootlin `aarch64--musl--stable-2025.08-1`** (GCC 14.3.0, musl 1.2.5, 81,430,896 B, sha256 `defba831ffa1175236f137069333e21ed46d4d19feb5080a90cf248b6fc2cb08`) | ❌ **No gfortran**. Tarball `bin/` has only C/C++ drivers; `buildroot.config` contains `BR2_TOOLCHAIN_BUILDROOT_CXX=y` and no `FORTRAN` option; no `libgfortran`/`f951`/`.mod`. | `probe_candidates.sh` log; local extraction of the tarball in WSL confirmed `aarch64-buildroot-linux-musl-gcc-14.3.0` + `libexec/gcc/.../cc1,cc1plus` only. Bootlin's 2020.08 blog announcement said Fortran was enabled, but current releases no longer ship it. |
| **Bootlin 2024.05-1** (73,504,096 B, sha256 `f847da1195325525f3f07eef045ef40c6b48464a37e0f7fea77360dfe0bc1aa1`) and **2026.08-1** (88,417,988 B, sha256 `b388c480a48e8e9f9b99e3d14e69219c4d61e5a2424a82faecb88a015b781a60`) | ❌ No gfortran in either. | `probe_candidates.sh` log: `gfortran binaries:` / `libgfortran:` empty. Older releases (`2021.11`, `2022.08`, `2023.08`, `2023.11`, `2024.02`) return HTTP 404 from `toolchains.bootlin.com`. |
| **musl.cc `aarch64-linux-musl-cross.tgz`** (108,096,828 B) | ❌ Unusable from GitHub Actions: DNS resolves to `216.82.192.11` (and IPv6 `2602:fcdb:0:2::1:11`); TCP connect to port 443 times out after 15 s on Azure-hosted runners (`curl: (28) Connection timed out`, code 000; also tried `-4`). It is reachable via the local WSL proxy (HTTP 200), so its contents could not be inspected in CI and it is not reproducible in CI. `musl.cc` publishes no checksums either. | `probe2_muslcc.sh` log. |
| **OpenHarmony `third_party_llvm-project` (Gitee / GitHub mirror)** | ❌ The OHOS 5.0 NDK is built from this LLVM 15.0.4 fork; `native/llvm/bin` has `clang`, `lld`, `llvm-*` but **no `flang`/`gfortran`**, and the sysroot has no Fortran runtime. The fork tracks upstream LLVM 15, which had no production Flang runtime for foreign targets. | Local listing of `$OHOS_NATIVE/llvm/bin`, sysroot and GitHub/Gitee repo. |
| **LLVM official prebuilt `LLVM-21.1.8-Linux-X64.tar.xz`** (2,019,005,384 B, sha256 `b3b7f2801d15d50736acea3c73982994d025b01c2f035b91ae3b49d1b575732b`) | ✅ **Host compiler works.** Ships `bin/flang` (and `flang-new`, `bbc`), `lib/libFortran*.a`, `lib/libflang*.a`, module files in `include/flang/*.mod` (`iso_fortran_env`, `iso_c_binding`, `ieee_*`), and `lib/clang/21/include/ISO_Fortran_binding.h`. Only x86_64 runtime present: `lib/clang/21/lib/x86_64-unknown-linux-gnu/libflang_rt.runtime.a`. `flang --target=aarch64-unknown-linux-ohos -c foo.f90` produces ELF64 AArch64 objects (F77 + F90 modules) with `_FortranA*` runtime references. | `probe2_llvm.sh`, `probe3_flang_cross.sh` logs. |
| **apt `flang-17..22` on ubuntu-26.04 runners** | Available in the image's apt sources but version drifting; not used — the pinned upstream tarball with known sha256 is used instead. | `probe2_muslcc.sh` log (`apt-cache search '^flang'`). |

**Decision:** use the official **LLVM/Flang 21.1.8 prebuilt** as the host cross compiler, and build the missing **`flang-rt` runtime** (`libflang_rt.runtime.a`) for `aarch64-linux-ohos` from the matching `llvm-project-21.1.8.src.tar.xz` with the OpenHarmony 5.0 NDK clang 15 + OHOS libc++. This is a fully upstream, pinned, reproducible path with no gfortran dependency.

---

## Phase B — what the CI pipeline does

Workflow: [`.github/workflows/build-fortran.yml`](.github/workflows/build-fortran.yml) (`workflow_dispatch` + push). Stages are implemented in [`scripts/ci_build.sh`](scripts/ci_build.sh):

1. **`sdk`** — runs [`scripts/setup_ohos_toolchain.py`](scripts/setup_ohos_toolchain.py) (copied from `harmonyos-ports`): downloads the public OpenHarmony 5.0.0 SDK + command-line-tools from the HuaweiCloud mirror with sha256 verification, assembles `$RUNNER_TEMP/ohos/ohos-sdk/12/native`. Non-native components are trimmed to keep the `actions/cache` entry small (~2.8 GB); cached under key `ohos-sdk-5.0.0.71-native-v1`.
2. **`llvm`** — downloads `LLVM-21.1.8-Linux-X64.tar.xz` (sha256 verified, full extraction so `LLVMExports.cmake` target checks pass) and `llvm-project-21.1.8.src.tar.xz` (sha256 `4633a23617fa31a3ea51242586ea7fb1da7140e426bd62fc164261fe036aa142`), extracts only the `runtimes/`, `flang-rt/`, `flang/{include,lib,module,cmake}`, `llvm/cmake`, `cmake/`, `third-party/` parts needed by the runtime build.
3. **`flangrt`** — standalone LLVM runtimes build of `flang-rt` for `aarch64-linux-ohos`:
   ```bash
   cmake -G Ninja -S llvm-project-21.1.8.src/runtimes -B flang-rt-build \
     -DLLVM_ENABLE_RUNTIMES=flang-rt -DLLVM_BINARY_DIR=$LLVM_DIR \
     -DLLVM_CONFIG_PATH=$LLVM_DIR/bin/llvm-config \
     -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
     -DCMAKE_C_COMPILER=$OHOS_CC -DCMAKE_CXX_COMPILER=$OHOS_CXX \
     -DCMAKE_Fortran_COMPILER=$FLANG \
     -DCMAKE_C_COMPILER_TARGET=aarch64-linux-ohos \
     -DCMAKE_CXX_COMPILER_TARGET=aarch64-linux-ohos \
     -DCMAKE_Fortran_COMPILER_TARGET=aarch64-linux-ohos \
     -DCMAKE_C_FLAGS="-fPIC -O2" -DCMAKE_CXX_FLAGS="-fPIC -O2" -DCMAKE_Fortran_FLAGS="-fPIC -O2" \
     -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY -DFOUND_LIBM=TRUE \
     -DCMAKE_EXE_LINKER_FLAGS="-L$WORK/overlay/lib" \
     -DFLANG_RT_ENABLE_STATIC=ON -DFLANG_RT_ENABLE_SHARED=OFF -DFLANG_RT_INCLUDE_TESTS=OFF
   cmake --build flang-rt-build -j$(nproc)
   ```
   * The runtime is C++ (FortranRuntime, Decimal, I/O, allocate/stop/command, etc.) plus one Fortran module (`iso_fortran_env_impl.f90`) compiled by the host Flang with `--target=aarch64-linux-ohos`.
   * `$WORK/overlay/lib/libm.so` is a symlink to the OHOS sysroot `libc.so` because OHOS ships an **empty `libm.a`**; this lets CMake's `check_library_exists(m sinl)` probe succeed without modifying the SDK. `-DFOUND_LIBM=TRUE` pre-seeds the same cache entry.
   * Output: `flang-rt-build/flang-rt/lib/libflang_rt.runtime.a` (AArch64, verified member `binary-to-decimal.cpp.o` is ELF64 AArch64; no separate `libflang_rt.quadmath.a` is produced).
4. **`openblas`** — OpenBLAS **0.3.34** (tarball sha256 `cd7e129868320cc2d033afa920e31202dfe0b8066a5b66661900ccc0f197dfed`):
   ```bash
   CC=$OHOS_CC FC=$WORK/bin/flang-ohos AR=$OHOS_LLVM/llvm-ar RANLIB=$OHOS_LLVM/llvm-ranlib \
   make -j$(nproc) CROSS=1 TARGET=ARMV8 NO_FORTRAN=0 USE_THREAD=0 NO_SHARED=1 libs
   ```
   `flang-ohos` is a tiny wrapper (`exec flang --target=aarch64-unknown-linux-ohos "$@"`). OpenBLAS's `f_check` detects `flang` ≥ 17 as `FLANGNEW`, compiles all of netlib LAPACK with Flang, and produces `libopenblas_armv8-r0.3.34.a` (1,953 members incl. `dgesv.o`, `dgetrf.o`, `dgetrs.o`, 4.4 MB). The archive is **static only** (`NO_SHARED=1`) and single-threaded (`USE_THREAD=0`).
5. **`tests`** — compiles and links the verification programs (see below), runs the static AArch64 executable under **qemu-user** (`qemu-aarch64`, installed via `qemu-user`; fallback static QEMU from `multiarch/qemu-user-static`), audits **every undefined symbol** of the resulting `.so` and dynamic executable against the OHOS sysroot `libc.so` (`scripts/check_symbols.py`), and exercises the user-facing `scripts/ohos-fc` wrapper end-to-end.
6. **`package`** — bundles runtime archives, wrapper, tests and logs into `flang-ohos-musl-v1-runtime.tar.zst`, writes `SHA256SUMS.txt` and `build-summary.md`, uploads artifacts, and (on `workflow_dispatch` with `publish=true`) creates/updates the GitHub Release `flang-ohos-musl-v1`.

### Verification tests (`tests/`)

| File | Content |
|---|---|
| `tests/f77_lapack.f` | Fixed-form **Fortran 77** subroutine `SOLVE_SYSTEM` calling LAPACK **`DGESV`** (from the cross-compiled OpenBLAS). |
| `tests/f90_module.f90` | **Fortran 90/95/2008** modules (`ohos_probe_mod`, `probe_api`) with `matmul`, `sum`, `maxval/minval`, `reshape`, `transpose`, `acos`, `bind(C)` C-interoperable entry points `probe_solve` / `probe_f90_features`. Produces `ohos_probe_mod.mod`, `probe_api.mod`. |
| `tests/fortran_main.f90` | Fortran main program solving a 4×4 non-symmetric system with known solution `(1, 2, -1, 0.5)`, checking `info == 0`, residual `< 1e-10`, and the module features value; prints `PROBE_OK`. |
| `tests/c_main.c` | C driver calling the Fortran `.so` API from C. |

Artifacts built (all **ELF64, AArch64**):

| Artifact | Type | NEEDED | Notes |
|---|---|---|---|
| `libfortran_lapack_probe.so` | DYN shared object | `libc.so` only | Static libc++ + static flang-rt + OpenBLAS LAPACK embedded; `-Wl,-z,defs` link (no unresolved symbols at link time). Dynamically exports `probe_solve` and `probe_f90_features` (plus module symbols `_QMohos_probe_modPcheck_pi`, `_QMohos_probe_modPresidual_norm2`). The LAPACK entry point `dgesv_` is linked in from `libopenblas_lapack.a` as a **local/hidden** symbol (`t`, 316 B) because of `-Wl,--exclude-libs,ALL`; it is present and called by `probe_solve`, not exported for external `-ldgesv`. |
| `fortran_lapack_probe_static` | EXEC static | — | Fully static; **executed under qemu-user on the AArch64 instruction set**. |
| `fortran_lapack_probe_dyn` | PIE executable | `libfortran_lapack_probe.so`, `libc.so` | Interpreter `/lib/ld-musl-aarch64.so.1`, RUNPATH `$ORIGIN` (same as OHOS NDK C binaries). |
| `fortran_lapack_probe_dyn_fortran` | PIE executable | `libfortran_lapack_probe.so`, `libc.so` | Same, with a Fortran main program. |

### Actual runtime output (qemu-user, AArch64)

```
dgesv info = 0
residual norm =   4.4409E-16
solution =  1.0000  2.0000 -1.0000  0.5000
f90 features =    34.0000
PROBE_OK
```

### Undefined-symbol audit against OHOS sysroot

`libfortran_lapack_probe.so` has 22 distinct undefined dynamic symbols: **19 resolve in the OHOS sysroot `libc.so`** (`malloc`, `free`, `memcpy`, `snprintf`, `pthread_*`, `dlopen`, `dl_iterate_phdr`, `__cxa_atexit`, `__errno_location`, `sinl`/`acosl`…, all present), **3 are weak** (`__at_fini`, `__deregister_frame_info`, `__register_frame_info`, emitted by static libunwind/libc++abi; allowed to be unresolved per ELF semantics), and **0 are missing**, with **0 glibc-only symbols** (`__isoc99_*`, `__libc_*`, `_dl_*`).

`fortran_lapack_probe_dyn` has 9 distinct undefined symbols: **6 resolve** in OHOS `libc.so` + its `libfortran_lapack_probe.so` dependency (`probe_solve`, `probe_f90_features`, `printf`, `__libc_start_main`, …), the same **3 weak** symbols are unresolved, **0 missing**.

Both audits were re-run locally against the local OHOS 5.0 NDK sysroot `libc.so` after downloading the published release assets: `AUDIT OK` for both. Full JSON is in the release `build-summary.md` and in `logs/audit_so.log` / `logs/audit_dyn.log` inside the runtime bundle. The static executable has **0 non-weak undefined symbols** (6 weak + linker-defined `_DYNAMIC`).

---

## Honest limitations

* **Not executed on a real OpenHarmony device.** Runtime correctness was demonstrated on the AArch64 instruction set via `qemu-user` using a **static** binary. The dynamically linked OHOS binaries (`libfortran_lapack_probe.so`, `fortran_lapack_probe_dyn`) were verified structurally (`readelf`, NEEDED = `libc.so`, interpreter `/lib/ld-musl-aarch64.so.1`, symbol audit against OHOS sysroot `libc.so`), not loaded on OHOS.
* **3 weak unresolved symbols** remain in the `.so` (`__at_fini`, `__deregister_frame_info`, `__register_frame_info`). They are weak references from the static C++ unwinder and are not exported by OHOS musl `libc.so`; the dynamic loader resolves them to 0 and code paths guard for that. This is standard behaviour for static libc++/libgcc_eh on musl.
* **`real(16)` / quad-precision math library is not produced.** flang-rt's `libflang_rt.quadmath.a` is only built when `quadmath.h` (libquadmath) is available; OHOS sysroot has none. Basic `real(16)` arithmetic works (compiler-rt soft-float helpers from OHOS `libclang_rt.builtins.a`), but transcendental `real(16)` intrinsics were not tested. `double precision` (real64) math uses OHOS libc's `sinl`/`acosl` (long double) or double functions as compiled by flang-rt.
* **OpenBLAS configuration**: `ARMV8` generic kernels, `USE_THREAD=0` (single-threaded), static archive only, **ILP64 off** (LP64, standard 32-bit integer LAPACK interface), no LAPACKE/CBLAS interface specifically built (the archive includes the usual symbols; only Fortran-LAPACK/BLAS was exercised).
* **Octave itself was not built** with this toolchain. The wrapper and flags are designed for `FC`/`F77` consumption but Octave's autoconf macros have not been run; Flang is not GCC and some GCC-specific probe assumptions may need cache overrides (see above).
* **Host Flang 21.1.8 vs OHOS NDK clang 15**: Fortran code is compiled by Flang 21, C/C++ runtime by OHOS clang 15; they interoperate through the standard AAPCS64 C ABI and the flang-rt runtime compiled with OHOS clang 15 headers. Object compatibility was verified by linking and executing.
* **Bootlin / musl.cc** prebuilt gfortran options: Bootlin current releases do not ship gfortran (verified by listing); musl.cc is not reachable from GitHub Actions runners (verified TCP timeout). If musl.cc is reachable from your network, its `aarch64-linux-musl-cross` tarball may contain gfortran, but it was not validated here.
* **The release bundle does not contain the 2 GB host LLVM tree** — download `LLVM-21.1.8-Linux-X64.tar.xz` (URL + sha256 above) and the OHOS SDK; the bundle contains the cross-specific pieces (`libflang_rt.runtime.a`, OpenBLAS+LAPACK archive, `ohos-fc` wrapper, probe binaries, logs).

---

## Pinned inputs (versions / URLs / sha256)

| Component | Version | URL | sha256 |
|---|---|---|---|
| LLVM/Flang prebuilt (host x86_64) | 21.1.8 | `https://github.com/llvm/llvm-project/releases/download/llvmorg-21.1.8/LLVM-21.1.8-Linux-X64.tar.xz` | `b3b7f2801d15d50736acea3c73982994d025b01c2f035b91ae3b49d1b575732b` |
| llvm-project sources | 21.1.8 | `https://github.com/llvm/llvm-project/releases/download/llvmorg-21.1.8/llvm-project-21.1.8.src.tar.xz` | `4633a23617fa31a3ea51242586ea7fb1da7140e426bd62fc164261fe036aa142` |
| OpenBLAS | 0.3.34 | `https://github.com/OpenMathLib/OpenBLAS/archive/refs/tags/v0.3.34.tar.gz` | `cd7e129868320cc2d033afa920e31202dfe0b8066a5b66661900ccc0f197dfed` |
| OpenHarmony SDK tar | 5.0.0 Release | `https://mirrors.huaweicloud.com/openharmony/os/5.0.0-Release/ohos-sdk-windows_linux-public.tar.gz` | `f06a2a8ae38a3cf01c583557f5a4bb1e6e3626df975599aa71f4a59e9af70ecc` |
| OHOS command-line-tools | 5.0.11.100 | `https://mirrors.huaweicloud.com/openharmony/compiler/hvigor/5.0.11.100/command-line-tools.tar` | `b37fa8aa15d19d10369497f52f9ca9a10ac1e467bf24401b010847be9ac71772` |
| OHOS NDK | 5.0.0.71-Release (API 12) | inside SDK tar (`native-linux-x64-*.zip`) | LLVM/Clang 15.0.4 (`aarch64-unknown-linux-ohos-clang`), ld.lld 15.0.4, musl sysroot |

## Release assets

Release: <https://github.com/tzhazuma/ohos-fortran-toolchain/releases/tag/flang-ohos-musl-v1>

| Asset | Size (bytes) | sha256 |
|---|---:|---|
| `flang-ohos-musl-v1-runtime.tar.zst` | 2,784,797 | `47a36a107f8d83a82041ad0ef3792c347a5695c5d49327b9dc9621d76de72635` |
| `libfortran_lapack_probe.so` | 59,600 | `76c85497c433c5a5dd58f876037dfec786043296d9b6be04a585317a64ef80a0` |
| `fortran_lapack_probe_static` | 2,170,752 | `f96a7b8e506cebd77dfd16b85f86eaba17b4ba73a8ae77e4d1a6c5e6cc14e812` |
| `fortran_lapack_probe_dyn` | 14,632 | `eb1ad4a0dd618a1af2242d20b36bf28fe5a61a2210eac0a7c1bf020619d2033a` |
| `SHA256SUMS.txt` | 385 | `39296d88d5f6c907f714fc404d0d0d4effbb7ebd42c88f8ff35e4c00af7d3cee` |

Sizes above are the GitHub Release asset sizes; sha256 values match `SHA256SUMS.txt` and the GitHub API asset digests. The `.tar.zst` bundles:

* `bin/ohos-fc`, `bin/ohos-fc-wrapper` (sets `OHOS_FORT_LIB=../lib`), `bin/check_symbols.py`, `bin/build-test-with-wrapper.sh`
* `lib/libflang_rt.runtime.a` (21,536,560 B, cross-built flang-rt runtime)
* `lib/libopenblas_lapack.a` (4,453,660 B; OpenBLAS 0.3.34 ARMV8 with LAPACK)
* `lib/libc.so.ohos-stub` (copy of the OHOS sysroot `libc.so` linker stub, for offline symbol audits)
* `include/ISO_Fortran_binding.h`, `tests/` (sources + built binaries), `logs/` (`qemu_static_run.log`, `audit_so.log`, `audit_dyn.log`, `flangrt-build.log`, `openblas-make.log`)

Note: the `.tar.zst` is not bit-reproducible across CI runs (it embeds build logs with timestamps and the run id); the sha256 above is for the published release asset and is what its `SHA256SUMS.txt` lists. The prebuilt binaries (`.so`, executables) are deterministic.

`fortran_lapack_probe_dyn` is an OHOS-style PIE executable (NEEDED `libfortran_lapack_probe.so` + `libc.so`, interpreter `/lib/ld-musl-aarch64.so.1`, RUNPATH `$ORIGIN`), verified structurally + symbol audit; `fortran_lapack_probe_static` is the fully static build actually executed under qemu-user (release notes contain the exact `readelf`, audit JSON, wrapper self-test, and qemu output).

## Repository layout

```
.github/workflows/build-fortran.yml   main reproducible pipeline (dispatch + push)
scripts/setup_ohos_toolchain.py       OHOS SDK downloader with sha256 verification (from harmonyos-ports)
scripts/ci_build.sh                   stage driver: sdk | llvm | flangrt | openblas | tests | package
scripts/common.sh                     pinned versions, paths, sha256
scripts/ohos-fc                       Fortran/mixed C++ compile+link wrapper for aarch64-linux-ohos
scripts/build-test-with-wrapper.sh    end-to-end test of scripts/ohos-fc
scripts/check_symbols.py              undefined-symbol audit against OHOS sysroot libs
scripts/probe*.sh                     Phase A research scripts (Bootlin/musl.cc/LLVM/flang probes)
tests/                                Fortran 77 + Fortran 90 + C verification sources
```
