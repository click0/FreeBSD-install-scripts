# Набор скриптов для установки FreeBSD
Тут находится набор скриптов, предназначенные для гарантированной установки ОС FreeBSD.

### Состав
***
- `gozfs.sh` - скрипт для установки FreeBSD на ZFS. Размер блока выбирается ключом `-a` (`512b`, `4k` (по умолчанию) или `8k`).
- `install_mfsbsd_img_to_sda.sh` - скрипт для записи [MfsBSD](https://mfsbsd.vx.sk/) .img или .iso поверх целого диска работающей системы Linux: для rescue Linux и систем без GRUB. **Стирает диск**
- `install_mfsbsd_iso.sh` - скрипт для записи [MfsBSD](https://mfsbsd.vx.sk/) ISO _на работающую_ систему Linux
- `mfsbsd_repack.sh` - скрипт для перепаковки образа MfsBSD с добавлением сетевых настроек.
- `zfsnetkey` - rc-скрипт, который разблокирует зашифрованный датасет паролем из сети. Необязательный, `gozfs.sh` его не устанавливает.
- `archive/` - директория со старыми исходными скриптами.
- `untested/` - директория с нетестированными скриптами.

### Описание

Для установки используется стандартный образ MfsBSD, где есть приложение `tmux` и доступы `root/mfsroot`.  
Сами архивы FreeBSD нам в образе не нужны, мы их отдельно скачаем со своего или публичного http сервера.  
Доступы к новой системе, если в аргументах не задали новый пароль, после установки скриптом `gozfs.sh` - `root/mfsroot123`.  
Сам MfsBSD настраивает только IPv4 через DHCP. `install_mfsbsd_iso.sh` и `install_mfsbsd_img_to_sda.sh` передают ему также статический адрес IPv4, шлюз вне подсети (`/32`) и IPv6.

### Стратегии использования
***

##### Если работает DHCP

1. есть rescue FreeBSD с ZFS ==> ставим через `gozfs.sh`
2. есть rescue FreeBSD без ZFS ==> пишем MfsBSD.img сразу на /dev/ada0
3. есть возможность грузить ISO ==> грузим MfsBSD и внутри него ставим через `gozfs.sh`
4. есть установленная Linux ==> то через GRUB, ISO MfsBSD, kFreeBSD
5. есть rescue Linux ==> тогда в vKVM (статически слинкованный qemu) грузим ISO MfsBSD, пробрасываем /dev/sda, через ssh или VNC клиент устанавливаем с ISO систему, потом правим сеть и пробуем перегрузить хост машину.

##### Если **НЕ** работает DHCP

6. есть установленная Linux ==> то через GRUB, ISO MfsBSD, kFreeBSD
7. есть rescue FreeBSD с ZFS ==> перепаковываем MfsBSD.img и потом пишем этот образ на /dev/ada0
8. есть возможность грузить ISO ==> модифицируем MfsBSD ISO, грузимся с нашего образа и с него ставим систему через `gozfs.sh`

### Синтаксис скриптов

- `gozfs.sh`
  
        sh gozfs.sh -p vtbd0 -s4G -n zroot  
    или  
  
        sh gozfs.sh -p ada0 -p ada1 -s4G -n tank -m mirror -P "my_new_pass"
    или, для устаревших дисков с физическим сектором 512 байт:
  
        sh gozfs.sh -p ada0 -s4G -n tank -a 512b

    Полный синтаксис:
    ```
    # sh gozfs.sh -p <geom_provider> -s <swap_partition_size> -S <zfs_partition_size> -n <zpoolname> -f <ftphost>
    [ -m <zpool-raidmode> -d <distribution_dir> -D <destination_dir> -o <offset_end_disk> -a <ashift_disk> -B <boot_mode>
    -E <encryption_mode> -e <passphrase_file> -P <new_password> -t <timezone> -k <url_ssh_key_file> -K <url_ssh_key_dir>
    -w <swap_mode> -z <file_zfs_skeleton> -Z <url_file_zfs_skeleton> -x ]
    [ -g <gateway> [-i <iface>] -I <IP_address/mask> -N <dns1,dns2,...> ]
    ```

    Опции:
    - `-f` - URL каталога с `base.txz`, `kernel.txz` и `lib32.txz`. По умолчанию - FreeBSD 15.2-RELEASE. Скрипт проверяет доступность файлов до того, как трогать диски.
      - Подходит и релиз на GitHub: `-f https://github.com/<владелец>/<репозиторий>/releases/download/<тег>`, а для последнего релиза - `-f https://github.com/<владелец>/<репозиторий>/releases/latest/download`. Страница релиза (`.../releases/tag/<тег>`) и образ ISO не подходят.
      - В релизе должны быть отдельные файлы `base.txz`, `kernel.txz` и `lib32.txz`, все от одной версии FreeBSD. Для `-x` нужны ещё `base-dbg.txz`, `kernel-dbg.txz` и `lib32-dbg.txz`. `MANIFEST` необязательный: если он есть, скрипт сверяет SHA-256 каждого архива перед распаковкой, а если нет - предупреждает об этом и продолжает работу.
    - `-B` - режим загрузки: `auto` (по умолчанию), `bios`, `uefi` или `hybrid`. UEFI Secure Boot нужно отключить: загрузчик FreeBSD не подписан. Диски с секторами 4096 байт (второе число в `diskinfo <диск>`) скорее всего загрузятся только через UEFI, скрипт об этом предупреждает.
    - `-m` - тип пула: `stripe` (один диск или несколько без избыточности), `mirror`, `raidz` (не менее трёх дисков) или `raid10` (чётное количество дисков, не менее четырёх). Без `-m` один диск становится `stripe`, четыре диска - `raid10`, любое другое количество - одним зеркалом с ёмкостью одного диска.
    - `-w` - режим swap: `plain` (по умолчанию) или `mirror`. С `plain` у каждого диска свой swap размером `-s`: если умрёт диск, на котором swap занят, сервер может перестать работать, хотя пул уцелел. С `mirror` swap один, размером `-s`, он зеркалируется на все диски (`/dev/mirror/swap`), и сервер работает дальше.
    - `-x` - установить также отладочные наборы (`base-dbg`, `lib32-dbg`, `kernel-dbg`).
    - `-N` - DNS-серверы для новой системы, через запятую.
    - `-E native` - создать дополнительный зашифрованный датасет `<zpoolname>/encrypted` (aes-256-gcm) с точкой монтирования `/encrypted`. По умолчанию выключено.
    - `-e` - файл с паролем шифрования в первой строке (8-512 байт). Без `-e` пароль берётся из переменной окружения `ZFS_ENCRYPT_PASSPHRASE` или запрашивается в терминале.

    Пример с зеркальным swap:

        sh gozfs.sh -p ada0 -p ada1 -s4G -n tank -m mirror -w mirror

    Пример с шифрованием:

        sh gozfs.sh -p ada0 -s4G -n tank -E native -e /root/zfs.key

    - Шифруется только `/encrypted`. Корень, `/home`, `/var` и swap **не** шифруются.
    - Загрузка не ждёт пароль. После каждой загрузки нужно зайти по ssh и разблокировать датасет:

            zfs load-key tank/encrypted && zfs mount tank/encrypted

    - Это можно изменить на установленном сервере:
        - Спрашивать пароль на консоли во время загрузки (FreeBSD 15.x, на 13.x и 14.x не действует). Загрузка, а с ней и ssh, будет ждать ответа:

                sysrc zfskeys_enable=YES zfskeys_prompt_enable=YES

        - Читать пароль из файла на отдельном носителе, например на флешке, которую `/etc/fstab` монтирует в `/keymedia` (опции `ro,failok`). Не храните этот файл на дисках сервера, иначе шифрование не имеет смысла:

                zfs set keylocation=file:///keymedia/encrypted.key tank/encrypted
                sysrc zfskeys_enable=YES

          Без носителя сервер загрузится, а `/encrypted` останется заблокированным. Разблокировать вручную: `zfs load-key -L prompt tank/encrypted && zfs mount tank/encrypted`

        - Брать пароль с сервера в сети скриптом `zfsnetkey` из этого репозитория. Он работает в фоне: загрузка и ssh не ждут, даже если сервер ключа не отвечает:

                mkdir -p /usr/local/etc/rc.d
                fetch -o /usr/local/etc/rc.d/zfsnetkey https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/zfsnetkey
                chmod 555 /usr/local/etc/rc.d/zfsnetkey
                sysrc zfsnetkey_enable="YES"
                sysrc zfsnetkey_url="https://keys.example.com/server1"

          Используйте `https`, так как по `http` пароль можно перехватить по пути. Отдавайте файл только на IP-адрес этого сервера и не убирайте кавычки вокруг URL. Скрипт делает 30 попыток с паузой 10 секунд и пишет результат в `/var/log/messages`. Другой датасет задаёт `zfsnetkey_dataset`. Разблокировать вручную можно обычной командой, приведённой выше.

          Сертификат сервера ключа может быть самоподписанным. Создайте его на сервере ключа, а если в URL IP-адрес, вместо `DNS:keys.example.com` напишите `IP:192.0.2.10`:

                openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=keys.example.com" -addext "subjectAltName=DNS:keys.example.com" -keyout key.pem -out cert.pem

          Скопируйте на этот сервер только `cert.pem` как `/usr/local/etc/zfsnetkey.pem` (или сертификат собственного центра сертификации) и задайте:

                sysrc zfsnetkey_ca_file="/usr/local/etc/zfsnetkey.pem"

          Тогда никакой другой сертификат от сервера ключа не принимается, а остальная система этому сертификату не доверяет.

          Если сертификат в этом файле просрочен или истекает менее чем через 30 дней, скрипт при запуске пишет предупреждение в `/var/log/messages`: во время загрузки или после `service zfsnetkey start`. Для собственного центра сертификации он проверяет только сертификат центра, а не сервера ключа.

          Чтобы заменить сертификат без перерыва, сначала допишите новый к старому на этом сервере, а затем включите новый на сервере ключа. Старый уберите из файла позже:

                cat new.pem >> /usr/local/etc/zfsnetkey.pem

    - Пока датасет заблокирован, пустой каталог `/encrypted` защищён от записи (флаг `schg`), чтобы туда ничего не попало в открытом виде.

    Замена вышедшего из строя диска в пуле `mirror`, `raidz` или `raid10`. В примере `ada0` - новый пустой диск, не меньше старого, а `ada1` - исправный диск. Сначала проверьте названия командами `zpool status` и `gpart show -l`: **первая команда стирает `ada0`**.

    - Если сервер не загружается с новым пустым диском, выберите в порядке загрузки BIOS исправный диск.
    - Скопируйте разделы и задайте метки старого диска. `gpart show -l` показывает номера разделов и метки исправного диска: здесь 2 - swap, 3 - ZFS, а с `-B hybrid` это 3 и 4:

            gpart backup ada1 | gpart restore -F ada0
            gpart show -l ada1
            gpart modify -i 2 -l swap-ada0 ada0
            gpart modify -i 3 -l system-ada0 ada0

    - Установите загрузчик. Для BIOS:

            gpart bootcode -b /boot/pmbr -p /boot/gptzfsboot -i 1 ada0

      Для UEFI (с `-B hybrid` выполните и команду для BIOS, а здесь укажите `ada1p2` и `ada0p2`):

            dd if=/dev/ada1p1 of=/dev/ada0p1 bs=1m

    - Верните диск в пул, данные копируются в фоне:

            zpool replace tank gpt/system-ada0
            zpool status tank

    - Включите swap. С `-w plain`:

            swapon /dev/gpt/swap-ada0

      С `-w mirror`:

            gmirror forget swap
            gmirror insert swap /dev/gpt/swap-ada0

    Переход установленного сервера с `-w plain` на `-w mirror` без переустановки и без перезагрузки. В примере у сервера два диска, `ada0` и `ada1`. Разделы swap вашего сервера показывает `swapinfo`, в первой команде укажите их все. Объём swap будет равен одному разделу, а не сумме всех.

    - Выключите swap и создайте зеркало. Всё, что лежит в swap, должно поместиться в свободную память. Если команда выведет ошибку, включите swap снова командой `swapon -a` и **дальше не продолжайте**:

            swapoff -a && kldload -n geom_mirror && gmirror label -F -b prefer swap /dev/gpt/swap-ada0 /dev/gpt/swap-ada1

    - Включите зеркало при загрузке, замените swap в `/etc/fstab` (старый файл останется как `/etc/fstab.bak`), включите новый swap и назначьте его для аварийных дампов ядра:

            sysrc -f /boot/loader.conf geom_mirror_load="YES"
            sed -i .bak '/gpt\/swap-/d' /etc/fstab
            echo '/dev/mirror/swap none swap sw 0 0' >> /etc/fstab
            swapon -a
            service dumpon restart

    - Проверьте результат: зеркало должно быть `COMPLETE`, а `/dev/mirror/swap` - единственным swap:

            gmirror status swap
            swapinfo

- `install_mfsbsd_iso.sh`

        sh install_mfsbsd_iso.sh
    или
 
        sh install_mfsbsd_iso.sh -m https://mfsbsd.vx.sk/files/iso/12/amd64/mfsbsd-12.2-RELEASE-amd64.iso -a 00eba73ac3a2940b533f2348da88d524 -p 'my_new_pass'
    Полный синтаксис:
    ```
    # sh install_mfsbsd_iso.sh [-DhSUv] [-m url_iso -a checksum] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD'] [-s need_free_space]
    ```

    - `-a` — контрольная сумма ISO, md5 или sha256. Для стандартных образов она не нужна.
    - Сетевые настройки берутся из работающей Linux. Перед перезагрузкой проверьте таблицу, которую печатает скрипт.
    - MfsBSD запускается один раз: следующая перезагрузка возвращает Linux. Отменить запуск до перезагрузки (в RHEL и подобных — `grub2-editenv` и `/boot/grub2/grubenv`):

            grub-editenv /boot/grub/grubenv unset mfsbsd_once

    - Если сеть Linux идёт через мост (bridge) или bond, скрипт сам находит сетевую карту. Если карт несколько, выберите одну ключом `-i`. Если сеть идёт через тегированный VLAN, скрипт останавливается: MfsBSD остался бы без сети.
    - UEFI: Secure Boot должен быть выключен. GRUB из RHEL 8 и его клонов не может запустить загрузчик FreeBSD, там это делает прошивка сервера, тоже один раз (через `efibootmgr`). Отменить запуск: `efibootmgr -N`.

- `install_mfsbsd_img_to_sda.sh`

        wget https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/install_mfsbsd_iso.sh
        wget https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/install_mfsbsd_img_to_sda.sh
        sh install_mfsbsd_img_to_sda.sh -d sda -p 'my_new_pass'
    Полный синтаксис:
    ```
    # sh install_mfsbsd_img_to_sda.sh [-DhkSvy] [-d disk] [-m url_img -a checksum] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD']
    ```
    - **Всё, что есть на диске, будет потеряно.** Скрипт показывает диск и просит набрать его имя, `-y` отключает вопрос. Затем записывает образ, сверяет с ним диск и сразу перезагружает сервер.
    - `-d` можно не указывать, если диск в сервере один. Если дисков несколько, выберите тот, с которого сервер загружается.
    - Linux на программном RAID (`md`): скрипт сам берёт тот диск RAID, который первый в порядке загрузки BIOS или UEFI, и показывает его перед вопросом. Другой можно указать через `-d`. Диск выходит из RAID, на него записывается MfsBSD. Если RAID не может работать без этого диска (RAID 0 или неполный массив), скрипт об этом предупредит: все его данные будут потеряны. На остальных дисках RAID данные остаются, но вместо GRUB там будет небольшой загрузчик: с какого бы диска сервер ни стартовал, запустится система с первого диска – и MfsBSD, и FreeBSD после `gozfs.sh`. Для UEFI на этих дисках должен быть раздел EFI; их старый загрузчик запускается, если ни на одном диске нет FreeBSD. Исходный код загрузчика – в `raid_boot/`.
    - Не каждый BIOS сообщает Linux свой порядок дисков. Тогда скрипт берёт порядок контроллеров и портов и пишет об этом.
    - Второй файл нужен в той же директории: функции у скриптов общие.
    - Сетевые настройки и пароль записываются в образ. Ключ `-k` оставляет готовые настройки вашего собственного образа.
    - `-m` принимает и `.img`, и `.iso`. ISO запускается только с CD, поэтому скрипт добавляет к нему загрузчик для диска, для BIOS и UEFI, как это делает FreeBSD в своих ISO. Образ должен полностью поместиться в память сервера.
    - MfsBSD остаётся на диске и запускается после каждой перезагрузки, пока вы не установите FreeBSD скриптом `gozfs.sh`.
    - UEFI: Secure Boot должен быть выключен. Диски с секторами 4096 байт не поддерживаются.

- остальные скрипты без аргументов


###### Untested
    https://sysadmin.pm/takeover-sh/
    Convert_UFS_to_ZFS.sh

###### Исходные ресурсы:
- [freebsd_81_zfs_install.sh](https://github.com/clickbg/scripts/blob/c5c90b8475ba32337de9fdb8808113d32f922454/FreeBSD/freebsd_81_zfs_install.sh)  
- [MfsBSD and kFreeBSD](https://forums.freebsd.org/threads/tip-booting-mfsbsd-iso-file-from-grub2-depenguination.46480/)

###### Deprecated:
- `mfsbsd_repack.sh`

#### Автор:

- Vladislav V. Prodan `<github.com/click0>`

### 🤝 Contributing

Contributions, issues and feature requests are welcome!<br />Feel free to check [issues page](https://github.com/click0/FreeBSD-install-scripts/issues).

### Show your support

Give a ⭐ if this project helped you!

<a href="https://www.buymeacoffee.com/click0" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-orange.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>
