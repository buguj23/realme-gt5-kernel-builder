#!/usr/bin/env python3
"""
Replace __symbols__ in a compiled mainline DTB so that ALL symbols referenced
by Qualcomm ABL's stock DTBO and hypervisor runtime overlays resolve strictly
to disabled placeholder nodes inside /dtbo-placeholders (zero collision with
real mainline nodes such as /soc@0, /reserved-memory, tlmm, or spmi_bus).
"""
import argparse
import re
import subprocess
import tempfile
from pathlib import Path

REQUIRED_DTBO_SYMBOLS = [
    "APC1_pause", "BOB1", "BOB2", "CPU0", "CPU3",
    "L10B", "L11B", "L12B", "L13B", "L14B", "L15B", "L16B", "L17B",
    "L1B", "L1C", "L1D", "L1E", "L1F", "L1G", "L1K", "L1M", "L1N",
    "L2B", "L2D_LEVEL", "L2E", "L2F", "L2G", "L2K", "L2M", "L2N",
    "L3C", "L3E", "L3F", "L3G", "L3K", "L3L", "L3M", "L3N",
    "L4B", "L4K", "L4L", "L4M", "L4N",
    "L5B", "L5K", "L5L", "L5M", "L5N",
    "L6B", "L6K", "L6L", "L6M", "L6N",
    "L7B", "L7K", "L7L", "L7M", "L7N",
    "L8B", "L9B",
    "VDD_MMCX_LEVEL", "VDD_MXA_LEVEL",
    "aliases", "altmode", "apps_smmu", "arch_timer", "audio_gpr",
    "battery_charger", "cam_cc_titan_top_gdsc", "cam_cci0", "cam_cci1",
    "cam_sensor_active_rst1", "cam_sensor_active_rst2",
    "cam_sensor_active_rst3", "cam_sensor_active_rst4",
    "cam_sensor_suspend_rst1", "cam_sensor_suspend_rst2",
    "cam_sensor_suspend_rst3", "cam_sensor_suspend_rst4",
    "camcc", "cdsp_sw", "config_noc",
    "cpu3_hotplug", "cpu4_hotplug", "cpu5_hotplug", "cpu6_hotplug", "cpu7_hotplug",
    "cpu_3_4_5_pause", "cpu_6_7_pause",
    "disp_cc_mdss_core_gdsc", "disp_rsc_drv0", "dispcc", "display_fps",
    "eusb2_phy0", "firmware", "fsa4480", "gcc",
    "gcc_ufs_mem_phy_gdsc", "gcc_ufs_phy_gdsc", "gcc_usb3_phy_gdsc",
    "gem_noc", "hwfence_shbuf",
    "i2s1_sck_active", "i2s1_sck_sleep",
    "i2s1_sd0_active", "i2s1_sd0_sleep",
    "i2s1_sd1_active", "i2s1_sd1_sleep",
    "i2s1_ws_active", "i2s1_ws_sleep",
    "lpass_audio_hw_vote", "lpass_cdc", "lpass_core_hw_vote", "lpi_tlmm",
    "mc_virt", "mmss_noc", "modem_lte_dsc", "modem_nr_dsc", "modem_nr_scg_dsc",
    "msm_gpu", "pcie1",
    "pm_humu_l15", "pm_humu_l17", "pm_humu_l5", "pm_humu_l8", "pm_humu_l9",
    "pm_v6d_l1", "pm_v6e_l1", "pm_v6e_l3", "pm_v6g_l1", "pm_v6g_l3", "pm_v6g_s4",
    "qupv3_hub_i2c3", "qupv3_hub_i2c3_pins", "qupv3_hub_i2c3_scl_active",
    "qupv3_hub_i2c3_sda_active", "qupv3_hub_i2c3_sleep", "qupv3_hub_i2c5",
    "qupv3_se0_i2c", "qupv3_se10_i2c", "qupv3_se11_spi", "qupv3_se12_i2c",
    "qupv3_se4_i2c", "qupv3_se4_spi", "qupv3_se6_i2c",
    "qupv3_se7_2uart", "qupv3_se7_2uart_pins",
    "qupv3_se8_i2c", "qupv3_se8_i2c_pins", "qupv3_se8_i2c_scl_active",
    "qupv3_se8_i2c_sda_active", "qupv3_se8_i2c_sleep",
    "ramoops_mem", "reserved_memory", "rpmhcc",
    "sdc2_off", "sdc2_on", "sdhc_2", "soc", "spf_core_platform", "spmi_bus",
    "stub_codec", "tcsrcc", "tdm1_dout_active", "thermal_zones", "tlmm",
    "ucsi", "ufshc_mem", "ufsphy_mem", "usb0", "usb_qmp_dp_phy",
    "wcd938x_reset_active", "wcd938x_reset_sleep",
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input_dtb", type=Path)
    ap.add_argument("output_dtb", type=Path)
    args = ap.parse_args()

    dts = subprocess.check_output(
        ["dtc", "-I", "dtb", "-O", "dts", str(args.input_dtb)],
        stderr=subprocess.DEVNULL,
    ).decode("utf-8", errors="ignore")

    # Strip any existing __symbols__ and previous dtbo-placeholders blocks
    dts = re.sub(r"\n\t__symbols__\s*\{.*?\n\t\};", "", dts, flags=re.S)
    dts = re.sub(r"\n\tdtbo-placeholders\s*\{.*?\n\t\};", "", dts, flags=re.S)

    # Find highest existing phandle so placeholder phandles never collide
    existing_phandles = [int(x, 16) for x in re.findall(r"phandle\s*=\s*<0x([0-9a-fA-F]+)>;", dts)]
    next_ph = (max(existing_phandles) if existing_phandles else 0x1000) + 1

    # Build isolated disabled container + explicit __symbols__ mapping
    lines = ["", "/ {", "\tdtbo-placeholders {", '\t\tstatus = "disabled";']
    sym_lines = ["\t__symbols__ {"]
    for idx, sym in enumerate(REQUIRED_DTBO_SYMBOLS):
        ph_val = next_ph + idx
        lines.append(f"\t\tph_{idx} {{")
        lines.append('\t\t\tstatus = "disabled";')
        lines.append(f"\t\t\tphandle = <0x{ph_val:x}>;")
        lines.append("\t\t};")
        sym_lines.append(f'\t\t{sym} = "/dtbo-placeholders/ph_{idx}";')
    lines.append("\t};")
    sym_lines.append("\t};")
    lines.extend(sym_lines)
    lines.append("};")
    lines.append("")

    patched_dts = dts + "\n".join(lines)
    with tempfile.NamedTemporaryFile("w", suffix=".dts", delete=False) as f:
        f.write(patched_dts)
        tmp_dts = Path(f.name)

    try:
        subprocess.check_call(
            ["dtc", "-I", "dts", "-O", "dtb", "-o", str(args.output_dtb), str(tmp_dts)],
            stderr=subprocess.DEVNULL,
        )
    finally:
        tmp_dts.unlink(missing_ok=True)

    # Self-verify that every symbol resolves strictly inside /dtbo-placeholders/
    verify_dts = subprocess.check_output(
        ["dtc", "-I", "dtb", "-O", "dts", str(args.output_dtb)],
        stderr=subprocess.DEVNULL,
    ).decode("utf-8", errors="ignore")
    m = re.search(r"__symbols__\s*\{(.*?)\};", verify_dts, re.S)
    assert m, "Missing __symbols__ in output DTB!"
    pairs = re.findall(r'^\s*([A-Za-z0-9_,-]+)\s*=\s*"([^"]+)";', m.group(1), re.M)
    assert len(pairs) == len(REQUIRED_DTBO_SYMBOLS), f"Expected {len(REQUIRED_DTBO_SYMBOLS)} symbols, got {len(pairs)}"
    leaks = [(k, v) for k, v in pairs if not v.startswith("/dtbo-placeholders/")]
    assert not leaks, f"Symbols leaking to real nodes: {leaks}"
    print(f"Verified: all {len(pairs)} __symbols__ isolated in /dtbo-placeholders/")


if __name__ == "__main__":
    main()
