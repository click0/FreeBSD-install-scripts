# A set of scripts for installing FreeBSD
Here is a set of scripts intended for a guaranteed installation of the FreeBSD OS.

### Set composition
***
- `gozfs.sh` - script to install FreeBSD on ZFS. Block size is selected via `-a` (`512b`, `4k` (default) or `8k`).
- `install_mfsbsd_img_to_sda.sh` - script to write [MfsBSD](https://mfsbsd.vx.sk) .img _to a running_ Linux system on the first HDD (with non-guaranteed results)
- `install_mfsbsd_iso.sh` - script to write [MfsBSD](https://mfsbsd.vx.sk) ISO _on a running_ Linux system
- `mfsbsd_repack.sh` - script for repacking the MfsBSD image with the addition of network settings.
- `zfsnetkey` - rc script that unlocks the encrypted dataset with a passphrase from the network. Optional, not installed by `gozfs.sh`.
- `archive/` - directory with old source scripts.
- `untested/` - directory with untested scripts.

### Description

For installation, a standard MfsBSD image is used, where there is a `tmux` application and `root/mfsroot` accesses.  
We do not need the FreeBSD archives in the image, we will download them separately from our own or public http server.  
Access to the new system, if no new password was specified in the arguments, after running `gozfs.sh` - `root/mfsroot123`.  
MfsBSD does **NOT** support IPv6.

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
    -z <file_zfs_skeleton> -Z <url_file_zfs_skeleton> -x ]
    [ -g <gateway> [-i <iface>] -I <IP_address/mask> -N <dns1,dns2,...> ]
    ```

    Options:
    - `-f` - URL of the directory with `base.txz`, `kernel.txz` and `lib32.txz`. The default is FreeBSD 15.2-RELEASE. The script checks that the files are available before it touches the disks.
    - `-B` - boot mode: `auto` (default), `bios`, `uefi` or `hybrid`. UEFI Secure Boot must be turned off: the FreeBSD boot loader is not signed. Disks with 4096-byte sectors (the second number of `diskinfo <disk>`) will most likely boot only through UEFI, the script warns about them.
    - `-x` - also install the debug sets (`base-dbg`, `lib32-dbg`, `kernel-dbg`).
    - `-N` - DNS servers for the new system, separated by commas.
    - `-E native` - create an additional encrypted dataset `<zpoolname>/encrypted` (aes-256-gcm), mounted at `/encrypted`. Off by default.
    - `-e` - file with the encryption passphrase in its first line (8-512 bytes). Without `-e`, the passphrase is taken from the `ZFS_ENCRYPT_PASSPHRASE` environment variable or asked for on the terminal.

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

- `install_mfsbsd_iso.sh`

        sh install_mfsbsd_iso.sh 
    or
 
        sh install_mfsbsd_iso.sh -m https://mfsbsd.vx.sk/files/iso/12/amd64/mfsbsd-12.2-RELEASE-amd64.iso -a 00eba73ac3a2940b533f2348da88d524 -p 'my_new_pass'
    Full syntax:
    ```
    # sh install_mfsbsd_iso.sh [-DhSUv] [-m url_iso -a md5_iso] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD'] [-s need_free_space]
    ```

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
