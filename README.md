# A set of scripts for installing FreeBSD
Here is a set of scripts intended for a guaranteed installation of the FreeBSD OS.

### Set composition
***
- `gozfs.sh` - script to install FreeBSD on ZFS. Block size is selected via `-a` (`512b`, `4k` (default) or `8k`).
- `install_mfsbsd_img_to_sda.sh` - script to write [MfsBSD](https://mfsbsd.vx.sk) .img or .iso over a whole disk of a running Linux system: for a rescue Linux and for systems without GRUB. **It erases the disk**
- `install_mfsbsd_iso.sh` - script to write [MfsBSD](https://mfsbsd.vx.sk) ISO _on a running_ Linux system
- `mfsbsd_repack.sh` - script for repacking the MfsBSD image with the addition of network settings.
- `zfsnetkey` - rc script that unlocks the encrypted dataset with a passphrase from the network. Optional, not installed by `gozfs.sh`.
- `archive/` - directory with old source scripts.
- `untested/` - directory with untested scripts.

### Description

For installation, a standard MfsBSD image is used, where there is a `tmux` application and `root/mfsroot` accesses.  
We do not need the FreeBSD archives in the image, we will download them separately from our own or public http server.  
Access to the new system, if no new password was specified in the arguments, after running `gozfs.sh` - `root/mfsroot123`.  
By itself MfsBSD sets up only IPv4 with DHCP. `install_mfsbsd_iso.sh` and `install_mfsbsd_img_to_sda.sh` also pass a static IPv4 address, a gateway outside the subnet (`/32`) and IPv6 to it.

### Usage strategies
***

##### If DHCP works

1. there is rescue FreeBSD with ZFS ==> install via `gozfs.sh`
2. there is rescue FreeBSD without ZFS ==> write MfsBSD.img directly to /dev/ada0
3. it is possible to load ISO ==> load MfsBSD and install inside it via `gozfs.sh`
4. there is Linux installed ==> then via GRUB, ISO MfsBSD, kFreeBSD
5. there is rescue Linux ==> then in vKVM (statically linked qemu) we load ISO MfsBSD, we forward /dev/sda, through ssh or VNC the client install with ISO system, then we correct a network and we try to reboot a host machine.

##### If DHCP is **NOT** working

6. there is Linux installed ==> then via GRUB, ISO MfsBSD, kFreeBSD
7. there is rescue FreeBSD with ZFS ==> repack MfsBSD.img and then write this image to /dev/ada0
8. it is possible to load ISO ==> modify MfsBSD ISO, boot from our image and install the system from it via `gozfs.sh`

### Script syntax

- `gozfs.sh`
  
        sh gozfs.sh -p vtbd0 -s4G -n zroot
  or
  
        sh gozfs.sh -p ada0 -p ada1 -s4G -n tank -m mirror -P "my_new_pass"
  or, for legacy disks with native 512-byte sectors:
  
        sh gozfs.sh -p ada0 -s4G -n tank -a 512b

    Full syntax:
    ```
    # sh gozfs.sh -p <geom_provider> -s <swap_partition_size> -S <zfs_partition_size> -n <zpoolname> -f <ftphost>
    [ -m <zpool-raidmode> -d <distribution_dir> -D <destination_dir> -o <offset_end_disk> -a <ashift_disk> -B <boot_mode>
    -E <encryption_mode> -e <passphrase_file> -P <new_password> -t <timezone> -k <url_ssh_key_file> -K <url_ssh_key_dir>
    -w <swap_mode> -z <file_zfs_skeleton> -Z <url_file_zfs_skeleton> -x ]
    [ -g <gateway> [-i <iface>] -I <IP_address/mask> -N <dns1,dns2,...> ]
    ```

    Options:
    - `-f` - URL of the directory with `base.txz`, `kernel.txz` and `lib32.txz`. The default is FreeBSD 15.2-RELEASE. The script checks that the files are available before it touches the disks.
      - A GitHub release works too: `-f https://github.com/<owner>/<repo>/releases/download/<tag>`, or `-f https://github.com/<owner>/<repo>/releases/latest/download` for the latest one. The page of the release (`.../releases/tag/<tag>`) and an ISO image do not work.
      - The release must contain `base.txz`, `kernel.txz` and `lib32.txz` as separate files, all from the same FreeBSD version. `-x` also needs `base-dbg.txz`, `kernel-dbg.txz` and `lib32-dbg.txz`. `MANIFEST` is optional: if it is there, the script checks the SHA-256 of every set before unpacking it, otherwise it prints a warning and goes on.
    - `-B` - boot mode: `auto` (default), `bios`, `uefi` or `hybrid`. UEFI Secure Boot must be turned off: the FreeBSD boot loader is not signed. Disks with 4096-byte sectors (the second number of `diskinfo <disk>`) will most likely boot only through UEFI, the script warns about them.
    - `-m` - pool type: `stripe` (one disk, or several without redundancy), `mirror`, `raidz` (at least three disks) or `raid10` (an even number of disks, at least four). Without `-m`, one disk is a `stripe`, four disks are a `raid10`, any other number is one mirror with the capacity of a single disk.
    - `-w` - swap mode: `plain` (default) or `mirror`. With `plain` every disk has its own swap of the size `-s`: if a disk with used swap dies, the server can stop working even though the pool survives. With `mirror` there is one swap of the size `-s`, mirrored over all disks (`/dev/mirror/swap`), and the server keeps working.
    - `-x` - also install the debug sets (`base-dbg`, `lib32-dbg`, `kernel-dbg`).
    - `-N` - DNS servers for the new system, separated by commas.
    - `-E native` - create an additional encrypted dataset `<zpoolname>/encrypted` (aes-256-gcm), mounted at `/encrypted`. Off by default.
    - `-e` - file with the encryption passphrase in its first line (8-512 bytes). Without `-e`, the passphrase is taken from the `ZFS_ENCRYPT_PASSPHRASE` environment variable or asked for on the terminal.

    Example with a mirrored swap:

        sh gozfs.sh -p ada0 -p ada1 -s4G -n tank -m mirror -w mirror

    Encryption example:

        sh gozfs.sh -p ada0 -s4G -n tank -E native -e /root/zfs.key

    - Only `/encrypted` is encrypted. The root, `/home`, `/var` and swap are **not**.
    - The boot does not wait for the passphrase. After every boot, log in over ssh and unlock the dataset:

            zfs load-key tank/encrypted && zfs mount tank/encrypted

    - To change this on the installed server:
        - Ask for the passphrase on the console during the boot (FreeBSD 15.x, ignored by 13.x and 14.x). The boot, and ssh with it, waits for the answer:

                sysrc zfskeys_enable=YES zfskeys_prompt_enable=YES

        - Read the passphrase from a file on a separate medium, for example a USB stick mounted at `/keymedia` by `/etc/fstab` (options `ro,failok`). Do not keep the file on the disks of the server, or the encryption is useless:

                zfs set keylocation=file:///keymedia/encrypted.key tank/encrypted
                sysrc zfskeys_enable=YES

          Without the medium the server boots and `/encrypted` stays locked. To unlock it by hand: `zfs load-key -L prompt tank/encrypted && zfs mount tank/encrypted`

        - Get the passphrase from a server in the network, with the `zfsnetkey` script from this repository. It works in the background: the boot and ssh do not wait, even if the key server does not answer:

                mkdir -p /usr/local/etc/rc.d
                fetch -o /usr/local/etc/rc.d/zfsnetkey https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/zfsnetkey
                chmod 555 /usr/local/etc/rc.d/zfsnetkey
                sysrc zfsnetkey_enable="YES"
                sysrc zfsnetkey_url="https://keys.example.com/server1"

          Use `https`, with plain `http` the passphrase can be read on the way. Give the file only to the IP address of this server and keep the quotes around the URL. The script tries 30 times with a pause of 10 seconds and writes the result to `/var/log/messages`. Another dataset is set with `zfsnetkey_dataset`. To unlock by hand, use the usual command above.

          The certificate of the key server can be self-signed. Create it on the key server, for an IP address in the URL write `IP:192.0.2.10` instead of `DNS:keys.example.com`:

                openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=keys.example.com" -addext "subjectAltName=DNS:keys.example.com" -keyout key.pem -out cert.pem

          Copy only `cert.pem` to this server as `/usr/local/etc/zfsnetkey.pem` (or the certificate of your own CA) and set:

                sysrc zfsnetkey_ca_file="/usr/local/etc/zfsnetkey.pem"

          Then no other certificate is accepted from the key server, and the rest of the system does not trust this one.

          If the certificate in this file has expired or expires in less than 30 days, the script writes a warning to `/var/log/messages` when it starts: during the boot or after `service zfsnetkey start`. With an own CA it checks only the certificate of the CA, not the one of the key server.

          To replace the certificate without a break, first add the new one to the old one on this server, then switch the key server to the new one. Remove the old one from the file later:

                cat new.pem >> /usr/local/etc/zfsnetkey.pem

    - While the dataset is locked, the empty `/encrypted` directory is write-protected (`schg` flag), so nothing gets there in plain text.

    Replacing a failed disk in a `mirror`, `raidz` or `raid10` pool. In this example `ada0` is the new empty disk, not smaller than the old one, and `ada1` is a working disk. Check the names with `zpool status` and `gpart show -l` first: **the first command erases `ada0`**.

    - If the server does not boot with the new empty disk, choose a working disk in the boot order of the BIOS.
    - Copy the partitions and set the labels of the old disk. `gpart show -l` prints the partition numbers and labels of the working disk: here 2 is swap and 3 is ZFS, with `-B hybrid` they are 3 and 4:

            gpart backup ada1 | gpart restore -F ada0
            gpart show -l ada1
            gpart modify -i 2 -l swap-ada0 ada0
            gpart modify -i 3 -l system-ada0 ada0

    - Install the boot loader. For BIOS:

            gpart bootcode -b /boot/pmbr -p /boot/gptzfsboot -i 1 ada0

      For UEFI (with `-B hybrid` run the BIOS command too, and use `ada1p2` and `ada0p2` here):

            dd if=/dev/ada1p1 of=/dev/ada0p1 bs=1m

    - Return the disk to the pool, the data is copied in the background:

            zpool replace tank gpt/system-ada0
            zpool status tank

    - Turn on the swap. With `-w plain`:

            swapon /dev/gpt/swap-ada0

      With `-w mirror`:

            gmirror forget swap
            gmirror insert swap /dev/gpt/swap-ada0

    Moving an installed server from `-w plain` to `-w mirror`, without a reinstall or a reboot. In this example the server has two disks, `ada0` and `ada1`. `swapinfo` shows the swap partitions of your server, list all of them in the first command. The size of the swap becomes the size of one partition, not the sum of all.

    - Turn off the swap and create the mirror. Everything that is in the swap must fit into the free memory. If the command prints an error, turn the swap on again with `swapon -a` and **do not go on**:

            swapoff -a && kldload -n geom_mirror && gmirror label -F -b prefer swap /dev/gpt/swap-ada0 /dev/gpt/swap-ada1

    - Load the mirror during the boot, replace the swap in `/etc/fstab` (the old file is kept as `/etc/fstab.bak`), turn on the new swap and use it for crash dumps:

            sysrc -f /boot/loader.conf geom_mirror_load="YES"
            sed -i .bak '/gpt\/swap-/d' /etc/fstab
            echo '/dev/mirror/swap none swap sw 0 0' >> /etc/fstab
            swapon -a
            service dumpon restart

    - Check the result: the mirror must be `COMPLETE`, and `/dev/mirror/swap` the only swap:

            gmirror status swap
            swapinfo

- `install_mfsbsd_iso.sh`

        sh install_mfsbsd_iso.sh 
    or
 
        sh install_mfsbsd_iso.sh -m https://mfsbsd.vx.sk/files/iso/12/amd64/mfsbsd-12.2-RELEASE-amd64.iso -a 00eba73ac3a2940b533f2348da88d524 -p 'my_new_pass'
    Full syntax:
    ```
    # sh install_mfsbsd_iso.sh [-DhSUv] [-m url_iso -a checksum] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD'] [-s need_free_space]
    ```

    - `-a` is the checksum of the ISO, md5 or sha256. It is not needed for the standard images.
    - The network settings are taken from the running Linux. Check the table that the script prints before you reboot.
    - MfsBSD is started once: the reboot after that returns to Linux. To cancel the start before the reboot (on RHEL-like systems `grub2-editenv` and `/boot/grub2/grubenv`):

            grub-editenv /boot/grub/grubenv unset mfsbsd_once

    - If the network of Linux goes through a bridge or a bond, the script finds the network card itself. If there are several cards, choose one with `-i`. If the network goes through a tagged VLAN, the script stops: MfsBSD would have no network.
    - UEFI: Secure Boot must be off. GRUB of RHEL 8 and its clones cannot start the FreeBSD loader, there the firmware of the server does it, also once (with `efibootmgr`). To cancel the start: `efibootmgr -N`.

- `install_mfsbsd_img_to_sda.sh`

        wget https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/install_mfsbsd_iso.sh
        wget https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/install_mfsbsd_img_to_sda.sh
        sh install_mfsbsd_img_to_sda.sh -d sda -p 'my_new_pass'
    Full syntax:
    ```
    # sh install_mfsbsd_img_to_sda.sh [-DhkSvy] [-d disk] [-m url_img -a checksum] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD']
    ```
    - **Everything on the disk is lost.** The script shows the disk and asks to type its name, `-y` turns the question off. Then it writes the image, compares the disk with it and restarts the server at once.
    - `-d` can be left out if the server has only one disk. If there are several, choose the disk the server starts from.
    - Linux on software RAID (`md`): the script itself takes the disk of the RAID that is the first one in the boot order of the BIOS or UEFI, and shows it before it asks. `-d` chooses another one. The disk leaves the RAID, MfsBSD is written to it. If the RAID cannot go on without this disk (RAID 0, or it is not complete), the script warns about it: all its data will be lost. The other disks of the RAID keep their data, but get a small boot code in the place of GRUB: whichever disk the server starts from, the system on the first disk is started, both MfsBSD and FreeBSD after `gozfs.sh`. With UEFI this needs an EFI partition on these disks; their old loader is started if there is no FreeBSD on any disk. The source of the boot code is in `raid_boot/`.
    - Not every BIOS tells Linux its order of the disks. Then the script takes the order of the controllers and ports and says so.
    - The second file is needed in the same directory: the scripts share the functions.
    - The network settings and the password are written into the image. `-k` keeps the ready settings of your own image.
    - `-m` takes both `.img` and `.iso`. An ISO starts only from a CD, so the script adds the boot code for a disk to it, for BIOS and UEFI, as FreeBSD does in its own ISO images. The whole image must fit into the memory of the server.
    - MfsBSD stays on the disk and starts after every reboot, until you install FreeBSD with `gozfs.sh`.
    - UEFI: Secure Boot must be off. Disks with 4096-byte sectors are not supported.

- other scripts without arguments


###### Untested
    https://sysadmin.pm/takeover-sh/
    Convert_UFS_to_ZFS.sh

###### Source resources:
- [freebsd_81_zfs_install.sh](https://github.com/clickbg/scripts/blob/c5c90b8475ba32337de9fdb8808113d32f922454/FreeBSD/freebsd_81_zfs_install.sh)  
- [MfsBSD and kFreeBSD](https://forums.freebsd.org/threads/tip-booting-mfsbsd-iso-file-from-grub2-depenguination.46480/)

###### Deprecated:
- `mfsbsd_repack.sh`

#### Author:

- Vladislav V. Prodan `<github.com/click0>`

### 🤝 Contributing

Contributions, issues and feature requests are welcome!<br />Feel free to check [issues page](https://github.com/click0/FreeBSD-install-scripts/issues).

### Show your support

Give a ⭐ if this project helped you!

<a href="https://www.buymeacoffee.com/click0" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-orange.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>
