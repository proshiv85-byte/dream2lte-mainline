#!/bin/sh
# Build libcamera with the dream2lte front camera support natively on the
# phone and install it over the distribution package (same version, 0.7.2).
#
#   PH="ssh root@172.16.42.1" tools/libcamera/build.sh
#
# Needs on the phone: gcc, meson, ninja, libyaml, python-yaml, python-jinja,
# python-ply, gstreamer + gst-plugins-base, libevent; and the libcamera,
# libcamera-ipa, libcamera-tools, gst-plugin-libcamera packages (installed
# first so that pacman knows the dependencies). `pacman -S libcamera
# libcamera-ipa libcamera-tools gst-plugin-libcamera` goes back to the stock
# build.
set -e
cd "$(dirname "$0")"
PH=${PH:-ssh root@172.16.42.1}
VER=v0.7.2
QCAM=${QCAM:-disabled}	# QCAM=enabled also builds the qcam viewer (needs qt6-base)
W=${WORK:-$PWD/../../out/libcamera}

if [ ! -d "$W/src" ]; then
	git clone -q --depth 1 --branch $VER https://git.libcamera.org/libcamera/libcamera.git "$W/src"
	git -C "$W/src" apply "$PWD"/0001-dream2lte-exynos8895-csis-and-s5k3h1.patch
	git -C "$W/src" apply "$PWD"/0002-dream2lte-soft-isp-contrast-autofocus.patch
	git -C "$W/src" apply "$PWD"/0003-dream2lte-soft-isp-low-light-colour.patch
	git -C "$W/src" apply "$PWD"/0004-dream2lte-soft-isp-highlight-desaturation.patch
	git -C "$W/src" apply "$PWD"/0005-dream2lte-soft-isp-steady-exposure-local-af.patch
	git -C "$W/src" apply "$PWD"/0006-dream2lte-soft-isp-awb-without-clipped-pixels.patch
fi
tar -C "$W/src" --exclude=.git -czf - . | $PH 'rm -rf /root/cam/libcamera && mkdir -p /root/cam/libcamera && tar -C /root/cam/libcamera -xzf -'
$PH "QCAM=$QCAM; "'cd /root/cam/libcamera &&
	meson setup build --prefix=/usr --buildtype=release \
		-Dpipelines=simple -Dipas=simple -Dcam=enabled -Dgstreamer=enabled \
		-Dqcam=$QCAM -Ddocumentation=disabled -Dtest=false \
		-Dlc-compliance=disabled -Dpycamera=disabled -Dv4l2=enabled >/dev/null &&
	ninja -C build &&
	meson install -C build --no-rebuild >/dev/null &&
	echo installed'
