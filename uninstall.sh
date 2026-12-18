#!/system/bin/sh
# 只清自己的运行残留，绝不碰 /data/adb/modules 下其他模块。
rm -rf /data/local/tmp/mu.[0-9]* /data/local/tmp/modules-updater.state \
    /data/local/tmp/modules-updater.result /data/local/tmp/modules-updater.lock \
    /data/local/tmp/modules_updater.* 2>/dev/null
exit 0
