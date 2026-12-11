<#
    FixDocuments.ps1 - починка сохранений Mafia II: Definitive Edition.

    Игра молчит, если в пути к папке «Документы» есть кириллица,
    например C:\Users\Иван\Documents, или если папкой управляет OneDrive.

    Меню:
        1. Удалить OneDrive
        2. Отключить OneDrive и перенести «Документы»
        3. Исправить через junction
        4. Откатить последнее изменение
        0. Выход

    Описание каждого пункта лежит рядом, в ИНСТРУКЦИЯ.md.

    Запуск: двойной клик по «Запустить.bat» или
            powershell -ExecutionPolicy Bypass -File .\FixDocuments.ps1

    Служебные ключи: -Check показывает состояние и выходит, -LoadOnly только
    загружает функции для проверок, -Rollback запускает откат без меню.
#>

param(
    [switch]$Check,
    [switch]$LoadOnly,
    [switch]$Rollback
)

# Папка, в которой лежит скрипт. Туда же складываются резервные копии.
$script:BaseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:BackupDir = Join-Path $script:BaseDir 'backups'
$script:JunctionLog = Join-Path $script:BackupDir 'junctions.txt'
# Путь последнего переноса «Документов» из пункта 2, чтобы пункт 5 мог найти копию.
$script:LastMovePathFile = Join-Path $script:BackupDir 'last_move_path.txt'

$script:UserShellKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
$script:ShellKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders'
$script:OneDrivePolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive'
$script:RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

# Функция проверяет, запущен ли скрипт от администратора.
function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Функция читает текущий путь папки «Документы» из реестра.
# Если значения нет, возвращает стандартный путь пользователя.
function Get-DocumentsPath {
    $raw = (Get-ItemProperty -Path $script:UserShellKey -Name 'Personal' -ErrorAction SilentlyContinue).Personal
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return (Join-Path $env:USERPROFILE 'Documents')
    }
    return [Environment]::ExpandEnvironmentVariables($raw)
}

# Функция читает путь «Документов» из второй ветки реестра (Shell Folders).
function Get-DocumentsPathFallback {
    $raw = (Get-ItemProperty -Path $script:ShellKey -Name 'Personal' -ErrorAction SilentlyContinue).Personal
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return ''
    }
    return $raw
}

# Функция возвращает $true, если в пути только латиница, цифры и обычная пунктуация.
function Test-AsciiPath {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ($Value -notmatch '[^\x20-\x7E]')
}

# Функция проверяет, лежат ли «Документы» внутри OneDrive.
function Test-InOneDrive {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    if ($Value -match 'OneDrive') { return $true }
    if ($env:OneDrive -and $Value.StartsWith($env:OneDrive, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $false
}

# Функция читает значение политики DisableFileSyncNGSC. Пусто, если политики нет.
function Get-OneDrivePolicy {
    return (Get-ItemProperty -Path $script:OneDrivePolicyKey -Name 'DisableFileSyncNGSC' -ErrorAction SilentlyContinue).DisableFileSyncNGSC
}

# Функция находит папку сохранений Mafia II в «Документах».
function Get-MafiaSaveFolder {
    $documents = Get-DocumentsPath
    $candidates = @(
        (Join-Path $documents 'My Games\Mafia II Definitive Edition'),
        (Join-Path $documents 'My Games\Mafia II'),
        (Join-Path $documents 'My Games\Mafia 2')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) { return $candidate }
    }
    return $candidates[0]
}

# Функция показывает, запущен ли процесс OneDrive.
function Test-OneDriveRunning {
    return [bool](Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue)
}

# Функция проверяет, указывает ли путь на junction или симлинк.
function Test-IsJunction {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $false }
    $item = Get-Item $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]$item.LinkType
}

# Функция печатает текущее состояние и ничего не меняет.
function Show-Status {
    $documents = Get-DocumentsPath
    $fallback = Get-DocumentsPathFallback
    $policy = Get-OneDrivePolicy

    Write-Host ''
    Write-Host '=== Состояние системы ===' -ForegroundColor Cyan
    if (Test-IsAdmin) { Write-Host 'Права администратора: есть' } else { Write-Host 'Права администратора: нет' }
    Write-Host ('Путь «Документов»:      ' + $documents)
    if ($fallback) { Write-Host ('Дубль в Shell Folders:  ' + $fallback) } else { Write-Host 'Дубль в Shell Folders:  нет значения' }

    if (Test-IsJunction $documents) {
        Write-Host '«Документы» это junction, ссылка на другую папку.' -ForegroundColor Yellow
    }

    if (Test-AsciiPath $documents) {
        Write-Host 'Кириллица в пути:       нет' -ForegroundColor Green
    }
    else {
        Write-Host 'Кириллица в пути:       ЕСТЬ, сохранения не будут работать' -ForegroundColor Red
    }

    if (Test-InOneDrive $documents) {
        Write-Host 'Путь внутри OneDrive:   да, синхронизация может вернуть папку обратно' -ForegroundColor Yellow
    }
    else {
        Write-Host 'Путь внутри OneDrive:   нет' -ForegroundColor Green
    }

    if ($policy -eq 1) {
        Write-Host 'Политика OneDrive:      синхронизация запрещена (DisableFileSyncNGSC = 1)' -ForegroundColor Green
    }
    elseif ($null -eq $policy) {
        Write-Host 'Политика OneDrive:      не задана' -ForegroundColor Yellow
    }
    else {
        Write-Host ('Политика OneDrive:      DisableFileSyncNGSC = ' + $policy) -ForegroundColor Yellow
    }

    if (Test-OneDriveRunning) {
        Write-Host 'OneDrive запущен.' -ForegroundColor Yellow
    }
    else {
        Write-Host 'OneDrive не запущен.' -ForegroundColor Green
    }

    $saves = Get-MafiaSaveFolder
    if (Test-Path $saves) {
        Write-Host ('Папка сохранений игры:  ' + $saves)
    }
    else {
        Write-Host ('Папки сохранений нет, ожидается здесь: ' + $saves) -ForegroundColor Yellow
    }

    if (Get-Process -Name 'Mafia2' -ErrorAction SilentlyContinue) {
        Write-Host 'Игра Mafia II сейчас запущена, перед изменениями её нужно закрыть.' -ForegroundColor Red
    }

    if (Test-Path $script:JunctionLog) {
        $count = (Get-Content $script:JunctionLog | Where-Object { $_.Trim() }).Count
        Write-Host ('Записей о junction:     ' + $count)
    }
    Write-Host ''
}

# Функция делает резервную копию веток реестра в папку backups.
# Возвращает путь к файлу с основными значениями.
function New-RegistryBackup {
    if (-not (Test-Path $script:BackupDir)) {
        New-Item -ItemType Directory -Path $script:BackupDir -Force | Out-Null
    }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    $mainFile = Join-Path $script:BackupDir ('shellfolders_' + $stamp + '.reg')
    $secondFile = Join-Path $script:BackupDir ('shellfolders_extra_' + $stamp + '.reg')

    reg export 'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' $mainFile /y | Out-Null
    reg export 'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders' $secondFile /y | Out-Null

    # Если первая ветка выгрузилась с ошибкой, работать дальше нельзя.
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $mainFile)) {
        throw 'Не удалось сохранить резервную копию реестра. Изменения отменены.'
    }
    Write-Host ('Резервная копия реестра: ' + $mainFile) -ForegroundColor Green
    Write-Host ('Дубль:                   ' + $secondFile)
    return $mainFile
}

# Функция делает снимок текущего состояния при запуске программы, до меню:
# ключи реестра и папка сохранений игры целиком, как есть.
# Снимок лежит в backups\auto_<дата> и сам не удаляется.
function New-AutoBackup {
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    $dir = Join-Path $script:BackupDir ('auto_' + $stamp)
    try {
        New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
    }
    catch {
        Write-Host ('Не удалось создать папку для резервной копии: ' + $dir) -ForegroundColor Yellow
        return
    }

    reg export 'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' (Join-Path $dir 'shellfolders.reg') /y | Out-Null
    reg export 'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders' (Join-Path $dir 'shellfolders_extra.reg') /y | Out-Null
    reg export 'HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive' (Join-Path $dir 'onedrive_policy.reg') /y | Out-Null

    $saves = Get-MafiaSaveFolder
    if (Test-Path $saves) {
        $savesCopy = Join-Path $dir 'saves'
        robocopy $saves $savesCopy /E /COPY:DAT /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null
        if ($LASTEXITCODE -ge 8) {
            Write-Host ('Папку сохранений скопировать не удалось: ' + $saves) -ForegroundColor Yellow
        }
    }

    Write-Host ('Резервная копия при запуске: ' + $dir) -ForegroundColor Green
}

# Функция копирует файлы из старой папки в новую, ничего не удаляя.
# robocopy /E копирует подпапки вместе с пустыми, /COPY:DAT сохраняет даты.
# Коды возврата 0..7 означают успех, 8 и выше означают ошибку.
function Copy-DocumentsFiles {
    param([string]$From, [string]$To)

    if (-not (Test-Path $From)) {
        Write-Host ('Старой папки нет: ' + $From + ', копировать нечего.') -ForegroundColor Yellow
        return $true
    }

    Write-Host ('Копирую файлы: ' + $From + ' -> ' + $To)
    robocopy $From $To /E /COPY:DAT /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null
    $code = $LASTEXITCODE
    if ($code -ge 8) {
        Write-Host ('robocopy вернул код ' + $code + ', копирование не удалось.') -ForegroundColor Red
        return $false
    }
    Write-Host 'Файлы скопированы, старая папка не тронута.' -ForegroundColor Green
    return $true
}

# Функция записывает новый путь «Документов» в обе ветки реестра.
# User Shell Folders хранит REG_EXPAND_SZ, Shell Folders хранит REG_SZ.
function Set-DocumentsPath {
    param([string]$NewPath)

    New-ItemProperty -Path $script:UserShellKey -Name 'Personal' -Value $NewPath -PropertyType ExpandString -Force | Out-Null
    New-ItemProperty -Path $script:ShellKey -Name 'Personal' -Value $NewPath -PropertyType String -Force | Out-Null
    Write-Host ('Новый путь записан: ' + $NewPath) -ForegroundColor Green
}

# Функция перезапускает проводник, чтобы Windows подхватила новый путь.
function Restart-Explorer {
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
        Start-Process explorer
    }
    Write-Host 'Проводник перезапущен.' -ForegroundColor Green
}

# Функция проверяет новый путь «Документов» до записи в реестр.
# Возвращает текст ошибки или пустую строку, если путь годится.
function Test-TargetPath {
    param([string]$Target, [string]$Old)

    if (-not (Test-AsciiPath $Target)) {
        return 'В новом пути есть кириллица. Возьмите путь из латинских букв, например C:\Documents.'
    }
    if ($Target -eq $Old) {
        return 'Новый путь совпадает со старым, менять нечего.'
    }
    if ($Target.StartsWith($Old.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
        return 'Новая папка не может лежать внутри старой.'
    }
    if (Test-InOneDrive $Target) {
        return 'Новый путь внутри OneDrive, папку вернёт синхронизация. Выберите путь вне OneDrive.'
    }

    $root = [System.IO.Path]::GetPathRoot($Target)
    if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path $root)) {
        return 'Диска с таким путём нет.'
    }
    $drive = Get-PSDrive -Name $root.TrimEnd(':\') -ErrorAction SilentlyContinue
    if ($drive -and $drive.Free -lt 500MB) {
        return 'На диске меньше 500 МБ свободного места, копирование может не пройти.'
    }
    if (Get-Process -Name 'Mafia2' -ErrorAction SilentlyContinue) {
        return 'Сначала закройте игру Mafia II.'
    }
    return ''
}

# Функция переносит «Документы» на новый путь через реестр.
function Invoke-MoveDocuments {
    param([string]$Target = '')

    $old = Get-DocumentsPath
    Write-Host ''
    Write-Host ('Сейчас «Документы» лежат здесь: ' + $old)
    if ([string]::IsNullOrWhiteSpace($Target)) {
        Write-Host 'Новый путь вводится без кириллицы, например C:\Documents'
        $Target = Read-Host 'Новый путь (Enter чтобы отменить)'
    }
    if ([string]::IsNullOrWhiteSpace($Target)) {
        Write-Host 'Отмена, ничего не изменилось.'
        return $false
    }

    $Target = $Target.Trim().TrimEnd('\')
    $errorText = Test-TargetPath -Target $Target -Old $old
    if ($errorText) {
        Write-Host $errorText -ForegroundColor Red
        return $false
    }

    Write-Host ''
    Write-Host 'Будет сделано:' -ForegroundColor Yellow
    Write-Host ('1. Резервная копия ключей реестра в ' + $script:BackupDir)
    Write-Host ('2. Копирование файлов из ' + $old + ' в ' + $Target)
    Write-Host '3. Запись нового пути в реестр'
    Write-Host 'Старая папка и её файлы останутся на месте, удалять их скрипт не станет.'
    $answer = Read-Host 'Напишите ДА заглавными, чтобы продолжить'
    if ($answer -ne 'ДА') {
        Write-Host 'Отмена, ничего не изменилось.'
        return $false
    }

    try {
        New-RegistryBackup | Out-Null
    }
    catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
        return $false
    }

    if (-not (Test-Path $Target)) {
        New-Item -ItemType Directory -Path $Target -Force | Out-Null
    }
    if (-not (Copy-DocumentsFiles -From $old -To $Target)) {
        return $false
    }

    Set-DocumentsPath $Target
    Restart-Explorer
    # Путь запоминается для пункта 5: оттуда он предложит удалить копию.
    try {
        if (-not (Test-Path $script:BackupDir)) {
            New-Item -ItemType Directory -Path $script:BackupDir -Force | Out-Null
        }
        Set-Content -Path $script:LastMovePathFile -Value $Target -Encoding UTF8
    }
    catch {
        Write-Host ('Не удалось запомнить путь для пункта 5: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host 'Готово. Запустите Mafia II и проверьте, что сохранение создаётся.' -ForegroundColor Green
    Write-Host 'Откат ключей реестра делает пункт 4 меню.'
    return $true
}

# Функция ставит политику, запрещающую OneDrive синхронизировать файлы.
# Нужны права администратора, ветка HKLM.
function Disable-OneDriveSync {
    if (-not (Test-IsAdmin)) {
        Write-Host 'Для этого шага нужны права администратора. Запустите «Запустить.bat» и согласитесь на запрос Windows.' -ForegroundColor Red
        return $false
    }

    $policy = Get-OneDrivePolicy
    if ($policy -eq 1) {
        Write-Host 'Политика уже стоит, DisableFileSyncNGSC = 1. Ничего не меняю.' -ForegroundColor Green
        return $true
    }

    Write-Host 'Будет создано значение DisableFileSyncNGSC = 1 в политике Windows.'
    Write-Host 'OneDrive перестанет синхронизировать папки. Приложение не удаляется, файлы не трогаются.'
    $answer = Read-Host 'Напишите ДА заглавными, чтобы продолжить'
    if ($answer -ne 'ДА') {
        Write-Host 'Отмена, ничего не изменилось.'
        return $false
    }

    if (-not (Test-Path $script:OneDrivePolicyKey)) {
        New-Item -Path $script:OneDrivePolicyKey -Force | Out-Null
    }
    New-ItemProperty -Path $script:OneDrivePolicyKey -Name 'DisableFileSyncNGSC' -Value 1 -PropertyType DWord -Force | Out-Null
    Write-Host 'Политика включена. Перезагрузите компьютер, чтобы OneDrive её увидел.' -ForegroundColor Green
    return $true
}

# Функция пункта 2: отключает синхронизацию OneDrive и переносит «Документы».
function Invoke-DisableAndMove {
    Write-Host ''
    Write-Host '=== Пункт 2: отключить OneDrive и перенести «Документы» ===' -ForegroundColor Cyan
    Write-Host 'Сначала ставится политика, потом переносится папка.'
    Write-Host 'Если перенести папку при живой синхронизации, OneDrive может вернуть всё обратно.'
    Write-Host ''

    if (-not (Disable-OneDriveSync)) {
        Write-Host 'Перенос не начат, сначала нужно разобраться с политикой.'
        return
    }

    Invoke-MoveDocuments | Out-Null
}

# Функция пункта 1: удаляет OneDrive с компьютера.
# Данные в облаке не трогаются, локальная копия может исчезнуть.
function Remove-OneDrive {
    Write-Host ''
    Write-Host '=== Пункт 1: удалить OneDrive ===' -ForegroundColor Cyan
    if (-not (Test-IsAdmin)) {
        Write-Host 'Нужны права администратора. Запустите «Запустить.bat».' -ForegroundColor Red
        return
    }

    Write-Host 'Что произойдёт:' -ForegroundColor Yellow
    Write-Host '1. Скрипт останавливает OneDrive и запускает официальный деинсталлятор OneDriveSetup.exe /uninstall.'
    Write-Host '2. Удаляется папка программы в LOCALAPPDATA и запись автозапуска.'
    Write-Host '3. Файлы, которые есть только в облаке, на диск не скачиваются.'
    Write-Host ''
    Write-Host 'Чего скрипт не делает: не удаляет вашу папку OneDrive с документами и не чистит облако.' -ForegroundColor Yellow
    Write-Host 'Перед удалением убедитесь, что нужные файлы скачаны на диск.' -ForegroundColor Red
    Write-Host ''

    $answer = Read-Host 'Напишите УДАЛИТЬ заглавными, чтобы продолжить'
    if ($answer -ne 'УДАЛИТЬ') {
        Write-Host 'Отмена, ничего не изменилось.'
        return
    }

    # Резервная копия автозапуска и веток «Документов» на случай отката.
    try {
        New-RegistryBackup | Out-Null
    }
    catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
        return
    }
    $runBackup = Join-Path $script:BackupDir ('run_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') + '.reg')
    reg export 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' $runBackup /y | Out-Null

    if (Test-OneDriveRunning) {
        Stop-Process -Name 'OneDrive' -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }

    $setup = Join-Path $env:SystemRoot 'SysWOW64\OneDriveSetup.exe'
    if (-not (Test-Path $setup)) {
        $setup = Join-Path $env:SystemRoot 'System32\OneDriveSetup.exe'
    }

    if (Test-Path $setup) {
        Write-Host 'Запускаю деинсталлятор OneDrive, это занимает до минуты.'
        Start-Process -FilePath $setup -ArgumentList '/uninstall' -Wait
    }
    else {
        Write-Host 'Деинсталлятор OneDriveSetup.exe не найден, удаляю остатки вручную.' -ForegroundColor Yellow
    }

    $programDir = Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive'
    if (Test-Path $programDir) {
        Remove-Item -Path $programDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    Remove-ItemProperty -Path $script:RunKey -Name 'OneDrive' -ErrorAction SilentlyContinue

    Write-Host ''
    if (Test-Path $programDir) {
        Write-Host 'Папка OneDrive осталась на месте. Перезагрузите компьютер и запустите пункт 1 ещё раз.' -ForegroundColor Yellow
    }
    else {
        Write-Host 'OneDrive удалён. Перезагрузите компьютер.' -ForegroundColor Green
    }
    Write-Host ('Копия автозапуска: ' + $runBackup)
}

# Функция пункта 3: чинит сохранения junction-ссылкой, не трогая реестр.
# Папка сохранений переезжает на путь без кириллицы, на старом месте остаётся ссылка.
function Install-JunctionFix {
    Write-Host ''
    Write-Host '=== Пункт 3: исправление через junction ===' -ForegroundColor Cyan

    if (Get-Process -Name 'Mafia2' -ErrorAction SilentlyContinue) {
        Write-Host 'Сначала закройте игру Mafia II.' -ForegroundColor Red
        return
    }

    $source = Get-MafiaSaveFolder
    Write-Host ('Папка сохранений игры: ' + $source)
    if (-not (Test-Path $source)) {
        Write-Host 'Такой папки нет. Запустите игру один раз, чтобы она её создала, или введите путь руками.' -ForegroundColor Yellow
        $source = Read-Host 'Путь к папке сохранений (Enter чтобы отменить)'
        if ([string]::IsNullOrWhiteSpace($source)) {
            Write-Host 'Отмена, ничего не изменилось.'
            return
        }
        $source = $source.Trim().TrimEnd('\')
        if (-not (Test-Path $source)) {
            Write-Host 'Папки по этому пути нет.' -ForegroundColor Red
            return
        }
    }

    if (Test-IsJunction $source) {
        Write-Host 'Это уже junction, чинить нечего.' -ForegroundColor Green
        return
    }

    Write-Host 'Новый путь для самих файлов, без кириллицы. По умолчанию C:\Mafia2Saves'
    $target = Read-Host 'Новый путь (Enter чтобы взять C:\Mafia2Saves)'
    if ([string]::IsNullOrWhiteSpace($target)) {
        $target = 'C:\Mafia2Saves'
    }
    $target = $target.Trim().TrimEnd('\')

    if (-not (Test-AsciiPath $target)) {
        Write-Host 'В новом пути есть кириллица, возьмите другой.' -ForegroundColor Red
        return
    }
    if ($target.StartsWith($source + '\', [StringComparison]::OrdinalIgnoreCase) -or $source.StartsWith($target + '\', [StringComparison]::OrdinalIgnoreCase)) {
        Write-Host 'Новый путь не должен пересекаться со старой папкой.' -ForegroundColor Red
        return
    }
    if (Test-Path $target) {
        $items = @(Get-ChildItem -Path $target -Force -ErrorAction SilentlyContinue)
        if ($items.Count -gt 0) {
            Write-Host 'Папка для новых файлов уже не пустая. Возьмите другую, чтобы не смешать данные.' -ForegroundColor Red
            return
        }
    }

    $backup = $source + '_backup_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss')

    Write-Host ''
    Write-Host 'Будет сделано:' -ForegroundColor Yellow
    Write-Host ('1. Файлы скопируются в ' + $target)
    Write-Host ('2. Старая папка переименуется в ' + $backup)
    Write-Host ('3. На старом месте появится junction на ' + $target)
    Write-Host 'Реестр не меняется, «Документы» остаются на месте.'
    $answer = Read-Host 'Напишите ДА заглавными, чтобы продолжить'
    if ($answer -ne 'ДА') {
        Write-Host 'Отмена, ничего не изменилось.'
        return
    }

    if (-not (Test-Path $target)) {
        New-Item -ItemType Directory -Path $target -Force | Out-Null
    }
    if (-not (Copy-DocumentsFiles -From $source -To $target)) {
        return
    }

    Rename-Item -Path $source -NewName (Split-Path -Leaf $backup) -ErrorAction Stop

    $result = cmd /c ('mklink /J "' + $source + '" "' + $target + '"')
    Write-Host ($result -join ' ')
    if (-not (Test-IsJunction $source)) {
        Write-Host 'Junction создать не удалось. Возвращаю папку на место.' -ForegroundColor Red
        Rename-Item -Path $backup -NewName (Split-Path -Leaf $source) -ErrorAction SilentlyContinue
        return
    }

    if (-not (Test-Path $script:BackupDir)) {
        New-Item -ItemType Directory -Path $script:BackupDir -Force | Out-Null
    }
    Add-Content -Path $script:JunctionLog -Value ($source + '|' + $backup + '|' + $target) -Encoding UTF8

    Write-Host ''
    Write-Host 'Готово. Ссылка стоит, старые файлы лежат в резервной папке.' -ForegroundColor Green
    Write-Host 'Если игра не увидит сохранения, пункт 4 меню вернёт всё как было.'
}

# Функция пункта 4: убирает junction-ссылки и откатывает ключи реестра.
function Invoke-Rollback {
    Write-Host ''
    Write-Host '=== Пункт 4: откат ===' -ForegroundColor Cyan

    if (-not (Test-IsAdmin)) {
        Write-Host 'Для отката нужны права администратора. Запустите «Запустить.bat».' -ForegroundColor Red
        return
    }

    $answer = Read-Host 'Вернуть ключи реестра и убрать junction, созданные скриптом? Напишите ДА'
    if ($answer -ne 'ДА') {
        Write-Host 'Отмена, ничего не изменилось.'
        return
    }

    # Сначала junction: удаляем ссылку и возвращаем старую папку.
    if (Test-Path $script:JunctionLog) {
        $lines = @(Get-Content -Path $script:JunctionLog -Encoding UTF8 | Where-Object { $_.Trim() })
        [array]::Reverse($lines)
        foreach ($line in $lines) {
            $parts = $line.Split('|')
            if ($parts.Count -ne 3) { continue }
            $link = $parts[0]
            $backup = $parts[1]
            $target = $parts[2]

            if (Test-IsJunction $link) {
                cmd /c ('rmdir "' + $link + '"') | Out-Null
                Write-Host ('Ссылка убрана: ' + $link) -ForegroundColor Green
            }
            if ((Test-Path $backup) -and -not (Test-Path $link)) {
                Rename-Item -Path $backup -NewName (Split-Path -Leaf $link) -ErrorAction SilentlyContinue
                Write-Host ('Старая папка возвращена: ' + $link) -ForegroundColor Green
            }
            if (Test-Path $target) {
                Write-Host ('Копия файлов осталась в ' + $target + ', удалите её сами, если не нужна.')
            }
        }
        Remove-Item -Path $script:JunctionLog -Force -ErrorAction SilentlyContinue
    }
    else {
        Write-Host 'Записей о junction нет.'
    }

    # Потом реестр: импортируем самую свежую копию.
    $files = @()
    if (Test-Path $script:BackupDir) {
        $files = @(Get-ChildItem -Path $script:BackupDir -Filter 'shellfolders_*.reg' |
            Where-Object { $_.Name -notlike 'shellfolders_extra_*' } |
            Sort-Object LastWriteTime -Descending)
    }
    if ($files.Count -gt 0) {
        $latest = $files[0]
        Write-Host ('Восстанавливаю ключи из ' + $latest.FullName)
        reg import $latest.FullName | Out-Null
        $extra = Join-Path $script:BackupDir ($latest.BaseName.Replace('shellfolders_', 'shellfolders_extra_') + '.reg')
        if (Test-Path $extra) {
            reg import $extra | Out-Null
        }
        Restart-Explorer
        Write-Host 'Ключи реестра восстановлены.' -ForegroundColor Green
    }
    else {
        Write-Host 'Резервных копий реестра нет, ключи не менялись.' -ForegroundColor Yellow
    }

    Write-Host 'Политику OneDrive откат не снимает. Если нужно вернуть синхронизацию, выберите пункт 5 меню.' -ForegroundColor Yellow
}

# Функция пункта 5: возвращает синхронизацию OneDrive и убирает копии файлов,
# оставшиеся после пунктов 2 и 3. Политика снимается удалением значения
# DisableFileSyncNGSC, копии удаляются после показа пути и подтверждения.
function Invoke-RestoreOneDrive {
    Write-Host ''
    Write-Host '=== Пункт 5: вернуть OneDrive и убрать копии ===' -ForegroundColor Cyan

    $policy = Get-OneDrivePolicy
    if ($null -ne $policy) {
        $answer = Read-Host 'Снять политику DisableFileSyncNGSC и разрешить OneDrive синхронизацию? Напишите ДА'
        if ($answer -eq 'ДА') {
            if (-not (Test-IsAdmin)) {
                Write-Host 'Снять политику без прав администратора нельзя. Запустите «Запустить.bat».' -ForegroundColor Yellow
            }
            else {
                Remove-ItemProperty -Path $script:OneDrivePolicyKey -Name 'DisableFileSyncNGSC' -Force -ErrorAction SilentlyContinue
                Write-Host 'Политика снята, синхронизация OneDrive снова разрешена.' -ForegroundColor Green
            }
        }
        else {
            Write-Host 'Политика осталась на месте.' -ForegroundColor Yellow
        }
    }
    else {
        Write-Host 'Политики DisableFileSyncNGSC нет, синхронизация и так разрешена.' -ForegroundColor Green
    }

    # Копии из пункта 2: скрипт помнит путь, куда переносил «Документы».
    $copyPaths = @()
    if (Test-Path $script:LastMovePathFile) {
        $moved = (Get-Content -Path $script:LastMovePathFile -Encoding UTF8 | Select-Object -First 1)
        if ($moved -and (Test-Path $moved)) { $copyPaths += $moved }
    }

    # Копии из пункта 3: цель junction записана в журнале.
    if (Test-Path $script:JunctionLog) {
        foreach ($line in (Get-Content -Path $script:JunctionLog -Encoding UTF8 | Where-Object { $_.Trim() })) {
            $parts = $line.Split('|')
            if ($parts.Count -eq 3 -and (Test-Path $parts[2])) { $copyPaths += $parts[2] }
        }
    }

    if ($copyPaths.Count -eq 0) {
        Write-Host 'Копий файлов, оставленных скриптом, не найдено.'
        return
    }

    Write-Host 'Найдены копии файлов:'
    foreach ($p in $copyPaths) { Write-Host ('  ' + $p) }

    $answer = Read-Host 'Удалить перечисленные копии? Напишите УДАЛИТЬ'
    if ($answer -ne 'УДАЛИТЬ') {
        Write-Host 'Копии остались на месте.'
        return
    }

    foreach ($p in ($copyPaths | Select-Object -Unique)) {
        Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path $p) {
            Write-Host ('Не удалось удалить: ' + $p) -ForegroundColor Yellow
        }
        else {
            Write-Host ('Копия удалена: ' + $p) -ForegroundColor Green
        }
    }
}

# Главное меню. Повторяется, пока пользователь не выберет выход.
# Перед первым показом меню один раз делается резервная копия как есть.
function Start-Menu {
    New-AutoBackup
    while ($true) {
        Write-Host ''
        Write-Host '=== Починка сохранений Mafia II ===' -ForegroundColor Cyan
        Write-Host '1. Удалить OneDrive'
        Write-Host '2. Отключить OneDrive и перенести «Документы»'
        Write-Host '3. Исправить через junction'
        Write-Host '4. Откатить последнее изменение'
        Write-Host '5. Вернуть синхронизацию OneDrive и убрать копии файлов'
        Write-Host '0. Выход'
        $choice = Read-Host 'Выберите пункт'

        if ($choice -eq '1') { Remove-OneDrive }
        elseif ($choice -eq '2') { Invoke-DisableAndMove }
        elseif ($choice -eq '3') { Install-JunctionFix }
        elseif ($choice -eq '4') { Invoke-Rollback }
        elseif ($choice -eq '5') { Invoke-RestoreOneDrive }
        elseif ($choice -eq '0') { return }
        else { Write-Host 'Такого пункта нет, введите цифру из списка.' -ForegroundColor Yellow }
    }
}

if ($LoadOnly) {
    return
}

if ($Check) {
    Show-Status
    return
}

if ($Rollback) {
    Invoke-Rollback
    return
}

Start-Menu
