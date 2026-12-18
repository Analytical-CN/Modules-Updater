"""把工程目录打成 KernelSU 可刷入 zip。安装器取自 KernelSU 官方源码。"""
import os
import stat
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Modules-Updater-beta1001.zip")

FILES = [
    "module.prop", "action.sh", "customize.sh", "hotinstall.sh",
    "uninstall.sh", "mirrors.conf",
    "scripts/core.sh", "scripts/check.sh", "scripts/update.sh", "scripts/mirrors.sh",
    "scripts/status.sh", "scripts/options.sh",
    "webroot/index.html",
    "build/META-INF/com/google/android/update-binary",
    "build/META-INF/com/google/android/updater-script",
]

with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
    for rel in FILES:
        src = os.path.join(ROOT, rel)
        arc = rel[len("build/"):] if rel.startswith("build/") else rel
        info = zipfile.ZipInfo(arc, date_time=(2026, 12, 18, 2, 0, 0))
        mode = 0o755 if arc.endswith(".sh") or arc.endswith("update-binary") else 0o644
        info.external_attr = (stat.S_IFREG | mode) << 16
        with open(src, "rb") as fh:
            z.writestr(info, fh.read())

print(OUT)
print(os.path.getsize(OUT), "bytes")
