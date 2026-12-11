param([switch]$SelfTest)

Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
$administrator = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $administrator.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $command = '-NoProfile -STA -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
    if ($SelfTest) { $command += ' -SelfTest' }
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $command -Verb RunAs -WindowStyle Hidden
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

function Read-Window([string]$Markup) {
    $reader = [Xml.XmlNodeReader]::new([xml]$Markup)
    try { [Windows.Markup.XamlReader]::Load($reader) }
    finally { $reader.Dispose() }
}

function Show-ErrorMessage([string]$Message) {
    [Windows.MessageBox]::Show($Message, 'GS.Shadow.Folder', 'OK', 'Error') | Out-Null
}

function Compare-Password([Security.SecureString]$First, [Security.SecureString]$Second) {
    if ($First.Length -ne $Second.Length) { return $false }
    $a = [IntPtr]::Zero
    $b = [IntPtr]::Zero
    try {
        $a = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($First)
        $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Second)
        for ($i = 0; $i -lt $First.Length * 2; $i += 2) {
            if ([Runtime.InteropServices.Marshal]::ReadInt16($a, $i) -ne [Runtime.InteropServices.Marshal]::ReadInt16($b, $i)) {
                return $false
            }
        }
        return $true
    } finally {
        if ($a -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($a) }
        if ($b -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
    }
}

function Read-SpyLogin {
    $gate = Read-Window @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="GS.Shadow.Folder · Вход" Width="510" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen" Background="#181025" Foreground="#F6EEFF"
        FontFamily="Segoe UI" FontSize="15">
  <StackPanel Margin="28">
    <TextBlock Text="GS.Shadow.Folder" FontSize="36" FontWeight="Bold" Foreground="#E8C4FF"/>
    <TextBlock Text="Войдите в локальный профиль или создайте свой." TextWrapping="Wrap" Margin="0,6,0,20" Foreground="#C6ACDD"/>
    <TextBlock Text="Логин (английскими буквами)"/>
    <TextBox x:Name="Login" MaxLength="32" Padding="8" Margin="0,5,0,12"/>
    <TextBlock Text="Пароль профиля"/>
    <PasswordBox x:Name="Password" MaxLength="256" Padding="8" Margin="0,5,0,12"/>
    <StackPanel x:Name="RegistrationFields" Visibility="Collapsed">
    <TextBlock Text="Повторите пароль (от 10 символов)." TextWrapping="Wrap" Foreground="#C6ACDD"/>
    <PasswordBox x:Name="Confirm" MaxLength="256" Padding="8" Margin="0,5,0,12"/>
    <TextBlock Text="Подсказка пароля (для нового профиля, необязательно)"/>
    <TextBox x:Name="HintField" MaxLength="120" Padding="8" Margin="0,5,0,8"/>
    <TextBlock Text="Запомните свой пароль и добавьте подсказку. Никто не восстановит ваш пароль, если вы его забудете!"
               TextWrapping="Wrap" Foreground="#C6ACDD" Margin="0,0,0,5"/>
    <TextBlock Text="Пароль в подсказку не пишите." Foreground="#C6ACDD" Margin="0,0,0,6"/>
    </StackPanel>
    <TextBlock x:Name="Notice" Foreground="#FFB0C8" TextWrapping="Wrap" Margin="0,0,0,12"/>
    <TextBlock x:Name="LoginHint" Foreground="#E8C4FF" TextWrapping="Wrap" Margin="0,0,0,8" Visibility="Collapsed"/>
    <WrapPanel>
      <Button x:Name="SignIn" Content="Войти" IsDefault="True" Padding="12,7" Margin="0,0,8,0"/>
      <Button x:Name="Register" Content="Создать аккаунт" Padding="12,7"/>
    </WrapPanel>
    <Button x:Name="BackupLogin" Content="Восстановить аккаунт из резервной копии…" Padding="10,6"
            HorizontalAlignment="Left" Margin="0,10,0,0" Visibility="Collapsed"/>
  </StackPanel>
</Window>
'@
    $logo = Join-Path $PSScriptRoot 'GS.SecretFolder-Detective-Safe.png'
    if ([IO.File]::Exists($logo)) { $gate.Icon = [Windows.Media.Imaging.BitmapImage]::new([Uri]::new($logo)) }
    $loginBox = $gate.FindName('Login')
    $secret = $gate.FindName('Password')
    $confirmation = $gate.FindName('Confirm')
    $hintField = $gate.FindName('HintField')
    $notice = $gate.FindName('Notice')
    $loginHint = $gate.FindName('LoginHint')
    $registration = $gate.FindName('RegistrationFields')
    $signIn = $gate.FindName('SignIn')
    $register = $gate.FindName('Register')
    $backupLogin = $gate.FindName('BackupLogin')
    $response = @{ Profile = $null }
    $mode = @{ Create = $false }
    $samePassword = (Get-Item function:Compare-Password).ScriptBlock
    $openProfile = Get-Command Open-SpyProfile
    $readHint = Get-Command Get-SpyProfileHint
    $roots = @(Get-SpyDrives | ForEach-Object { $_.Name })
    $default = if ('C:\' -in $roots) { 'C:\' } else { $roots | Select-Object -First 1 }
    $submit = {
        param([bool]$Create, [switch]$FromBackup)
        $password = $secret.SecurePassword
        try {
            if ($Create) {
                $repeat = $confirmation.SecurePassword
                try {
                    if (-not (& $samePassword $password $repeat)) { throw 'Пароли не совпадают.' }
                } finally { $repeat.Dispose() }
            }
            $backup = ''
            if ($FromBackup) {
                $picker = [Windows.Forms.FolderBrowserDialog]::new()
                try {
                    $picker.Description = 'Выберите папку резервной копии с файлом profile.spy.'
                    if ($picker.ShowDialog() -ne 'OK') { return }
                    $backup = $picker.SelectedPath
                } finally { $picker.Dispose() }
            }
            $response.Profile = & $openProfile $loginBox.Text $password -Create:$Create -Roots $roots -DefaultRoot $default -BackupDirectory $backup -Hint $hintField.Text.Trim()
            if ($FromBackup) {
                $null = [Windows.MessageBox]::Show($gate, 'Аккаунт открыт. Чтобы вернуть контейнеры на выбранный диск, нажмите «Восстановить из копии» и выберите эту же папку.', 'GS.Shadow.Folder', 'OK', 'Information')
            }
            $gate.DialogResult = $true
        } catch {
            $notice.Text = $_.Exception.Message
            if (-not $Create) {
                if ($notice.Text -match 'Профиль не найден|Недействительный файл профиля|Неизвестная версия профиля') {
                    $backupLogin.Visibility = 'Visible'
                }
                try {
                    $value = & $readHint $loginBox.Text
                    if ($value) {
                        $loginHint.Text = "Подсказка: $value"
                        $loginHint.Visibility = 'Visible'
                    }
                } catch { }
            }
        }
        finally { $password.Dispose() }
    }.GetNewClosure()
    $signIn.Add_Click({ & $submit $mode.Create }.GetNewClosure())
    $register.Add_Click({
        $mode.Create = -not $mode.Create
        $registration.Visibility = if ($mode.Create) { 'Visible' } else { 'Collapsed' }
        $signIn.Content = if ($mode.Create) { 'Создать' } else { 'Войти' }
        $register.Content = if ($mode.Create) { 'Назад ко входу' } else { 'Создать аккаунт' }
        $gate.Title = if ($mode.Create) { 'GS.Shadow.Folder · Новый аккаунт' } else { 'GS.Shadow.Folder · Вход' }
        $backupLogin.Visibility = 'Collapsed'
        $loginHint.Visibility = 'Collapsed'
        $notice.Text = ''
        $secret.Clear()
        $confirmation.Clear()
    }.GetNewClosure())
    $backupLogin.Add_Click({ & $submit $false -FromBackup }.GetNewClosure())
    $loginBox.Add_TextChanged({
        $notice.Text = ''
        $loginHint.Visibility = 'Collapsed'
    }.GetNewClosure())
    $null = $gate.ShowDialog()
    $secret.Clear()
    $confirmation.Clear()
    $response.Profile
}

function Read-VaultInput([bool]$Creating, [string]$VaultName, [string]$PasswordHint = '') {
    $dialog = Read-Window @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="405" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner"
        ShowInTaskbar="False" FontFamily="Segoe UI" FontSize="14" Background="#181025" Foreground="#F6EEFF">
  <StackPanel Margin="20">
    <StackPanel x:Name="CreateFields">
      <TextBlock Text="Название"/>
      <TextBox x:Name="TitleField" MaxLength="80" Margin="0,4,0,12" Padding="5"/>
      <TextBlock Text="Хранилище растёт по мере записи файлов." Foreground="#C6ACDD" Margin="0,0,0,12"/>
    </StackPanel>
    <TextBlock Text="Пароль"/>
    <PasswordBox x:Name="PasswordField" Margin="0,4,0,12" Padding="5"/>
    <StackPanel x:Name="ConfirmFields">
      <TextBlock Text="Повторите пароль (от 10 символов)"/>
      <PasswordBox x:Name="ConfirmField" Margin="0,4,0,8" Padding="5"/>
      <TextBlock Text="Подсказка пароля (необязательно)"/>
      <TextBox x:Name="HintField" MaxLength="120" Margin="0,4,0,8" Padding="5"/>
      <TextBlock Text="Запомните свой пароль и добавьте подсказку. Никто не восстановит ваш пароль, если вы его забудете!"
                 TextWrapping="Wrap" Foreground="#C6ACDD" Margin="0,0,0,8"/>
      <TextBlock Text="Пароль в подсказку не пишите." Foreground="#C6ACDD" Margin="0,0,0,8"/>
    </StackPanel>
    <TextBlock x:Name="ExistingHint" Visibility="Collapsed" TextWrapping="Wrap" Foreground="#C6ACDD" Margin="0,0,0,8"/>
    <TextBlock x:Name="Validation" Foreground="#FFB0C8" TextWrapping="Wrap" Margin="0,0,0,8"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
      <Button x:Name="Ok" IsDefault="True" MinWidth="95" Padding="12,5" Margin="0,0,8,0"/>
      <Button IsCancel="True" Content="Отмена" MinWidth="95" Padding="12,5"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $dialog.Owner = $window
    $dialog.Icon = $window.Icon
    $title = $dialog.FindName('TitleField')
    $password = $dialog.FindName('PasswordField')
    $confirm = $dialog.FindName('ConfirmField')
    $hintField = $dialog.FindName('HintField')
    $validation = $dialog.FindName('Validation')
    $ok = $dialog.FindName('Ok')
    $answer = @{ Value = $null }
    $samePassword = Get-Item function:Compare-Password | Select-Object -ExpandProperty ScriptBlock
    if ($Creating) {
        $dialog.Title = 'Новое хранилище'
        $ok.Content = 'Создать'
        [Windows.Input.FocusManager]::SetFocusedElement($dialog, $title)
    } else {
        $dialog.Title = "Открыть «$VaultName»"
        $dialog.FindName('CreateFields').Visibility = 'Collapsed'
        $dialog.FindName('ConfirmFields').Visibility = 'Collapsed'
        if ($PasswordHint) {
            $dialog.FindName('ExistingHint').Text = "Подсказка: $PasswordHint"
            $dialog.FindName('ExistingHint').Visibility = 'Visible'
        }
        $ok.Content = 'Открыть'
        [Windows.Input.FocusManager]::SetFocusedElement($dialog, $password)
    }
    $ok.Add_Click({
        $secret = $password.SecurePassword
        $accepted = $false
        try {
            if ($Creating) {
                if (-not $title.Text.Trim()) {
                    $validation.Text = 'Укажите название хранилища.'
                    return
                }
                $repeat = $confirm.SecurePassword
                try {
                    if ($secret.Length -lt 10 -or -not (& $samePassword $secret $repeat)) {
                        $validation.Text = 'Пароли должны совпадать и содержать минимум 10 символов.'
                        return
                    }
                } finally { $repeat.Dispose() }
            } elseif ($secret.Length -eq 0) {
                $validation.Text = 'Введите пароль хранилища.'
                return
            }
            $answer.Value = @{ Name = $title.Text; Password = $secret; Hint = $hintField.Text.Trim() }
            $accepted = $true
            $dialog.DialogResult = $true
        } finally {
            if (-not $accepted) { $secret.Dispose() }
        }
    }.GetNewClosure())
    $script:activeVaultDialog = $dialog
    try { $null = $dialog.ShowDialog(); $answer.Value }
    finally { $script:activeVaultDialog = $null; $password.Clear(); $confirm.Clear() }
}

function Update-VaultList([guid]$SelectId = [guid]::Empty) {
    $rows = @(foreach ($item in Get-Vaults $store | Sort-Object Name) {
        $connection = $store.Open[$item.Id]
        $drive = if ($null -ne $connection) { $connection.Root } else { '' }
        $state = if ($null -ne $connection) { 'Подключено' } else { 'Закрыто' }
        [pscustomobject]@{ Id = $item.Id; Name = $item.Name; Hint = $item.Hint; State = $state; Drive = $drive }
    })
    $list.ItemsSource = $rows
    $selected = $rows | Where-Object Id -eq $SelectId | Select-Object -First 1
    if ($null -ne $selected) { $list.SelectedItem = $selected }
    elseif ($rows.Count) { $list.SelectedIndex = 0 }
    $hint.Text = if ($rows.Count) { '' } else { 'Создайте первое хранилище.' }
    $disconnectAll.IsEnabled = $store.Open.Count -gt 0
}

function Invoke-WindowAction([scriptblock]$Action) {
    if ($autoLockPending) { return }
    $window.Cursor = [Windows.Input.Cursors]::Wait
    try { & $Action }
    catch { Show-ErrorMessage ($_.Exception.Message.Replace($store.Directory, '[хранилище]')) }
    finally { $window.Cursor = $null }
}

function Select-VaultFolder([string]$Title) {
    $picker = [Windows.Forms.FolderBrowserDialog]::new()
    $owner = [Windows.Forms.NativeWindow]::new()
    try {
        $owner.AssignHandle([Windows.Interop.WindowInteropHelper]::new($window).Handle)
        $picker.Description = $Title
        if ($picker.ShowDialog($owner) -eq 'OK') { $picker.SelectedPath }
    } finally {
        $owner.ReleaseHandle()
        $picker.Dispose()
    }
}

function Show-VaultMessage([string]$Message) {
    [Windows.MessageBox]::Show($window, $Message, 'GS.Shadow.Folder', 'OK', 'Information') | Out-Null
}

function Start-VaultTransfer([string]$Mode, [string]$Destination, [string]$BackupDirectory) {
    if ($autoLockPending) { return }
    $worker = [PowerShell]::Create()
    try {
        $null = $worker.AddScript({
            param($Module, $Store, $Destination, $Mode, $BackupDirectory)
            $ErrorActionPreference = 'Stop'
            Import-Module $Module -DisableNameChecking
            if ($Mode -eq 'Restore' -and $Store.ContainsKey('ProfileKey')) { Restore-SpyVaults $Store $BackupDirectory }
            else { Copy-VaultSnapshot $Store $Destination $Mode $BackupDirectory }
        }).AddArgument($vaultModule).AddArgument($store).AddArgument($Destination).AddArgument($Mode).AddArgument($BackupDirectory)
        $pending = $worker.BeginInvoke()
    } catch {
        $worker.Dispose()
        throw
    }
    $script:transfer = @{ Worker = $worker; Pending = $pending; Mode = $Mode }
    $panel.IsEnabled = $false
    $hint.Text = 'Копирование и проверка файлов…'
    $transferTimer.Start()
}

function Complete-VaultTransfer {
    if (-not $transfer.Pending.IsCompleted) { return }
    $transferTimer.Stop()
    $job = $transfer
    $script:transfer = $null
    try {
        $result = @($job.Worker.EndInvoke($job.Pending))
        if ($autoLockPending) { return }
        if ($job.Worker.Streams.Error.Count) { throw $job.Worker.Streams.Error[0] }
        if ($result.Count -ne 1) { throw 'Операция копирования не завершилась.' }
        $copy = $result[0]
        if ($job.Mode -eq 'Backup') {
            Show-VaultMessage ("Резервная копия готова. Хранилищ: {0}.{1}{2}" -f $copy.Count, [Environment]::NewLine, $copy.Directory)
        } elseif ($store.ContainsKey('ProfileKey')) {
            Show-VaultMessage 'Хранилища восстановлены на выбранном диске. Для открытия используйте прежние пароли.'
        } else {
            $nextStore = New-VaultStore $copy.Directory
            try { Set-VaultLocation $locationFile $nextStore.Directory }
            catch { $nextStore.Lock.Dispose(); throw }
            $store.Lock.Dispose()
            $script:store = $nextStore
            $message = if ($job.Mode -eq 'Restore') {
                'Хранилища восстановлены. Для открытия используйте прежние пароли.'
            } else {
                'Программа использует новое место хранения. Исходные файлы сохранены.'
            }
            Show-VaultMessage ("$message" + [Environment]::NewLine + $nextStore.Directory)
        }
    } catch {
        Show-ErrorMessage $_.Exception.Message
    } finally {
        $job.Worker.Dispose()
        if (-not $autoLockPending) {
            $panel.IsEnabled = $true
            Update-VaultList
        }
    }
}

function Invoke-SpyAutoLock {
    if (-not $autoLockPending) {
        $script:autoLockPending = $true
        $panel.Visibility = 'Collapsed'
        $lockedStatus.Visibility = 'Visible'
        if ($null -ne $activeVaultDialog) { $activeVaultDialog.Close() }
    }
    if ($null -ne $transfer) { return }
    try { Lock-SpySession $store }
    catch {
        $lockedStatus.Text = 'Хранилища ещё отключаются. GS.Shadow.Folder повторяет попытку.'
        return
    }
    $autoLockTimer.Stop()
    $script:restartLogin = $true
    $window.Close()
}

# --- Обновления через GitHub Releases --------------------------------------------
$shadowRepo = 'Grubaka/GS.Shadow.Folder'
$appVersion = '0'
try { $appVersion = ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'version.txt'))).Trim() } catch { }

# Последний выпуск: версия, описание, ссылка на установщик и его SHA-256. $null — выпусков нет.
function Get-ShadowRelease {
    # param внутри тела: тот же текст запускается и в фоновом потоке
    param([string]$Repo, [string]$Version)
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = "GS.Shadow.Folder/$Version"; 'Accept' = 'application/vnd.github+json' }
    try { $r = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers -TimeoutSec 20 }
    catch {
        $resp = $_.Exception.PSObject.Properties['Response']
        if ($resp -and $resp.Value -and [int]$resp.Value.StatusCode -eq 404) { return $null }
        throw
    }
    $setup = $null; $shaUrl = $null
    foreach ($a in @($r.assets)) {
        if ($a.name -eq 'GS.Shadow.Folder-Setup.exe') { $setup = $a }
        elseif ($a.name -eq 'GS.Shadow.Folder-Setup.exe.sha256') { $shaUrl = $a.browser_download_url }
    }
    if ($null -eq $setup) { return $null }
    $sha = $null
    $digest = $setup.PSObject.Properties['digest']
    if ($digest -and "$($digest.Value)" -like 'sha256:*') { $sha = "$($digest.Value)".Substring(7).ToLowerInvariant() }
    elseif ($shaUrl) { $sha = ((Invoke-RestMethod -Uri $shaUrl -Headers $headers -TimeoutSec 20) -split '\s+')[0].ToLowerInvariant() }
    $number = [decimal]0
    $null = [decimal]::TryParse(([string]$r.tag_name).TrimStart('v', 'V'), [Globalization.NumberStyles]::Number, [Globalization.CultureInfo]::InvariantCulture, [ref]$number)
    [pscustomobject]@{ Tag = ([string]$r.tag_name).TrimStart('v', 'V'); Number = $number; Notes = [string]$r.body; Url = $setup.browser_download_url; Sha256 = $sha }
}

function Test-ShadowNewer($Release) {
    if ($null -eq $Release) { return $false }
    $mine = [decimal]0
    $null = [decimal]::TryParse($appVersion, [Globalization.NumberStyles]::Number, [Globalization.CultureInfo]::InvariantCulture, [ref]$mine)
    $Release.Number -gt $mine
}

# Кнопка «Проверить обновления»: спросить, скачать, проверить, установить и перезапуститься
function Invoke-ShadowUpdate {
    $release = Get-ShadowRelease $shadowRepo $appVersion
    if (-not (Test-ShadowNewer $release)) { Show-VaultMessage "У вас последняя версия: $appVersion."; return }
    if ($store.Open.Count) { throw "Доступна версия $($release.Tag). Сначала отключите все хранилища, затем нажмите кнопку обновления снова." }
    $notes = $release.Notes.Trim()
    if ($notes.Length -gt 700) { $notes = $notes.Substring(0, 700) + '…' }
    $nl = [Environment]::NewLine
    $text = "Доступна новая версия: $($release.Tag) (у вас $appVersion).$nl$nl" +
        $(if ($notes) { "Что нового:$nl$notes$nl$nl" } else { '' }) +
        "Обновить сейчас? Программа закроется, установит обновление и откроется снова. Профили и хранилища не затрагиваются."
    if ([Windows.MessageBox]::Show($window, $text, 'GS.Shadow.Folder', 'YesNo', 'Question') -ne 'Yes') { return }
    if (-not $release.Sha256) { throw 'У выпуска нет контрольной суммы — обновление отменено.' }
    $file = Join-Path ([IO.Path]::GetTempPath()) ('GS.Shadow.Folder-Setup-' + $release.Tag + '.exe')
    $old = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
    try { Invoke-WebRequest -Uri $release.Url -OutFile $file -UseBasicParsing -Headers @{ 'User-Agent' = "GS.Shadow.Folder/$appVersion" } -TimeoutSec 120 }
    finally { $ProgressPreference = $old }
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() -ne $release.Sha256) {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
        throw 'Скачанный файл не прошёл проверку контрольной суммы. Обновление отменено.'
    }
    Start-Process -FilePath $file -ArgumentList ('/update "{0}"' -f $PSScriptRoot)
    $window.Close()
}

$testReport = Join-Path $PSScriptRoot 'Self-test.log'
$testRoot = Join-Path $PSScriptRoot ('self-test-' + [guid]::NewGuid().ToString('N'))
$vaultModule = Join-Path $PSScriptRoot 'Vault.psm1'
$locationFile = Join-Path $env:LOCALAPPDATA 'SecretFolders.location'
$store = $null
$profile = $null
$transfer = $null
$restartLogin = $false
$autoLockPending = $false
$activeVaultDialog = $null
$autoLockTimer = $null
try {
    if ($SelfTest) { [IO.File]::WriteAllLines($testReport, [string[]]@('STARTED')) }
    Import-Module $vaultModule -DisableNameChecking
    [SecretFolders.VirtualDisk]::SetDesktopIdentity()
    if ($SelfTest) {
        $store = New-VaultStore $testRoot
    } else {
        $profile = Read-SpyLogin
        if ($null -eq $profile) { return }
        $autoLockMinutes = Get-SpyTimeout $profile
        $loginDeadline = [DateTime]::UtcNow.AddMinutes($autoLockMinutes)
        $loginClock = [Diagnostics.Stopwatch]::StartNew()
        $store = Open-SpyDrive $profile $profile.InitialRoot
    }
    $window = Read-Window @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="GS.Shadow.Folder" Width="1280" Height="760" MinWidth="1100" MinHeight="620"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="14"
        Background="#150F20" Foreground="#F5EBFF">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#FAF1FF"/>
      <Setter Property="Background" Value="#42295D"/>
      <Setter Property="BorderBrush" Value="#765497"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Surface" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Background" Value="#614085"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Surface" Property="Background" Value="#321D4A"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Surface" Property="BorderBrush" Value="#E8BAFF"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Surface" Property="Opacity" Value=".42"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="GridViewColumnHeader">
      <Setter Property="Background" Value="#372349"/>
      <Setter Property="Foreground" Value="#ECD6FF"/>
      <Setter Property="Padding" Value="8"/>
    </Style>
    <Style TargetType="ListViewItem">
      <Setter Property="Foreground" Value="#F5EBFF"/>
      <Setter Property="Padding" Value="4,6"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListViewItem">
            <Border x:Name="Row" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" Padding="{TemplateBinding Padding}">
              <GridViewRowPresenter Content="{TemplateBinding Content}"
                  Columns="{Binding Path=(GridView.ColumnCollection), RelativeSource={RelativeSource TemplatedParent}}"
                  VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Row" Property="Background" Value="#372349"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Row" Property="Background" Value="#563474"/>
                <Setter TargetName="Row" Property="BorderBrush" Value="#A675D3"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Row" Property="BorderBrush" Value="#E2B9FF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid>
   <Grid.ColumnDefinitions><ColumnDefinition Width="440"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
   <!-- Слева во всю высоту — грифон из частиц -->
   <Grid x:Name="CharacterArea" Grid.Column="0" Background="#1B1128">
     <Image x:Name="SpyCharacter" Stretch="Uniform" Margin="10"/>
   </Grid>
   <DockPanel Grid.Column="1" x:Name="VaultPanel" Margin="26,20,22,20">
    <StackPanel DockPanel.Dock="Top" Margin="0,0,0,14">
      <TextBlock Text="GS.Shadow.Folder" FontSize="38" FontWeight="Bold" Foreground="#E4B6FF"/>
      <DockPanel Margin="0,2,0,8">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
          <TextBlock x:Name="VersionLabel" Foreground="#9E86B5" FontSize="12" VerticalAlignment="Center" Margin="12,0,8,0"/>
          <Button x:Name="CheckUpdates" Content="Проверить обновления" FontSize="12" Padding="9,3"/>
        </StackPanel>
        <TextBlock x:Name="ProfileName" Foreground="#C8B0DD" VerticalAlignment="Center"/>
      </DockPanel>
      <WrapPanel>
        <TextBlock Text="Диск хранения" VerticalAlignment="Center" Margin="0,0,9,0"/>
        <ComboBox x:Name="StorageDrive" MinWidth="86" Margin="0,0,8,0"/>
        <Button x:Name="SignOut" Content="Сменить профиль" Padding="9,5"/>
      </WrapPanel>
      <WrapPanel Margin="0,8,0,0">
        <TextBlock Text="Автовыход, мин (0 — выкл.)" VerticalAlignment="Center" Margin="0,0,9,0"/>
        <TextBox x:Name="TimeoutMinutes" Width="64" MaxLength="4" Padding="5" Margin="0,0,8,0"/>
        <Button x:Name="ApplyTimeout" Content="Применить" Padding="9,5"/>
      </WrapPanel>
    </StackPanel>
    <TextBlock x:Name="Hint" DockPanel.Dock="Bottom" Foreground="#D5BDEA" Margin="0,8,0,0" TextWrapping="Wrap"/>
    <Border DockPanel.Dock="Bottom" Background="#2D1B3D" CornerRadius="7" Padding="10" Margin="0,10,0,0">
      <TextBlock Foreground="#E2CEEF" FontSize="12" TextWrapping="Wrap"
                 Text="При автовыходе хранилища отключаются. Сохраняйте правки: открытые файлы могут быть отключены принудительно. Для восстановления храните копию профиля и VHDX отдельно от рабочего диска."/>
    </Border>
    <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
      <Button x:Name="Backup" Content="Сделать резервную копию" Padding="14,6" Margin="0,0,8,0"/>
      <Button x:Name="Restore" Content="Восстановить из копии" Padding="14,6" Margin="0,0,8,0"/>
      <Button x:Name="Location" Content="Место хранения" Padding="14,6"/>
    </WrapPanel>
    <WrapPanel DockPanel.Dock="Bottom" Margin="0,12,0,0">
      <Button x:Name="Create" Content="Создать" Padding="14,6" Margin="0,0,8,0"/>
      <Button x:Name="OpenVault" Content="Подключить" Padding="14,6" Margin="0,0,8,0" IsEnabled="False"/>
      <Button x:Name="Browse" Content="Проводник" Padding="14,6" Margin="0,0,8,0" IsEnabled="False"/>
      <Button x:Name="Disconnect" Content="Отключить" Padding="14,6" IsEnabled="False"/>
      <Button x:Name="DisconnectAll" Content="Отключить все" Padding="14,6" Margin="8,0,0,0" IsEnabled="False"/>
    </WrapPanel>
    <ListView x:Name="VaultList" SelectionMode="Single" Background="#20162D" Foreground="#F5EBFF" BorderBrush="#493260">
      <ListView.View>
        <GridView>
          <GridViewColumn Header="Хранилище" Width="225" DisplayMemberBinding="{Binding Name}"/>
          <GridViewColumn Header="Состояние" Width="120" DisplayMemberBinding="{Binding State}"/>
          <GridViewColumn Header="Диск" Width="60" DisplayMemberBinding="{Binding Drive}"/>
        </GridView>
      </ListView.View>
    </ListView>
   </DockPanel>
   <TextBlock x:Name="LockedStatus" Grid.Column="1" Margin="26,0,22,0" Visibility="Collapsed" VerticalAlignment="Center"
              Text="Время сеанса истекло. Отключаем хранилища…" TextWrapping="Wrap"
              FontSize="23" Foreground="#E4B6FF"/>
  </Grid>
</Window>
'@
    $iconPath = Join-Path $PSScriptRoot 'GS.SecretFolder-Detective-Safe.png'
    if ([IO.File]::Exists($iconPath)) {
        $window.Icon = [Windows.Media.Imaging.BitmapImage]::new([Uri]::new($iconPath))
    }
    $characterPath = Join-Path $PSScriptRoot 'GS.SHADOW-Character.png'
    if ([IO.File]::Exists($characterPath)) {
        # Анимированный грифон из частиц; если не получилось — обычная картинка
        $griffinDll = Join-Path $PSScriptRoot 'GS.Shadow.Griffin.dll'
        $animated = $false
        if ([IO.File]::Exists($griffinDll)) {
            try {
                Add-Type -AssemblyName System.Drawing, WindowsFormsIntegration
                Add-Type -Path $griffinDll
                $griffinHost = [Windows.Forms.Integration.WindowsFormsHost]::new()
                $griffinHost.Child = [GSShadow.ShadowGriffin]::new([Drawing.Bitmap]::new($characterPath))
                $area = $window.FindName('CharacterArea')
                $area.Children.Clear()
                $null = $area.Children.Add($griffinHost)
                $animated = $true
            } catch { $animated = $false }
        }
        if (-not $animated) {
            $window.FindName('SpyCharacter').Source = [Windows.Media.Imaging.BitmapImage]::new([Uri]::new($characterPath))
        }
    }
    $window.FindName('VersionLabel').Text = 'Версия ' + $appVersion
    $updateButton = $window.FindName('CheckUpdates')
    $updateButton.Add_Click({ Invoke-WindowAction { Invoke-ShadowUpdate } })
    $panel = $window.FindName('VaultPanel')
    $lockedStatus = $window.FindName('LockedStatus')
    $list = $window.FindName('VaultList')
    $hint = $window.FindName('Hint')
    $connect = $window.FindName('OpenVault')
    $browse = $window.FindName('Browse')
    $disconnect = $window.FindName('Disconnect')
    $disconnectAll = $window.FindName('DisconnectAll')
    $drivePicker = $window.FindName('StorageDrive')
    $profileLabel = $window.FindName('ProfileName')
    $timeoutBox = $window.FindName('TimeoutMinutes')
    $script:changingDrive = $false
    if ($null -ne $profile) {
        $profileLabel.Text = 'Локальный профиль · ' + $profile.Login
        $drivePicker.ItemsSource = $profile.Roots
        $drivePicker.SelectedItem = $profile.InitialRoot
        $timeoutBox.Text = [string]$autoLockMinutes
        $window.FindName('Location').Visibility = 'Collapsed'
        $window.FindName('Backup').Content = 'Копия выбранного диска'
    } else {
        $drivePicker.IsEnabled = $false
        $window.FindName('SignOut').IsEnabled = $false
        $window.FindName('ApplyTimeout').IsEnabled = $false
        $timeoutBox.IsEnabled = $false
    }
    $drivePicker.Add_SelectionChanged({
        if ($changingDrive -or $null -eq $profile -or -not $drivePicker.SelectedItem) { return }
        $previous = $profile.InitialRoot
        try {
            $selectedRoot = [string]$drivePicker.SelectedItem
            if ($selectedRoot -eq $previous) { return }
            if ($store.Open.Count) { throw 'Отключите открытые хранилища перед сменой диска.' }
            $nextStore = Open-SpyDrive $profile $selectedRoot
            $store.Lock.Dispose()
            $script:store = $nextStore
            $profile.InitialRoot = $selectedRoot
            Update-VaultList
        } catch {
            $script:changingDrive = $true
            $drivePicker.SelectedItem = $previous
            $script:changingDrive = $false
            Show-ErrorMessage $_.Exception.Message
        }
    })
    $window.FindName('SignOut').Add_Click({
        if ($store.Open.Count) { Show-ErrorMessage 'Отключите открытые хранилища перед выходом.'; return }
        $script:restartLogin = $true
        $window.Close()
    })
    $testResult = @{ Error = $null; AfterClose = $null }
    $transferTimer = [Windows.Threading.DispatcherTimer]::new()
    $transferTimer.Interval = [TimeSpan]::FromMilliseconds(250)
    $transferTimer.Add_Tick({ Complete-VaultTransfer })
    $window.FindName('ApplyTimeout').Add_Click({
        Invoke-WindowAction {
            $minutes = 0
            if (-not [int]::TryParse($timeoutBox.Text, [ref]$minutes) -or $minutes -lt 0 -or $minutes -gt 1440) {
                throw 'Укажите от 0 до 1440 минут. Ноль отключает автовыход.'
            }
            Set-SpyTimeout $profile $minutes
            $script:autoLockMinutes = $minutes
            $script:loginDeadline = [DateTime]::UtcNow.AddMinutes($minutes)
            $loginClock.Restart()
            $hint.Text = if ($minutes -eq 0) { 'Автовыход отключён.' } else { "Автовыход через $minutes мин." }
        }
    })
    if ($null -ne $profile) {
        $autoLockTimer = [Windows.Threading.DispatcherTimer]::new()
        $autoLockTimer.Interval = [TimeSpan]::FromSeconds(2)
        $autoLockTimer.Add_Tick({
            if ($autoLockPending -or ($autoLockMinutes -gt 0 -and
                ([DateTime]::UtcNow -ge $loginDeadline -or $loginClock.Elapsed.TotalMinutes -ge $autoLockMinutes))) {
                Invoke-SpyAutoLock
            }
        })
        $autoLockTimer.Start()
    }

    $list.Add_SelectionChanged({
        $selected = $list.SelectedItem
        $active = $null -ne $selected -and $store.Open.ContainsKey($selected.Id)
        $connect.IsEnabled = $null -ne $selected -and -not $active
        $browse.IsEnabled = $active
        $disconnect.IsEnabled = $active
    })
    $window.FindName('Create').Add_Click({
        Invoke-WindowAction {
            $fields = Read-VaultInput $true ''
            if ($null -eq $fields) { return }
            try {
                if ($autoLockPending) { return }
                $created = New-Vault $store $fields.Name (Get-VaultAutomaticSize $store) $fields.Password $fields.Hint
                Update-VaultList $created.Id
            } finally { $fields.Password.Dispose() }
        }
    })
    $connect.Add_Click({
        Invoke-WindowAction {
            $selected = $list.SelectedItem
            if ($null -eq $selected) { return }
            $passwordHint = Get-SpyVaultHint $store $selected.Id $selected.Hint
            $fields = Read-VaultInput $false $selected.Name $passwordHint
            if ($null -eq $fields) { return }
            try {
                if ($autoLockPending) { return }
                $root = Open-Vault $store $selected.Id $fields.Password
                Update-VaultList $selected.Id
                Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList $root
            } catch {
                $passwordHint = Get-SpyVaultHint $store $selected.Id $selected.Hint
                if ($passwordHint) { throw ($_.Exception.Message + [Environment]::NewLine + 'Подсказка: ' + $passwordHint) }
                throw
            } finally { $fields.Password.Dispose() }
        }
    })
    $browse.Add_Click({
        Invoke-WindowAction {
            $selected = $list.SelectedItem
            if ($null -ne $selected -and $store.Open.ContainsKey($selected.Id)) {
                Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList $selected.Drive
            }
        }
    })
    $disconnect.Add_Click({
        Invoke-WindowAction {
            $selected = $list.SelectedItem
            if ($null -eq $selected) { return }
            Close-Vault $store $selected.Id
            Update-VaultList $selected.Id
        }
    })
    $disconnectAll.Add_Click({
        Invoke-WindowAction {
            try { foreach ($id in @($store.Open.Keys)) { Close-Vault $store $id } }
            finally { Update-VaultList }
        }
    })
    $window.FindName('Backup').Add_Click({
        Invoke-WindowAction {
            if ($store.Open.Count) { throw 'Сначала отключите все хранилища.' }
            if (-not @(Get-Vaults $store).Count) { throw 'Список хранилищ пуст.' }
            $destination = Select-VaultFolder 'Выберите диск или папку для резервной копии.'
            if ($destination) { Start-VaultTransfer 'Backup' $destination '' }
        }
    })
    $window.FindName('Restore').Add_Click({
        Invoke-WindowAction {
            if ($store.Open.Count) { throw 'Сначала отключите все хранилища.' }
            $backup = Select-VaultFolder 'Выберите папку резервной копии, в которой лежат файлы VHDX.'
            if (-not $backup) { return }
            $destination = if ($null -ne $profile) { Split-Path $store.Directory }
                           else { Select-VaultFolder 'Выберите диск или папку для восстановленных хранилищ.' }
            if ($destination) { Start-VaultTransfer 'Restore' $destination $backup }
        }
    })
    $window.FindName('Location').Add_Click({
        Invoke-WindowAction {
            if ($store.Open.Count) { throw 'Сначала отключите все хранилища.' }
            $message = "Текущее место хранения:$([Environment]::NewLine)$($store.Directory)" +
                "$([Environment]::NewLine)$([Environment]::NewLine)Выбрать новое место? Существующие хранилища будут скопированы."
            if ([Windows.MessageBox]::Show($window, $message, 'Место хранения', 'YesNo', 'Question') -ne 'Yes') { return }
            $destination = Select-VaultFolder 'Выберите диск или папку для рабочих хранилищ.'
            if ($destination) { Start-VaultTransfer 'Move' $destination '' }
        }
    })
    $window.Add_Closing({
        param($sender, $eventArgs)
        if ($null -ne $transfer) {
            $eventArgs.Cancel = $true
            Show-VaultMessage 'Дождитесь завершения копирования.'
            return
        }
        try { Close-VaultStore $store }
        catch {
            if ($SelfTest) { $testResult.Error = $_ }
            else {
                $eventArgs.Cancel = $true
                Update-VaultList
                Show-ErrorMessage ("Не удалось отключить все диски. Сохраните и закройте открытые файлы, затем повторите." +
                    [Environment]::NewLine + $_.Exception.Message.Replace($store.Directory, '[хранилище]'))
            }
        }
    })
    Update-VaultList

    # Тихая проверка обновлений в фоне: если есть новая версия — кнопка подсветится
    $updateCheck = $null
    if (-not $SelfTest) {
        try {
            $checker = [PowerShell]::Create()
            $null = $checker.AddScript((Get-Item function:Get-ShadowRelease).ScriptBlock.ToString()).AddArgument($shadowRepo).AddArgument($appVersion)
            $updateCheck = @{ Worker = $checker; Pending = $checker.BeginInvoke() }
            $updateTimer = [Windows.Threading.DispatcherTimer]::new()
            $updateTimer.Interval = [TimeSpan]::FromSeconds(1)
            $updateTimer.Add_Tick({
                if (-not $updateCheck.Pending.IsCompleted) { return }
                $updateTimer.Stop()
                try {
                    $found = @($updateCheck.Worker.EndInvoke($updateCheck.Pending)) | Select-Object -First 1
                    if (Test-ShadowNewer $found) {
                        $updateButton.Content = "Обновить до $($found.Tag)"
                        $updateButton.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#8A3FC4')
                    }
                } catch { } finally { $updateCheck.Worker.Dispose() }
            })
            $updateTimer.Start()
        } catch { }
    }

    if ($SelfTest) {
        . (Join-Path $PSScriptRoot 'SelfTest.ps1')
        $window.Title = 'GS.Shadow.Folder — проверка двух хранилищ'
        $window.ShowInTaskbar = $false
        $window.ShowActivated = $false
        $window.Add_ContentRendered({
            try { $testResult.AfterClose = @(Invoke-VaultChecks $store) }
            catch { $testResult.Error = $_ }
            finally { $window.Close() }
        })
    }
    $null = $window.ShowDialog()
    if ($SelfTest) {
        if ($null -ne $testResult.Error) { throw $testResult.Error }
        if (@($testResult.AfterClose).Count -ne 2) { throw 'Проверка закрытия окна не выполнилась.' }
        foreach ($probe in $testResult.AfterClose) { Assert-PathGone $probe }
        Write-TestLine 'PASS: both drive roots and nested paths are inaccessible after the main window closes.'
        Write-TestLine 'RESULT: PASS'
    }
} catch {
    if ($SelfTest) {
        [IO.File]::AppendAllLines($testReport, [string[]]@('RESULT: FAIL', ($_ | Out-String), $_.ScriptStackTrace))
    } else { Show-ErrorMessage $_.Exception.Message }
    exit 1
} finally {
    if ($null -ne $autoLockTimer) { $autoLockTimer.Stop() }
    if ($null -ne $store) {
        foreach ($session in $store.Open.Values) { $session.Handle.Dispose() }
        $store.Lock.Dispose()
    }
    if ($null -ne $profile) { [Array]::Clear($profile.Key, 0, $profile.Key.Length) }
}
if ($restartLogin) {
    $command = '-NoProfile -STA -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $command -WindowStyle Hidden
}
