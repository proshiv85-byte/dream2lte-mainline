#!/system/bin/sh
# mainline test boot, after sys.boot_completed: /data is new on every boot and the ROM ships
# Launcher3/SystemUI only verify-compiled. AOT-compile the always-visible apps, then restart
# them: ART only maps the new code when a process starts (SystemUI comes back by itself).
for p in com.android.systemui com.android.launcher3 com.android.settings com.android.inputmethod.latin; do
	cmd package compile -m speed -f "$p" >/dev/null 2>&1 &
done
wait
am force-stop com.android.launcher3
am force-stop com.android.inputmethod.latin
kill "$(pidof com.android.systemui)"
log -t mainline-postboot "apps compiled (speed) and restarted"
