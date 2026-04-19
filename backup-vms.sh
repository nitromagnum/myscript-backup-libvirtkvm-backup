#!/bin/bash

# Дата год-месяц-день
data=$(date +%Y-%m-%d)
# Временная метка для папки бэкапа
backup_timestamp=$(date +%Y-%m-%d_%H-%M-%S)
# Временная метка для лога
timestamp=$(date +%Y-%m-%d_%H-%M-%S)
# Папка для бэкапов
backup_dir=/mnt/tmp_backup

# Имя хоста для уникальной папки на SMB сервере
HOSTNAME=$(hostname -s)
# Или используйте полное имя: HOSTNAME=$(hostname)

# Список работающих VM
vm_list=$(virsh list | grep running | awk '{print $2}')
# Список VM, заданных вручную, через пробел
#vm_list=(srv3)

# Папка для логов
log_dir=/var/log/kvmbackup
# Лог файл (новый на каждый запуск)
logfile="$log_dir/backup-$timestamp.log"
# Создаем папку для логов если её нет
mkdir -p $log_dir

# Функция для логирования с временной меткой
log_message() {
    local message="$(date +%Y-%m-%d_%H-%M-%S) $1"
    echo "$message" >> $logfile
    echo "$message"
}

# Записываем первую строку в новый лог
log_message "========== Starting backup script =========="
log_message "Log file: $logfile"

# Удаляем логи старше 3 месяцев (30 дней)
echo "Cleaning up old logs (older than 30 days)..."
find $log_dir -name "backup-*.log" -type f -mtime +30 -delete

# Создаем папку для бэкапов
mkdir -p $backup_dir
log_message "Created/Verified $backup_dir"

# Проверяем, не смонтировано ли что-то в $backup_dir
if mountpoint -q $backup_dir; then
    log_message "WARNING: $backup_dir is already a mount point"
    # Опционально: можно размонтировать существующую папку
    # log_message "Attempting to unmount existing mount..."
    # sudo umount $backup_dir >>$logfile 2>&1
fi

# Создание файла с учетными данными
cat > /root/.smbcredentials << EOF
username=****
password=****
EOF
log_message "Created credentials file"

# Монтирование сетевой папки с именем хоста
smb_path="//192.168.1.240/VMsBackup/$HOSTNAME"
log_message "Attempting to mount: $smb_path"

# Проверяем, не смонтирована ли уже папка
if mountpoint -q $backup_dir; then
    log_message "Network share already mounted at $backup_dir, using existing mount"
else
    # Пытаемся смонтировать
    if sudo mount -t cifs -o credentials=/root/.smbcredentials,file_mode=0777,dir_mode=0777 $smb_path $backup_dir >>$logfile 2>&1; then
        log_message "Successfully mounted $smb_path to $backup_dir"
    else
        log_message "ERROR: Failed to mount network share"
        # Проверяем, возможно папка уже смонтирована но mountpoint не распознал
        if mount | grep -q "$backup_dir"; then
            log_message "WARNING: Share appears to be mounted despite mountpoint check, continuing..."
        else
            rm -f /root/.smbcredentials
            exit 1
        fi
    fi
fi

# Бэкап каждой ВМ из списка
for activevm in $vm_list; do
    log_message "========== Processing VM: $activevm =========="

    # Создаем папку для ВМ
    mkdir -p $backup_dir/$activevm
    log_message "Created directory $backup_dir/$activevm"

    # Удаляем старые бэкапы (старше 3 дней)
    log_message "Deleting files older than 2 days in $backup_dir/$activevm"
    find $backup_dir/$activevm -type f -mtime +3 -delete >>$logfile 2>&1

    # Выключаем машину
    log_message "Shutting down VM $activevm"
    virsh shutdown --mode agent $activevm >>$logfile 2>&1

    # Проверяем статус через virsh domstate
    vmStatus=$(virsh domstate $activevm 2>/dev/null | tr '[:upper:]' '[:lower:]')

    # ждем пока машина завершит работу
    while [ "$vmStatus" != "shut off" ]; do
        log_message "Wait shutting down $activevm current status: $vmStatus"
        sleep 5
        vmStatus=$(virsh domstate $activevm 2>/dev/null | tr '[:upper:]' '[:lower:]')
    done

    log_message "VM $activevm is shut off, starting backup"

    # Бэкапим конфигурацию
    log_message "Backing up configuration for $activevm"
    if virsh dumpxml $activevm > $backup_dir/$activevm/$activevm-$data.xml; then
        log_message "Configuration saved: $activevm-$data.xml"
    else
        log_message "ERROR: Failed to backup configuration for $activevm"
    fi

    # Получаем список дисков ВМ
    log_message "Checking disks for VM: $activevm"
    disk_paths=($(virsh domblklist $activevm | grep -E 'vd' | awk '{print $2}'))

    if [ ${#disk_paths[@]} -eq 0 ]; then
        log_message "WARNING: No disks found for VM $activevm"
    else
        log_message "Found ${#disk_paths[@]} disk(s):"
        for path in "${disk_paths[@]}"; do
            # Показываем имя диска и его размер
            if [[ "$path" =~ ^/dev/ ]]; then
                disk_size=$(lsblk -b -n -o SIZE "$path" 2>/dev/null | numfmt --to=iec 2>/dev/null || echo "unknown")
            else
                disk_size=$(du -sh "$path" 2>/dev/null | cut -f1 || echo "unknown")
            fi
            log_message "  - $(basename $path) ($path) [$disk_size]"
        done
    fi
    sleep 2

    # Бэкапим каждый диск
    for path in "${disk_paths[@]}"; do
        log_message "Starting backup of disk: $path"

        # Вычленяем имя файла из пути
        filename=$(basename $path)
        backup_file="$backup_dir/$activevm/$filename-$data.gz"

        # Бэкапим диск с помощью dd и pigz
        log_message "Creating backup: $backup_file"
        dd if=$path bs=4M | pigz -p6 -c > $backup_file

        # Проверяем успешность выполнения
        if [ ${PIPESTATUS[0]} -eq 0 ]; then
            # Получаем размер созданного файла
            file_size=$(du -h $backup_file | cut -f1)
            log_message "SUCCESS: Disk $filename backed up successfully (size: $file_size)"
        else
            log_message  "ERROR: Failed to backup disk $filename"
        fi

        sleep 2
    done

    log_message "Finished backup for $activevm"

    # Включаем машину обратно
    log_message  "Starting VM $activevm"
    if virsh start $activevm >>$logfile 2>&1; then
       sleep 3
       # Проверяем, что ВМ запустилась
       newStatus=$(virsh domstate $activevm 2>/dev/null | tr '[:upper:]' '[:lower:]')
       log_message "SUCCESS: VM $activevm started successfully, current status: $newStatus"
    else
       log_message "ERROR: failed to start VM $activevm"
    fi
done

sleep 2

# Отмонтируем сетевую папку
sleep 2
if umount $backup_dir >> $logfile 2>&1; then
    log_message "Unmounted $backup_dir"
else
    log_message "ERROR: Failed to unmount $backup_dir"
fi

# Удаляем папку бэкапа
##rmdir $backup_dir >>$logfile 2>&1
##log_message "Removed directory $backup_dir"

# Удаляем файл с учетными данными
rm -f '/root/.smbcredentials'
log_message "Removed credentials file"

log_message "========== Backup script completed for $vm_list =========="

# Создаем символическую ссылку на последний лог для удобства
ln -sf $logfile $log_dir/last-backup.log

# Выводим информацию о логе на экран
echo "Backup script completed. Log file: $logfile"
echo "Last backup log: $log_dir/last-backup.log"

