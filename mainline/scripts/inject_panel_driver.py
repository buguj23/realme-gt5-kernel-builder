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

ts_src = os.path.join(DRIVERS_DIR, "synaptics-tcm-spi.c")
if os.path.exists(ts_src):
    dst = os.path.join(LINUX_SRC, "drivers/input/touchscreen/synaptics-tcm-spi.c")
    shutil.copy2(ts_src, dst)
    kconfig_path = os.path.join(LINUX_SRC, "drivers/input/touchscreen/Kconfig")
    with open(kconfig_path, "r") as f:
        txt = f.read()
    if "TOUCHSCREEN_SYNAPTICS_TCM_SPI" not in txt:
        entry = (
            "\nconfig TOUCHSCREEN_SYNAPTICS_TCM_SPI\n"
            '\ttristate "Synaptics S3910 TouchComm v1 SPI touchscreen"\n'
            "\tdepends on SPI_MASTER\n"
            "\thelp\n"
            "\t  Synaptics S3910 TouchComm v1 SPI touchscreen driver (realme GT5).\n\n"
        )
        idx = txt.rfind("endif")
        if idx == -1:
            raise RuntimeError("Could not find endif in drivers/input/touchscreen/Kconfig")
        txt = txt[:idx] + entry + txt[idx:]
        with open(kconfig_path, "w") as f:
            f.write(txt)
    mk_path = os.path.join(LINUX_SRC, "drivers/input/touchscreen/Makefile")
    with open(mk_path, "r") as f:
        mk = f.read()
    if "synaptics-tcm-spi.o" not in mk:
        with open(mk_path, "a") as f:
            f.write("\nobj-$(CONFIG_TOUCHSCREEN_SYNAPTICS_TCM_SPI) += synaptics-tcm-spi.o\n")
    print("Injected synaptics-tcm-spi.c cleanly.")

# Fix Linux v6.18.0 upstream NULL deref in a7xx_patch_pwrup_reglist() for Adreno 740 (ifpc_reglist == NULL)
a6xx_path = os.path.join(LINUX_SRC, "drivers/gpu/drm/msm/adreno/a6xx_gpu.c")
if os.path.exists(a6xx_path):
    with open(a6xx_path, "r") as f:
        src = f.read()
    old = """\treglist = adreno_gpu->info->a6xx->ifpc_reglist;
\tlock->ifpc_list_len = reglist->count;

\t/*
\t * For each entry in each of the lists, write the offset and the current
\t * register value into the GPU buffer
\t */
\tfor (i = 0; i < reglist->count; i++) {
\t\t*dest++ = reglist->regs[i];
\t\t*dest++ = gpu_read(gpu, reglist->regs[i]);
\t}"""
    new = """\treglist = adreno_gpu->info->a6xx->ifpc_reglist;
\tif (reglist) {
\t\tlock->ifpc_list_len = reglist->count;

\t\t/*
\t\t * For each entry in each of the lists, write the offset and the current
\t\t * register value into the GPU buffer
\t\t */
\t\tfor (i = 0; i < reglist->count; i++) {
\t\t\t*dest++ = reglist->regs[i];
\t\t\t*dest++ = gpu_read(gpu, reglist->regs[i]);
\t\t}
\t} else {
\t\tlock->ifpc_list_len = 0;
\t}"""
    if old in src:
        src = src.replace(old, new, 1)
        with open(a6xx_path, "w") as f:
            f.write(src)
        print("Patched a6xx_gpu.c: guarded NULL ifpc_reglist on Adreno 740.")
    elif "if (reglist) {" in src:
        print("a6xx_gpu.c already patched.")
    else:
        raise RuntimeError("Could not locate ifpc_reglist block in a6xx_gpu.c")

# Support DSC 1.1 SCR v1 (DRM_DSC_1_2_444) + panel-specified first_line_bpg_offset (e.g. 15 on NT37705)
dsi_host_path = os.path.join(LINUX_SRC, "drivers/gpu/drm/msm/dsi/dsi_host.c")
if os.path.exists(dsi_host_path):
    with open(dsi_host_path, "r") as f:
        src = f.read()
    old_dsc = """\t/* DPU supports only pre-SCR panels */
\tret = drm_dsc_setup_rc_params(dsc, DRM_DSC_1_1_PRE_SCR);
\tif (ret) {
\t\tDRM_DEV_ERROR(&msm_host->pdev->dev, "could not find DSC RC parameters\\n");
\t\treturn ret;
\t}"""
    new_dsc = """\t/* Preserve panel-provided first_line_bpg_offset & use SCR v1 (1.2_444) RC table when requested */
\t{
\t\tu8 saved_fl_bpg = dsc->first_line_bpg_offset;
\t\tret = drm_dsc_setup_rc_params(dsc, saved_fl_bpg ? DRM_DSC_1_2_444 : DRM_DSC_1_1_PRE_SCR);
\t\tif (ret) {
\t\t\tDRM_DEV_ERROR(&msm_host->pdev->dev, "could not find DSC RC parameters\\n");
\t\t\treturn ret;
\t\t}
\t\tif (saved_fl_bpg)
\t\t\tdsc->first_line_bpg_offset = saved_fl_bpg;
\t}"""
    if old_dsc in src:
        src = src.replace(old_dsc, new_dsc, 1)
        with open(dsi_host_path, "w") as f:
            f.write(src)
        print("Patched dsi_host.c: support DSC SCR v1 (1_2_444) + panel first_line_bpg_offset.")
    elif "saved_fl_bpg" in src:
        print("dsi_host.c already patched.")
    else:
        raise RuntimeError("Could not locate drm_dsc_setup_rc_params block in dsi_host.c")

# Support panel-specified dsc_slice_per_pkt (e.g. slice_per_pkt = 2 on NT37705)
mipi_dsi_h = os.path.join(LINUX_SRC, "include/drm/drm_mipi_dsi.h")
if os.path.exists(mipi_dsi_h):
    with open(mipi_dsi_h, "r") as f:
        hdr = f.read()
    old_h = "\tstruct drm_dsc_config *dsc;\n};"
    new_h = "\tstruct drm_dsc_config *dsc;\n\tu32 dsc_slice_per_pkt;\n};"
    if old_h in hdr:
        hdr = hdr.replace(old_h, new_h, 1)
        with open(mipi_dsi_h, "w") as f:
            f.write(hdr)
        print("Patched drm_mipi_dsi.h: added dsc_slice_per_pkt.")
    elif "dsc_slice_per_pkt" in hdr:
        print("drm_mipi_dsi.h already patched.")
    else:
        raise RuntimeError("Could not locate struct mipi_dsi_device dsc field in drm_mipi_dsi.h")

if os.path.exists(dsi_host_path):
    with open(dsi_host_path, "r") as f:
        src = f.read()
    if "dsc_slice_per_pkt" not in src:
        replacements = [
            (
                "\tstruct drm_display_mode *mode;\n\tstruct drm_dsc_config *dsc;\n",
                "\tstruct drm_display_mode *mode;\n\tstruct drm_dsc_config *dsc;\n\tu32 dsc_slice_per_pkt;\n",
            ),
            (
                "\tif (dsi->dsc)\n\t\tmsm_host->dsc = dsi->dsc;\n",
                "\tif (dsi->dsc) {\n\t\tmsm_host->dsc = dsi->dsc;\n\t\tmsm_host->dsc_slice_per_pkt = dsi->dsc_slice_per_pkt ? : 1;\n\t}\n",
            ),
            (
                "\tbytes_per_pkt = dsc->slice_chunk_size; /* * slice_per_pkt; */\n",
                "\tbytes_per_pkt = dsc->slice_chunk_size * (msm_host->dsc_slice_per_pkt ? : 1);\n",
            ),
            (
                "\tpkt_per_line = slice_per_intf;\n",
                "\tpkt_per_line = slice_per_intf / (msm_host->dsc_slice_per_pkt ? : 1);\n",
            ),
            (
                "\t\t\twc = msm_host->dsc->slice_chunk_size + 1;\n",
                "\t\t\twc = msm_host->dsc->slice_chunk_size * (msm_host->dsc_slice_per_pkt ? : 1) + 1;\n",
            ),
        ]
        for old_s, new_s in replacements:
            if old_s not in src:
                raise RuntimeError(f"Could not locate slice_per_pkt target in dsi_host.c: {old_s!r}")
            src = src.replace(old_s, new_s, 1)
        with open(dsi_host_path, "w") as f:
            f.write(src)
        print("Patched dsi_host.c: wired dsc_slice_per_pkt for CMD/VID DSC packetization.")
    else:
        print("dsi_host.c dsc_slice_per_pkt already patched.")

# Inject NXP TFA9873 stereo speaker amp codec driver
tfa_src = os.path.join(DRIVERS_DIR, "tfa9873.c")
if os.path.exists(tfa_src):
    dst = os.path.join(LINUX_SRC, "sound/soc/codecs/tfa9873.c")
    shutil.copy2(tfa_src, dst)
    kconfig_path = os.path.join(LINUX_SRC, "sound/soc/codecs/Kconfig")
    with open(kconfig_path, "r") as f:
        txt = f.read()
    if "SND_SOC_TFA9873" not in txt:
        entry = (
            "\nconfig SND_SOC_TFA9873\n"
            '\ttristate "NXP Semiconductors TFA9873 Smart Amplifier"\n'
            "\tdepends on I2C\n"
            "\tselect REGMAP_I2C\n"
            "\thelp\n"
            "\t  NXP TFA9873 non-DSP I2S/TDM smart speaker amplifier driver (realme GT5).\n\n"
        )
        idx = txt.rfind("endmenu")
        if idx == -1:
            raise RuntimeError("Could not find endmenu in sound/soc/codecs/Kconfig")
        txt = txt[:idx] + entry + txt[idx:]
        with open(kconfig_path, "w") as f:
            f.write(txt)
    mk_path = os.path.join(LINUX_SRC, "sound/soc/codecs/Makefile")
    with open(mk_path, "r") as f:
        mk = f.read()
    if "snd-soc-tfa9873" not in mk:
        with open(mk_path, "a") as f:
            f.write("\nsnd-soc-tfa9873-y := tfa9873.o\nobj-$(CONFIG_SND_SOC_TFA9873) += snd-soc-tfa9873.o\n")
    print("Injected tfa9873.c cleanly.")
