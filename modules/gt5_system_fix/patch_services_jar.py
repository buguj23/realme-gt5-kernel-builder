#!/usr/bin/env python3
"""Reproducible patcher for Project Infinity-X 3.12 services.jar (classes2.dex).

1. Expands ComputerEngine.isSystemWhitelistedUid(I)Z and
   PermissionManagerService.isSystemWhitelistedUid(I)Z so Android core system apps
   (MediaProvider, PhotoPicker, DocumentsUI, WallpaperPicker, IntentResolver,
   PermissionController, CameraExtensions, Gboard, OmniStyle) can resolve
   preinstalled org.lineageos.glimpse / org.lineageos.aperture / org.lineageos.*
   packages without SecurityException, while keeping GMS/WebView and all
   third-party detector apps strictly non-whitelisted.
2. Enhances FrameworkResourcesServiceNameResolver.readServiceName(I)Ljava/lang/String;
   so config_defaultWallpaperEffectsGenerationService (0x01040264) falls back to our
   offline com.gt5.wallpapereffects/.CinematicEffectsService whenever the configured
   default service (e.g. Pixel AiAi com.google.android.as) is not installed.
"""

import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

EXACT = [
    "com.android.systemui",
    "com.android.launcher3",
    "com.android.settings",
    "com.android.settings.intelligence",
    "com.android.shell",
    "com.android.documentsui",
    "com.google.android.documentsui",
    "com.android.permissioncontroller",
    "com.google.android.permissioncontroller",
    "com.android.photopicker",
    "com.google.android.photopicker",
    "com.android.externalstorage",
    "com.android.intentresolver",
    "com.android.avatarpicker",
    "com.android.cameraextensions",
    "com.google.android.apps.wallpaper",
    "com.google.android.apps.magicportrait",
    "com.google.android.apps.emojiwallpaper",
    "com.google.android.apps.customization.pixel",
    "com.google.android.inputmethod.latin",
    "com.android.dreams.phototable",
    "com.infinity.updater",
    "co.aospa.sense",
]

PREFIX = [
    "org.lineageos.",
    "org.omnirom.",
    "com.android.launcher",
    "com.android.providers.",
    "com.google.android.providers.media",
    "com.android.wallpaper.",
    "com.android.axion.",
    "com.libremobileos.",
    "org.protonaosp.",
]


def build_smali_method(get_pkgs_insn: str) -> str:
    lines = [
        ".method public final isSystemWhitelistedUid(I)Z",
        "    .locals 5",
        "",
        "    const/16 v0, 0x2710",
        "    const/4 v1, 0x1",
        "    if-ge p1, v0, :cond_0",
        "    return v1",
        "",
        "    :cond_0",
        get_pkgs_insn,
        "    move-result-object p0",
        "    const/4 p1, 0x0",
        "    if-eqz p0, :cond_3",
        "",
        "    array-length v0, p0",
        "    move v2, p1",
        "",
        "    :goto_0",
        "    if-ge v2, v0, :cond_3",
        "    aget-object v3, p0, v2",
        "    if-eqz v3, :cond_1",
    ]
    for s in EXACT:
        lines += [
            f'    const-string/jumbo v4, "{s}"',
            "    invoke-virtual {v4, v3}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z",
            "    move-result v4",
            "    if-nez v4, :cond_2",
        ]
    for s in PREFIX:
        lines += [
            f'    const-string/jumbo v4, "{s}"',
            "    invoke-virtual {v3, v4}, Ljava/lang/String;->startsWith(Ljava/lang/String;)Z",
            "    move-result v4",
            "    if-nez v4, :cond_2",
        ]
    lines += [
        "    :cond_1",
        "    add-int/lit8 v2, v2, 0x1",
        "    goto :goto_0",
        "",
        "    :cond_2",
        "    return v1",
        "",
        "    :cond_3",
        "    return p1",
        ".end method",
    ]
    return "\n".join(lines)


WALLPAPER_EFFECTS_FALLBACK_SMALI = """.method public readServiceName(I)Ljava/lang/String;
    .locals 6

    iget-object v0, p0, Lcom/android/server/infra/ServiceNameBaseResolver;->mContext:Landroid/content/Context;

    invoke-virtual {v0}, Landroid/content/Context;->getResources()Landroid/content/res/Resources;

    move-result-object v0

    iget v1, p0, Lcom/android/server/infra/FrameworkResourcesServiceNameResolver;->mStringResourceId:I

    invoke-virtual {v0, v1}, Landroid/content/res/Resources;->getString(I)Ljava/lang/String;

    move-result-object v0

    const v2, 0x1040264

    if-ne v1, v2, :cond_ret

    :try_start_0
    invoke-static {v0}, Landroid/text/TextUtils;->isEmpty(Ljava/lang/CharSequence;)Z

    move-result v2

    if-nez v2, :cond_fb

    invoke-static {v0}, Landroid/content/ComponentName;->unflattenFromString(Ljava/lang/String;)Landroid/content/ComponentName;

    move-result-object v2

    if-eqz v2, :cond_fb

    invoke-static {}, Landroid/app/AppGlobals;->getPackageManager()Landroid/content/pm/IPackageManager;

    move-result-object v3

    const-wide/16 v4, 0x0

    invoke-interface {v3, v2, v4, v5, p1}, Landroid/content/pm/IPackageManager;->getServiceInfo(Landroid/content/ComponentName;JI)Landroid/content/pm/ServiceInfo;

    move-result-object v2
    :try_end_0
    .catch Ljava/lang/Exception; {:try_start_0 .. :try_end_0} :catch_0

    if-eqz v2, :cond_fb

    return-object v0

    :catch_0
    :cond_fb
    const-string v0, "com.gt5.wallpapereffects/com.gt5.wallpapereffects.CinematicEffectsService"

    :cond_ret
    return-object v0
.end method"""


def patch_services_jar(src_jar: Path, dst_jar: Path) -> None:
    apktool = shutil.which("apktool")
    if not apktool:
        raise RuntimeError("apktool not found in PATH")

    with tempfile.TemporaryDirectory(prefix="gt5_svc_patch_") as tmp:
        tmp_path = Path(tmp)
        c2_jar = tmp_path / "c2.jar"
        smali_dir = tmp_path / "smali"
        rebuilt_jar = tmp_path / "c2_patched.jar"

        with zipfile.ZipFile(src_jar, "r") as zin:
            c2_bytes = zin.read("classes2.dex")
        with zipfile.ZipFile(c2_jar, "w", compression=zipfile.ZIP_STORED) as zc:
            zc.writestr("classes.dex", c2_bytes)

        subprocess.run([apktool, "d", "-f", "-r", "-o", str(smali_dir), str(c2_jar)], check=True)

        targets = [
            (
                smali_dir / "smali/com/android/server/pm/ComputerEngine.smali",
                "    invoke-virtual {p0, p1}, Lcom/android/server/pm/ComputerEngine;->getPackagesForUid(I)[Ljava/lang/String;",
            ),
            (
                smali_dir / "smali/com/android/server/pm/permission/PermissionManagerService.smali",
                "    iget-object p0, p0, Lcom/android/server/pm/permission/PermissionManagerService;->mContext:Landroid/content/Context;\n"
                "    invoke-virtual {p0}, Landroid/content/Context;->getPackageManager()Landroid/content/pm/PackageManager;\n"
                "    move-result-object p0\n"
                "    invoke-virtual {p0, p1}, Landroid/content/pm/PackageManager;->getPackagesForUid(I)[Ljava/lang/String;",
            ),
        ]

        pat = re.compile(r"\.method public final isSystemWhitelistedUid\(I\)Z.*?\.end method", re.S)
        for path, insn in targets:
            txt = path.read_text(encoding="utf-8")
            matches = pat.findall(txt)
            if len(matches) != 1:
                raise RuntimeError(f"{path}: expected 1 isSystemWhitelistedUid match, found {len(matches)}")
            path.write_text(pat.sub(lambda _: build_smali_method(insn), txt, count=1), encoding="utf-8")

        resolver_path = smali_dir / "smali/com/android/server/infra/FrameworkResourcesServiceNameResolver.smali"
        resolver_txt = resolver_path.read_text(encoding="utf-8")
        res_pat = re.compile(r"\.method public readServiceName\(I\)Ljava/lang/String;.*?\.end method", re.S)
        res_matches = res_pat.findall(resolver_txt)
        if len(res_matches) != 1:
            raise RuntimeError(f"{resolver_path}: expected 1 readServiceName match, found {len(res_matches)}")
        resolver_path.write_text(res_pat.sub(lambda _: WALLPAPER_EFFECTS_FALLBACK_SMALI, resolver_txt, count=1), encoding="utf-8")

        subprocess.run([apktool, "b", "-o", str(rebuilt_jar), str(smali_dir)], check=True)

        with zipfile.ZipFile(rebuilt_jar, "r") as zr:
            new_c2 = zr.read("classes.dex")

        dst_jar.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(src_jar, "r") as zin, zipfile.ZipFile(dst_jar, "w") as zout:
            for info in zin.infolist():
                if info.filename == "classes2.dex":
                    ni = zipfile.ZipInfo(info.filename, date_time=info.date_time)
                    ni.compress_type = info.compress_type
                    ni.external_attr = info.external_attr
                    zout.writestr(ni, new_c2)
                else:
                    zout.writestr(info, zin.read(info.filename))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <input services.jar> <output services.jar>", file=sys.stderr)
        sys.exit(2)
    patch_services_jar(Path(sys.argv[1]), Path(sys.argv[2]))
    print(f"Patched successfully -> {sys.argv[2]}")
