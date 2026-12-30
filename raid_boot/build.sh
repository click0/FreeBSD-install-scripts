#!/bin/sh

# Builds the boot code for the other disks of a software RAID, the one inside
# install_mfsbsd_img_to_sda.sh. Needs nasm, clang and lld (made with clang 18).
# The last line is CHAIN_SUM of the script.

set -e
cd "$(dirname "$0")"
nasm -f bin -o chainmbr.bin chainmbr.asm
clang --target=x86_64-unknown-windows -Os -Wall -ffreestanding -fshort-wchar \
	-mno-red-zone -fno-stack-protector -mno-stack-arg-probe -nostdlib \
	-fuse-ld=lld -Wl,-entry:efi_main -Wl,-subsystem:efi_application \
	-Wl,-Brepro -o chainefi.efi chainefi.c
cat chainmbr.bin chainefi.efi | sha256sum
