# Восстановление виртуальной машины из резервной копии

Восстановление виртуальной машины из резервной копии, созданной вашим скриптом, — это процесс, 
обратный созданию бэкапа. Он состоит из трех основных шагов: восстановление дисков, 
восстановление конфигурации и регистрация ВМ в KVM.

Ниже представлена пошаговая инструкция.

---

## Шаг 1: Подготовка окружения

Сначала необходимо подключить сетевую папку с вашим бэкапом и перейти в каталог нужной виртуальной машины.

```bash
# 1. Создайте временную папку для подключения бэкапа (если ее нет)
mkdir -p /mnt/restore

# 2. Подключите сетевую папку с бэкапами
#    (используйте те же учетные данные, что и в скрипте)
mount -t cifs -o credentials=/root/.smbcredentials,file_mode=0777,dir_mode=0777 //192.168.1.240/VMsBackup/rapidvmsbackup /mnt/restore

# 3. Перейдите в каталог с бэкапом нужной ВМ
#    (замените srv3_2026-04-18_12-39-28 на нужную папку)
cd /mnt/restore/srv3_2026-04-18_12-39-28
```

> **Примечание:** Убедитесь, что целевая ВМ в данный момент не работает и не определена в
системе, чтобы избежать конфликтов. При необходимости удалите старую ВМ командами.
$ virsh destroy <vm_name> и virsh undefine <vm_name>

## Шаг 2: Восстановление дисков

Ваш бэкап создает сжатые образы дисков. Восстановить их можно так же, как и создавали — через dd, но теперь наоборот: читаем из сжатого файла и пишем в устройство LVM.


> **Примечание:** Посмотреть целевые диски можно командой.
virsh domblklist <vm_name>
```bash
root@rapid:/home/maxim# virsh domblklist srv3
 Target   Source
--------------------------------------------------
 vda      /dev/vg00/dick_C
 vdb      /dev/vg00/srv3_disk_d
 hdb      /var/lib/libvirt/images/virtio-win.iso
```
В вашем примере это /dev/vg00/dick_C и /dev/vg00/srv3_disk_d.
Если их нет — создайте командой: lvcreate -L <размер> vg00 -n <имя>

##### Восстановление дисков из сжатых архивов
```bash
# 1. Восстанавливаем первый диск (dick_C)
#    Команда читает сжатый файл через pigz и записывает его в LVM-том
pigz -d -c dick_C-2026-04-17.gz | dd of=/dev/vg00/dick_C bs=4M status=progress

# 2. Восстанавливаем второй диск (srv3_disk_d)
pigz -d -c srv3_disk_d-2026-04-17.gz | dd of=/dev/vg00/srv3_disk_d bs=4M status=progress
```
> **Примечание:** В этой команде используется pigz -d, чтобы распаковать архив.
Параметр status=progress покажет прогресс восстановления.

## Шаг 3: Восстановление конфигурации ВМ и ее запуск

```bash
# 1. Импортируем конфигурацию ВМ из XML-файла
#    (файл должен называться как srv3-2026-04-17.xml)
virsh define srv3-2026-04-17.xml

# 2. Проверяем, что ВМ появилась в списке и находится в состоянии "shut off"
virsh list --all | grep srv3

# 3. Запускаем восстановленную виртуальную машину
virsh start srv3

# 4. (Опционально) Настраиваем автозапуск ВМ при старте хоста
virsh autostart srv3
```

# Полный пример восстановления

```bash
# Подготовка
mkdir -p /mnt/restore
mount -t cifs -o credentials=/root/.smbcredentials,file_mode=0777,dir_mode=0777 //192.168.1.240/VMsBackup/rapidvmsbackup /mnt/restore
cd /mnt/restore/srv3_2026-04-17_12-39-28

# Восстановление дисков
pigz -d -c dick_C-2026-04-17.gz | dd of=/dev/vg00/dick_C bs=4M status=progress
pigz -d -c srv3_disk_d-2026-04-17.gz | dd of=/dev/vg00/srv3_disk_d bs=4M status=progress

# Регистрация и запуск
virsh define srv3-2026-04-17.xml
virsh start srv3
virsh autostart srv3
```

---

# Устранение неполадок

## Проблема: Невозможно подключить сетевую папку

```bash
# Проверьте наличие файла с учетными данными
cat /root/.smbcredentials
# Формат файла:
# username=your_username
# password=your_password
```

## Стандартный лог ВМ
```bash
# Посмотреть последние сообщения об ошибках ВМ
cat /var/log/libvirt/qemu/<имя_ВМ>.log
```

# Требования

Для успешного восстановления убедитесь, что в системе установлены необходимые пакеты:
```bash
# Debian/Ubuntu
apt-get install pigz cifs-utils libvirt-clients

# CentOS/RHEL/Rocky
yum install pigz cifs-utils libvirt-client
```
