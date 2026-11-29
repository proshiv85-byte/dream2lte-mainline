#!/bin/sh
# Prepare the modem userspace on the phone (run as root on the phone):
# a small bionic chroot in /root/modem/cbdroot with Samsung's cbd (the CP
# boot daemon) and the libraries it needs, copied from the phone's own
# VENDOR and SYSTEM partitions, plus a COPY of EFS for the NV data (the real
# EFS partition is only mounted read-only, never written).
set -e
R=${R:-/root/modem/cbdroot}
part() { for d in /sys/class/block/*; do
	grep -qx "PARTNAME=$1" $d/uevent 2>/dev/null && { echo /dev/${d##*/}; return; }
done; echo "no partition $1" >&2; exit 1; }
VENDOR=$(part VENDOR); SYSTEM=$(part SYSTEM); EFS=$(part EFS); RADIO=$(part RADIO)
M=$(mktemp -d)
mkdir -p $M/v $M/s $M/e
mount -o ro $VENDOR $M/v
mount -o ro $SYSTEM $M/s
mount -o ro,noload $EFS $M/e
trap 'umount $M/v $M/s $M/e; rmdir $M/v $M/s $M/e $M' EXIT
SYS=$M/s/system; [ -d $SYS/lib64 ] || SYS=$M/s
mkdir -p $R/system/bin $R/system/lib64 $R/vendor/bin $R/proc $R/sys $R/dev $R/efs \
	$R/data/vendor/log/cbd $R/mnt/vendor
cp -f $M/v/bin/cbd $R/vendor/bin/
cp -f $SYS/bin/bootstrap/linker64 $R/system/bin/
for l in libc.so libdl.so libm.so libdl_android.so; do cp -f $SYS/lib64/bootstrap/$l $R/system/lib64/; done
for l in liblog.so libcutils.so libc++.so libbase.so; do cp -f $SYS/lib64/$l $R/system/lib64/; done
[ -f $R/efs/nv_data.bin ] || cp -a $M/e/. $R/efs/
chown -R 1001:1001 $R/data/vendor/log/cbd
ln -sfn /efs $R/mnt/vendor/efs
echo "RADIO=$RADIO" > $R/../radio.conf
echo "cbd chroot ready in $R"
