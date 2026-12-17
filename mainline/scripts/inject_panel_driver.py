#!/usr/bin/env python3
"""Apply RMX3820 standard Git patch series and board drivers cleanly to linux-src.

All modifications to upstream Linux kernel files live in standard unified Git
patches under mainline/patches/ and are applied strictly via `git apply --check`
and `git am` so any upstream drift fails loudly and `git log` / `git bisect`
remain intact.
"""
import glob
import os
import shutil
import subprocess
import sys

LINUX_SRC = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "linux-src")
DRIVERS_DIR = os.path.abspath(sys.argv[2] if len(sys.argv) > 2 else "mainline/drivers")
PATCHES_DIR = os.path.abspath(
    os.path.join(os.path.dirname(DRIVERS_DIR), "patches")
)

GIT_AUTHOR = [
    "-c", "user.name=RMX3820 Mainline Port",
    "-c", "user.email=buguj23@users.noreply.github.com",
]

DRIVER_MAP = {
    "panel-tianma-nt37705.c": "drivers/gpu/drm/panel/panel-tianma-nt37705.c",
    "synaptics-tcm-spi.c": "drivers/input/touchscreen/synaptics-tcm-spi.c",
    "tfa9873.c": "sound/soc/codecs/tfa9873.c",
    "rmx3820-dt-fixup.c": "drivers/soc/qcom/rmx3820-dt-fixup.c",
}


def git(*args, check=True):
    return subprocess.run(["git", "-C", LINUX_SRC, *GIT_AUTHOR, *args], check=check, text=True)


# If workflow already modified arch/arm64/boot/dts/qcom/Makefile before invoking us,
# stash tracked changes so `git am` runs against a clean upstream index.
dirty = subprocess.run(
    ["git", "-C", LINUX_SRC, "diff", "--name-only"],
    check=True, capture_output=True, text=True,
).stdout.strip()
stashed = False
if dirty:
    git("stash", "push", "-m", "pre-patch-dts-makefile")
    stashed = True

patches = sorted(glob.glob(os.path.join(PATCHES_DIR, "*.patch")))
if not patches:
    raise RuntimeError(f"No standard Git patches found in {PATCHES_DIR}")

for patch in patches:
    name = os.path.basename(patch)
    git("apply", "--check", patch)
    git("am", "--keep-cr", patch)
    print(f"Applied standard Git patch cleanly via git am: {name}")

if stashed:
    git("stash", "pop")

for src_name, rel_dst in DRIVER_MAP.items():
    src = os.path.join(DRIVERS_DIR, src_name)
    if not os.path.isfile(src):
        raise FileNotFoundError(f"Missing board driver source: {src}")
    dst = os.path.join(LINUX_SRC, rel_dst)
    shutil.copy2(src, dst)
    print(f"Copied driver: {src_name} -> {rel_dst}")

print("\n=== Applied patch commits in linux-src ===")
git("log", "--oneline", "-n", str(len(patches) + 2))
