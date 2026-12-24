#!/usr/bin/env python3
"""Download, verify and lay out public OpenHarmony 5.0.0 SDK (API 12) + command-line-tools.

Works on Ubuntu x86_64 (GitHub Actions ubuntu-latest or WSL). Uses parallel HTTP Range
requests with true byte-offset resume (never restarts a partially downloaded range from 0).
"""
import argparse
import hashlib
import math
import os
import shutil
import subprocess
import threading
import time
from pathlib import Path

SDK_URL = "https://mirrors.huaweicloud.com/openharmony/os/5.0.0-Release/ohos-sdk-windows_linux-public.tar.gz"
SDK_SHA256 = "f06a2a8ae38a3cf01c583557f5a4bb1e6e3626df975599aa71f4a59e9af70ecc"
SDK_SIZE = 2666450421
CLT_URL = "https://mirrors.huaweicloud.com/openharmony/compiler/hvigor/5.0.11.100/command-line-tools.tar"
CLT_SHA256 = "b37fa8aa15d19d10369497f52f9ca9a10ac1e467bf24401b010847be9ac71772"
CLT_SIZE = 317665280

COMPONENTS = ["native", "ets", "js", "toolchains", "previewer"]
VERSION_DIR = "5.0.0.71-Release"


def log(msg):
    print(msg, flush=True)


def proxy_args(use_proxy):
    proxy = os.environ.get("https_proxy") or os.environ.get("HTTPS_PROXY") or ("http://127.0.0.1:7897" if use_proxy else "")
    return ["-x", proxy] if proxy else []


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for blk in iter(lambda: f.read(32 * 1024 * 1024), b""):
            h.update(blk)
    return h.hexdigest()


def download_whole(url, expected_size, expected_sha, dest, use_proxy, label):
    if dest.exists() and dest.stat().st_size == expected_size and sha256_file(dest) == expected_sha:
        log(f"[{label}] already present and sha256 OK, skip download")
        return
    tmp = dest.with_suffix(".part")
    if tmp.exists():
        tmp.unlink()
    pargs = proxy_args(use_proxy)
    for attempt in range(5):
        t0 = time.time()
        p = subprocess.run(["curl", "-fL", *pargs, "--connect-timeout", "15", "--max-time", "900", "-o", str(tmp), url],
                           capture_output=True, text=True)
        if p.returncode == 0 and tmp.exists() and tmp.stat().st_size == expected_size:
            got = sha256_file(tmp)
            if got == expected_sha:
                tmp.rename(dest)
                log(f"[{label}] downloaded in {time.time()-t0:.0f}s, sha256 verified")
                return
        log(f"[{label}] attempt {attempt+1} failed rc={p.returncode}; retrying")
        time.sleep(5)
    raise RuntimeError(f"{label} download failed")


def download_parallel_sdk(dest, use_proxy, workers=12):
    if dest.exists() and dest.stat().st_size == SDK_SIZE and sha256_file(dest) == SDK_SHA256:
        log("SDK tar already present and sha256 OK, skip download")
        return
    tmpdir = dest.parent / (dest.name + ".chunks")
    tmpdir.mkdir(parents=True, exist_ok=True)
    chunk = math.ceil(SDK_SIZE / workers)
    specs = [(i, i * chunk, min(SDK_SIZE - 1, (i + 1) * chunk - 1)) for i in range(workers)]
    pargs = proxy_args(use_proxy)
    stop_hb = threading.Event()

    def heartbeat():
        while not stop_hb.is_set():
            total_got = 0
            for i, _, _ in specs:
                p = tmpdir / f"part_{i:02d}"
                if p.exists():
                    total_got += p.stat().st_size
            log(f"[sdk] downloaded {total_got/1048576:.0f}/{SDK_SIZE/1048576:.0f} MiB ({total_got*100/SDK_SIZE:.1f}%)")
            stop_hb.wait(20)

    def fetch(spec):
        i, start, end = spec
        pf = tmpdir / f"part_{i:02d}"
        want = end - start + 1
        cur = pf.stat().st_size if pf.exists() else 0
        if cur > want:
            pf.unlink()
            cur = 0
        stall = 0
        while cur < want:
            abs_from = start + cur
            abs_to = end
            buf = tmpdir / f"part_{i:02d}.buf"
            if buf.exists():
                buf.unlink()
            t0 = time.time()
            p = subprocess.run(
                ["curl", "-sS", *pargs, "--connect-timeout", "15", "--max-time", "240",
                 "--range", f"{abs_from}-{abs_to}", "-w", "%{http_code}", "-o", str(buf), SDK_URL],
                capture_output=True, text=True)
            code = (p.stdout or "").strip()[-3:]
            got = buf.stat().st_size if buf.exists() else 0
            if code == "200" and abs_from != start:
                # server ignored range: write into fresh part file from 0
                with open(buf, "rb") as src, open(pf, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                cur = pf.stat().st_size
                continue
            if got > want - cur:
                got = want - cur
            if got == 0:
                stall += 1
                if stall >= 8:
                    raise RuntimeError(f"chunk {i} stalled at {cur}/{want}: {p.stderr[-200:]}")
                time.sleep(4)
                continue
            stall = 0
            with open(buf, "rb") as src:
                src.seek(0)
                with open(pf, "ab") as dst:
                    remaining = got
                    while remaining > 0:
                        chunk_b = src.read(min(4 * 1024 * 1024, remaining))
                        if not chunk_b:
                            break
                        dst.write(chunk_b)
                        remaining -= len(chunk_b)
            buf.unlink(missing_ok=True)
            cur = pf.stat().st_size
        if cur != want:
            raise RuntimeError(f"chunk {i} size mismatch {cur} != {want}")

    log(f"starting {workers}-way range download of SDK ({SDK_SIZE/1048576:.0f} MiB)...")
    hb = threading.Thread(target=heartbeat, daemon=True)
    hb.start()
    t_all = time.time()
    try:
        with __import__("concurrent.futures", fromlist=["ThreadPoolExecutor"]).ThreadPoolExecutor(max_workers=workers) as ex:
            futs = [ex.submit(fetch, s) for s in specs]
            for f in futs:
                f.result()
    finally:
        stop_hb.set()
        hb.join(timeout=3)

    assembling = dest.with_suffix(".assembling")
    with open(assembling, "wb") as out:
        for i, _, _ in specs:
            pf = tmpdir / f"part_{i:02d}"
            with open(pf, "rb") as inp:
                shutil.copyfileobj(inp, out, length=16 * 1024 * 1024)
    os.replace(assembling, dest)
    got_sha = sha256_file(dest)
    if got_sha != SDK_SHA256:
        raise RuntimeError(f"SDK sha256 mismatch: {got_sha} != {SDK_SHA256}")
    log(f"SDK tar assembled and sha256 verified in {time.time()-t_all:.0f}s")
    for i, _, _ in specs:
        (tmpdir / f"part_{i:02d}").unlink(missing_ok=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default="/home/azuma/harmonyos/toolchain-ci")
    ap.add_argument("--use-proxy", action="store_true")
    ap.add_argument("--workers", type=int, default=12)
    a = ap.parse_args()

    root = Path(a.root).resolve()
    dl = root / "downloads"
    clt_dir = root / "command-line-tools"
    sdk_dir = root / "ohos-sdk"
    marker = sdk_dir / "12" / ".layout-ok"

    if not marker.exists():
        dl.mkdir(parents=True, exist_ok=True)
        clt_tar = dl / "command-line-tools.tar"
        download_whole(CLT_URL, CLT_SIZE, CLT_SHA256, clt_tar, a.use_proxy, "clt")
        clt_extract = root / "clt-extract"
        clt_extract.mkdir(parents=True, exist_ok=True)
        subprocess.run(["tar", "-xf", str(clt_tar), "-C", str(clt_extract)], check=True)
        # locate directory containing hvigor/bin/hvigorw
        found = list(clt_extract.rglob("hvigor/bin/hvigorw"))
        if not found:
            raise RuntimeError("hvigorw not found after CLT extract")
        extracted_base = found[0].parent.parent.parent
        if clt_dir.exists():
            shutil.rmtree(clt_dir)
        shutil.move(str(extracted_base), str(clt_dir))
        for s in list(clt_dir.rglob("hvigorw")) + list((clt_dir / "ohpm" / "bin").glob("ohpm")):
            if s.is_file():
                s.chmod(0o755)

        sdk_tar = dl / "ohos-sdk.tar.gz"
        download_parallel_sdk(sdk_tar, a.use_proxy, a.workers)

        pkg_dir = root / "linux-packages"
        if pkg_dir.exists():
            shutil.rmtree(pkg_dir)
        pkg_dir.mkdir(parents=True)
        members = [f"linux/{c}-linux-x64-{VERSION_DIR}.zip" for c in COMPONENTS]
        subprocess.run(["tar", "-xzf", str(sdk_tar), "-C", str(pkg_dir)] + members, check=True)

        base12 = sdk_dir / "12"
        base12.mkdir(parents=True, exist_ok=True)
        for comp in COMPONENTS:
            z = next((pkg_dir / "linux").glob(f"{comp}-linux-x64-*.zip"))
            udir = root / "unpacked" / comp
            if udir.exists():
                shutil.rmtree(udir)
            udir.mkdir(parents=True)
            subprocess.run(["unzip", "-q", "-o", str(z), "-d", str(udir)], check=True)
            inner = udir / comp
            if not (inner / "oh-uni-package.json").exists():
                inner = udir
            link = base12 / comp
            if link.exists() or link.is_symlink():
                link.unlink()
            rel_target = os.path.relpath(inner.resolve(), base12.resolve())
            link.symlink_to(rel_target, target_is_directory=True)

        nroot = (base12 / "native").resolve()
        for sub in ("llvm/bin", "build-tools", "build"):
            p = nroot / sub
            if p.exists():
                for f in p.rglob("*"):
                    if f.is_file():
                        f.chmod(f.stat().st_mode | 0o111)
        troot = (base12 / "toolchains").resolve()
        for f in troot.rglob("*"):
            if f.is_file() and (f.name in ("restool",) or "bin" in f.parts):
                f.chmod(f.stat().st_mode | 0o111)
        marker.write_text("ok\n")
        # keep zips removed later only after layout verified
    else:
        log("toolchain layout marker present, skipping setup downloads")

    log(f"OHOS_BASE_SDK_HOME={sdk_dir}")
    log(f"CLT_DIR={clt_dir}")
    log(f"HAP_SIGN_JAR={(sdk_dir/'12'/'toolchains').resolve()/'lib'/'hap-sign-tool.jar'}")


if __name__ == "__main__":
    main()
