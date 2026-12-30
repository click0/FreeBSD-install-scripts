#!/bin/sh

# Copyright
# Vladyslav V. Prodan <github.com/click0>
# https://support.od.ua
# 2022-2026

# Writes the MfsBSD image (.img or .iso) over a whole disk of a running Linux.
# Meant for systems without GRUB, such as the rescue system of a hosting
# provider; where GRUB is there, install_mfsbsd_iso.sh is the safer way.
#
# If Linux is on a software RAID, the image goes to the disk of the RAID that is
# the first one for the BIOS. The other disks get a boot code that starts the
# system on that disk, or the BIOS could still start the old Linux from them.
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

version_script="2.4"

URL_IMG="https://mfsbsd.vx.sk/files/images/14/amd64/mfsbsd-14.2-RELEASE-amd64.img"
DISK=""
KEEP_SETTINGS=0
ASSUME_YES=0
RAM_DIR=""
RAID_PEERS="" # the other disks of the software RAID that DISK belongs to
PEERS=""      # those of them that get the boot code for the BIOS

usage_img() {
	cat <<-EOF_USAGE
		Usage: $0 [-DhkSvy] [-d disk] [-m url_img -a checksum] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD']

		Writes the MfsBSD image to a disk and restarts the server from it.
		EVERYTHING ON THE DISK IS LOST.

		  -a :  Checksum of the image: md5 or sha256. Known for the standard ones.
		  -d :  Disk to write to (sda, vda, nvme0n1, /dev/disk/by-id/...).
		        Can be left out if there is only one disk, or if Linux is on
		        a software RAID: then it is the first disk of the RAID in the
		        order of the BIOS. The other disks of the RAID get a boot code
		        that starts MfsBSD from this one.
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
		  -m :  URL of the image, .img or .iso. The default is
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

disks_below() (
	# Print the disks that block device $1 is on. Usage: disks_below md0
	if [ -n "$(ls "/sys/class/block/$1/slaves" 2>/dev/null)" ]; then
		for _s in "/sys/class/block/$1/slaves"/*; do
			disks_below "${_s##*/}"
		done
	elif [ -e "/sys/class/block/$1/partition" ]; then
		_d=$(readlink -f "/sys/class/block/$1/..")
		echo "${_d##*/}" | tr '!' '/'
	else
		echo "$1" | tr '!' '/'
	fi
)

md_arrays() {
	# Print "<array> <disk> <disk> ..." for every software RAID of Linux. A RAID
	# of the firmware (Intel, DDF) is left out: its disks are one disk for the
	# BIOS. Its metadata are "external" for Linux.
	for _a in /sys/block/md*; do
		case "$(cat "${_a}/md/metadata_version" 2>/dev/null)" in
		'' | external*) continue ;;
		esac
		# shellcheck disable=SC2046
		echo "${_a##*/}" $(disks_below "${_a##*/}" | sort -u)
	done
	# An array that is not running, as it may be in a rescue system. Its parts
	# have the same UUID.
	for _part in $(blkid -c /dev/null -t TYPE=linux_raid_member -o device 2>/dev/null); do
		[ -z "$(ls "/sys/class/block/${_part##*/}/holders" 2>/dev/null)" ] || continue
		echo "$(blkid -c /dev/null -o value -s UUID "${_part}") $(disks_below "${_part##*/}")"
	done | sort -u | awk '{ d[$1] = d[$1] " " $2 } END { for (u in d) print u d[u] }'
}

raid_disks_with() {
	# Print the disks of all arrays that disk $1 belongs to, with this disk
	md_arrays | awk -v d="$1" '{ for (i = 2; i <= NF; i++) if ($i == d) for (k = 2; k <= NF; k++) print $k }' | sort -u
}

raid_of_system() {
	# Print the disks of the software RAID that Linux is on. In a rescue system,
	# print the disks of the only RAID that the server has.
	for _m in / /boot; do
		_dev=$(awk -v m="${_m}" '$2 == m && $1 ~ "^/dev/" { d = $1 } END { print d }' /proc/mounts)
		_dev=$(readlink -f "${_dev:-/}")
		[ -b "${_dev}" ] || continue
		for _n in $(disks_below "${_dev##*/}"); do
			raid_disks_with "${_n}"
		done | sort -u
		return 0
	done
	_first=$(md_arrays | awk 'NR == 1 { print $2 }')
	[ -n "${_first}" ] || return 0
	_set=$(raid_disks_with "${_first}")
	for _n in $(md_arrays | cut -s -d ' ' -f 2-); do
		echo "${_set}" | grep -qx "${_n}" || return 0
	done
	echo "${_set}"
}

efi_boot_disks() {
	# Print the disks of the UEFI boot entries in the order of the firmware, then
	# the one that this system was started from
	_vars=/sys/firmware/efi/efivars
	_guid=8be4df61-93ca-11d2-aa0d-00e098032b8c
	for _v in BootOrder BootCurrent; do
		# 4 bytes of attributes, then the numbers of the entries
		od -An -v -j 4 -t x1 "${_vars}/${_v}-${_guid}" 2>/dev/null |
			tr -s ' ' '\n' | sed '/^$/d' | paste -d ' ' - - |
			while read -r _lo _hi; do
				# the partition in the entry: node 04 01, 42 bytes long, its number,
				# start and size, then its GUID, then "GPT, GUID"
				_id=$(od -An -v -t x1 "${_vars}/Boot$(echo "${_hi}${_lo}" | tr 'a-f' 'A-F')-${_guid}" 2>/dev/null |
					tr -d ' \n' | sed -n 's/.*04012a00.\{40\}\(.\{32\}\)0202.*/\1/p' |
					awk '{ print substr($0, 7, 2) substr($0, 5, 2) substr($0, 3, 2) substr($0, 1, 2) "-" substr($0, 11, 2) substr($0, 9, 2) "-" substr($0, 15, 2) substr($0, 13, 2) "-" substr($0, 17, 4) "-" substr($0, 21) }')
				_dev=$(readlink -f "/dev/disk/by-partuuid/${_id:-none}" || true)
				if [ -b "${_dev}" ]; then disks_below "${_dev##*/}"; fi
			done
	done
	return 0
}

edd_first_disk() {
	# Print which of the disks "$@" is the first one of the BIOS (number 0x80).
	# The BIOS tells that to a kernel that was started from the network or by
	# syslinux. GRUB skips this step, then there is nothing to read here.
	modprobe edd 2>/dev/null || true
	_edd=/sys/firmware/edd/int13_dev80
	[ -d "${_edd}" ] || return 0
	_sig=$(cat "${_edd}/mbr_signature" 2>/dev/null || true)
	_pci=$(readlink -f "${_edd}/pci_dev" 2>/dev/null || true)
	_found=""
	for _n in "$@"; do
		_id=0x$(od -An -v -j 440 -N 4 -t x4 "/dev/${_n}" | tr -d ' ')
		if [ "${_id}" = "${_sig}" ] && [ "${_id}" != "0x00000000" ]; then
			_found="${_found} ${_n}"
		fi
	done
	if [ -z "${_found}" ] && [ -n "${_pci}" ]; then
		for _n in "$@"; do
			case "$(readlink -f "/sys/block/$(echo "${_n}" | tr '/' '!')")" in
			"${_pci}"/*) _found="${_found} ${_n}" ;;
			esac
		done
	fi
	# two disks with the same signature or on the same controller say nothing
	[ "$(echo "${_found}" | wc -w)" -ne 1 ] || echo "${_found# }"
}

first_disk() {
	# Set DISK to that of the disks "$@" which the BIOS starts first
	FIRST_BY="the UEFI boot entries"
	for _n in $(efi_boot_disks); do
		for DISK in "$@"; do
			[ "${_n}" != "${DISK}" ] || return 0
		done
	done
	FIRST_BY="the disk list of the BIOS"
	DISK=$(edd_first_disk "$@")
	[ -z "${DISK}" ] || return 0
	FIRST_BY="the order of the controllers and ports: the firmware does not name its first disk"
	DISK=$(for _n in "$@"; do
		echo "$(readlink -f "/sys/block/$(echo "${_n}" | tr '/' '!')") ${_n}"
	done | sort -V | awk 'NR == 1 { print $NF }')
}

choose_disk() {
	# Set DISK to the name of the disk (without /dev/) and check it
	_disks=$(list_disks)
	if [ -z "${DISK}" ] && [ "$(echo "${_disks}" | wc -w)" -gt 1 ]; then
		_raid=$(raid_of_system)
		if [ -n "${_raid}" ]; then
			# shellcheck disable=SC2086
			first_disk ${_raid}
			echo "Software RAID on $(echo "${_raid}" | tr '\n' ' ')"
			echo "MfsBSD goes to ${DISK}, the first one in ${FIRST_BY}"
		fi
	fi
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
	RAID_PEERS=$(raid_disks_with "${DISK}" | grep -vx "${DISK}" | tr '\n' ' ')
	RAID_PEERS="${RAID_PEERS% }"
}

prepare_peers() {
	# Prepare the boot code for the other disks of the RAID, see raid_boot/ in
	# the repository. Nothing is written to them yet.
	[ -n "${RAID_PEERS}" ] || return 0
	chain_mbr >chain.mbr 2>/dev/null || true
	chain_efi >chain.efi 2>/dev/null || true
	if [ "$(cat chain.mbr chain.efi | sha256sum | cut -d ' ' -f 1)" != "${CHAIN_SUM}" ]; then
		exit_error "The boot code for the RAID in this script is damaged, download the script again. Nothing was changed."
	fi
	[ ! -d /sys/firmware/efi ] || return 0

	# BIOS: the first 440 bytes of the disk. They find DISK by its signature.
	_sig=$(od -An -N 4 -t x4 /dev/urandom | tr -d ' ')
	_sig=$((0x${_sig} | 1))
	le "${_sig}" 4 | dd of="${IMG}" bs=1 seek=440 conv=notrunc 2>/dev/null
	_i=0
	for _n in ${RAID_PEERS}; do
		_sys="/sys/block/$(echo "${_n}" | tr '/' '!')"
		if [ "$(cat "${_sys}/queue/logical_block_size")" != "512" ] ||
			[ "$(od -An -j 510 -N 2 -t x1 "/dev/${_n}" | tr -d ' ')" != "55aa" ]; then
			echo "${_n} is not a disk that the BIOS can start from, it is left as it is"
			continue
		fi
		_i=$((_i + 1))
		dd if="/dev/${_n}" of="peer${_i}" bs=4096 count=1 2>/dev/null
		{
			head -c 436 chain.mbr
			le "${_sig}" 4
		} | dd of="peer${_i}" bs=1 conv=notrunc 2>/dev/null
		[ "$(wc -c <"peer${_i}")" -eq 4096 ] || exit_error "The boot code for ${_n} could not be prepared. Nothing was changed."
		PEERS="${PEERS} ${_n}"
	done
}

arrays_of_disk() {
	# Print the running arrays that DISK belongs to
	for _a in $(md_arrays | awk -v d="${DISK}" '{ for (i = 2; i <= NF; i++) if ($i == d) { print $1; next } }'); do
		[ ! -d "/sys/block/${_a}/md" ] || echo "${_a}"
	done
}

can_leave() {
	# Can array $1 go on without one of its disks? Not if it is not complete or
	# is being synchronized. RAID 0 never can, it has none of these files.
	[ "$(cat "/sys/block/$1/md/degraded" "/sys/block/$1/md/sync_action" 2>/dev/null | tr '\n' ' ')" = "0 idle " ]
}

leave_raid() {
	# Take DISK out of its arrays. Linux goes on from the other disks, and the
	# kernel does not write to this one any more.
	[ -n "${RAID_PEERS}" ] || return 0
	_stay=""
	for _a in $(arrays_of_disk); do
		for _s in "/sys/block/${_a}/md"/dev-*; do
			disks_below "${_s##*/dev-}" | grep -qx "${DISK}" || continue
			if can_leave "${_a}" && echo faulty 2>/dev/null >"${_s}/state"; then
				_i=0
				while [ -e "${_s}" ] && [ "${_i}" -lt 20 ]; do
					echo remove 2>/dev/null >"${_s}/state" || sleep 0.5
					_i=$((_i + 1))
				done
			fi
			[ ! -e "${_s}" ] || _stay="${_stay} ${_a}"
		done
	done
	[ -z "${_stay}" ] || echo "${DISK} stays in${_stay}: the array needs it"
}

efi_partitions() {
	# Print the EFI partitions of disk $1
	for _p in "/sys/block/$1"/*/partition; do
		[ -e "${_p}" ] || continue
		_num=$(cat "${_p}")
		_p="${_p%/partition}"
		_p="${_p##*/}"
		# lsblk takes the type from udev, which may not work in a rescue system
		_type=$(lsblk -dnro PARTTYPE "/dev/${_p}" 2>/dev/null || true)
		[ -n "${_type}" ] || _type=$(sfdisk --part-type "/dev/$1" "${_num}" 2>/dev/null || true)
		case "$(echo "${_type}" | tr 'A-F' 'a-f')" in
		c12a7328-f81f-11d2-ba4b-00a0c93ec93b | 0xef | ef) echo "${_p}" ;;
		esac
	done
}

put_efi_peers() {
	# UEFI: put the boot program into the EFI partitions of the other disks, in
	# the place of GRUB. The old loader stays there as linux.efi: it is started
	# if there is no disk with the system.
	[ -n "${RAID_PEERS}" ] && [ -d /sys/firmware/efi ] || return 0
	mkdir -p esp
	_done=""
	for _n in ${RAID_PEERS}; do
		_parts=$(efi_partitions "${_n}")
		[ -n "${_parts}" ] || echo "${_n} has no EFI partition, UEFI cannot start from it"
		for _p in ${_parts}; do
			# an EFI partition on RAID 1: the filesystem is on the array
			for _h in "/sys/class/block/${_p}/holders"/md*; do
				[ ! -e "${_h}" ] || _p="${_h##*/}"
			done
			case " ${_done} " in *" ${_p} "*) continue ;; esac
			_done="${_done} ${_p}"
			_dir=$(awk -v d="/dev/${_p}" '$1 == d { print $2; exit }' /proc/mounts)
			_own=""
			if [ -z "${_dir}" ]; then
				_dir="${RAM_DIR}/esp"
				if mount -t vfat "/dev/${_p}" "${_dir}" 2>/dev/null; then _own=1; else _dir=/nonexistent; fi
			fi
			if put_chain_efi "${_dir}/EFI"; then
				echo "${_n}: its EFI partition (${_p}) starts the system on ${DISK} now"
			else
				echo "WARNING: the EFI partition ${_p} of ${_n} could not be changed: choose ${DISK} in the UEFI menu if the old Linux starts." >&2
			fi
			sync
			[ -z "${_own}" ] || umount "${_dir}"
		done
	done
}

put_chain_efi() {
	# Usage: put_chain_efi /directory/EFI
	[ -d "${1%/*}" ] && mkdir -p "$1/BOOT" 2>/dev/null || return 1
	for _d in "$1"/*/; do
		for _f in grubx64.efi grub.efi systemd-bootx64.efi; do
			swap_loader "${_d}${_f}" || return 1
		done
	done
	# The loader for a disk without a boot entry. If it is shim, it starts one of
	# those above, itself or through fbx64.efi.
	if [ ! -e "$1/BOOT/BOOTX64.EFI" ]; then
		cp chain.efi "$1/BOOT/BOOTX64.EFI" || return 1
	elif [ "$(tr -d '\000' <"$1/BOOT/BOOTX64.EFI" | grep -ac 'mmx64\.efi\|MokManager')" = "0" ]; then
		swap_loader "$1/BOOT/BOOTX64.EFI" || return 1
	fi
}

swap_loader() {
	# Put the boot program in the place of loader $1, the old one is linux.efi
	[ -e "$1" ] || return 0
	if ! grep -aqs 'click0 chain' "$1"; then
		mv -f "$1" "${1%/*}/linux.efi" || return 1
	fi
	cp chain.efi "$1" && cmp -s chain.efi "$1"
}

le() {
	# Print number $1 as $2 bytes, the lowest one first
	_v="$1"
	_k="$2"
	while [ "${_k}" -gt 0 ]; do
		# shellcheck disable=SC2059
		printf "\\$(printf '%03o' $((_v & 255)))"
		_v=$((_v >> 8))
		_k=$((_k - 1))
	done
}

zeros() {
	head -c "$1" /dev/zero
}

crc32() {
	# Print the CRC-32 of the input as 4 bytes: gzip ends with it and the size
	gzip -c | tail -c 8 | head -c 4
}

number_at() {
	# Print the number of $3 bytes (2 or 4) at offset $2 of file $1
	od -An -v -j "$2" -N "$3" -t "u$3" "$1" | tr -d ' '
}

gpt_partition() {
	# Print a GPT entry. Usage: gpt_partition <type, octal> <first> <last sector>
	# shellcheck disable=SC2059
	printf "$1"
	head -c 16 /dev/urandom
	le "$2" 8
	le "$3" 8
	zeros 80
}

gpt_header() {
	# Usage: gpt_header <own sector> <sector of the other one> <sector of the table>
	{
		printf 'EFI PART\000\000\001\000'
		le 92 4
		zeros 8 # the checksum of the header goes here
		le "$1" 8
		le "$2" 8
		le 34 8
		le $((_sectors - 34)) 8
		cat gpt.id
		le "$3" 8
		le 128 4
		le 128 4
		crc32 <gpt.table
	} >gpt.head
	head -c 16 gpt.head
	crc32 <gpt.head
	tail -c +21 gpt.head
	zeros 420
}

is_iso() {
	[ "$(dd if="$1" bs=1 skip=32769 count=5 2>/dev/null | tr -d '\000')" = "CD001" ]
}

make_iso_bootable() {
	# An MfsBSD ISO starts only from a CD. ISO 9660 leaves the first 32 kB of
	# the image unused: put the boot code for a disk there, as FreeBSD does it
	# in its own ISO images. BIOS: pmbr -> isoboot -> /boot/loader of the ISO.
	# UEFI: the EFI partition is the image that the ISO has for UEFI anyway.
	# Usage: make_iso_bootable /path/to/iso
	if [ "$(head -c 32768 "$1" | tr -d '\000' | wc -c)" -gt 0 ]; then
		echo "The ISO has its own boot code for a disk, it is left as it is"
		# an ISO is a multiple of 2 kB, the rest of the script needs 4 kB
		truncate -s $((($(wc -c <"$1") + 4095) / 4096 * 4096)) "$1"
		return 0
	fi

	# The boot catalog (El Torito): BIOS is the first entry, UEFI the second
	_efi_first=0
	_efi_last=0
	_cat=$(($(number_at "$1" $((17 * 2048 + 71)) 4) * 2048))
	case "$(od -An -v -j $((_cat + 64)) -N 2 -t x1 "$1" | tr -d ' ')" in
	90ef | 91ef)
		_efi_first=$(($(number_at "$1" $((_cat + 104)) 4) * 4))
		_efi_last=$((_efi_first + $(number_at "$1" $((_cat + 102)) 2) - 1))
		;;
	esac
	if [ "${_efi_last}" -le "${_efi_first}" ] && [ -d /sys/firmware/efi ]; then
		exit_error "This ISO cannot start under UEFI, and the server uses UEFI. Nothing was changed."
	fi

	boot_code >boot.code 2>/dev/null || true
	if [ "$(sha256sum <boot.code | cut -d ' ' -f 1)" != "${BOOT_CODE_SUM}" ]; then
		exit_error "The boot code in this script is damaged, download the script again. Nothing was changed."
	fi

	# room for the second GPT behind the ISO
	_sectors=$((($(wc -c <"$1") + 33 * 512 + 1048575) / 1048576 * 2048))
	truncate -s $((_sectors * 512)) "$1"

	head -c 16 /dev/urandom >gpt.id
	{
		# freebsd-boot
		gpt_partition '\235\153\275\203\101\177\334\021\276\013\000\025\140\270\117\017' 34 58
		if [ "${_efi_last}" -gt "${_efi_first}" ]; then
			gpt_partition '\050\163\052\301\037\370\322\021\272\113\000\240\311\076\311\073' "${_efi_first}" "${_efi_last}"
		else
			zeros 128
		fi
		zeros $((126 * 128))
	} >gpt.table
	{
		head -c 440 boot.code
		zeros 6
		printf '\000\000\002\000\356\377\377\377'
		le 1 4
		le $((_sectors - 1)) 4
		zeros 48
		printf '\125\252'
		gpt_header 1 $((_sectors - 1)) 2
		cat gpt.table
		tail -c +441 boot.code
	} >gpt.first
	{
		cat gpt.table
		gpt_header $((_sectors - 1)) 1 $((_sectors - 33))
	} >gpt.second
	# 34 sectors and the 25 of isoboot; a different size means a failed command
	if [ "$(wc -c <gpt.first)" -ne $((59 * 512)) ] || [ "$(wc -c <gpt.second)" -ne $((33 * 512)) ]; then
		exit_error "The boot code for the ISO could not be prepared. Nothing was changed."
	fi
	dd if=gpt.first of="$1" bs=512 conv=notrunc 2>/dev/null
	dd if=gpt.second of="$1" bs=512 seek=$((_sectors - 33)) conv=notrunc 2>/dev/null
	echo "The ISO got the boot code for a disk"
}

text_at() {
	# Print the text file at sector _start of image $1. It ends with zeros, in
	# an ISO the next file may follow them after 2 kB.
	dd if="$1" bs=512 skip="${_start}" count=8 2>/dev/null |
		tr '\000\n' '\n\001' | sed -n '1p;1q' | tr -d '\n' | tr '\001' '\n'
}

put_settings() {
	# Write the MfsBSD settings into /boot/loader.conf inside image $1.
	# Linux cannot write to UFS or to an ISO, so the text is replaced in place.
	# The file is shorter than one UFS fragment (4 kB) and in one piece, about
	# 1 kB of it are comments. The size stays the same: the rest is filled
	# with empty lines.
	_at=$(LC_ALL=C grep -abo 'This is the /boot/loader.conf of your image' "$1" | cut -d: -f1)
	case "${_at}" in
	'' | *[!0-9]*) return 1 ;; # not found, or found twice
	esac
	_start=$((_at / 512))
	text_at "$1" >loader.old
	_size=$(wc -c <loader.old)
	# a whole number of blocks: the next file may follow without a gap
	[ $((_size % 2048)) -ne 0 ] && [ "${_size}" -lt 4096 ] || return 1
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
	text_at "$1" | cmp -s - loader.txt
}

copy_tools() {
	# While the disk is overwritten, no program can be read from it: only what
	# is in the memory by chance still starts. So the programs for the last step
	# go into the memory first, with their libraries, and so does the shell.
	# A program names its dynamic loader by a path on the disk. In the copies it
	# is replaced by "ram/ld", which is taken from the current directory. To run
	# the loader itself ("ld-linux.so.2 ram/dd") is not enough: dd, md5sum and
	# sleep of Ubuntu 26.04 (uutils) refuse to start that way. Their dd cannot
	# read a disk past the cache either, so the GNU ones are taken, which are
	# there too, as gnudd and so on.
	mkdir ram
	for _p in sh dd md5sum sleep; do
		_f=$(command -v "gnu${_p}" || command -v "${_p}")
		_f=$(readlink -f "${_f}")
		cp "${_f}" "ram/${_p}" || return 1
		for _l in $(ldd "${_f}" 2>/dev/null | sed -n 's/.*=> *\(\/[^ ]*\).*/\1/p'); do
			cp "${_l}" ram/ || return 1
		done
		# the first such text in the file is the path of the loader; a static
		# program has none and needs none
		_ld=$(LC_ALL=C grep -abo '/[A-Za-z0-9_/.-]*/ld[A-Za-z0-9_.-]*' "ram/${_p}" | head -n 1)
		if [ -n "${_ld}" ] && [ -f "${_ld#*:}" ]; then
			cp "${_ld#*:}" ram/ld || return 1
			printf 'ram/ld\000' | dd of="ram/${_p}" bs=1 seek="${_ld%%:*}" conv=notrunc 2>/dev/null
		fi
		# With this variable the loader only lists the files it takes
		if LD_LIBRARY_PATH=ram LD_TRACE_LOADED_OBJECTS=1 "ram/${_p}" </dev/null 2>/dev/null |
			sed 's/.*=> *//' | grep '^[[:space:]]*/'; then
			return 1
		fi
	done

	cat >ram/write.sh <<-'EOF_WRITE'
		# Usage: write.sh check|write

		# the md5 sum of as many bytes of file or disk $1 as the image has
		sum() {
			_mb=$((IMG_BLOCKS / 256))
			{
				ram/dd if="$1" bs=1M count="${_mb}" $2 2>/dev/null
				ram/dd if="$1" bs=4096 skip="$((_mb * 256))" count="$((IMG_BLOCKS % 256))" $2 2>/dev/null
			} | ram/md5sum | {
				read -r _sum _rest
				echo "${_sum}"
			}
		}

		# The other disks of the RAID get their boot code only now, when the disk
		# with the system is ready
		boot_code_for_peers() {
			_i=0
			for _peer in ${PEERS}; do
				_i=$((_i + 1))
				ram/dd if="peer${_i}" of="/dev/${_peer}" bs=4096 count=1 conv=notrunc,fsync 2>/dev/null
				if [ "$(ram/dd if="/dev/${_peer}" bs=4096 count=1 iflag=direct 2>/dev/null | ram/md5sum)" = "$(ram/md5sum <"peer${_i}")" ]; then
					echo "${_peer} starts the system on ${DISK} now"
				else
					echo "WARNING: ${_peer} did not get its boot code: choose ${DISK} in the BIOS if the old Linux starts." >&2
				fi
			done
		}

		if [ "$1" = "check" ]; then
			ram/sleep 0 && [ "$(sum mfsbsd.img)" = "${IMG_SUM}" ]
			exit
		fi

		for _try in 1 2 3; do
			ram/dd if=mfsbsd.img of="/dev/${DISK}" bs=1M conv=fsync 2>/dev/null
			if [ "$(sum "/dev/${DISK}" iflag=direct)" = "${IMG_SUM}" ]; then
				boot_code_for_peers
				echo "Written and checked. The server restarts now, this connection will be lost."
				ram/sleep 2
				# nothing may have been written to the disk meanwhile
				if [ "$(sum "/dev/${DISK}" iflag=direct)" = "${IMG_SUM}" ]; then
					echo b >/proc/sysrq-trigger
					ram/sleep 60
				fi
			fi
			echo "${DISK} differs from the image (attempt ${_try} of 3)" >&2
			ram/sleep 1
		done
		echo "ERROR: the image could not be written to ${DISK}, the server will not start from it." >&2
		exit 1
	EOF_WRITE
	LC_ALL=C # no locale files from the disk
	export LC_ALL IMG_BLOCKS IMG_SUM DISK PEERS
	LD_LIBRARY_PATH=ram ram/sh ram/write.sh check || return 1
	# the written disk is read past the cache, in blocks of both sizes
	for _bs in 1048576 4096; do
		[ "$(LD_LIBRARY_PATH=ram ram/dd if="/dev/${DISK}" bs="${_bs}" count=1 iflag=direct 2>/dev/null | wc -c)" -eq "${_bs}" ] || return 1
	done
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
	leave_raid
	put_efi_peers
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
	# A filesystem that finds foreign data on its disk marks itself as damaged,
	# although it is read-only: ext4 writes its superblock then, into the new
	# image. It does not do that if the kernel takes its partition as read-only.
	for _dev in $(awk '$1 ~ "^/dev/" { print $1 }' /proc/mounts | sort -u); do
		_dev=$(readlink -f "${_dev}")
		if [ -b "${_dev}" ] && [ "${_dev}" != "/dev/${DISK}" ]; then
			blockdev --setro "${_dev}" || true
		fi
	done
	sleep 2
	# If the disk could not leave its array, the array writes its state a moment
	# later, and its bitmap up to three times every 5 seconds
	for _h in "${SYS_DISK}"/holders/md* "${SYS_DISK}"/*/holders/md*; do
		if [ -e "${_h}" ]; then
			sleep 14
			break
		fi
	done
}

# The boot code of FreeBSD 15.2 for make_iso_bootable: /boot/pmbr (440 bytes) and
# /boot/isoboot. (c) The FreeBSD Project and its contributors, BSD licence.
# It is a part of the official ISO images, to compare:
#   head -c 32768 FreeBSD-15.2-RELEASE-amd64-bootonly.iso >h
#   { head -c 440 h; tail -c +17409 h | head -c 12800; } | sha256sum
BOOT_CODE_SUM="cf272d8660ffcb6c398332c9b3b68fb58d64cdce41ee6f2783f1c8a442f0edd6"
boot_code() {
	base64 -d <<-EOF_CODE | gzip -dc
		H4sIAAAAAAAC/417DXwTVbb4nWTSpunHBCwIykdw290WRBsFpQjKV0pFCoFSPtSiCI0lVMB2RnC1kjLNo7dDuoi6b/+7+n/yYN9P
		XXwLPq0tYEma2rR8toUHRVio2mUnTNVA137Q2nnnTNKKPn0/i8m9c++5557ve86d2G/1VngrWiuajpCEmjtePnpHVPVVpnNfkJS7
		broKY8sfEFhXvWvajULdBy75PKlkDgPcm9HyB8RR8jBJsGU8ahHiocsm2GcvXSbolPGuAYZz+0klqTEPP/pmtEO8m3GIT7KkmiWd
		f1a8NZkJh4lZLiT08tF90dVm0vkfQga94hEsh73RFX7rxeXycrLaIdlSHA+xAgedux0PzWMFQ4U/uERwiCxgW8aSnV7Ra5lJdhVG
		yXZS1fa7Cq9S71AT7An8qj3LEhh/SR8ZXvimQ4zKTIAFIxcmEMXtUHnWoU6JynYyTjO9WkXmnLxNrDMXjvfXkOEBdhypIpknbys0
		+2tmR8sW4q9ZGi2PJspAjTNaHkaUrpqyaDmGKF8fjiYfJpw07y/1Cv/0L9y0Zl3eOsumjQUvWqZOmbqBPLrxhTUF69dZNq8p5Nfz
		6zdttPBrninII4/eu9iSV1i4qdBSAEvWb3zW8symTbz2kFdIstYXFf14jCHhv7c2fCLO3nZpWE0sGfF01WJuF/xZGyt8FRcqmo+Q
		lw9vf1naYmIuL6Ihn8wayCzxKlfRWkVM0K3wHjaSknri2tk6mRgrWo+q23Z6seetJq7vOvc9JnwBWHyIYrEJNEJ2MaeY04sWd+7r
		v/kon9i+7h2d0H2g+eo6rXfzwJWrT/eVjSQxwYrblIQ5y1YyOtLN7YpCKm+CJYEVjUJzcjh1jreOktXVZHTnXw7f/wao+aiL0LHz
		5/9F9LNfdMFUzRdv7P/Dq1+O3b/7/dferzQ2K0Wx1FAm6MpyDKKX9RQbv+hQLtfbDKPqbUZzvc2Rf9iSIlcTjhl37g2OGdn0Bmfx
		zuLu8l7buctIrI0HzRXNB6dx5MIh8jYhD3AfG25jCfG1mSYTMyGpTQfvX2LP1+kIcU5Sp8btImQJ/C09GO0kX/SviR7P7eHePX0T
		qCcE8CarqroNcFsbubsu3MMxI5reIMRxrWvXKHLQUtGMEqv4vCKYidvHvkoIcl7Reti4WR6FBF56o68rKnoXww8EogrZKcOvhVQS
		ap9gb99jPzDsquXq22WtVyeU9Vzdc4C9OuGADlrm6oSre1bifxP8TqJMcTJKmlOv3O1klRSnQUlyRikWZ7QyxmmE1gRtrDLKGack
		OuMVszNBiXOaFaJOSaqfl8SS/nFRT3PvcG+Pi3KILyfNMwr6kQqr8kl2/DjN48dF0y9rmN8TchS5XSFngVBWy3o9IZ51SaNAFq4Z
		SXp+BHwzgql7XpIZ7VAwBC8PqCpAGE+74qNBfkzwJAwAQQ87Y5TpQNQDQNR9QNQ9QNREIOrXTk65y7lZGed8XrnDWaiMdBYpw528
		kuAUFJPzBSXKuUXROdX+CLEaZR4+aR5N7s8lRMroEHtU4e7DqE76mX51vzSJuUZH9ODcHFYaLq3u6a4FMoiQXPKl2t+nKiOtLeH5
		6jgwR1TsYWANbEAnEeUuBNYR4Q66LCmthgf2ZTPMhjW/JngUeHHQsV8j9njE8SXneeXIcs/zRghbBALXatiPjv0nzBx+4DWgaGwI
		unuv5aJdJLw2Cq1moAHt4c7XNHuAiKpZgiPaMd7B7XFw7zrWHLmWe/pIT67jaQf3joN72zHOEeV405Gvgx0cb2lrvP/bvDe8Nmje
		aHaSJhwUkyv5JBjld5rNizORZMJneV6Rl9cgkdVGjeqq+6EJc/CXMF+eFxM9U89CZ0fzEGfDUTYs4RP21MFEslqDssjoichGrGNP
		iz2McMfI6Kjx42Dobe7dKtSKfl5SnOdpdqXa9MCgSRzqV9X3IC5ypf8CuN9x8TfKPj0w8739y7maEHO561OGj3a8L78Ac12f6vio
		9+U1WpflF4zrnmvXFGTiiIMV2E8fUGLe3/2+r41lmn7/ge6geb+cAbADjXzcgcmuXiOvO2B5T7k2cIxPOGB672A0PA00Cn3KufGr
		D5i6PgWrh5HgZnDk9/x2n2yWMZiulDFQ/Uud3Suz4YEkboZpzPp74yzv+WWMYhjTu/xPWxs/jD5sR71Itx0lrlgybW2voHdY1Rkm
		/vZXD9i7rpIm11nS3Paqg7LcHNdNeyGb1jJQ7xoYXTjC8zEIhziqvfrOPx+wHLR3Ov5SOcpBb1vjB2+ZAd4yDbxlCnhLGnjL3eAt
		KeAtSeAtFvCWMeAto8BbEsFbzOAtceAtRvAWFryF2Mfl0L/vWB1l9fq+1FW0StHSU7odGSyM5I4/HjksiKrC1x9Ph9vdkfaPkfHd
		Wvs2uXk63N44TZ61/OEpQgl5hOwCg/pXhqwGGD1iMlf0Fa981VzBkJ3wraqG3czXDOl4TQfftt3EtH4jv30WHGnb5+U5Crbb89Zv
		Ls/MW7N1+5S8Z7ZuT8lbu3V7Wt66reV35xWt3z4mb9367aPyntm83ZJXtLmcrC0qWbiuqCQur6jEaLE4ikrMzxaVJBYVUXZt0XTA
		tDOzCNqizTsJnDKW/DUFfN4609DZujxr2gOWpXnPC3lFvIl4PgRx7+q3Hz05Eax9ZybE+940b+d7vzNkQp+2GQh4w96F0JfXAluy
		Hk6EEyes3pNpVWgEJ9NO/M5gh9n8ZQgyDIessgkaMH11Ks74dxQksTtso3ZkjdmRY9mRm2R/c+UOW4r9LWleknGH7W4KzcodQtqO
		4ikI6Qc1Za9YXtKRCCYkJm8FDCRgQOzoZwHDSuiN0MYKoGeRsbcZeonaGA89++ys7D1IfXX+veBYDdTnC7Lcx400/kkYFNu4vWVI
		6zyw7y7Dy9CFnCsRmCmZWRBZzblZeJbGboX1NLdD7GT2FEBXmooI6XVqC8X4Yi5wr9dK8ZthpEpVowk9nd4gxfP4iKTSLHl0A7fb
		W1p7qA0ky7O0VxlBQ1PBMkisLXToyUmExPhpr5BITeJMjUugAkgKUhRecQfDve6lN0pqVfUbVSoOiefVw9hN/0y8QrjdtZZa101G
		+JQeY25IxbJkCw0L0OL2owhChY7U7sNIxGh/SYCBDcUzpPszTV932toLDVKuDNTObJoYoXV0q5TVwYkC7E610UNn4Su4Fp7FmUg9
		EX4tJi8LawLlPxwtgYWwvwclxn3shVxhLwJK8ciXu5Fzu/9PtTGgNtn/3ZAChHF7UIfSCNSf7wsz93GD73MT00w1fErUIF7B+gM6
		vkdIygBh4XdDFOHy8GLgMI2k+7jX/NII5C29ltsdsFxxqYwwKmDAEQQo8RHSptJ4ZFwxuVtoE1f6Bx0yhCNMgzQCDSq1aW8rPKYC
		XZegtS+RHWMhEK66lVHkB3OlKhJDyCTNi7hKsrcd4K2NEN3/n48BS5QnIuXGSURLVAOGadBbRnA/FKMvCMTPmjQoT+1xHnQGDDPg
		+99nTkIz3ra3A0DF+H/Ctyom9yMnYnIPNp632kAU9XoSsIWQrqNPwwrPR219MGjAPqlOSwGBfQ6bU19Ms2CunonPzZFnfhz15avw
		kC0/aEBXNrq923RWb32pARET1ydawy8QO9h8OHhI9nJ5w3gENNPrnpw2OQir3F7OvQ+PKMMz4BQWYSQAZ+fjvvlnfwOb7TJrC+rd
		Gq4uW4gRzADi1Mv/yhGy6nG3V8h0zdSo5Q2yDcIQzsbnb0nBzKt/nLZanhwZT8y/po23R8ZHwPgBBjw1aAIzjuARbv8eRT6OyB+F
		wQdpnLIH9QSylTQNaTDqVE3CU1Ha6hSPORUUn9+FHJzicPGoLsMJmNIBkbdB8hThBzci8smEMCd8fFhM8jhYotw2uF0cQpnkrfFo
		RB4PLkTp/YVF6fHDcDZaflybDa4CNuRHosEvF0MvbI+ecimTISWf48E0aJR70IAihhp8HDCG46nYUUCzzlq7nOYnrCqdkVT9Moay
		z+RpEKsDEIENRGvZi8BYgE0qhll52xikQxjPVRoQGhIZ/o6ZeBJypb3AjehnxPNE+cDqDX4Njx7bHyGUs4jsLqIhGZUGSBxjMKeT
		ss660u+FkAbh2NYesDWhWVpbrN6ArQ27Ula7Kx3w/hUQgdK4Stuf9LY3qc1r7ZJs+6jtrLUxYGtAyIeEs5z4WwTrdnQH1GhhOi2W
		6TF9jlfKbaCtYhOhbBI9pfEnPx4TtsMFSG49A3GQ5jYc0li/DmGTq9TRU76rsSDsd9AAaU4HzarjV0m2JrG4DcjxYyRnk6oZULps
		DSMrfRcHfVzlLBaf3mFQMjopp4MrdWt9lnPvRhdbAVYWsF1Cop26lcEtDEaCBRbPk6YJTFOE73T/lvV0TBIKTRfRQAF6InunJvrZ
		rpd00cJDrpfYGthAeNj1kuEbYRpXOTeKAolJSaS6E/QFU/LrRq21NgJNb/hoVhtoZRoaSk6HEh3ZjKucYwHhehZMQM+45JkN363W
		i9aWOTTrBBwhNPcI0+r20hw4T9q5mnlmlavAOF7q5afOuJe3SjkyV7NwmDqtAUqc4ktE2OJZ6Rb7rhbqRW9beoOQDwBzpNwjj6k2
		OFFOKPslG4h4HqOKPQ/xI8Seezj3a6hr2wkpS3bNMD4kPAAQqbaQWBwir7ykZoWknNZy3YyHgAO2fkYXHJ9zaE5rqY+/rMQBEau4
		Sq/Ycy+/BIVdqeMq43TuRp5lTtMBplZzdimrLngRbD4i9uoFKWh8szAMJIAwuMrZOtHbB4+izxCBCX6LpdhdqzzFfwS09FznPmS+
		Eh3QhJsZVFu70jGDEXPb1QNMMBuwW8Eq6Q2xrmD1U0/k+q3eLtt/6WoQlxDkKoU/6YU3wWaVvw06Xpxki5OmuuYDKedip5ZCyyfS
		EfgsJuMTNLuwkWZik9qb7ivUUZ9kM9KsDjhKS1/V0okQtcn0pu9a7B5cow+vb4ITYici9kljy7A9E3Ocv5OOwP5enIAQUv3yIxCx
		5MVRGIpK/gGpCpxNYC2pPVJuKN0vCTJs5/fsQDAM0fbl8r+N1qKilBVKvcBc1o9Fumj4+woNBZ9Fu7J1iHVxmgAG+Uykx2lOm3gX
		oZc9LzFcpd6T2S323r4l7pCeuAi39xjtK2xHl3kevfd6dzPkSM6BJ1I7aTE4POdZ0i3evH2LGRKuw+EFZ6TcjsJYUDE3X82SH1M+
		8zzF1EcTxQAgtE/smcy5/0uLHSHP87AfI/bY+efEnmzehLtgvqPcT0/RK2K9ztrI1axWPdlN4s2YLaYNjSbmWAZtVq6BfP9/belF
		7o164znax5UWwyJn56rpJXeDx/OxKH4vDM1Wviqn01M1YzrTZjU8rUUQpaz69xCqJ8VjLK5aDLbWxZgFriQepyHtslS9loKHxVn0
		6D0xKH96PWhX0YK4yoVRDKI/jwbQm8LrZykKzW0HZlzp02lnNUCpwnCuJkH0NYm9MdyOaUCHZ7UOLeFC6vXZkNK4k2GoXA8hMu4j
		PJamM4KxPJuZvoTh48QBHVdqgPkM5XM6FQ8zrmYu+GmTljVAQNnMua/i1j2A+m8YHGoeM9BjYm0THYHnnctX7+rt5rZDdQvQUamc
		uyosarFX5XW0QfRHWxtxk90+3+fRjI/G48kp2doCWkZDL0vAi01mQt2t6d1caRDcZiZWRlt4sBwcBVOzLw8fwmm3a+YWrAMgGl+H
		hxhKkDvUFleNbuVqZqA/tkh3UF8Wj2ftuyhcrvR1gK8itQwcJN1TcZm8lQ2H6N/CjCsZQb8LbtQ8NlOsS/yBtc6r1va+3AN7+mKa
		+DEe24fgcDQn5Jxil3v0kYM7Q6ybp8z4YVoApP9kUoAI80sxt3gfNf7XaGRrnbarZPvQMTMWCo3vMB0D1ZJfFTfQvklj0XQCBs3/
		zSjfDiknpApV2fILEQo4928BvEblULpVTCiZhFSV8Q9CHsmWFw5Boml5cur0hf0lVxFM/3iPh71f0uwTVZQ5KZwssUvt8uERmtA9
		T45jPbY6SRPbB8wgCfZs+VvdINpeiJD63LrwjJPNlj8bmsKLLSnWM5elA+DNnhf7w0AraLdd/nAIqkpDIAeXAv6Z22wLM4RH4Yjd
		i1zD8dPFfWxrS/cXPQbmVJRBQ742g6fq9fmDpDgtK+T1Q6ieG0Btio9gecTUz1X8+TtR4A0o8Ie1EBdcgAH97ZWalGl9mHux3sJP
		lf5AoDuhL/W4VNaDwSx+19Au6gE2ExM0zHpxJxriPw0SwFSFktcbGgAyInrmQliS3MdZ7UD6VY9dn35MeB5SnA3eFM88Y8re79E6
		wfvhQX6HGWRgP5ijU7f6qIzR+WumMF1TyIpseWKiphDRz0rz+29BoT6YLa8fWv4cLNePFwMpSm3EjE5otS7jp2MXYpZfhlZI4+Pg
		u1zzybJ4rBeq1x4ZZvmVFplKGtGnpBFaUKj8YEwqFl5oyFB4xdwoOQazb3tcxrCt2J0E/y1dskKOBe7FOkvwWr+WVCoD8AWnFLev
		Sef7QqexYV+6JB/3lB9ltNR40N3sELUw+/DE6bqb9FlGsY3xPGmcwFXex5zzzNVb1fRQ0SuIQacKoWw5argmCnC/Z7XB/IEU1M03
		wwaHl4aHN2nDrUPDcZAZ6Rg/JE7vKfdK2ax2+j2I95kyuoZWxwgjpaJE6Ym4KpwAZV4OvoR17xXaI9axgxFiuV0S4parglF+EOID
		hG2f1Zt+nU+8xdiaNa/TAgu7Otd/4oTdcahPf0D82nVNv9Lxjfag/3oOfqyNH7nkyVjHsF90H2D8APmdHgZndbxj+byPN6x0XTN8
		7Zdjtcz6WyxXrhk6/BqQtyOJGZShVDwKqJJyjIPlw/g9Dag1r3Evtvb8bKCLnpEf1GNmD8w6AoakTIwrDjrz19AJG0o9vS5+zjlo
		fArW2l+zDjp1ItbeuWY69m7sCIl0alrm/y7fb/u+2p4DYFCTYrXuceEe39+xPB25YynFO5a2r9BbI0U+fxcUEs9lama1PNsejpS/
		R1m6dZq1RIQZ0QHUAMYfkwAhksQTKKr2FmgE4r0JRFmSG3zhK80oUXHGcEHG8EY6JUn+QLvm0So0ISqsKxrS2iA/MLjGZoRzkL9T
		7DEJcVC4xOP9xn9qFoNw+6D3U5REhKG/lRL5qw6IiFNRMuKpHncXzwE+C06sBiwZyldhEgZJ/THakXh2QgQ0agzKbwMywBEfluAs
		nrV6FYN2xTGEBs8yo7Wry7AWbMIsLJCKh/g3w9Z4GMsVsDVY/lClGiP/23fayAi3yjcrI92qwGE1IecBoBIDg3HWrgwUk3H1U7n+
		cBN84ruwMsMbLY9Y5QbBOByCuDp/cLN8wPGuCqIVJgLpwaoCdvAeRDK6L9JjkD18Bt7UXBjvGXNf+gV6pvBTRfcD74tkzYIREudM
		SNad256inRp9cYB7JskGGfXyeq6yQew18pPF3m18ithr4h8Qe+N5q2d2m9izestp2poaesgWKtKXxc6lcUnycCBJqU7vfOGjx4BU
		Fis61LPyH/V6cksqa5eyjB5bHLX1H4oCvUH8kw3adWZc7tDV5C7U0jl6HGTtJPm/QTt2oB2/EKsBAts6KLKLQwFbu3YXKFxyXwzY
		vI8DDK+nuV4J8XcEbNqVugSVa3G7JECA1Ik9yVD7mLLkLh/DT8Z3AfNNeA5cwiQYwpGdnlGbNd9WYmEXQ1lUhqKzds2Zr9RSIUSL
		22nOO545UAl5P7ZEir6A7UC4+TDcyOGmLtxUhevwSEEesO0PNyfCTWu4aQg3ZzVqbV56jqs0el78m6iu8NihZvZyO1aD5sv6oJBU
		kz6ZgWlyC1fZuKHF5Fk2rInmHCnPZGaVnXYF6l3qt1v+joRDjanoobYru0JvALXKO1qVdiCIkv04zd11CPfidyuV2viHykta26YU
		ubugSpN0/GIoh5SntNH9Sq7WNik5WntCyYI6ECQWpT1WidcZqOqVadpTg5Im2c7CWRFlbZxNsxpEqPptZ5U73d4XEyChLT5BuNd9
		3a1QEENtLNayNKcDaQyyYHlOk6JzmldKWW3uRjibYUfBJBY3QNA+CzFASpdms54lxoNMRPLBTkynbB2YW4H0jKma9mHzLqyLS/EA
		sba4vVJWqyScxeu19Cau9BSMumaMBJy10JujKE5zsBTxCJfQSnJCUu47D+V6iya7u8r1/CiuxquZBWj+vHqO3gSYsHG0gHHo5oBx
		tMydr5yCrBZAsESWgzs1NxaLWwneMNv2I4XTRC+rWaRGOPAIvFkbrd7g/REWzNJWlquJ9niw9gO9YU6ArtESHb71s8lQheReQsZq
		2DQQ72/cF3kTkqaeWblKGQmFAyjEWMaAzEN4IaHdSy5STom2DmOq0B6xS42qUkww5iPDue2wJyamRu1a6MhAA1eJ8uL2+ooykQcZ
		efC1sWLD3WBV4f3O/fx+8+cCPrFnAqAqPq2Zg6y85drGWDzbmG3dyu5Bxmcrd4CuzU7TSrG4ifDGYIz2ujY8CTUOpIdZbYO6d0eS
		5oj6rY1gMkDzHwKW09YuerP7s9H13G5bQ1nx2VJVYGk9vemxHQkLUhXa4FRvWrFcLo+KyLFOLN5PuDcCYIuqEZgTVTPPlvkUvVO3
		ShJapRz5ruIGAevZSttZpgENlmehkmXp9VSfqy8NomuzlHOEnk49vw26TENqPcKUFcvCPNpp7YJ6wO195W7JdgmUFAsCc1rUJpDY
		7ZItBCMx9cSC1yW3qOgkbfX1jJ/QmglqovWu4rOEHw6qBv2acflkTcFjYES5YwjH5B/gUG3tLlAVFVq50kfxUt3WJPaY8bg1cu5p
		MAC41iKuNMQVvMZoI/lwACzHITDo5c6t2tRFvKDObUfFRyyGKz1yU1WD8/FlUfGBQXV8b9K0B4i3NgadWKggeVypCBD1JE27FXpF
		g9aGt0LXESBpW0WvDqc2MWGUglkEnlHbHwJ6fPUppYs+FmtFxP29u0fjFsLZ5fLWGO18BkOFg60JjI0eS63VQktlHy1uFTLcLa/M
		SW2wdqWHeGs4uA8D9lWhlQYgvPegBw9Z8OgfecxxUIO1ZQFsBK7Dis8dYQof1HCUR/HDB8PBeUBz8wdofugIGXip5R9yOqCsVOiF
		jKCFq3gOWianHa8D67s/gziSEraV4REKz6tNGuo5ypdWr7uru4U/XzYOcgWlKYIODqJgCiC5VWp7yA+UEny7D+/oBo1DeTDSF23t
		OmUi6D52yBpuMcy0HxvVYre6rQXiTnEdBJ0Hf3nQab414CDvL0KSr+SIxXWEHw1kch9PC2Zj9ocDSdzR9GCcZj0dHjsrFlcRiWDy
		4aUBLUTGQ7TyLAlPxMBETSNtALugp4M3etEgtLhtawWvu4f6IUpFnO7c/+F082lrJgTt4vZgazegQO1KQocUxZXyYH4ag80rV0lZ
		7cEWzX4vof1uCE85k4MZgy6gxWTuY3bLL5VNhtKMVsUI7cHV2s6t7kZB7zSv0tBJs0B5shhkuO34epEe5yqjfTILLMJh5HoTX3PG
		RyxQY2/0T28C8LAQaoSfXvUzpNELaB3z3Re5UrwQkQQ4aaKAr8lhBzINSuXn1oO9ZCgn6IXgDNQsnDrBl7tQxW2EnyvltNMm0BkI
		WZkfNvelKMqHMTRKYKCr4eB1t4DA+Vw4VeE0VZ7UdoE5/qF6JllJw7MA0AAG3h7GlSDWs1TooLNZOixo7kJpRlbE1DMP/4A2UH57
		8Ktvh3wivBJA2oPnvw17kmSrg/IFnInnpKgIZnOw+ltM43nz4JADxv6sragi/PnB0TJzcBcMDqaqHfju6ng4p6U9JXWYcw1mv7lB
		5cb3r4zM9LyUa5Ry4oDYeobQZl/veDjTIPIJ7UuWZq+g52SzIXxw5cjUx/31VPcFerN8J/emdt/YKwbconq17GShoeyk69M2sTgR
		lN/O68qCUnGobOGDTIaUFZd+jB6D83P0cRqQcuWifYwQkmxYzesopGpQg5gHicN79Cyj6OPEz0M0fgq+kG3YOw2aW6oGzoqvL6bO
		gFF3F1f6OB4YYLszZ2H9Oy9Te7uUGsDKvgULeOpXhTg5gF3Pk3pLeOMYu/wRjkD25GX86Vek3A5uuxkw6YVQ/hcgwuXyi1r1L01F
		jNJM3M2z8EGWfqYKsvw1QWzz0ti9OMsEaq6DwJevkG3aGo2IWdqU3oALoYhYYZdTtMkV8gxs9QacvgVmuV2O/pnVQhxMXtPux5bL
		A7qh1ZJgdndpgPwjYdB8pMMu1+h+EhFg2RfBUqX7KRryBbzMlrdpQKo2+8M3APQ8PQX6sV4Ub5pog9hKCu+CNNG0ZIWs6MJGcoZe
		p7XZ8kn0X1BkHUv9EYhv9BpEuetzoLGMHTeXtt6CWcoyg0ePAkOEnMAK2eus8jEPTx8zXYien94rdFq9t8LazGBUUo4RYuLr/vRm
		7vWA8QrnDuDLtuaip+jxmDNdfj0/iR63YocGBBM9J17VO9mnUrvFHkjQCnV0gHaX3zEHzt7FQndqCEYLh9N639c6aTpNh6IAjv9F
		QqfYpueLrF3lY+4rG2PNSA8J3yrrmFrGR8/EHMctUugZ6/HwFgZ6XvyHXuwxDGF/XF1Qtkp9dLHwbRh/Yhj/b/vF2n76Yr/o618k
		XMcdhnW3wh5P3qeWPWlVF8EunT9iNicuzGmOMcLqf2sX9UbgdkaEFK709xhBI+TUA8dIjpNdnTqAHAeApm56ivaVm+aUJWQ8Bjz3
		KOuZWs8UhjbHXO/yIS/NVuxQP/ByRvxS4wXXXYFVC4CXReqix4CXnjAvAd83OmmBxsuifrG+f3GYl4eBF7V84XS1bOHD6uL0HqFT
		mURPhcWrLTHRBBRvPbs4LN54AI+bXhb38HwA/layGYd4hzwcrMFmLB9jKhtjLL3I62crnU9EbkTASugN8Yt+SUd93c0GdWBgYEKD
		ZwH7rgv++GFWr2dGVPrpIqPrEcIvmqVcT70h1kbTJmkYPdd9znNIg+/uDmjQd5a28OMd3bVE5cfib/1Uwt9RchPEyRTeBnYACY0S
		EL3fKVGid0BhMvG+ZDAYjZKyElFDQlxMg3PWU7SPHwnHaRz3SbFZ7B4vnrYoUdwnvdAFPmJC9AJMd+E0uMb18WKjNn0KurQv9ThU
		O32PaFUxtwMbwYQvCG8E/xMV2zrghXzEDuYAud8p+b+ZcGy3yTSn/cAjKa04CXEOo54nMpcT6j7PdAdsHdoFwEW3yq+E0IxvePed
		Y+Ck4vYdY7h9PsbDzoW6OxZCfhaUkJdod/d5eqb7DLDF+CVb4rAA7fMp433qeNo7wferYnPqTYy/xZdGn4IzAs7SNmWfhk3DBKV7
		zDGxbtSPLnrCUtKcGwX1BL3yc4KioZgmfoS7RYjlPrksdo4Xj2tTn0GX9qS2ij2PvMDSM8owfEF43doFz9rvoIQ4GsJbk3C0ghMg
		LK+lS+T3IsdgPT1z4JGJ+MODIUmtjUzZQFL64sHbGmsjiOogt6+T0QQFK/bVMrE5soedDZC0uINeAQld725GCfmAtWGnaa8vqEmo
		lfb9KjcRhTQgFXeMbqX++cpBvAmEaAUhrstnEdBY8K6HNp1p4/58TjGe+cLqheKuid6I3Bpqh+AgrFGDrT1zjXu/HmBlawvA1tIQ
		wJLkoumW5CIyd15ampWkWe+7f8rUBx6clk5sKx9dRizEtpSYMgrz8uZkz7t367QHtB/Pm+blOdYIBTwsFKYnF6UkC5uThdTkIhNO
		TreQDS9sLly/kXeQe3Hg3rWbNjrWPxt+uCfycA9xrCMv5hWR5LVGcs89JMXxHG/ZKBQUpJqIbdEy2DXbTubayJp1xBRBE/nF/vqi
		TfhIHJsKn1vDk42bNA7Cv/pPFiwFz6yxJBcUCCZteNEm4M2yaeMPCP3+N45AMnks78VnNq0pXDdde0rbmmYh69ZEttyQV7gxryDS
		kOxlZFEWMVqMJEWjlJBCOOr+AZ+F8BnH6ublr5m7dt2zz23c/Hxh0Qtj40i8KYozj0kcYWBiSdVIQv79dkI+GRtub/28B3PeyHwD
		tBMjfQ+09l/w+TG+n/vcPu6Xw/740/ITdEeP/mVrx44i5C1Y/+sfjTeNjIxFePgq0vYCnUmAOwT9v8PYSOg/Dv3t0B9+y55/gs9E
		+PwRxr833TXPrF2X53g2f71zQ8FzGzehMnjhhS1bX/yt9uPdWobc+/KTkwf/z4+f//sfT696ergzAAA=
	EOF_CODE
}

# The boot code for the other disks of a software RAID. The sources and the
# script that builds them are in raid_boot/, build.sh prints this sum.
CHAIN_SUM="e0ec339255f68448c4dac769206df2c177718302deebe0ccc8085dcb8f65eba7"
chain_mbr() {
	base64 -d <<-EOF_CODE | gzip -dc
		H4sIAAAAAAAC//tleKDvwh6Gmr4bfQd+/9nHULOfgW0nA+Pnpa/k2BgY9u1he9HOsKnhhQ9DEXfawh21adZsW9hLTP4davjVX/YSKGHMUCTSYMdQ
		w1DCu4+FfT9L7U4ehs/LSoUgKh7s+8H2wo3hrMSX13/3fWB7Yc3wCqiU4RibADvzcTYRdgGG42xi7IwM+0TYtzgFnRWOKuYzeAKi//EJsJfe/Xm4
		0e5fbeiqUqYfh38eDlrTcqCEcwvfbnaGswKvP0UdDnL0dFFIySzOtlLIyc/PzsxLV0jLL1IoyUgFiyqUZ5ZkgHnFlcUlqbl6enoKDGn5pXkpvFwM
		efklCjB2ck5mcraBQnJGYmYew4QJEwQYGBlAzhyswNfJLRgAtf94q7gBAAA=
	EOF_CODE
}
chain_efi() {
	base64 -d <<-EOF_CODE | gzip -dc
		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
	EOF_CODE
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

FILENAME_IMG="${URL_IMG##*/}"
[ -n "${ISO_HASH}" ] || ISO_HASH=$(known_hash "${FILENAME_IMG}")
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
# a limit, not a reservation
mount -t tmpfs -o size="$(awk '/^MemAvailable:/ { a = $2 } /^MemFree:/ { f = $2 } END { print int((a ? a : f) * 3 / 4) }' /proc/meminfo)k" tmpfs "${RAM_DIR}"
cd "${RAM_DIR}"
IMG="${RAM_DIR}/mfsbsd.img"
download_image "${URL_IMG}" "${IMG}"
echo "${HASH_TYPE} OK"
if is_iso "${IMG}"; then
	make_iso_bootable "${IMG}"
fi

IMG_SIZE=$(wc -c <"${IMG}")
[ $((IMG_SIZE % 4096)) -eq 0 ] && [ "${IMG_SIZE}" -gt 0 ] ||
	exit_error "${FILENAME_IMG} is not a disk image: its size is not a multiple of 4096 bytes. Nothing was changed."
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
prepare_peers
IMG_SUM=$(md5sum <"${IMG}" | cut -d ' ' -f 1)
copy_tools || exit_error "The programs for the last step (sh, dd, md5sum, sleep) do not work from the memory. Nothing was changed."

echo
echo "Image: ${FILENAME_IMG}"
echo "Disk:  $(describe_disk "${DISK}")"
if [ "${KEEP_SETTINGS}" = "0" ] && [ -z "${PASSWORD}" ] && ! grep -q '^mfsbsd\.rootpw' loader.new; then
	echo "WARNING: there is no -p: everybody can log in with the standard password 'mfsroot'." >&2
fi
echo
echo "ALL DATA ON ${DISK} WILL BE LOST, and the server will restart at once."
if [ -n "${RAID_PEERS}" ]; then
	echo "The other disks of the software RAID (${RAID_PEERS}) stay as they are, but they"
	echo "will start the system on ${DISK} instead of the old Linux."
	for _a in $(arrays_of_disk); do
		can_leave "${_a}" ||
			echo "WARNING: ${_a} cannot go on without ${DISK} now: its data will be lost on the other disks too." >&2
	done
fi
if [ "${ASSUME_YES}" = "0" ]; then
	printf 'Type the name of the disk (%s) to go on: ' "${DISK}"
	_answer=""
	read -r _answer || true
	[ "${_answer}" = "${DISK}" ] || exit_error "Not confirmed. Nothing was changed."
fi

stop_writes
export LD_LIBRARY_PATH=ram
exec ram/sh ram/write.sh write
