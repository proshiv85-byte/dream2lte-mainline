#!/system/bin/sh
# kernel request_module() helper for the mainline test boot (/proc/sys/kernel/modprobe):
# "modprobe -q -- NAME" -> insmod /metadata/mainline/modules/NAME.ko if we have it
for a in "$@"; do
	case $a in -*) continue ;; esac
	f=/metadata/mainline/modules/$a.ko
	[ -f "$f" ] && /system/bin/insmod "$f"
done
exit 0
