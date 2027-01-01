# Набір скриптів для встановлення FreeBSD
Тут знаходиться набір скриптів, призначених для гарантованого встановлення ОС FreeBSD.

### Склад
***
- `gozfs.sh` - скрипт для встановлення FreeBSD на ZFS. Розмір блоку обирається ключем `-a` (`512b`, `4k` (за замовчуванням) або `8k`).
- `install_mfsbsd_img_to_sda.sh` - скрипт для запису [MfsBSD](https://mfsbsd.vx.sk/) .img або .iso поверх цілого диска працюючої системи Linux: для rescue Linux і систем без GRUB. **Стирає диск**
- `install_mfsbsd_iso.sh` - скрипт для запису [MfsBSD](https://mfsbsd.vx.sk/) ISO _на працюючу_ систему Linux
- `mfsbsd_repack.sh` - скрипт для перепакування образу MfsBSD з додаванням мережевих налаштувань.
- `zfsnetkey` - rc-скрипт, який розблоковує зашифрований датасет паролем із мережі. Необов'язковий, `gozfs.sh` його не встановлює.
- `archive/` - директорія зі старими вихідними скриптами.
- `untested/` - директорія з нетестованими скриптами.

### Опис

Для встановлення використовується стандартний образ MfsBSD, де є застосунок `tmux` та доступи `root/mfsroot`.
Самі архіви FreeBSD нам в образі не потрібні, ми їх окремо завантажимо зі свого або публічного http сервера.
Доступи до нової системи, якщо в аргументах не задали новий пароль, після встановлення скриптом `gozfs.sh` - `root/mfsroot123`.
Сам MfsBSD налаштовує лише IPv4 через DHCP. `install_mfsbsd_iso.sh` та `install_mfsbsd_img_to_sda.sh` передають йому також статичну адресу IPv4, шлюз поза підмережею (`/32`) та IPv6.

### Стратегії використання
***

##### Якщо працює DHCP

1. є rescue FreeBSD з ZFS ==> ставимо через `gozfs.sh`
2. є rescue FreeBSD без ZFS ==> пишемо MfsBSD.img одразу на /dev/ada0
3. є можливість завантажити ISO ==> завантажуємо MfsBSD і всередині нього ставимо через `gozfs.sh`
4. є встановлена Linux ==> то через GRUB, ISO MfsBSD, kFreeBSD
5. є rescue Linux ==> тоді у vKVM (статично злінкований qemu) завантажуємо ISO MfsBSD, прокидаємо /dev/sda, через ssh або VNC клієнт встановлюємо з ISO систему, потім виправляємо мережу і пробуємо перезавантажити хост машину.

##### Якщо **НЕ** працює DHCP

6. є встановлена Linux ==> то через GRUB, ISO MfsBSD, kFreeBSD
7. є rescue FreeBSD з ZFS ==> перепаковуємо MfsBSD.img і потім пишемо цей образ на /dev/ada0
8. є можливість завантажити ISO ==> модифікуємо MfsBSD ISO, завантажуємося з нашого образу і з нього ставимо систему через `gozfs.sh`

### Синтаксис скриптів

- `gozfs.sh`

        sh gozfs.sh -p vtbd0 -s4G -n zroot
    або

        sh gozfs.sh -p ada0 -p ada1 -s4G -n tank -m mirror -P "my_new_pass"
    або, для застарілих дисків з фізичним сектором 512 байт:

        sh gozfs.sh -p ada0 -s4G -n tank -a 512b

    Повний синтаксис:
    ```
    # sh gozfs.sh -p <geom_provider> -s <swap_partition_size> -S <zfs_partition_size> -n <zpoolname> -f <ftphost>
    [ -m <zpool-raidmode> -d <distribution_dir> -D <destination_dir> -o <offset_end_disk> -a <ashift_disk> -B <boot_mode>
    -E <encryption_mode> -e <passphrase_file> -P <new_password> -t <timezone> -k <url_ssh_key_file> -K <url_ssh_key_dir>
    -w <swap_mode> -z <file_zfs_skeleton> -Z <url_file_zfs_skeleton> -x ]
    [ -g <gateway> [-i <iface>] -I <IP_address/mask> -N <dns1,dns2,...> ]
    ```

    Опції:
    - `-f` - URL каталогу з `base.txz`, `kernel.txz` та `lib32.txz`. За замовчуванням - FreeBSD 15.2-RELEASE. Скрипт перевіряє доступність файлів до того, як чіпати диски.
      - Підходить і реліз на GitHub: `-f https://github.com/<власник>/<репозиторій>/releases/download/<тег>`, а для останнього релізу - `-f https://github.com/<власник>/<репозиторій>/releases/latest/download`. Сторінка релізу (`.../releases/tag/<тег>`) та образ ISO не підходять.
      - У релізі мають бути окремі файли `base.txz`, `kernel.txz` та `lib32.txz`, усі від однієї версії FreeBSD. Для `-x` потрібні ще `base-dbg.txz`, `kernel-dbg.txz` та `lib32-dbg.txz`. `MANIFEST` необов'язковий: якщо він є, скрипт звіряє SHA-256 кожного архіву перед розпакуванням, а якщо немає - попереджає про це і продовжує роботу.
    - `-B` - режим завантаження: `auto` (за замовчуванням), `bios`, `uefi` або `hybrid`. UEFI Secure Boot треба вимкнути: завантажувач FreeBSD не підписаний. Диски з секторами 4096 байтів (друге число у `diskinfo <диск>`) найімовірніше завантажаться лише через UEFI, скрипт про це попереджає.
    - `-m` - тип пулу: `stripe` (один диск або кілька без надлишковості), `mirror`, `raidz` (щонайменше три диски) або `raid10` (парна кількість дисків, щонайменше чотири). Без `-m` один диск стає `stripe`, чотири диски - `raid10`, будь-яка інша кількість - одним дзеркалом з місткістю одного диска.
    - `-w` - режим swap: `plain` (за замовчуванням) або `mirror`. З `plain` кожен диск має власний swap розміром `-s`: якщо помре диск, на якому swap зайнятий, сервер може перестати працювати, хоча пул уцілів. З `mirror` swap один, розміром `-s`, він дзеркалиться на всі диски (`/dev/mirror/swap`), і сервер працює далі.
    - `-x` - встановити також налагоджувальні набори (`base-dbg`, `lib32-dbg`, `kernel-dbg`).
    - `-N` - DNS-сервери для нової системи, через кому.
    - `-E native` - створити додатковий зашифрований датасет `<zpoolname>/encrypted` (aes-256-gcm) з точкою монтування `/encrypted`. За замовчуванням вимкнено.
    - `-e` - файл з паролем шифрування у першому рядку (8-512 байт). Без `-e` пароль береться зі змінної середовища `ZFS_ENCRYPT_PASSPHRASE` або запитується в терміналі.

    Приклад із дзеркальним swap:

        sh gozfs.sh -p ada0 -p ada1 -s4G -n tank -m mirror -w mirror

    Приклад із шифруванням:

        sh gozfs.sh -p ada0 -s4G -n tank -E native -e /root/zfs.key

    - Шифрується лише `/encrypted`. Корінь, `/home`, `/var` та swap **не** шифруються.
    - Завантаження не чекає на пароль. Після кожного завантаження треба зайти через ssh і розблокувати датасет:

            zfs load-key tank/encrypted && zfs mount tank/encrypted

    - Це можна змінити на встановленому сервері:
        - Питати пароль на консолі під час завантаження (FreeBSD 15.x, на 13.x і 14.x не діє). Завантаження, а з ним і ssh, чекатиме на відповідь:

                sysrc zfskeys_enable=YES zfskeys_prompt_enable=YES

        - Читати пароль з файлу на окремому носії, наприклад на флешці, яку `/etc/fstab` монтує в `/keymedia` (опції `ro,failok`). Не тримайте цей файл на дисках сервера, інакше шифрування не має сенсу:

                zfs set keylocation=file:///keymedia/encrypted.key tank/encrypted
                sysrc zfskeys_enable=YES

          Без носія сервер завантажиться, а `/encrypted` лишиться заблокованим. Розблокувати вручну: `zfs load-key -L prompt tank/encrypted && zfs mount tank/encrypted`

        - Брати пароль із сервера в мережі скриптом `zfsnetkey` з цього репозиторію. Він працює у фоні: завантаження і ssh не чекають, навіть якщо сервер ключа не відповідає:

                mkdir -p /usr/local/etc/rc.d
                fetch -o /usr/local/etc/rc.d/zfsnetkey https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/zfsnetkey
                chmod 555 /usr/local/etc/rc.d/zfsnetkey
                sysrc zfsnetkey_enable="YES"
                sysrc zfsnetkey_url="https://keys.example.com/server1"

          Використовуйте `https`, бо через `http` пароль можна перехопити дорогою. Віддавайте файл лише на IP-адресу цього сервера й не прибирайте лапки навколо URL. Скрипт робить 30 спроб із паузою 10 секунд і пише результат у `/var/log/messages`. Інший датасет задає `zfsnetkey_dataset`. Розблокувати вручну можна звичайною командою, наведеною вище.

          Сертифікат сервера ключа може бути самопідписаним. Створіть його на сервері ключа, а якщо в URL IP-адреса, замість `DNS:keys.example.com` напишіть `IP:192.0.2.10`:

                openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=keys.example.com" -addext "subjectAltName=DNS:keys.example.com" -keyout key.pem -out cert.pem

          Скопіюйте на цей сервер лише `cert.pem` як `/usr/local/etc/zfsnetkey.pem` (або сертифікат власного центру сертифікації) і задайте:

                sysrc zfsnetkey_ca_file="/usr/local/etc/zfsnetkey.pem"

          Тоді жоден інший сертифікат від сервера ключа не приймається, а решта системи цьому сертифікату не довіряє.

          Якщо сертифікат у цьому файлі прострочений або закінчується менш ніж за 30 днів, скрипт під час запуску пише попередження в `/var/log/messages`: під час завантаження або після `service zfsnetkey start`. Для власного центру сертифікації він перевіряє лише сертифікат центру, а не сервера ключа.

          Щоб замінити сертифікат без перерви, спершу допишіть новий до старого на цьому сервері, а потім увімкніть новий на сервері ключа. Старий приберіть із файла згодом:

                cat new.pem >> /usr/local/etc/zfsnetkey.pem

    - Поки датасет заблокований, порожній каталог `/encrypted` захищений від запису (прапорець `schg`), щоб туди нічого не потрапило у відкритому вигляді.

    Заміна диска, що вийшов з ладу, у пулі `mirror`, `raidz` або `raid10`. У прикладі `ada0` - новий порожній диск, не менший за старий, а `ada1` - справний диск. Спершу перевірте назви командами `zpool status` і `gpart show -l`: **перша команда стирає `ada0`**.

    - Якщо сервер не завантажується з новим порожнім диском, виберіть у порядку завантаження BIOS справний диск.
    - Скопіюйте розділи й задайте мітки старого диска. `gpart show -l` показує номери розділів і мітки справного диска: тут 2 - swap, 3 - ZFS, а з `-B hybrid` це 3 і 4:

            gpart backup ada1 | gpart restore -F ada0
            gpart show -l ada1
            gpart modify -i 2 -l swap-ada0 ada0
            gpart modify -i 3 -l system-ada0 ada0

    - Встановіть завантажувач. Для BIOS:

            gpart bootcode -b /boot/pmbr -p /boot/gptzfsboot -i 1 ada0

      Для UEFI (з `-B hybrid` виконайте й команду для BIOS, а тут вкажіть `ada1p2` і `ada0p2`):

            dd if=/dev/ada1p1 of=/dev/ada0p1 bs=1m

    - Поверніть диск у пул, дані копіюються у фоні:

            zpool replace tank gpt/system-ada0
            zpool status tank

    - Увімкніть swap. З `-w plain`:

            swapon /dev/gpt/swap-ada0

      З `-w mirror`:

            gmirror forget swap
            gmirror insert swap /dev/gpt/swap-ada0

    Перехід встановленого сервера з `-w plain` на `-w mirror` без перевстановлення і без перезавантаження. У прикладі сервер має два диски, `ada0` і `ada1`. Розділи swap вашого сервера показує `swapinfo`, у першій команді вкажіть їх усі. Обсяг swap дорівнюватиме одному розділу, а не сумі всіх.

    - Вимкніть swap і створіть дзеркало. Усе, що лежить у swap, має вміститися у вільну пам'ять. Якщо команда виведе помилку, увімкніть swap знову командою `swapon -a` і **далі не продовжуйте**:

            swapoff -a && kldload -n geom_mirror && gmirror label -F -b prefer swap /dev/gpt/swap-ada0 /dev/gpt/swap-ada1

    - Увімкніть дзеркало при завантаженні, замініть swap у `/etc/fstab` (старий файл залишиться як `/etc/fstab.bak`), увімкніть новий swap і призначте його для аварійних дампів ядра:

            sysrc -f /boot/loader.conf geom_mirror_load="YES"
            sed -i .bak '/gpt\/swap-/d' /etc/fstab
            echo '/dev/mirror/swap none swap sw 0 0' >> /etc/fstab
            swapon -a
            service dumpon restart

    - Перевірте результат: дзеркало має бути `COMPLETE`, а `/dev/mirror/swap` - єдиним swap:

            gmirror status swap
            swapinfo

- `install_mfsbsd_iso.sh`

        sh install_mfsbsd_iso.sh
    або

        sh install_mfsbsd_iso.sh -m https://mfsbsd.vx.sk/files/iso/12/amd64/mfsbsd-12.2-RELEASE-amd64.iso -a 00eba73ac3a2940b533f2348da88d524 -p 'my_new_pass'
    Повний синтаксис:
    ```
    # sh install_mfsbsd_iso.sh [-DhSUv] [-m url_iso -a checksum] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD'] [-s need_free_space]
    ```

    - `-a` - контрольна сума ISO, md5 або sha256. Для стандартних образів вона не потрібна.
    - Мережеві налаштування беруться з працюючої Linux. Перед перезавантаженням перевірте таблицю, яку друкує скрипт.
    - MfsBSD запускається один раз: наступне перезавантаження повертає Linux. Скасувати запуск до перезавантаження (у RHEL та подібних — `grub2-editenv` і `/boot/grub2/grubenv`):

            grub-editenv /boot/grub/grubenv unset mfsbsd_once

    - Якщо мережа Linux іде через міст (bridge) або bond, скрипт сам знаходить мережеву карту. Якщо карт кілька, оберіть одну ключем `-i`. Якщо мережа йде через тегований VLAN, скрипт зупиняється: MfsBSD залишився б без мережі.
    - UEFI: Secure Boot має бути вимкнено. GRUB з RHEL 8 та його клонів не може запустити завантажувач FreeBSD, там це робить прошивка сервера, теж один раз (через `efibootmgr`). Скасувати запуск: `efibootmgr -N`.

- `install_mfsbsd_img_to_sda.sh`

        wget https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/install_mfsbsd_iso.sh
        wget https://raw.githubusercontent.com/click0/FreeBSD-install-scripts/master/install_mfsbsd_img_to_sda.sh
        sh install_mfsbsd_img_to_sda.sh -d sda -p 'my_new_pass'
    Повний синтаксис:
    ```
    # sh install_mfsbsd_img_to_sda.sh [-DhkSvy] [-d disk] [-m url_img -a checksum] [-H your_hostname] [-i network_iface] [-I freebsd_iface] [-p 'myPassW0rD']
    ```
    - **Усе, що є на диску, буде втрачено.** Скрипт показує диск і просить набрати його ім'я, `-y` вимикає запитання. Потім записує образ, звіряє з ним диск і одразу перезавантажує сервер.
    - `-d` можна не вказувати, якщо диск у сервері один. Якщо дисків кілька, оберіть той, з якого сервер завантажується.
    - Linux на програмному RAID (`md`): скрипт сам бере той диск RAID, який перший у порядку завантаження BIOS чи UEFI, і показує його перед запитанням. Інший можна вказати через `-d`. Диск виходить із RAID, на нього записується MfsBSD. Якщо RAID не може працювати без цього диска (RAID 0 або неповний масив), скрипт про це попередить: усі його дані буде втрачено. На решті дисків RAID дані лишаються, але замість GRUB там буде невеликий завантажувач: з якого б диска сервер не стартував, запуститься система з першого диска – і MfsBSD, і FreeBSD після `gozfs.sh`. Для UEFI на цих дисках має бути розділ EFI; їхній старий завантажувач запускається, якщо на жодному диску немає FreeBSD. Вихідний код завантажувача – у `raid_boot/`.
    - Не кожен BIOS повідомляє Linux свій порядок дисків. Тоді скрипт бере порядок контролерів і портів і пише про це.
    - Другий файл потрібен у тій самій директорії: функції у скриптів спільні.
    - Мережеві налаштування та пароль записуються в образ. Ключ `-k` залишає готові налаштування вашого власного образу.
    - `-m` приймає і `.img`, і `.iso`. ISO запускається лише з CD, тому скрипт додає до нього завантажувач для диска, для BIOS і UEFI, як це робить FreeBSD у своїх ISO. Образ має повністю вміститися в пам'ять сервера.
    - MfsBSD залишається на диску й запускається після кожного перезавантаження, доки ви не встановите FreeBSD скриптом `gozfs.sh`.
    - UEFI: Secure Boot має бути вимкнено. Диски із секторами 4096 байтів не підтримуються.

- решта скриптів без аргументів


###### Untested
    https://sysadmin.pm/takeover-sh/
    Convert_UFS_to_ZFS.sh

###### Вихідні ресурси:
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
