Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'

if (-not ('SecretFolders.VirtualDisk' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'VirtualDisk.cs')
}
if (-not ('SecretFolders.ProfileCrypto' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'ProfileCrypto.cs')
}

function Get-SpyDrives {
    [IO.DriveInfo]::GetDrives() | Where-Object {
        $_.DriveType -in @('Fixed', 'Removable') -and $_.IsReady -and $_.DriveFormat -eq 'NTFS'
    } | Sort-Object Name
}

function Get-SpyProfilePath([string]$Root, [string]$Login) {
    $path = Join-Path (Join-Path $Root 'GS.SPY.Data') $Login
    foreach ($part in (Split-Path $path), $path) {
        $entry = Get-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        if ($entry -and (-not $entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw 'Каталог профиля должен быть обычной папкой.'
        }
    }
    $path
}

function Read-SpyProfileRecord([string]$Directory) {
    $file = Get-Item -LiteralPath (Join-Path $Directory 'profile.spy') -Force
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.Length -gt 4096) {
        throw 'Недействительный файл профиля.'
    }
    $record = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($record.Version -ne 1) { throw 'Неизвестная версия профиля.' }
    $record
}

function Get-SpyLogin([string]$Login) {
    $Login = $Login.Trim().ToLowerInvariant()
    if ($Login -notmatch '^[a-z][a-z0-9_-]{2,31}$' -or $Login -match '^(con|prn|aux|nul|com[0-9]|lpt[0-9])$') {
        throw 'Логин: от 3 до 32 английских букв, цифр, дефисов или подчёркиваний. Начните с буквы.'
    }
    $Login
}

function Get-SpyProfileHint([string]$Login, [string]$CatalogRoot = (Join-Path $env:ProgramData 'GS.SPY\Profiles')) {
    $Login = Get-SpyLogin $Login
    $attempt = Join-Path (Join-Path $CatalogRoot '.attempts') ('login-' + $Login + '.bin')
    if ((Get-SpyFailureCount $attempt) -lt 3) { return }
    $path = Join-Path $CatalogRoot $Login
    if (-not [IO.File]::Exists((Join-Path $path 'profile.spy'))) { return }
    $record = Read-SpyProfileRecord $path
    if ($record.PSObject.Properties['Hint']) { [string]$record.Hint }
}

function Get-SpyFailureCount([string]$File) {
    try {
        $bytes = [IO.File]::ReadAllBytes($File)
        if ($bytes.Length -eq 12) {
            $count = [BitConverter]::ToInt32($bytes, 0)
            if ($count -lt 18 -or [BitConverter]::ToInt64($bytes, 4) -gt [DateTime]::UtcNow.Ticks) {
                return [Math]::Max(0, $count)
            }
        }
    } catch [IO.IOException], [UnauthorizedAccessException] { }
    0
}

function Get-SpyVaultHint($Store, [guid]$Id, [string]$Hint) {
    if ($Hint -and $Store.ContainsKey('AttemptDirectory')) {
        $attempt = Join-Path $Store.AttemptDirectory ($Id.ToString('N') + '.bin')
        if ((Get-SpyFailureCount $attempt) -ge 3) { $Hint }
    }
}

function Test-SpyPasswordFailure($Failure) {
    if ($Failure.Exception.Message -like '*Неверный пароль профиля*' -or ($Failure | Out-String) -match '0x80310027') { return $true }
    for ($errorItem = $Failure.Exception; $null -ne $errorItem; $errorItem = $errorItem.InnerException) {
        if (('{0:X8}' -f $errorItem.HResult) -eq '80310027') { return $true }
    }
    $false
}

function Invoke-SpyPasswordCheck([string]$File, [scriptblock]$Check) {
    $null = [IO.Directory]::CreateDirectory((Split-Path $File))
    $item = Get-Item -LiteralPath $File -Force -ErrorAction SilentlyContinue
    if ($item -and ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))) { throw 'Недействительная запись попыток входа.' }
    try { $stream = [IO.File]::Open($File, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [IO.IOException] { throw 'Другая попытка уже выполняется. Повторите позже.' }
    try {
        $bytes = [byte[]]::new(12)
        $fails = 0
        if ($stream.Length -eq $bytes.Length -and $stream.Read($bytes, 0, $bytes.Length) -eq $bytes.Length) {
            $fails = [Math]::Min(18, [Math]::Max(0, [BitConverter]::ToInt32($bytes, 0)))
            $deadline = [BitConverter]::ToInt64($bytes, 4)
            if ($deadline -gt [DateTime]::UtcNow.Ticks) {
                $seconds = [Math]::Ceiling(($deadline - [DateTime]::UtcNow.Ticks) / [TimeSpan]::TicksPerSecond)
                $time = if ($seconds -ge 3600) { "$([Math]::Ceiling($seconds / 3600)) ч." }
                        elseif ($seconds -ge 60) { "$([Math]::Ceiling($seconds / 60)) мин." }
                        else { "$seconds сек." }
                throw "Слишком много попыток. Повторите через $time"
            }
            if ($fails -ge 18) { $fails = 0 }
        }
        try { $result = & $Check }
        catch {
            if (Test-SpyPasswordFailure $_) {
                $fails++
                $pause = if ($fails -ge 18) { 86400 } elseif ($fails % 6 -eq 0) { 300 } else { 0 }
                $bytes = [byte[]]([BitConverter]::GetBytes([int]$fails) + [BitConverter]::GetBytes([DateTime]::UtcNow.AddSeconds($pause).Ticks))
                $stream.Position = 0
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush($true)
                if ($pause -eq 86400) { throw 'Слишком много попыток. Вход заблокирован на 24 часа.' }
                if ($pause -eq 300) { throw 'Слишком много попыток. Вход заблокирован на 5 минут.' }
            }
            throw
        }
        $stream.SetLength(0)
        $stream.Flush($true)
        ,$result
    } finally { $stream.Dispose() }
}

function Open-SpyProfile([string]$Login, [Security.SecureString]$Password, [switch]$Create, [string[]]$Roots, [string]$DefaultRoot,
        [string]$CatalogRoot = (Join-Path $env:ProgramData 'GS.SPY\Profiles'), [string]$BackupDirectory, [string]$Hint = '') {
    $Login = Get-SpyLogin $Login
    if ($Hint.Length -gt 120) { throw 'Подсказка может содержать до 120 символов.' }
    $found = @(foreach ($root in $Roots) {
        $directory = Get-SpyProfilePath $root $Login
        if ([IO.Directory]::Exists($directory)) { $root }
    })
    $catalog = Join-Path $CatalogRoot $Login
    $recordPath = Join-Path $catalog 'profile.spy'
    $hasRecord = [IO.File]::Exists($recordPath)
    if ($Create) {
        if ($hasRecord -or $found.Count) { throw 'Профиль с этим логином уже есть. Войдите или выберите резервную копию профиля.' }
        if ($Password.Length -lt 10) { throw 'Пароль профиля должен содержать минимум 10 символов.' }
        $salt = [SecretFolders.ProfileCrypto]::Salt()
        $key = [SecretFolders.ProfileCrypto]::Derive($Password, $salt)
        $record = @{
            Version = 1
            Salt = [Convert]::ToBase64String($salt)
            Hint = $Hint
            Proof = [SecretFolders.ProfileCrypto]::Seal($key, 'GS.SPY/profile/v1', ($Login + [char]10 + $Hint))
        }
    } else {
        if (-not $hasRecord -and -not $BackupDirectory) { throw 'Профиль не найден. Проверьте логин или выберите резервную копию профиля.' }
        if ($BackupDirectory) {
            $backup = Get-LocalVaultDirectory $BackupDirectory
            if (-not [IO.File]::Exists((Join-Path $backup.FullName 'profile.spy'))) {
                throw 'В этой папке нет profile.spy. Выберите папку, созданную кнопкой «Копия выбранного диска».'
            }
            $record = Read-SpyProfileRecord $backup.FullName
            if ($hasRecord) {
                $existing = Read-SpyProfileRecord $catalog
                if ($record.Salt -cne $existing.Salt -or $record.Proof -cne $existing.Proof) {
                    throw 'Эта копия не совпадает с локальным аккаунтом. Используйте обычный вход.'
                }
            }
        } else {
            $record = Read-SpyProfileRecord $catalog
        }
        $attempt = Join-Path (Join-Path $CatalogRoot '.attempts') ('login-' + $Login + '.bin')
        $key = Invoke-SpyPasswordCheck $attempt {
            $candidateKey = [SecretFolders.ProfileCrypto]::Derive($Password, [Convert]::FromBase64String($record.Salt))
            try {
                $proof = if ($record.PSObject.Properties['Hint']) { $Login + [char]10 + $record.Hint } else { $Login }
                if ([SecretFolders.ProfileCrypto]::Open($candidateKey, 'GS.SPY/profile/v1', $record.Proof) -cne $proof) { throw 'Проверка логина не прошла.' }
                ,$candidateKey
            } catch {
                [Array]::Clear($candidateKey, 0, $candidateKey.Length)
                throw 'Неверный пароль профиля или запись повреждена.'
            }
        }
    }
    $initialRoot = if ($found.Count -and $DefaultRoot -notin $found) { $found[0] } else { $DefaultRoot }
    $profile = @{ Login = $Login; Key = $key; RecordPath = $recordPath; Roots = $Roots; InitialRoot = $initialRoot }
    try {
        if ($initialRoot -notin $Roots) { throw 'Нет доступного диска NTFS.' }
        if (-not $hasRecord) {
            $null = [IO.Directory]::CreateDirectory($catalog)
            $null = Get-LocalVaultDirectory $catalog
            $staging = Join-Path $catalog ('profile-' + [guid]::NewGuid().ToString('N') + '.tmp')
            try {
                [IO.File]::WriteAllText($staging, ($record | ConvertTo-Json -Compress))
                [IO.File]::Move($staging, $recordPath)
            } finally { [IO.File]::Delete($staging) }
        }
    } catch {
        [Array]::Clear($key, 0, $key.Length)
        throw
    }
    $profile
}

function Open-SpyDrive($Profile, [string]$Root) {
    if ($Root -notin $Profile.Roots) { throw 'Выберите диск NTFS из списка.' }
    $path = Get-SpyProfilePath $Root $Profile.Login
    $store = New-VaultStore $path
    try {
        $parent = [IO.DirectoryInfo]::new((Split-Path $path))
        $parent.Attributes = $parent.Attributes -bor [IO.FileAttributes]::Hidden
        $notice = Join-Path $parent.FullName 'GS.SPY - READ FIRST.txt'
        if (-not [IO.File]::Exists($notice)) {
            try {
                $stream = [IO.File]::Open($notice, 'CreateNew', 'Write', 'Read')
                try {
                    $bytes = [Text.Encoding]::UTF8.GetBytes('Это каталог зашифрованных хранилищ GS.SPY. Удаление файла VHDX удалит хранилище вместе с данными. Перед удалением сделайте резервную копию через GS.SPY.')
                    $stream.Write($bytes, 0, $bytes.Length)
                } finally { $stream.Dispose() }
            } catch [IO.IOException] {
                if (-not [IO.File]::Exists($notice)) { throw }
            }
        }
        $store.ProfileKey = $Profile.Key
        $store.ProfileRecordPath = $Profile.RecordPath
        $store.AttemptDirectory = Join-Path (Split-Path $Profile.RecordPath) 'Attempts'
        $null = @(Get-Vaults $store)
        $store
    } catch { $store.Lock.Dispose(); throw }
}

function New-VaultStore([string]$Directory) {
    $folder = [IO.Directory]::CreateDirectory($Directory)
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Каталог хранилищ не может быть ссылкой.'
    }
    $lock = [IO.File]::Open((Join-Path $folder.FullName 'session.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    @{ Directory = $folder.FullName; Open = @{}; Lock = $lock }
}

function Get-VaultPath($Store, [guid]$Id, [string]$Extension) {
    Join-Path $Store.Directory ($Id.ToString('N') + $Extension)
}

function Get-Vaults($Store) {
    foreach ($file in Get-ChildItem -LiteralPath $Store.Directory -Filter '*.json' -File) {
        if ($file.BaseName -notmatch '^[0-9a-f]{32}$' -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            continue
        }
        $raw = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
        if ($Store.ContainsKey('ProfileKey')) {
            $raw = [SecretFolders.ProfileCrypto]::Open($Store.ProfileKey, 'GS.SPY/vault/v1/' + $file.BaseName.ToLowerInvariant(), $raw)
        }
        $item = $raw | ConvertFrom-Json
        $hint = if ($item.PSObject.Properties['Hint']) { [string]$item.Hint } else { '' }
        [pscustomobject]@{ Id = [guid]$file.BaseName; Name = [string]$item.Name; Hint = $hint }
    }
}

function Wait-VaultValue([scriptblock]$Read, [string]$Failure, [int]$Seconds = 15) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $detail = ''
    do {
        try {
            $value = & $Read
            if ($null -ne $value) { return $value }
        } catch {
            $detail = $_.Exception.Message
        }
        Start-Sleep -Milliseconds 250
    } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    throw "$Failure $detail"
}

function Get-VaultDisk($Handle) {
    $physical = [SecretFolders.VirtualDisk]::PhysicalPath($Handle)
    if ($physical -notmatch '^\\\\\.\\physicaldrive([0-9]+)$') {
        throw 'Windows не вернула номер виртуального диска.'
    }
    $number = [uint32]$Matches[1]
    Wait-VaultValue { Get-Disk -Number $number } 'Виртуальный диск не появился.'
}

function Get-VaultPartition([uint32]$DiskNumber) {
    Wait-VaultValue {
        $partitions = @(Get-Partition -DiskNumber $DiskNumber)
        if ($partitions.Count -eq 1) { $partitions[0] }
    } 'Ожидался один раздел на виртуальном диске.'
}

function Get-VaultVolumePath($Partition) {
    Wait-VaultValue {
        $volume = Get-Volume -Partition $Partition
        if ($volume.Path -match '^\\\\\?\\Volume\{[0-9a-f-]{36}\}\\$') { $volume.Path }
    } 'Windows не вернула идентификатор тома.'
}

function Remove-VaultDriveLetter($Partition) {
    if ($Partition.DriveLetter -match '^[A-Z]$') {
        $root = '{0}:\' -f $Partition.DriveLetter
        Remove-PartitionAccessPath -DiskNumber $Partition.DiskNumber -PartitionNumber $Partition.PartitionNumber -AccessPath $root -Confirm:$false
    }
}

function Assert-VaultProtection($Volume) {
    $passwordKey = @($Volume.KeyProtector | Where-Object { $_.KeyProtectorType -eq 'Password' })
    if ($Volume.ProtectionStatus -ne 'On' -or $Volume.VolumeStatus -notin @('FullyEncrypted', 'UsedSpaceOnlyEncrypted') -or
        $Volume.AutoUnlockEnabled -or $passwordKey.Count -ne 1) {
        throw 'Проверка защиты BitLocker не пройдена.'
    }
}

function Get-VaultAutomaticSize($Store) {
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Store.Directory))
    [uint64][Math]::Min(2097151, [Math]::Floor($drive.TotalSize / 1MB))
}

function New-Vault($Store, [string]$Name, [uint64]$SizeMiB, [Security.SecureString]$Password, [string]$Hint = '') {
    $Name = $Name.Trim()
    if ($Name.Length -lt 1 -or $Name.Length -gt 80 -or $Password.Length -lt 10) { throw 'Введите название (1–80 символов) и пароль от 10 символов.' }
    if ($Hint.Length -gt 120) { throw 'Подсказка может содержать до 120 символов.' }
    if ($SizeMiB -lt 256 -or $SizeMiB -gt 2097151) { throw 'Диск не поддерживает необходимый размер хранилища.' }
    if (@(Get-Vaults $Store | Where-Object Name -eq $Name).Count) { throw 'Это название уже занято.' }

    $id = [guid]::NewGuid()
    $image = Get-VaultPath $Store $id '.vhdx'
    $metadata = Get-VaultPath $Store $id '.json'
    $staging = Get-VaultPath $Store $id '.tmp'
    $created = $false
    $handle = $null
    try {
        [SecretFolders.VirtualDisk]::Create($image, ($SizeMiB * 1MB))
        $created = $true
        $handle = [SecretFolders.VirtualDisk]::Attach($image)
        $disk = Get-VaultDisk $handle
        if ($disk.IsBoot -or $disk.IsSystem -or $disk.PartitionStyle -ne 'RAW') {
            throw 'Новый виртуальный диск не пуст.'
        }
        if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
        Initialize-Disk -Number $disk.Number -PartitionStyle MBR | Out-Null
        $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize
        Format-Volume -Partition $partition -FileSystem NTFS -NewFileSystemLabel 'Private' -Force -Confirm:$false | Out-Null
        $path = Get-VaultVolumePath $partition
        $null = Wait-VaultValue { Get-BitLockerVolume -MountPoint $path } 'BitLocker не обнаружил новый том.'
        $protection = @{
            MountPoint = $path; PasswordProtector = $true; Password = $Password; EncryptionMethod = 'XtsAes256'
            UsedSpaceOnly = $true; SkipHardwareTest = $true; Confirm = $false
        }
        Enable-BitLocker @protection | Out-Null
        $volume = Wait-VaultValue {
            $current = Get-BitLockerVolume -MountPoint $path
            if ($current.ProtectionStatus -eq 'On' -and $current.VolumeStatus -in @('FullyEncrypted', 'UsedSpaceOnlyEncrypted')) {
                $current
            }
        } 'BitLocker не завершил начальное шифрование.' 90
        Assert-VaultProtection $volume
        Lock-BitLocker -MountPoint $path -Confirm:$false | Out-Null
        if ((Get-BitLockerVolume -MountPoint $path).LockStatus -ne 'Locked') { throw 'BitLocker не заблокировал том.' }
        [SecretFolders.VirtualDisk]::Detach($handle)

        $record = @{ Name = $Name; Hint = $Hint } | ConvertTo-Json -Compress
        if ($Store.ContainsKey('ProfileKey')) {
            $record = [SecretFolders.ProfileCrypto]::Seal($Store.ProfileKey, 'GS.SPY/vault/v1/' + $id.ToString('N'), $record)
        }
        [IO.File]::WriteAllText($staging, $record)
        [IO.File]::Move($staging, $metadata)
        [pscustomobject]@{ Id = $id; Name = $Name }
    } catch {
        if ($null -ne $handle) { $handle.Dispose() }
        if ($created -and -not [IO.File]::Exists($metadata)) { [IO.File]::Delete($image) }
        [IO.File]::Delete($staging)
        throw
    }
}

function Open-Vault($Store, [guid]$Id, [Security.SecureString]$Password) {
    if ($Store.Open.ContainsKey($Id)) { throw 'Хранилище уже подключено.' }
    $image = Get-Item -LiteralPath (Get-VaultPath $Store $Id '.vhdx')
    if ($image.PSIsContainer -or ($image.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Требуется обычный файл VHDX.'
    }

    $handle = [SecretFolders.VirtualDisk]::Attach($image.FullName)
    try {
        $disk = Get-VaultDisk $handle
        if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
        $partition = Get-VaultPartition $disk.Number
        $path = Get-VaultVolumePath $partition
        $volume = Wait-VaultValue { Get-BitLockerVolume -MountPoint $path } 'BitLocker не обнаружил том.'
        if ($volume.LockStatus -ne 'Locked') { throw 'Ожидался заблокированный том BitLocker.' }
        # Windows can remember the access path of another copy with the same volume identity.
        Remove-VaultDriveLetter $partition
        if ($Store.ContainsKey('AttemptDirectory')) {
            $attempt = Join-Path $Store.AttemptDirectory ($Id.ToString('N') + '.bin')
            $null = Invoke-SpyPasswordCheck $attempt { Unlock-BitLocker -MountPoint $path -Password $Password -Confirm:$false | Out-Null }
        } else {
            Unlock-BitLocker -MountPoint $path -Password $Password -Confirm:$false | Out-Null
        }
        $volume = Get-BitLockerVolume -MountPoint $path
        if ($volume.LockStatus -ne 'Unlocked') { throw 'Том не разблокирован.' }
        Assert-VaultProtection $volume

        $partition = Get-VaultPartition $disk.Number
        if ($partition.DriveLetter -notmatch '^[A-Z]$') {
            Add-PartitionAccessPath -DiskNumber $disk.Number -PartitionNumber $partition.PartitionNumber -AssignDriveLetter
        }
        $partition = Get-VaultPartition $disk.Number
        if ($partition.DriveLetter -notmatch '^[A-Z]$') { throw 'Не удалось назначить букву диска.' }
        $root = '{0}:\' -f $partition.DriveLetter
        $null = Wait-VaultValue { if ([IO.Directory]::Exists($root)) { $true } } 'Диск не появился в Проводнике.'
        $Store.Open[$Id] = @{ Handle = $handle; VolumePath = $path; Root = $root }
        $root
    } catch {
        try { [SecretFolders.VirtualDisk]::Detach($handle) }
        catch { $handle.Dispose() }
        throw
    }
}

function Close-Vault($Store, [guid]$Id, [switch]$Force) {
    if (-not $Store.Open.ContainsKey($Id)) { return }
    $session = $Store.Open[$Id]
    $volume = Get-BitLockerVolume -MountPoint $session.VolumePath
    if ($volume.LockStatus -ne 'Locked') {
        Lock-BitLocker -MountPoint $session.VolumePath -ForceDismount:$Force -Confirm:$false | Out-Null
        if ((Get-BitLockerVolume -MountPoint $session.VolumePath).LockStatus -ne 'Locked') {
            throw 'BitLocker не подтвердил блокировку. Закройте файлы на диске и повторите.'
        }
    }
    $disk = Get-VaultDisk $session.Handle
    Remove-VaultDriveLetter (Get-VaultPartition $disk.Number)
    [SecretFolders.VirtualDisk]::Detach($session.Handle)
    $Store.Open.Remove($Id)
}

function Close-VaultStore($Store) {
    foreach ($id in @($Store.Open.Keys)) { Close-Vault $Store $id }
    $Store.Lock.Dispose()
}

function Lock-SpySession($Store) {
    $failure = $null
    foreach ($id in @($Store.Open.Keys)) {
        try { Close-Vault $Store $id }
        catch {
            try { Close-Vault $Store $id -Force }
            catch { $failure = $_ }
        }
    }
    if ($null -ne $failure) { throw $failure }
}

function Get-LocalVaultDirectory([string]$Path) {
    $folder = Get-Item -LiteralPath $Path -Force
    if (-not $folder.PSIsContainer -or $folder.PSProvider.Name -ne 'FileSystem') {
        throw 'Выберите папку на локальном диске.'
    }
    $drive = [IO.DriveInfo]::new($folder.Root.FullName)
    if ($drive.DriveType -notin @('Fixed', 'Removable')) { throw 'Выберите локальный или съёмный диск.' }
    for ($parent = $folder; $null -ne $parent; $parent = $parent.Parent) {
        if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Выберите папку без ссылок и точек подключения в её пути.'
        }
    }
    $folder
}

function Get-VaultSnapshotFiles([string]$Source, [byte[]]$ProfileKey) {
    $sourceStore = @{ Directory = $Source }
    if ($ProfileKey) { $sourceStore.ProfileKey = $ProfileKey }
    $catalog = @(Get-Vaults $sourceStore)
    $images = @(Get-ChildItem -LiteralPath $Source -Filter '*.vhdx' -File -Force)
    if ($catalog.Count -ne $images.Count) {
        throw 'В выбранной папке не каждому VHDX соответствует запись в списке хранилищ.'
    }
    foreach ($entry in $catalog) {
        if ([string]::IsNullOrWhiteSpace($entry.Name)) { throw 'В списке есть хранилище без названия.' }
        foreach ($extension in '.vhdx', '.json') {
            $path = Get-VaultPath @{ Directory = $Source } $entry.Id $extension
            $file = Get-Item -LiteralPath $path
            if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw 'Копия должна содержать обычные файлы хранилищ.'
            }
            $file
        }
    }
}

function Get-VaultSnapshotHashes([string]$Source, $Files) {
    $manifestPath = Join-Path $Source 'backup.json'
    $manifestFile = Get-Item -LiteralPath $manifestPath -ErrorAction SilentlyContinue
    if ($null -eq $manifestFile) {
        if ([IO.Path]::GetFileName($Source).StartsWith('SecretFolders-Backup-', [StringComparison]::OrdinalIgnoreCase)) {
            throw 'В резервной копии отсутствует файл backup.json.'
        }
        return @{}
    }
    if ($manifestFile.PSIsContainer -or ($manifestFile.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Файл проверки резервной копии повреждён.'
    }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.Version -ne 1 -or @($manifest.Files).Count -ne $Files.Count) {
        throw 'Список файлов резервной копии неполный или неизвестного формата.'
    }
    $expected = @{}
    foreach ($record in $manifest.Files) {
        if ($record.Name -notmatch '^([0-9a-f]{32}\.(vhdx|json)|profile\.spy)$' -or $record.Sha256 -notmatch '^[0-9a-f]{64}$' -or
            $expected.ContainsKey($record.Name)) {
            throw 'Файл проверки резервной копии повреждён.'
        }
        $expected[$record.Name] = $record.Sha256
    }
    foreach ($file in $Files) {
        if (-not $expected.ContainsKey($file.Name)) { throw 'Файлы не совпадают со списком резервной копии.' }
    }
    $expected
}

function Copy-VaultSnapshotFile($File, [string]$Destination, [string]$ExpectedHash) {
    $sourceStream = [IO.File]::Open($File.FullName, 'Open', 'Read', 'Read')
    try {
        if ($File.Extension -eq '.vhdx') {
            $signature = [byte[]]::new(8)
            if ($sourceStream.Read($signature, 0, 8) -ne 8 -or [Text.Encoding]::ASCII.GetString($signature) -cne 'vhdxfile') {
                throw 'Один из файлов не является корректным контейнером VHDX.'
            }
            $sourceStream.Position = 0
        }
        $output = [IO.File]::Open($Destination, 'CreateNew', 'Write', 'None')
        try { $sourceStream.CopyTo($output); $output.Flush($true) }
        finally { $output.Dispose() }
        $sourceStream.Position = 0
        $originalHash = (Get-FileHash -InputStream $sourceStream -Algorithm SHA256).Hash
        if ($ExpectedHash -and $originalHash -ne $ExpectedHash) {
            throw 'Контрольная сумма не совпала. Резервная копия повреждена.'
        }
        $copiedHash = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash
        if ($originalHash -ne $copiedHash) { throw 'Проверка скопированного файла не прошла.' }
        @{ Name = $File.Name; Sha256 = $copiedHash }
    } finally { $sourceStream.Dispose() }
}

function Copy-VaultSnapshot($Store, [string]$Destination, [ValidateSet('Backup', 'Restore', 'Move')][string]$Mode,
        [string]$BackupDirectory) {
    if ($Store.Open.Count) { throw 'Сначала отключите все хранилища.' }
    $source = if ($Mode -eq 'Restore') { Get-LocalVaultDirectory $BackupDirectory } else { Get-LocalVaultDirectory $Store.Directory }
    $target = Get-LocalVaultDirectory $Destination
    if ($source.Name.StartsWith('.secretfolders-incomplete-', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Выбрана незавершённая копия.'
    }
    $targetPath = $target.FullName.TrimEnd('\') + '\'
    $storePath = $Store.Directory.TrimEnd('\') + '\'
    $sourcePath = $source.FullName.TrimEnd('\') + '\'
    if ($targetPath.StartsWith($storePath, [StringComparison]::OrdinalIgnoreCase) -or
        $targetPath.StartsWith($sourcePath, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Выберите папку назначения вне текущего хранилища и исходной копии.'
    }
    if ($Mode -eq 'Restore' -and $sourcePath.StartsWith($storePath, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Выберите резервную копию вне текущего хранилища.'
    }
    if ($Mode -ne 'Backup' -and [IO.DriveInfo]::new($target.Root.FullName).DriveFormat -ne 'NTFS') {
        throw 'Для рабочих хранилищ выберите диск NTFS.'
    }

    $sourceLock = $null
    $staging = $null
    $written = [Collections.Generic.List[string]]::new()
    try {
        if ($Mode -eq 'Restore') {
            $lockPath = Join-Path $source.FullName 'session.lock'
            $lockFile = Get-Item -LiteralPath $lockPath -ErrorAction SilentlyContinue
            if ($null -ne $lockFile) {
                if ($lockFile.PSIsContainer -or ($lockFile.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'Файл блокировки выбранной копии недействителен.'
                }
                $sourceLock = [IO.File]::Open($lockPath, 'Open', 'Read', 'None')
            }
        }
        $profileMarker = if ($Mode -ne 'Restore' -and $Store.ContainsKey('ProfileRecordPath')) { $Store.ProfileRecordPath }
                         else { Join-Path $source.FullName 'profile.spy' }
        $profileKey = $null
        if ([IO.File]::Exists($profileMarker)) {
            if (-not $Store.ContainsKey('ProfileKey')) { throw 'Для этой копии войдите в профиль владельца.' }
            $record = Read-SpyProfileRecord (Split-Path $profileMarker)
            $active = Read-SpyProfileRecord (Split-Path $Store.ProfileRecordPath)
            if ($record.Salt -cne $active.Salt -or $record.Proof -cne $active.Proof) { throw 'Копия принадлежит другому профилю.' }
            $profileKey = $Store.ProfileKey
        }
        $files = @(Get-VaultSnapshotFiles $source.FullName $profileKey)
        $vaultCount = $files.Count / 2
        if (-not $files.Count -and $Mode -ne 'Move') { throw 'В выбранной папке нет хранилищ.' }
        if ($profileKey) { $files += Get-Item -LiteralPath $profileMarker }
        $expected = if ($Mode -eq 'Restore') { Get-VaultSnapshotHashes $source.FullName $files } else { @{} }
        $id = [guid]::NewGuid().ToString('N')
        $staging = Join-Path $target.FullName ('.secretfolders-incomplete-' + $id)
        [IO.Directory]::CreateDirectory($staging) | Out-Null
        $hashes = @(foreach ($file in $files) {
            $copy = Join-Path $staging $file.Name
            $written.Add($copy)
            Copy-VaultSnapshotFile $file $copy $expected[$file.Name]
        })
        if ($Mode -eq 'Backup') {
            $marker = Join-Path $staging 'backup.json'
            $written.Add($marker)
            $manifest = @{ Version = 1; Files = $hashes } | ConvertTo-Json -Depth 4
            [IO.File]::WriteAllText($marker, $manifest)
        }
        $prefix = if ($Mode -eq 'Backup') { 'SecretFolders-Backup' } else { 'SecretFolders' }
        $published = Join-Path $target.FullName ('{0}-{1}-{2}' -f $prefix, (Get-Date -Format 'yyyyMMdd-HHmmss'), $id.Substring(0, 8))
        [IO.Directory]::Move($staging, $published)
        $staging = $null
        [pscustomobject]@{ Directory = $published; Count = $vaultCount }
    } finally {
        if ($null -ne $sourceLock) { $sourceLock.Dispose() }
        if ($null -ne $staging) {
            foreach ($file in $written) { [IO.File]::Delete($file) }
            if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging) }
        }
    }
}

function Set-VaultLocation([string]$File, [string]$Directory) {
    $staging = $File + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($staging, $Directory)
        if ([IO.File]::Exists($File)) { [IO.File]::Replace($staging, $File, [NullString]::Value) }
        else { [IO.File]::Move($staging, $File) }
    } finally { [IO.File]::Delete($staging) }
}

function Get-SpyTimeout($Profile) {
    $file = Join-Path (Split-Path $Profile.RecordPath) 'timeout.spy'
    if (-not [IO.File]::Exists($file)) { return 60 }
    try {
        $setting = [SecretFolders.ProfileCrypto]::Open($Profile.Key, 'GS.SPY/timeout/v1', [IO.File]::ReadAllText($file))
        $minutes = 0
        if ([int]::TryParse($setting, [ref]$minutes) -and $minutes -ge 0 -and $minutes -le 1440) { return $minutes }
    } catch { }
    60
}

function Set-SpyTimeout($Profile, [ValidateRange(0,1440)][int]$Minutes) {
    $file = Join-Path (Split-Path $Profile.RecordPath) 'timeout.spy'
    $sealed = [SecretFolders.ProfileCrypto]::Seal($Profile.Key, 'GS.SPY/timeout/v1', [string]$Minutes)
    Set-VaultLocation $file $sealed
}

function Restore-SpyVaults($Store, [string]$BackupDirectory) {
    $copy = Copy-VaultSnapshot $Store (Split-Path $Store.Directory) 'Restore' $BackupDirectory
    try {
        $sourceStore = @{ Directory = $copy.Directory }
        if ([IO.File]::Exists((Join-Path $copy.Directory 'profile.spy'))) { $sourceStore.ProfileKey = $Store.ProfileKey }
        $entries = @(Get-Vaults $sourceStore)
        foreach ($entry in $entries) {
            foreach ($ext in '.vhdx', '.json') {
                if (Test-Path -LiteralPath (Get-VaultPath $Store $entry.Id $ext)) {
                    throw 'Это хранилище уже есть на выбранном диске. Выберите другой диск.'
                }
            }
        }
        foreach ($entry in $entries) {
            $sourceImage = Get-VaultPath $sourceStore $entry.Id '.vhdx'
            $targetImage = Get-VaultPath $Store $entry.Id '.vhdx'
            $metadata = Get-VaultPath $Store $entry.Id '.json'
            $staging = Get-VaultPath $Store $entry.Id '.restore'
            $record = @{ Name = $entry.Name; Hint = $entry.Hint } | ConvertTo-Json -Compress
            $sealed = [SecretFolders.ProfileCrypto]::Seal($Store.ProfileKey, 'GS.SPY/vault/v1/' + $entry.Id.ToString('N'), $record)
            [IO.File]::WriteAllText($staging, $sealed)
            try {
                [IO.File]::Move($sourceImage, $targetImage)
                try { [IO.File]::Move($staging, $metadata) }
                catch { [IO.File]::Move($targetImage, $sourceImage); throw }
            } finally { [IO.File]::Delete($staging) }
        }
        [pscustomobject]@{ Directory = $Store.Directory; Count = $entries.Count }
    } finally {
        foreach ($file in [IO.Directory]::GetFiles($copy.Directory)) { [IO.File]::Delete($file) }
        [IO.Directory]::Delete($copy.Directory)
    }
}

Export-ModuleMember -Function New-VaultStore, Get-Vaults, New-Vault, Open-Vault, Close-Vault, Close-VaultStore,
    Copy-VaultSnapshot, Set-VaultLocation, Get-SpyDrives, Open-SpyProfile, Open-SpyDrive, Restore-SpyVaults, Lock-SpySession, Get-VaultAutomaticSize,
    Get-SpyProfileHint, Get-SpyVaultHint, Get-SpyTimeout, Set-SpyTimeout
