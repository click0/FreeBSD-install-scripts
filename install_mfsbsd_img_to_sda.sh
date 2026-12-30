#!/bin/sh

# Copyright
# Vladyslav V. Prodan <github.com/click0>
# https://support.od.ua
# 2022-2026

# Writes the raw MfsBSD image over a whole disk of a running Linux.
# Meant for systems without GRUB, such as the rescue system of a hosting
# provider; where GRUB is there, install_mfsbsd_iso.sh is the safer way.
#
# source:
# https://forums.freebsd.org/threads/installing-freebsd-in-hetzner.85399/post-575112

script_dir=$(dirname "$0")

# The network detection and the download are in install_mfsbsd_iso.sh
LIB="${script_dir}/install_mfsbsd_iso.sh"
if ! grep -qs 'MFSBSD_FUNCTIONS_ONLY' "${LIB}"; then
	echo "A current install_mfsbsd_iso.sh is needed in the directory of this script:" >&2
	echo "  wget -O ${LIB} https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/install_mfsbsd_iso.sh" >&2
	exit 1
fi
MFSBSD_FUNCTIONS_ONLY=1
# shellcheck source=install_mfsbsd_iso.sh
. "${LIB}"

version_script="2.0"

URL_IMG="https://mfsbsd.vx.sk/files/images/14/amd64/mfsbsd-14.2-RELEASE-amd64.img"
DISK=""
KEEP_SETTINGS=0
ASSUME_YES=0
RAM_DIR=""

usage_img() {
	cat <<-EOF_USAGE
		Usage: $0 [-DhkSvy] [-d disk] [-m url_img -a md5_img] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD']

		Writes the raw MfsBSD image to a disk and restarts the server from it.
		EVERYTHING ON THE DISK IS LOST.

		  -a :  Md5 checksum of the image. Known for the standard images.
		  -d :  Disk to write to (sda, vda, nvme0n1, /dev/disk/by-id/...).
		        Can be left out if there is only one disk.
		  -D :  Force DHCP/SLAAC for both IPv4 and IPv6 (override auto-detection).
		  -h :  Show help
		  -H :  Set the hostname of the host. The default value is 'YOURHOSTNAME'.
		  -i :  Network interface to take the settings from. By default, the one
		        that carries the default route.
		  -I :  FreeBSD name of that interface (em0, igb0, ix0, vtnet0, ...),
		        guessed from the Linux driver by default. Needed for IPv6 and
		        for a gateway outside the subnet (/32).
		  -k :  Keep the settings that are in the image (your own image, for
		        example from mfsbsd_repack.sh). Not with -D, -H, -i, -I, -p, -S.
		  -m :  URL of the image. The default is
		        ${URL_IMG}
		  -p :  Password of root in MfsBSD. By default, it is 'mfsroot', and ssh
		        is open to everybody.
		  -S :  Force static config for both IPv4 and IPv6 (override auto-detection).
		  -v :  Show version
		  -y :  Do not ask for a confirmation

	EOF_USAGE
}

cleanup() {
	if [ -n "${RAM_DIR}" ]; then
		cd /
		umount "${RAM_DIR}" 2>/dev/null
		rmdir "${RAM_DIR}" 2>/dev/null
	fi
	return 0
}

list_disks() {
	# Print the names of the disks, one per line
	for _d in /sys/block/*; do
		_n="${_d##*/}"
		case "${_n}" in
		loop* | ram* | zram* | sr* | fd* | md* | dm-* | nbd* | zd* | mtd* | mmcblk*boot* | mmcblk*rpmb) continue ;;
		esac
		_n=$(echo "${_n}" | tr '!' '/')
		if [ -b "/dev/${_n}" ] && [ "$(cat "${_d}/size")" -gt 0 ]; then
			echo "${_n}"
		fi
	done
}

describe_disk() {
	# Print the size, the model and the mount points of disk $1
	_sys="/sys/block/$(echo "$1" | tr '/' '!')"
	_used=$(lsblk -nro MOUNTPOINT "/dev/$1" 2>/dev/null | sed '/^$/d' | tr '\n' ' ')
	_model=$(cat "${_sys}/device/model" 2>/dev/null | tr -s ' ' | sed 's/ $//')
	echo "$1, $(($(cat "${_sys}/size") / 2097152)) GB${_model:+, ${_model}}${_used:+, in use: ${_used% }}"
}

choose_disk() {
	# Set DISK to the name of the disk (without /dev/) and check it
	_disks=$(list_disks)
	if [ -z "${DISK}" ]; then
		if [ "$(echo "${_disks}" | wc -w)" -ne 1 ]; then
			echo "Choose the disk with -d. There are:" >&2
			for _n in ${_disks}; do
				echo "  $(describe_disk "${_n}")" >&2
			done
			exit 1
		fi
		DISK="${_disks}"
	fi
	case "${DISK}" in
	/*) _path="${DISK}" ;;
	*) _path="/dev/${DISK}" ;;
	esac
	# -b first: "dd of=/dev/sda" without such a disk makes a plain file
	[ -b "${_path}" ] || exit_error "There is no disk ${_path}. Nothing was changed."
	DISK=$(readlink -f "${_path}")
	DISK="${DISK#/dev/}"
	echo "${_disks}" | grep -qx "${DISK}" ||
		exit_error "${DISK} is not a whole disk. There are: $(echo "${_disks}" | tr '\n' ' '). Nothing was changed."
	SYS_DISK="/sys/block/$(echo "${DISK}" | tr '/' '!')"
	[ "$(cat "${SYS_DISK}/ro")" = "0" ] || exit_error "${DISK} is read-only. Nothing was changed."
	if [ "$(cat "${SYS_DISK}/queue/logical_block_size")" != "512" ]; then
		exit_error "${DISK} has sectors of $(cat "${SYS_DISK}/queue/logical_block_size") bytes. The MfsBSD image starts only from a disk with 512-byte sectors. Nothing was changed."
	fi
	# ZFS would go on writing to the disk
	if command -v zpool >/dev/null 2>&1 && zpool status -LP 2>/dev/null | grep -q "/dev/${DISK}"; then
		exit_error "${DISK} belongs to an imported ZFS pool. Do this from a rescue system. Nothing was changed."
	fi
}

put_settings() {
	# Write the MfsBSD settings into /boot/loader.conf inside image $1.
	# Linux cannot write to UFS, so the text is replaced in place. The file is
	# shorter than one UFS fragment (4 kB), so it is in one piece, and about
	# 1 kB of it are comments. The size stays the same: the rest is filled
	# with empty lines.
	_at=$(LC_ALL=C grep -abo 'This is the /boot/loader.conf of your image' "$1" | cut -d: -f1)
	case "${_at}" in
	'' | *[!0-9]*) return 1 ;; # not found, or found twice
	esac
	_start=$((_at / 512))
	dd if="$1" bs=512 skip="${_start}" count=8 2>/dev/null | tr -d '\000' >loader.old
	_size=$(wc -c <loader.old)
	[ "${_size}" -lt 4096 ] || return 1
	# without the comments and the settings that are replaced; the password
	# of your own image stays if there is no other one
	_drop='/^mfsbsd\./d'
	[ -n "${PASSWORD}" ] || _drop='/^mfsbsd\.rootpw/!{/^mfsbsd\./d;}'
	sed "/^[[:space:]]*#/d;/^[[:space:]]*\$/d;${_drop}" loader.old >loader.new
	emit_mfsbsd_net loader.new ""
	_new=$(wc -c <loader.new)
	[ "${_new}" -le "${_size}" ] || return 1
	{
		cat loader.new
		dd if=/dev/zero bs=1 count=$((_size - _new)) 2>/dev/null | tr '\000' '\n'
	} >loader.txt
	dd if=loader.txt of="$1" bs=512 seek="${_start}" conv=notrunc 2>/dev/null
	# read it back
	dd if="$1" bs=512 skip="${_start}" count=8 2>/dev/null | tr -d '\000' | cmp -s - loader.txt
}

image_sum() {
	# Print the md5 sum of the first IMG_BLOCKS blocks of file or disk $1
	# shellcheck disable=SC2086
	dd if="$1" bs=4096 count="${IMG_BLOCKS}" $2 2>/dev/null | md5sum | cut -d ' ' -f 1
}

writable_mounts() {
	# Print the mount points of the filesystems on disks that can be written to
	awk '$1 ~ "^/dev/" && $3 !~ "^fuse" && ("," $4 ",") ~ ",rw," { print $2 }' /proc/mounts
}

stop_writes() {
	# Nothing may write to the disk any more: neither the system that runs
	# from it nor the swap.
	trap '' HUP INT TERM PIPE # a lost ssh connection must not stop this
	swapoff -a || exit_error "The swap cannot be turned off: there is not enough free memory. Nothing was written to ${DISK}."
	sync
	echo u >/proc/sysrq-trigger # all filesystems become read-only
	_i=0
	while [ -n "$(writable_mounts)" ] && [ "${_i}" -lt 10 ]; do
		sleep 1
		_i=$((_i + 1))
	done
	# btrfs does not react to that
	for _m in $(writable_mounts); do
		_m=$(printf '%b' "${_m}")
		mount -o remount,ro "${_m}" 2>/dev/null || fsfreeze -f "${_m}" ||
			exit_error "${_m} cannot be made read-only. Nothing was written to ${DISK}. Restart the server."
	done
	sleep 2 # software RAID writes its state a moment later
}

write_and_restart() {
	# The rest runs from the memory: the shell has read this function already,
	# and dd, md5sum and cut were used a moment ago.
	set +e
	for _try in 1 2 3; do
		dd if="${IMG}" of="/dev/${DISK}" bs=1M conv=fsync 2>/dev/null
		if [ "$(image_sum "/dev/${DISK}" iflag=direct)" = "${IMG_SUM}" ]; then
			echo "Written and checked. The server restarts now, this connection will be lost."
			sleep 2
			echo b >/proc/sysrq-trigger
			sleep 60
		fi
		echo "${DISK} differs from the image (attempt ${_try} of 3)" >&2
		sleep 1
	done
	trap - EXIT
	echo "ERROR: the image could not be written to ${DISK}, the server will not start from it." >&2
	exit 1
}

while getopts "a:d:DhkSvyH:i:I:m:p:" flags; do
	case "${flags}" in
	a) ISO_HASH="${OPTARG}" ;;
	d) DISK="${OPTARG}" ;;
	D) FORCE_DHCP=1 ;;
	h)
		usage_img
		exit 0
		;;
	k) KEEP_SETTINGS=1 ;;
	S) FORCE_STATIC=1 ;;
	v)
		print_version
		exit 0
		;;
	y) ASSUME_YES=1 ;;
	H) HOSTNAME="${OPTARG}" ;;
	i)
		INTERFACE="${OPTARG}"
		INTERFACE_USER_SET=1
		;;
	I) BSD_IFACE="${OPTARG}" ;;
	m) URL_IMG="${OPTARG}" ;;
	p) PASSWORD="${OPTARG}" ;;
	*) exit_error "$(usage_img)" ;;
	esac
done
shift "$((OPTIND - 1))"
[ $# -eq 0 ] || exit_error "Unknown argument: $1. The disk is passed with -d. Nothing was changed."

if [ "${FORCE_DHCP}" = "1" ] && [ "${FORCE_STATIC}" = "1" ]; then
	exit_error "-D and -S are mutually exclusive"
fi
if [ "${KEEP_SETTINGS}" = "1" ] &&
	[ "${FORCE_DHCP}${FORCE_STATIC}${INTERFACE_USER_SET}${BSD_IFACE}${PASSWORD}${HOSTNAME}" != "000YOURHOSTNAME" ]; then
	exit_error "-k keeps the settings of the image: it cannot be used with -D, -H, -i, -I, -p or -S."
fi
case "${BSD_IFACE}" in
*[!a-z0-9]*) exit_error "Invalid FreeBSD interface name for -I: ${BSD_IFACE}" ;;
esac

# Checksums of the standard images (https://mfsbsd.vx.sk/files/images/); -a wins
FILENAME_IMG="${URL_IMG##*/}"
if [ -z "${ISO_HASH}" ]; then
	case "${FILENAME_IMG}" in
	mfsbsd-13.0-RELEASE-amd64.img) ISO_HASH=981cfb159ddfc74176a49f0ef01a80fc ;;
	mfsbsd-13.1-RELEASE-amd64.img) ISO_HASH=095875d116d6539f50a0a3a88a3fb4a1 ;;
	mfsbsd-13.2-RELEASE-amd64.img) ISO_HASH=1f7fdc2599fa0050dba1e931d75507d1 ;;
	mfsbsd-14.0-RELEASE-amd64.img) ISO_HASH=07f9585c413338bf98d575adbb4ec8a7 ;;
	mfsbsd-14.2-RELEASE-amd64.img) ISO_HASH=ec4b18a2dbbc97c882eae587659794c4 ;;
	esac
fi
[ -n "${ISO_HASH}" ] || exit_error "No checksum defined for ${FILENAME_IMG}. Use -a to provide one."
check_iso_hash

[ "$(id -u)" = "0" ] || exit_error "Run this script as root."
[ -e /proc/sysrq-trigger ] || exit_error "There is no /proc/sysrq-trigger: this looks like a container, not a server. Nothing was changed."

case "$(secure_boot_state)" in
*"SecureBoot enabled"*)
	exit_error "Secure Boot is on: the firmware will not start MfsBSD. Turn it off first. Nothing was changed."
	;;
esac

choose_disk
if [ "${KEEP_SETTINGS}" = "0" ]; then
	network_settings
fi

trap cleanup EXIT
trap 'exit 1' HUP INT TERM
ensure_wget
RAM_DIR=$(mktemp -d)
mount -t tmpfs -o size=300m tmpfs "${RAM_DIR}"
cd "${RAM_DIR}"
IMG="${RAM_DIR}/mfsbsd.img"
download_image "${URL_IMG}" "${IMG}"
echo "md5 OK"

IMG_SIZE=$(wc -c <"${IMG}")
[ $((IMG_SIZE % 4096)) -eq 0 ] && [ "${IMG_SIZE}" -gt 0 ] ||
	exit_error "${FILENAME_IMG} is not a raw disk image: its size is not a multiple of 4096 bytes. Nothing was changed."
IMG_BLOCKS=$((IMG_SIZE / 4096))
[ $((IMG_SIZE / 512)) -le "$(cat "${SYS_DISK}/size")" ] || exit_error "${DISK} is smaller than the image. Nothing was changed."

if [ "${KEEP_SETTINGS}" = "0" ]; then
	make_password_hash
	# gozfs.sh needs no hint here: started from a disk, MfsBSD knows the boot mode
	BOOT_MODE=""
	put_settings "${IMG}" ||
		exit_error "The settings could not be written into the image: its /boot/loader.conf was not found or is too short. With -k the image is used as it is. Nothing was changed."
	print_network_settings
fi
IMG_SUM=$(image_sum "${IMG}")

echo
echo "Image: ${FILENAME_IMG}"
echo "Disk:  $(describe_disk "${DISK}")"
if [ "${KEEP_SETTINGS}" = "0" ] && [ -z "${PASSWORD}" ] && ! grep -q '^mfsbsd\.rootpw' loader.new; then
	echo "WARNING: there is no -p: everybody can log in with the standard password 'mfsroot'." >&2
fi
echo
echo "ALL DATA ON ${DISK} WILL BE LOST, and the server will restart at once."
if [ "${ASSUME_YES}" = "0" ]; then
	printf 'Type the name of the disk (%s) to go on: ' "${DISK}"
	_answer=""
	read -r _answer || true
	[ "${_answer}" = "${DISK}" ] || exit_error "Not confirmed. Nothing was changed."
fi

stop_writes
write_and_restart
