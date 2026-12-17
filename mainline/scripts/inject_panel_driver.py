#!/usr/bin/env python3
"""Inject RMX3820 out-of-tree drivers (Tianma NT37705 panel, etc.) into linux-src."""
import os
import shutil
import sys

LINUX_SRC = sys.argv[1] if len(sys.argv) > 1 else "linux-src"
DRIVERS_DIR = sys.argv[2] if len(sys.argv) > 2 else "mainline/drivers"

panel_src = os.path.join(DRIVERS_DIR, "panel-tianma-nt37705.c")
if os.path.exists(panel_src):
    dst = os.path.join(LINUX_SRC, "drivers/gpu/drm/panel/panel-tianma-nt37705.c")
    shutil.copy2(panel_src, dst)

    kconfig_path = os.path.join(LINUX_SRC, "drivers/gpu/drm/panel/Kconfig")
    with open(kconfig_path, "r") as f:
        txt = f.read()
    if "DRM_PANEL_TIANMA_NT37705" not in txt:
        entry = (
            "\nconfig DRM_PANEL_TIANMA_NT37705\n"
            '\ttristate "Tianma NT37705 1240x2772 DSC CMD AMOLED DSI panel"\n'
            "\tdepends on OF\n"
            "\tdepends on DRM_MIPI_DSI\n"
            "\tdepends on BACKLIGHT_CLASS_DEVICE\n"
            "\tselect DRM_DISPLAY_DSC_HELPER\n"
            "\tselect DRM_DISPLAY_HELPER\n"
            "\thelp\n"
            "\t  Tianma NT37705 1240x2772 DSC command-mode AMOLED panel (realme GT5).\n\n"
        )
        idx = txt.rfind("endmenu")
        if idx == -1:
            raise RuntimeError("Could not find endmenu in drivers/gpu/drm/panel/Kconfig")
        txt = txt[:idx] + entry + txt[idx:]
        with open(kconfig_path, "w") as f:
            f.write(txt)

    mk_path = os.path.join(LINUX_SRC, "drivers/gpu/drm/panel/Makefile")
    with open(mk_path, "r") as f:
        mk = f.read()
    if "panel-tianma-nt37705.o" not in mk:
        with open(mk_path, "a") as f:
            f.write("\nobj-$(CONFIG_DRM_PANEL_TIANMA_NT37705) += panel-tianma-nt37705.o\n")
    print("Injected panel-tianma-nt37705.c cleanly.")

fixup_src = os.path.join(DRIVERS_DIR, "rmx3820-dt-fixup.c")
if os.path.exists(fixup_src):
    dst = os.path.join(LINUX_SRC, "drivers/soc/qcom/rmx3820-dt-fixup.c")
    shutil.copy2(fixup_src, dst)
    mk_path = os.path.join(LINUX_SRC, "drivers/soc/qcom/Makefile")
    with open(mk_path, "r") as f:
        mk = f.read()
    if "rmx3820-dt-fixup.o" not in mk:
        with open(mk_path, "a") as f:
            f.write("\nobj-y += rmx3820-dt-fixup.o\n")
    print("Injected rmx3820-dt-fixup.c cleanly.")
