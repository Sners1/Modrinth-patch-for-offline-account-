# Modrinth App custom patch - installer, verifier and restorer.
#
# SAFETY: this script NEVER terminates, restarts or stops any process.
# It only reads process information to detect a running Modrinth App.
# It replaces only "Modrinth App.exe" in the selected installation folder.
# It never writes user data, Minecraft, other applications, the uninstaller or the registry.
# Registry uninstall entries are only read to auto-detect the installation folder.
#
# Requires Windows PowerShell 5.1 (built into Windows 10/11).

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch { }

$script:KitRoot = Split-Path -Parent $PSScriptRoot
$script:MetaPath = [IO.Path]::Combine($script:KitRoot, 'patch.json')
$script:PayloadPath = [IO.Path]::Combine($script:KitRoot, 'payload', 'Modrinth App.exe')
$script:LocalAppData = $env:LOCALAPPDATA
if ([string]::IsNullOrWhiteSpace($script:LocalAppData)) { $script:LocalAppData = [Environment]::GetFolderPath('LocalApplicationData') }
if ([string]::IsNullOrWhiteSpace($script:LocalAppData)) {
    Write-Host '[ОШИБКА] Не удалось определить папку LOCALAPPDATA.' -ForegroundColor Red
    exit 1
}
$script:BackupRoot = [IO.Path]::Combine($script:LocalAppData, 'ModrinthPatch', 'backups')
$script:OriginalHash = '8989432EB1DC0794C373ED15302EDDA581C3DA99E9AA24CA7563D9E78B2633D4'
$script:OriginalSize = 57628256
$script:ExitKitDamaged = 4

function Write-Head([string]$Text) {
    Write-Host ''
    Write-Host ('=== ' + $Text + ' ===') -ForegroundColor Cyan
}
function Write-Ok([string]$Text) {
    Write-Host ('[OK] ' + $Text) -ForegroundColor Green
}
function Write-Detail([string]$Text) {
    Write-Host ('     ' + $Text)
}
function Write-Warn([string]$Text) {
    Write-Host ('[!] ' + $Text) -ForegroundColor Yellow
}
function Write-Err([string]$Text) {
    Write-Host ('[ОШИБКА] ' + $Text) -ForegroundColor Red
}
function Wait-IfInteractive {
    if ($env:PATCH_NO_PAUSE -eq '1') { return }
    if ($NoPause -or $Yes -or $NoLaunch -or $DryRun -or $ListOnly) { return }
    if ($Command -eq 'help') { return }
    try {
        if ([Console]::IsInputRedirected) { return }
    } catch {
        return
    }
    Write-Host ''
    try { [void](Read-Host 'Нажмите Enter, чтобы закрыть окно') } catch { }
}
function Stop-WithError {
    param([string]$Message, [int]$Code = 1)
    Write-Err $Message
    Wait-IfInteractive
    exit $Code
}
function Format-Bytes([int64]$Bytes) {
    return $Bytes.ToString('N0', [Globalization.CultureInfo]::InvariantCulture).Replace(',', ' ')
}
function Format-Date([string]$Iso) {
    try { return ([datetime]::Parse($Iso)).ToString('yyyy-MM-dd HH:mm:ss') } catch { return [string]$Iso }
}
function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToUpperInvariant()
}
function Get-ExeVersion([string]$Path) {
    try {
        $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        $raw = [string]$vi.FileVersion
        if (-not $raw) { $raw = [string]$vi.ProductVersion }
        if ($raw -match '^\s*(\d+\.\d+\.\d+)') { return $Matches[1] }
        return $raw.Trim()
    } catch {
        return ''
    }
}
function Get-SignatureInfo([string]$Path) {
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path
        $subject = ''
        if ($sig.SignerCertificate) { $subject = [string]$sig.SignerCertificate.Subject }
        return [pscustomobject]@{ Status = [string]$sig.Status; Subject = $subject }
    } catch {
        return [pscustomobject]@{ Status = 'Unknown'; Subject = '' }
    }
}
function Get-ExeSnapshot([string]$ExePath) {
    $item = Get-Item -LiteralPath $ExePath
    $hash = Get-Sha256 -Path $ExePath
    $version = Get-ExeVersion -Path $ExePath
    $sig = Get-SignatureInfo -Path $ExePath
    return [pscustomobject]@{
        Size = [int64]$item.Length
        Hash = $hash
        Version = $version
        Signature = $sig
    }
}
function Write-ExeState([object]$State) {
    Write-Detail "Текущий exe: версия '$($State.Version)', $(Format-Bytes $State.Size) байт"
    Write-Detail "SHA-256: $($State.Hash)"
    $sigText = [string]$State.Signature.Status
    if ($State.Signature.Subject) { $sigText += " ($($State.Signature.Subject))" }
    Write-Detail "Подпись: $sigText"
}
function Test-IsOriginal([object]$State) {
    if ($State.Hash -ieq $script:OriginalHash) { return $true }
    if (([string]$State.Signature.Status -eq 'Valid') -and ([string]$State.Signature.Subject -match 'Rinth')) { return $true }
    return $false
}

function Show-Help {
    Write-Host ''
    Write-Host 'Modrinth App - установщик пользовательского патча' -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Запуск (двойной щелчок):'
    Write-Host '  install.cmd     установить патч (интерактивно)'
    Write-Host '  verify.cmd      проверить, какой exe установлен'
    Write-Host '  restore.cmd     откатить патч из резервной копии'
    Write-Host ''
    Write-Host 'Параметры командной строки:'
    Write-Host '  install.cmd [--target <папка или exe>] [--yes] [--force] [--dry-run] [--no-launch] [--no-pause]'
    Write-Host '  verify.cmd  [--target <папка или exe>] [--no-pause]'
    Write-Host '  restore.cmd [--list | --original | --latest | --backup <id>] [--target <папка или exe>] [--yes] [--dry-run] [--no-pause]'
    Write-Host ''
    Write-Host '  --target     папка установки или путь к exe (по умолчанию: автоопределение)'
    Write-Host '  --yes        без вопросов (для автоматизации; ничего не запускает и не делает паузу)'
    Write-Host '  --force      разрешить установку поверх другой версии Modrinth App (не рекомендуется)'
    Write-Host '  --dry-run    только проверить и показать план, ничего не изменять'
    Write-Host '  --no-launch  не предлагать запуск Modrinth App после установки'
    Write-Host '  --no-pause   не делать паузу в конце (также без паузы при --yes/--no-launch/--dry-run/--list)'
    Write-Host '  --original   восстановить оригинальный exe (последнюю копию с подписью/хешем оригинала)'
    Write-Host '  --latest     восстановить самую новую резервную копию'
    Write-Host '  --backup ID  восстановить конкретную резервную копию'
    Write-Host '  --list       показать список резервных копий'
    Write-Host ''
    Write-Host 'Важно:'
    Write-Host '  * Установщик НЕ закрывает процессы. Если Modrinth App запущен, закройте его вручную.'
    Write-Host '  * Minecraft, пользовательские данные и другие приложения не затрагиваются.'
    Write-Host '  * Резервные копии: %LOCALAPPDATA%\ModrinthPatch\backups'
    Write-Host '  * Нужен установленный официальный Modrinth App (патч заменяет только exe).'
    Write-Host '  * Автопоиск: %LOCALAPPDATA%\Programs\Modrinth App, затем %LOCALAPPDATA%\Modrinth App, затем реестр.'
    Write-Host '  * Переменная окружения PATCH_NO_PAUSE=1 также отключает паузу в конце.'
    Write-Host '  * Коды выхода: 0 - успех/оригинал/уже установлен; 1 - ошибка/несовпадение цели;'
    Write-Host '    2 - приложение запущено; 3 - файл занят/нет прав/ошибка чтения, замены или бэкапа;'
    Write-Host '    4 - комплект повреждён или неполон (install/verify/restore); 5 - неподходящая версия; 64 - неверные параметры.'
    Write-Host ''
}

function Get-MetaText {
    # Reads patch.json as text so that value types can be validated strictly and
    # every problem is reported as a damaged-kit error instead of an exception.
    if (-not (Test-Path -LiteralPath $script:MetaPath -PathType Leaf)) {
        Stop-WithError 'В комплекте отсутствует patch.json. Перекачайте архив патча.' $script:ExitKitDamaged
    }
    try {
        return [IO.File]::ReadAllText($script:MetaPath, [Text.Encoding]::UTF8)
    } catch {
        Stop-WithError ('Не удалось прочитать patch.json: ' + $_.Exception.Message) $script:ExitKitDamaged
    }
}
function Get-StrictJsonValue {
    param([string]$Text, [string]$Name)
    # Extracts a top-level JSON value of patch.json without depending on the
    # PowerShell version's JSON type mapping: ConvertFrom-Json in 5.1 turns
    # integers into Int32/Decimal and cannot distinguish 1 from "1".
    if ($null -eq $Text) { return $null }
    if ($Text -notmatch ('(?s)(?:^|[{,]\s*)"' + [regex]::Escape($Name) + '"\s*:\s*(?<value>"(?:[^"\\]|\\.)*"|true|false|null|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?|[\[{])')) { return $null }
    $raw = $Matches['value']
    if ($raw -eq '{' -or $raw -eq '[') {
        if ($Matches['value'] -eq '{') { return [pscustomobject]@{ Kind = 'object'; Value = $null } }
        return [pscustomobject]@{ Kind = 'array'; Value = $null }
    }
    if ($raw -eq 'true' -or $raw -eq 'false') { return [pscustomobject]@{ Kind = 'bool'; Value = $raw } }
    if ($raw -eq 'null') { return [pscustomobject]@{ Kind = 'null'; Value = $null } }
    if ($raw.StartsWith('"')) {
        try { $s = $raw | ConvertFrom-Json } catch { $s = $null }
        return [pscustomobject]@{ Kind = 'string'; Value = [string]$s }
    }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $num = 0L
    if ($raw -match '^-?\d+$' -and [int64]::TryParse($raw, [Globalization.NumberStyles]::Integer, $inv, [ref]$num)) {
        return [pscustomobject]@{ Kind = 'integer'; Value = $num; Raw = $raw }
    }
    return [pscustomobject]@{ Kind = 'number'; Value = $raw }
}
function Read-Meta {
    $code = $script:ExitKitDamaged
    $text = Get-MetaText
    try {
        $meta = $text | ConvertFrom-Json
    } catch {
        Stop-WithError ('Не удалось прочитать patch.json: ' + $_.Exception.Message + ' Комплект повреждён; перекачайте архив патча.') $code
    }
    if ($null -eq $meta -or $meta -isnot [System.Management.Automation.PSCustomObject]) {
        Stop-WithError 'patch.json имеет неверную структуру (ожидается объект). Комплект повреждён; перекачайте архив патча.' $code
    }
    $requiredStringFields = @('patch_version', 'app_version', 'sha256', 'original_sha256')
    foreach ($field in $requiredStringFields) {
        $v = Get-StrictJsonValue -Text $text -Name $field
        if ($null -eq $v -or $v.Kind -ne 'string') {
            Stop-WithError "В patch.json поле '$field' отсутствует или имеет неверный тип (ожидается строка). Комплект повреждён; перекачайте архив патча." $code
        }
        if ([string]::IsNullOrWhiteSpace([string]$v.Value)) {
            Stop-WithError "В patch.json поле '$field' пустое. Комплект повреждён; перекачайте архив патча." $code
        }
    }
    # Optional metadata: if present it must still be a string, not an object/array/number.
    foreach ($field in @('base_tag', 'base_commit', 'built_at', 'caption')) {
        $v = Get-StrictJsonValue -Text $text -Name $field
        if ($null -ne $v -and $v.Kind -ne 'string') {
            Stop-WithError "В patch.json поле '$field' имеет неверный тип (ожидается строка). Комплект повреждён; перекачайте архив патча." $code
        }
    }
    $intFields = @('schema', 'size', 'original_size')
    foreach ($field in $intFields) {
        $v = Get-StrictJsonValue -Text $text -Name $field
        if ($null -eq $v -or $v.Kind -ne 'integer') {
            Stop-WithError "В patch.json поле '$field' отсутствует или имеет неверный тип (ожидается целое число). Комплект повреждён; перекачайте архив патча." $code
        }
        if ($v.Value -le 0) {
            Stop-WithError "В patch.json поле '$field' должно быть положительным. Комплект повреждён; перекачайте архив патча." $code
        }
    }
    $schema = Get-StrictJsonValue -Text $text -Name 'schema'
    if ([int64]$schema.Value -ne 1) {
        Stop-WithError "Неподдерживаемая версия схемы patch.json: $($schema.Value). Комплект повреждён или несовместим; перекачайте архив патча." $code
    }
    $metaSize = Get-StrictJsonValue -Text $text -Name 'size'
    $metaOriginalSize = Get-StrictJsonValue -Text $text -Name 'original_size'
    if ([int64]$metaOriginalSize.Value -ne [int64]$script:OriginalSize) {
        Stop-WithError "Размер оригинала в patch.json ($($metaOriginalSize.Value)) не соответствует ожидаемому ($($script:OriginalSize)). Комплект повреждён; перекачайте архив патча." $code
    }
    $sha = Get-StrictJsonValue -Text $text -Name 'sha256'
    if ([string]$sha.Value -notmatch '^[0-9A-Fa-f]{64}$') {
        Stop-WithError 'Некорректный SHA-256 payload в patch.json. Комплект повреждён; перекачайте архив патча.' $code
    }
    $shaOriginal = Get-StrictJsonValue -Text $text -Name 'original_sha256'
    if ([string]$shaOriginal.Value -notmatch '^[0-9A-Fa-f]{64}$') {
        Stop-WithError 'Некорректный SHA-256 оригинала в patch.json. Комплект повреждён; перекачайте архив патча.' $code
    }
    if ([string]$shaOriginal.Value -ine $script:OriginalHash) {
        Stop-WithError 'SHA-256 оригинала в patch.json не совпадает с известным оригиналом 0.25.1. Комплект повреждён; перекачайте архив патча.' $code
    }
    foreach ($field in @('patch_version', 'app_version')) {
        $v = Get-StrictJsonValue -Text $text -Name $field
        if ([string]$v.Value -notmatch '^[0-9]+(\.[0-9]+){1,3}([-+][0-9A-Za-z.-]+)?$') {
            Stop-WithError "В patch.json поле '$field' имеет неверный формат версии. Комплект повреждён; перекачайте архив патча." $code
        }
    }
    $expectedSize = [int64]$metaSize.Value
    if ($expectedSize -lt 1024 -or $expectedSize -gt 1073741824) {
        Stop-WithError "Некорректный размер payload в patch.json: $expectedSize. Комплект повреждён; перекачайте архив патча." $code
    }
    return $meta
}
function Assert-Payload {
    param([object]$Meta)
    $code = $script:ExitKitDamaged
    if (-not (Test-Path -LiteralPath $script:PayloadPath -PathType Leaf)) {
        Stop-WithError 'В комплекте отсутствует payload\Modrinth App.exe. Комплект неполон; перекачайте архив патча.' $code
    }
    $size = [int64](Get-Item -LiteralPath $script:PayloadPath).Length
    if ($size -ne [int64]$Meta.size) {
        Stop-WithError ("Размер payload ($(Format-Bytes $size)) не совпадает с patch.json ($(Format-Bytes ([int64]$Meta.size))). Комплект повреждён; перекачайте архив патча.") $code
    }
    $hash = Get-Sha256 -Path $script:PayloadPath
    if ($hash -ine ([string]$Meta.sha256)) {
        Stop-WithError 'SHA-256 payload не совпадает с patch.json. Комплект повреждён: файл повреждён или заменён. Операция остановлена.' $code
    }
    return $hash
}

function Get-DefaultTargetExe {
    # Auto-detection order (kept in sync with README.md and --help):
    #   1. %LOCALAPPDATA%\Programs\Modrinth App\Modrinth App.exe
    #   2. %LOCALAPPDATA%\Modrinth App\Modrinth App.exe
    #   3. Uninstall registry entries (read-only): HKCU, HKLM, HKLM WOW6432Node
    #   4. Fallback: the per-user Programs path (reported as not found by callers).
    $perUser = [IO.Path]::Combine($script:LocalAppData, 'Programs', 'Modrinth App', 'Modrinth App.exe')
    $legacy = [IO.Path]::Combine($script:LocalAppData, 'Modrinth App', 'Modrinth App.exe')
    foreach ($candidate in @($perUser, $legacy)) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $roots = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            $props = $null
            try { $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop } catch { continue }
            if ($props.DisplayName -and ([string]$props.DisplayName -match '^Modrinth App')) {
                $loc = ([string]$props.InstallLocation).Trim().Trim('"')
                if ($loc) {
                    $exe = $loc
                    if ([IO.Path]::GetExtension($loc).ToLowerInvariant() -ne '.exe') {
                        $exe = [IO.Path]::Combine($loc, 'Modrinth App.exe')
                    }
                    try { $exe = [IO.Path]::GetFullPath($exe) } catch { continue }
                    if (([IO.Path]::GetFileName($exe) -ieq 'Modrinth App.exe') -and (Test-Path -LiteralPath $exe -PathType Leaf)) { return $exe }
                }
            }
        }
    }
    return $perUser
}

function Assert-TargetExeName {
    param([string]$Path, [int]$Code = 64, [string]$Label = 'Целевой файл')
    if ([string]::IsNullOrWhiteSpace($Path)) {
        Stop-WithError "$Label не задан." $Code
    }
    if ([IO.Path]::GetFileName($Path) -ine 'Modrinth App.exe') {
        Stop-WithError "$Label должен называться 'Modrinth App.exe': $Path" $Code
    }
}

function Resolve-BackupExePath {
    param([string]$Directory, [string]$Leaf)
    # backup_exe must be a plain leaf file name inside the selected backup folder:
    # no rooted/UNC/ADS paths, no path separators, no "." / "..", no trailing dot/space.
    if ([string]::IsNullOrWhiteSpace($Leaf) -or $Leaf.Length -gt 128 -or
        $Leaf -ne [IO.Path]::GetFileName($Leaf) -or
        $Leaf -match '[\\/:*?"<>|\x00-\x1F]' -or
        $Leaf -match '^\s|\s$' -or
        $Leaf -match '^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$' -or
        $Leaf -match '[. ]$' -or $Leaf -eq '.' -or $Leaf -eq '..') {
        Stop-WithError 'В manifest.json резервной копии некорректное имя backup_exe.' 1
    }
    $root = [IO.Path]::GetFullPath($Directory).TrimEnd('\')
    $candidate = [IO.Path]::GetFullPath([IO.Path]::Combine($root, $Leaf))
    if (-not $candidate.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) {
        Stop-WithError 'Файл резервной копии указывает за пределы её каталога.' 1
    }
    if ([IO.Path]::GetFileName($candidate) -ine $Leaf) {
        Stop-WithError 'В manifest.json резервной копии некорректное имя backup_exe.' 1
    }
    return $candidate
}
function Resolve-TargetExe {
    param([string]$Specified)
    if ($Specified) {
        $p = $Specified
        try {
            if (Test-Path -LiteralPath $p -PathType Container) {
                $p = [IO.Path]::Combine($p, 'Modrinth App.exe')
            } elseif (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
                if ([IO.Path]::GetExtension($p).ToLowerInvariant() -ne '.exe') {
                    $p = [IO.Path]::Combine($p, 'Modrinth App.exe')
                }
            }
        } catch {
            Stop-WithError "Некорректный путь: $Specified" 64
        }
    } else {
        $p = Get-DefaultTargetExe
    }
    try { $full = [IO.Path]::GetFullPath($p) } catch { Stop-WithError "Некорректный путь: $p" 64 }
    Assert-TargetExeName -Path $full
    return $full
}

function Test-IsReparsePoint {
    param([string]$Path)
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch {
        return $false
    }
}

function Test-ManifestTargetPath {
    param([string]$Target)
    # Validates a target_exe path read from a backup manifest.
    # Returns the canonical full path only when it is a local, rooted path to a
    # plain "Modrinth App.exe" with no traversal, ADS, UNC or wildcard parts.
    # Anything else returns $null and the caller must require an explicit --target.
    if ([string]::IsNullOrWhiteSpace($Target)) { return $null }
    if ($Target.IndexOf([char]0) -ge 0) { return $null }
    if ($Target -notmatch '^[A-Za-z]:\\') { return $null }
    if ($Target -match '(^|[\\/])\.\.([\\/]|$)') { return $null }
    if ($Target -match '[\\/]\.[\\/]') { return $null }
    if ($Target.IndexOf(':', 2) -ge 0) { return $null }
    if ($Target -match '[*?"<>|]') { return $null }
    if ([IO.Path]::GetFileName($Target) -ine 'Modrinth App.exe') { return $null }
    try { $full = [IO.Path]::GetFullPath($Target) } catch { return $null }
    if ($full -ine $Target) { return $null }
    return $full
}

function Assert-ValidInstallTarget {
    param([string]$ExePath, [int]$Code = 1)
    $dir = [IO.Path]::GetDirectoryName($ExePath)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        Stop-WithError "Папка установки не найдена: $dir" $Code
    }
    $driveRoot = [IO.Path]::GetPathRoot($ExePath).TrimEnd('\')
    if ($dir.TrimEnd('\') -ieq $driveRoot) {
        Stop-WithError "Недопустимый каталог установки (корень диска): $dir" $Code
    }
    if (Test-IsReparsePoint -Path $dir) {
        Stop-WithError "Каталог установки является ссылкой или точкой монтирования; операция остановлена: $dir`nУкажите реальный каталог через --target." $Code
    }
    if (Test-Path -LiteralPath $ExePath -PathType Leaf) {
        if (Test-IsReparsePoint -Path $ExePath) {
            Stop-WithError "Целевой exe является ссылкой; операция остановлена: $ExePath" $Code
        }
    }
}

function Assert-TargetCanBeReplaced {
    param([string]$ExePath)
    # Probes that the target can be opened for writing and that a staging file can
    # be created next to it. Called before a safety backup is made during restore,
    # so a locked/read-only target does not leave an unnecessary copy behind (F-10).
    $dir = [IO.Path]::GetDirectoryName($ExePath)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw "Папка установки не найдена: $dir" }
    if (Test-Path -LiteralPath $ExePath -PathType Leaf) {
        $item = Get-Item -LiteralPath $ExePath -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReadOnly) -ne 0) {
            throw 'Целевой файл помечен как «Только чтение». Снимите атрибут ReadOnly и повторите.'
        }
        $stream = $null
        $opened = $false
        $lastError = $null
        for ($attempt = 1; $attempt -le 2; $attempt++) {
            try {
                $stream = [IO.File]::Open($ExePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                $opened = $true
                break
            } catch {
                $lastError = $_
                if ($attempt -lt 2) { Start-Sleep -Milliseconds 200 }
            } finally {
                if ($stream) { $stream.Dispose(); $stream = $null }
            }
        }
        if (-not $opened) {
            $detail = ''
            if ($lastError) { $detail = ' (' + $lastError.Exception.Message + ')' }
            throw ('Целевой файл занят или недоступен для записи' + $detail + '.')
        }
    }
    $probe = [IO.Path]::Combine($dir, '.ModrinthApp-probe-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllBytes($probe, [byte[]]@())
    } finally {
        if (Test-Path -LiteralPath $probe) { Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue }
    }
}

function Get-RunningTargetProcesses {
    param([string]$ExePath)
    # Read-only process lookup. This function NEVER terminates anything.
    $base = [IO.Path]::GetFileNameWithoutExtension($ExePath)
    $result = @()
    foreach ($p in @(Get-Process -Name $base -ErrorAction SilentlyContinue)) {
        $procPath = $null
        try { $procPath = $p.Path } catch { }
        if ($procPath) {
            try {
                if ([IO.Path]::GetFullPath($procPath) -ieq $ExePath) { $result += $p }
            } catch {
                $result += $p
            }
        } else {
            # Cannot read the path - be conservative and assume it may be the target.
            $result += $p
        }
    }
    return @($result | Sort-Object -Property Id -Unique)
}
function Confirm-TargetNotRunning {
    param([string]$ExePath, [string]$ActionName = 'установка')
    while ($true) {
        $procs = @(Get-RunningTargetProcesses -ExePath $ExePath)
        if ($procs.Count -eq 0) { return }
        $pidList = ($procs | ForEach-Object { [string]$_.Id }) -join ', '
        Write-Warn "Целевой Modrinth App сейчас запущен (PID: $pidList)."
        Write-Detail 'Установщик не закрывает процессы сам - ни лаунчер, ни Minecraft, ни другие приложения.'
        if ($DryRun -or $Yes -or [Console]::IsInputRedirected) {
            Stop-WithError "Закройте Modrinth App вручную и повторите. Целевой файл не изменён." 2
        }
        $answer = Read-Host 'Закрой Modrinth App вручную, затем нажми Enter (или введи q для отмены)'
        if ($answer -match '^\s*(q|quit|no|n|нет|отмена)\s*$') {
            Stop-WithError 'Отменено. Целевой файл не изменён.' 2
        }
    }
}

function Get-BackupRecords {
    $records = @()
    if (-not (Test-Path -LiteralPath $script:BackupRoot -PathType Container)) { return @() }
    foreach ($dir in @(Get-ChildItem -LiteralPath $script:BackupRoot -Directory -ErrorAction SilentlyContinue)) {
        $manifestPath = [IO.Path]::Combine($dir.FullName, 'manifest.json')
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { continue }
        try {
            $m = (Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8) | ConvertFrom-Json
            $m | Add-Member -NotePropertyName directory -NotePropertyValue $dir.FullName -Force
            $records += $m
        } catch { }
    }
    return @($records | Sort-Object -Property created_at -Descending)
}
function Show-BackupList {
    param([object[]]$Backups)
    if (-not $Backups -or $Backups.Count -eq 0) {
        Write-Detail 'Резервных копий пока нет.'
        return
    }
    $i = 0
    foreach ($b in $Backups) {
        $i++
        $kind = 'изменённый/патч'
        if ($b.is_original -eq $true) { $kind = 'оригинал' }
        $short = ([string]$b.target_hash).ToUpperInvariant()
        if ($short.Length -gt 12) { $short = $short.Substring(0, 12) + '...' }
        $ver = [string]$b.target_version
        if (-not $ver) { $ver = '?' }
        Write-Host ("  [{0}] {1}  {2,-13}  v{3}  {4}" -f $i, (Format-Date $b.created_at), $kind, $ver, $short)
        Write-Host ("      id={0}" -f $b.id)
        Write-Host ("      {0}" -f $b.target_exe)
    }
}
function New-ExeBackup {
    param([string]$ExePath, [object]$State)
    if (-not (Test-Path -LiteralPath $script:BackupRoot -PathType Container)) {
        New-Item -ItemType Directory -Path $script:BackupRoot -Force | Out-Null
    }
    $short = $State.Hash.Substring(0, 8).ToLowerInvariant()
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $baseId = $stamp + '_' + $short
    $id = $baseId
    $n = 2
    while (Test-Path -LiteralPath ([IO.Path]::Combine($script:BackupRoot, $id))) {
        $id = $baseId + '-' + $n
        $n++
    }
    $dir = [IO.Path]::Combine($script:BackupRoot, $id)
    $createdDir = $false
    try {
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop | Out-Null
        $createdDir = $true
        $dest = [IO.Path]::Combine($dir, 'Modrinth App.exe')
        Copy-Item -LiteralPath $ExePath -Destination $dest -Force -ErrorAction Stop
        $copyHash = Get-Sha256 -Path $dest
        if ($copyHash -ine $State.Hash) {
            throw 'Резервная копия не прошла проверку SHA-256.'
        }
        $isOriginal = Test-IsOriginal -State $State
        $manifest = [pscustomobject][ordered]@{
            schema = 1
            id = $id
            created_at = (Get-Date).ToString('o')
            target_exe = $ExePath
            target_version = $State.Version
            target_hash = $State.Hash
            target_size = $State.Size
            target_signature = [string]$State.Signature.Status
            is_original = [bool]$isOriginal
            backup_exe = 'Modrinth App.exe'
        }
        $manifestPath = [IO.Path]::Combine($dir, 'manifest.json')
        [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
        return [pscustomobject]@{ Id = $id; Directory = $dir; ExePath = $dest; Manifest = $manifest }
    } catch {
        # Do not leave a half-written, manifest-less backup folder behind.
        if ($createdDir -and (Test-Path -LiteralPath $dir -PathType Container)) {
            try {
                $dirItem = Get-Item -LiteralPath $dir -Force -ErrorAction Stop
                if (($dirItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
                    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
                }
            } catch { }
        }
        throw
    }
}

function Install-ExeFile {
    param([string]$SourcePath, [string]$DestinationPath, [string]$ExpectedHash)
    $destDir = [IO.Path]::GetDirectoryName($DestinationPath)
    if (-not (Test-Path -LiteralPath $destDir -PathType Container)) {
        throw "Папка назначения не найдена: $destDir"
    }
    $stage = [IO.Path]::Combine($destDir, '.ModrinthApp-patch-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $old = [IO.Path]::Combine($destDir, '.ModrinthApp-old-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Copy-Item -LiteralPath $SourcePath -Destination $stage -Force -ErrorAction Stop
        $stageHash = Get-Sha256 -Path $stage
        if ($stageHash -ine $ExpectedHash) {
            throw 'Временный файл не прошёл проверку SHA-256.'
        }
        if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
            $destItem = Get-Item -LiteralPath $DestinationPath -Force -ErrorAction Stop
            if (($destItem.Attributes -band [IO.FileAttributes]::ReadOnly) -ne 0) {
                throw 'Целевой файл помечен как «Только чтение». Снимите атрибут ReadOnly и повторите.'
            }
            # Windows PowerShell 5.1 rejects $null for the backup path argument,
            # so pass a real temp file name and delete it after a successful swap.
            [IO.File]::Replace($stage, $DestinationPath, $old)
            if (Test-Path -LiteralPath $old -PathType Leaf) {
                Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
            }
        } else {
            [IO.File]::Move($stage, $DestinationPath)
        }
    } catch {
        if (Test-Path -LiteralPath $stage) {
            Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
        }
        if ((Test-Path -LiteralPath $old -PathType Leaf) -and (-not (Test-Path -LiteralPath $DestinationPath -PathType Leaf))) {
            try { [IO.File]::Move($old, $DestinationPath) } catch { }
        }
        throw
    }
}

function Invoke-Install {
    $meta = Read-Meta
    $payloadHash = Assert-Payload -Meta $meta
    $exePath = Resolve-TargetExe -Specified $TargetSpec

    Write-Head "Modrinth App - установка патча $($meta.patch_version)"
    Write-Detail "Комплект: $($script:KitRoot)"
    Write-Detail "Целевой exe: $exePath"
    if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) {
        Stop-WithError ("Не найден установленный Modrinth App: $exePath`nСначала установите официальный Modrinth App $($meta.app_version), затем повторите. Патч заменяет только exe и не устанавливает приложение с нуля.") 1
    }
    Assert-ValidInstallTarget -ExePath $exePath -Code 1
    Write-Ok "Пакет проверен: $(Format-Bytes ([int64]$meta.size)) байт, SHA-256 $payloadHash"
    try {
        $state = Get-ExeSnapshot -ExePath $exePath
    } catch {
        Stop-WithError ("Не удалось прочитать целевой exe: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и повторите. Целевой файл не изменён.") 3
    }
    Write-ExeState -State $state

    if ($state.Hash -ieq $payloadHash) {
        Write-Ok "Уже установлен этот же exe: патч $($meta.patch_version) для Modrinth App $($meta.app_version)."
        Write-Detail 'Целевой файл не изменялся.'
        return
    }

    $expectedApp = [string]$meta.app_version
    if ($state.Version -ne $expectedApp) {
        $verMsg = "Версия установленного Modrinth App: '$($state.Version)', а патч собран для '$expectedApp'."
        if (-not $Force) {
            Stop-WithError ($verMsg + "`nУстановка поверх другой версии не выполняется, чтобы не повредить данные. Для новой версии Modrinth App нужен патч, пересобранный из исходников (см. source\BUILDING.md). Если вы понимаете риск и всё равно хотите заменить exe: install.cmd --force. Целевой файл не изменён.") 5
        }
        Write-Warn ($verMsg + ' Продолжаю из-за --force.')
    }

    if ($DryRun) {
        Write-Head 'Режим проверки (--dry-run)'
        Write-Detail "Будет создана резервная копия текущего exe в: $($script:BackupRoot)"
        Confirm-TargetNotRunning -ExePath $exePath
        Write-Ok 'Проверка пройдена: установка возможна. Изменения не вносились.'
        return
    }

    Confirm-TargetNotRunning -ExePath $exePath

    if (-not $Yes) {
        if ([Console]::IsInputRedirected) {
            Stop-WithError 'Нет интерактивного ввода. Запустите install.cmd двойным щелчком или добавьте --yes.' 64
        }
        $answer = Read-Host "Установить патч $($meta.patch_version)? Текущий exe будет сохранён в резервную копию [y/N]"
        if ($answer -notmatch '^\s*(y|yes|д|да)\s*$') {
            Write-Host 'Отменено. Изменения не внесены.'
            return
        }
    }

    # Fail early on a locked/read-only target, before creating a backup folder.
    try {
        Assert-TargetCanBeReplaced -ExePath $exePath
    } catch {
        Stop-WithError ("Целевой exe нельзя заменить: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и повторите. Целевой файл не изменён; резервная копия не создавалась.") 3
    }

    try {
        $backup = New-ExeBackup -ExePath $exePath -State $state
    } catch {
        Stop-WithError ('Не удалось создать резервную копию: ' + $_.Exception.Message + '. Целевой файл не изменён.') 3
    }
    Write-Ok "Резервная копия: $($backup.Directory)"

    try {
        Install-ExeFile -SourcePath $script:PayloadPath -DestinationPath $exePath -ExpectedHash $payloadHash
    } catch {
        Stop-WithError ("Не удалось заменить exe: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и повторите. Если файл помечен «Только чтение», снимите этот атрибут; если ошибка про права - запустите install.cmd из cmd от имени администратора. Резервная копия сохранена: " + $backup.Directory) 3
    }

    try {
        $newHash = Get-Sha256 -Path $exePath
    } catch {
        Stop-WithError ("Не удалось прочитать целевой exe после замены: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и проверьте файл через verify.cmd. Резервная копия сохранена: " + $backup.Directory) 3
    }
    if ($newHash -ine $payloadHash) {
        try { Copy-Item -LiteralPath $backup.ExePath -Destination $exePath -Force -ErrorAction Stop } catch { }
        Stop-WithError "После замены SHA-256 не совпал с ожидаемым. Выполнена попытка отката. Проверьте файл через verify.cmd." 3
    }

    Write-Head 'Готово'
    Write-Ok "Установлен патч $($meta.patch_version) для Modrinth App $($meta.app_version)."
    Write-Detail "Целевой exe: $exePath"
    Write-Detail "SHA-256: $newHash"
    Write-Detail "Резервная копия: $($backup.Directory)"
    Write-Detail ('Откат: "' + $script:KitRoot + '\restore.cmd" --backup ' + $backup.Id)

    if (-not $NoLaunch -and -not $Yes -and -not [Console]::IsInputRedirected) {
        $launch = Read-Host 'Запустить Modrinth App сейчас? [y/N]'
        if ($launch -match '^\s*(y|yes|д|да)\s*$') {
            Start-Process -FilePath $exePath | Out-Null
            Write-Detail 'Modrinth App запущен.'
        }
    }
}

function Invoke-Verify {
    # 1) Kit integrity is always checked first, regardless of the target state.
    #    A damaged kit exits with the dedicated code 4 and is reported separately
    #    from the target status (0 = patched/original, 1 = unknown/missing, 3 = unreadable).
    Write-Head 'Проверка целостности комплекта'
    $meta = Read-Meta
    $payloadHash = Assert-Payload -Meta $meta
    Write-Ok "Комплект проверен: $(Format-Bytes ([int64]$meta.size)) байт, SHA-256 $payloadHash"

    Write-Head 'Проверка установленного Modrinth App'
    $exePath = Resolve-TargetExe -Specified $TargetSpec
    Write-Detail "Целевой exe: $exePath"
    if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) {
        Stop-WithError "Установленный Modrinth App не найден: $exePath" 1
    }
    try {
        $state = Get-ExeSnapshot -ExePath $exePath
    } catch {
        Stop-WithError ("Не удалось прочитать целевой exe: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и повторите.") 3
    }
    Write-ExeState -State $state

    $running = @(Get-RunningTargetProcesses -ExePath $exePath)
    if ($running.Count -gt 0) {
        $pidList = ($running | ForEach-Object { [string]$_.Id }) -join ', '
        Write-Detail "Сейчас запущен (PID: $pidList). Это не мешает проверке."
    }
    $backups = @(Get-BackupRecords)
    Write-Detail "Резервных копий: $($backups.Count) (папка: $($script:BackupRoot))"

    if ($state.Hash -ieq $payloadHash) {
        Write-Ok "Патч установлен: версия $($meta.patch_version) для Modrinth App $($meta.app_version)."
        if ($state.Version -ne [string]$meta.app_version) {
            Write-Warn "Версия exe '$($state.Version)' не совпадает с версией патча '$($meta.app_version)'."
        }
        return
    }
    if ($state.Hash -ieq $script:OriginalHash) {
        Write-Ok 'Комплект цел; установленный exe - оригинальный Modrinth App 0.25.1 (без патча).'
        return
    }
    Write-Warn 'Установленный exe не совпадает ни с комплектом этого патча, ни с известным оригиналом 0.25.1.'
    Write-Detail 'Это может быть другая версия патча или другая версия приложения.'
    Write-Detail 'Целостность комплекта при этом подтверждена (код 4 означал бы повреждённый комплект).'
    exit 1
}

function Invoke-List {
    Write-Head 'Резервные копии Modrinth App'
    Write-Detail "Папка: $($script:BackupRoot)"
    $backups = @(Get-BackupRecords)
    Show-BackupList -Backups $backups
}

function Remove-SafetyBackup {
    param([object]$Backup)
    # Removes only a backup folder created by this run, directly under BackupRoot.
    if (-not $Backup) { return $false }
    try {
        $root = [IO.Path]::GetFullPath($script:BackupRoot).TrimEnd('\')
        $dir = [IO.Path]::GetFullPath([string]$Backup.Directory).TrimEnd('\')
        if (-not $dir.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) { return $false }
        if ([IO.Path]::GetFileName($dir) -ine ([string]$Backup.Id)) { return $false }
        if (Test-IsReparsePoint -Path $dir) { return $false }
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $true }
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
        return (-not (Test-Path -LiteralPath $dir))
    } catch {
        return $false
    }
}

function Invoke-Restore {
    $backups = @(Get-BackupRecords)
    if ($backups.Count -eq 0) {
        Stop-WithError "Резервных копий нет ($($script:BackupRoot)). Откат невозможен." 1
    }

    $selected = $null
    if ($BackupId) {
        $selected = @($backups | Where-Object { ([string]$_.id) -ieq $BackupId })[0]
        if (-not $selected) {
            Stop-WithError "Резервная копия с id '$BackupId' не найдена. Список: restore.cmd --list" 1
        }
    } elseif ($Original) {
        $selected = @($backups | Where-Object { $_.is_original -eq $true })[0]
        if (-not $selected) {
            Stop-WithError 'Среди резервных копий нет оригинала Modrinth App. Список: restore.cmd --list' 1
        }
    } elseif ($Latest) {
        $selected = $backups[0]
    } else {
        Write-Head 'Откат патча - выбор резервной копии'
        Show-BackupList -Backups $backups
        if ($Yes -or [Console]::IsInputRedirected) {
            Stop-WithError 'Укажите --backup <id>, --original или --latest.' 64
        }
        $answer = (Read-Host 'Введи номер копии (Enter = последняя, q = отмена)').Trim()
        if ($answer -match '^(q|quit|отмена|no|n)$') {
            Write-Host 'Отменено.'
            return
        }
        if ($answer -eq '') {
            $selected = $backups[0]
        } elseif ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le $backups.Count) {
            $selected = $backups[[int]$answer - 1]
        } else {
            Stop-WithError "Некорректный выбор: $answer" 64
        }
    }

    # target_exe from a user-editable manifest is never trusted blindly.
    # It is accepted only when it is a canonical local path to "Modrinth App.exe";
    # an untrusted/missing value requires an explicit --target from the user.
    $backupTargetRaw = [string]$selected.target_exe
    $backupTarget = Test-ManifestTargetPath -Target $backupTargetRaw
    if ($TargetSpec) {
        $targetPath = Resolve-TargetExe -Specified $TargetSpec
        Assert-ValidInstallTarget -ExePath $targetPath -Code 1
        if ($backupTarget -and ($targetPath -ine $backupTarget)) {
            Stop-WithError ("Резервная копия $($selected.id) сделана для пути: $backupTarget.`nУказанный --target: $targetPath.`nУкажите --target, совпадающий с путём копии.") 1
        }
        if (-not $backupTarget) {
            Write-Warn 'target_exe в manifest.json не прошёл проверку; используется явно указанный --target.'
        }
    } else {
        if (-not $backupTarget) {
            Stop-WithError ("В manifest.json резервной копии некорректный или подозрительный target_exe: $backupTargetRaw`nВосстановление без --target невозможно. Если вы доверяете копии, укажите --target с путём к установленному Modrinth App.exe.") 1
        }
        try { $targetPath = [IO.Path]::GetFullPath((Get-DefaultTargetExe)) } catch { Stop-WithError 'Не удалось определить автоматический путь установки. Укажите --target.' 1 }
        Assert-TargetExeName -Path $targetPath
        Assert-ValidInstallTarget -ExePath $targetPath -Code 1
        if ($targetPath -ine $backupTarget) {
            Stop-WithError ("Резервная копия $($selected.id) сделана для пути: $backupTarget.`nАвтоопределённый путь: $targetPath.`nУкажите --target, совпадающий с путём копии.") 1
        }
    }
    $targetDir = [IO.Path]::GetDirectoryName($targetPath)
    if (-not (Test-Path -LiteralPath $targetDir -PathType Container)) {
        Stop-WithError "Папка установки не найдена: $targetDir" 1
    }

    # The backup folder must be a direct child of the backups root.
    try {
        $backupRootFull = [IO.Path]::GetFullPath($script:BackupRoot).TrimEnd('\')
        $backupDirFull = [IO.Path]::GetFullPath([string]$selected.directory).TrimEnd('\')
    } catch {
        Stop-WithError 'Некорректный путь к резервной копии в manifest.json.' 1
    }
    if (-not $backupDirFull.StartsWith($backupRootFull + '\', [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($backupDirFull) -ine ([string]$selected.id) -or
        (Test-IsReparsePoint -Path $backupDirFull) -or
        -not (Test-Path -LiteralPath $backupDirFull -PathType Container)) {
        Stop-WithError 'Каталог резервной копии находится вне папки резервных копий, недоступен или является ссылкой.' 1
    }

    $backupExe = Resolve-BackupExePath -Directory $backupDirFull -Leaf ([string]$selected.backup_exe)
    if (-not (Test-Path -LiteralPath $backupExe -PathType Leaf)) {
        Stop-WithError "Файл резервной копии отсутствует: $backupExe" 1
    }
    if (Test-IsReparsePoint -Path $backupExe) {
        Stop-WithError 'Файл резервной копии является ссылкой; восстановление остановлено.' 1
    }
    $targetHashExpected = [string]$selected.target_hash
    if ($targetHashExpected -notmatch '^[0-9A-Fa-f]{64}$') {
        Stop-WithError 'В manifest.json резервной копии некорректный target_hash.' 1
    }
    try {
        $backupHash = Get-Sha256 -Path $backupExe
    } catch {
        Stop-WithError ("Не удалось прочитать файл резервной копии: " + $_.Exception.Message) 3
    }
    if ($backupHash -ine $targetHashExpected) {
        Stop-WithError "Резервная копия повреждена: SHA-256 не совпадает с manifest.json ($backupExe)." 1
    }

    $kind = 'изменённый/пропатченный exe'
    if ($selected.is_original -eq $true) { $kind = 'оригинальный exe' }
    Write-Head 'Откат патча - восстановление exe'
    Write-Detail "Выбрана копия: $($selected.id) ($kind, создана $(Format-Date $selected.created_at))"
    Write-Detail "Целевой exe: $targetPath"
    Write-Detail "Хеш восстанавливаемого exe: $backupHash"

    $curExists = Test-Path -LiteralPath $targetPath -PathType Leaf
    $curState = $null
    if ($curExists) {
        try {
            $curState = Get-ExeSnapshot -ExePath $targetPath
        } catch {
            Stop-WithError ("Не удалось прочитать целевой exe: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и повторите. Целевой файл не изменён.") 3
        }
        Write-ExeState -State $curState
        if ($curState.Hash -ieq $backupHash) {
            Write-Ok 'Целевой exe уже совпадает с выбранной копией; изменения не нужны.'
            return
        }
    } else {
        Write-Detail 'Целевой exe сейчас отсутствует - он будет восстановлен из копии.'
    }

    if ($DryRun) {
        Write-Head 'Режим проверки (--dry-run)'
        if ($curExists) { Write-Detail "Текущий exe будет сохранён ещё одной резервной копией в: $($script:BackupRoot)" }
        Confirm-TargetNotRunning -ExePath $targetPath
        Write-Ok 'Проверка пройдена: откат возможен. Изменения не вносились.'
        return
    }

    Confirm-TargetNotRunning -ExePath $targetPath

    if (-not $Yes) {
        if ([Console]::IsInputRedirected) {
            Stop-WithError 'Нет интерактивного ввода. Добавьте --yes.' 64
        }
        $answer = Read-Host 'Восстановить этот exe? [y/N]'
        if ($answer -notmatch '^\s*(y|yes|д|да)\s*$') {
            Write-Host 'Отменено. Изменения не внесены.'
            return
        }
    }

    # Check writability BEFORE creating a safety backup, so a read-only or locked
    # target fails without leaving an extra copy (F-10). Install-ExeFile still
    # performs the real atomic replace and handles races.
    try {
        Assert-TargetCanBeReplaced -ExePath $targetPath
    } catch {
        Stop-WithError ("Целевой exe нельзя заменить: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и повторите. Целевой файл не изменён; дополнительные резервные копии не создавались.") 3
    }

    $safety = $null
    if ($curExists) {
        try {
            $safety = New-ExeBackup -ExePath $targetPath -State $curState
        } catch {
            Stop-WithError ('Не удалось сохранить текущий exe перед откатом: ' + $_.Exception.Message + '. Целевой файл не изменён.') 3
        }
        Write-Ok "Текущий exe сохранён на всякий случай: $($safety.Directory)"
    }

    try {
        Install-ExeFile -SourcePath $backupExe -DestinationPath $targetPath -ExpectedHash $backupHash
    } catch {
        $errMsg = "Не удалось восстановить exe: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и повторите. Исходная резервная копия на месте: $($selected.directory)"
        if ($safety) {
            # Only discard the extra copy if the target is verifiably unchanged.
            $targetUnchanged = $false
            if ($curExists) {
                try { $targetUnchanged = ((Get-Sha256 -Path $targetPath) -ieq $curState.Hash) } catch { $targetUnchanged = $false }
            }
            if ($targetUnchanged -and (Remove-SafetyBackup -Backup $safety)) {
                $errMsg += "`nДополнительная страховая копия удалена: целевой exe не изменён."
            } elseif ($targetUnchanged) {
                $errMsg += "`nДополнительную страховую копию не удалось удалить автоматически: $($safety.Directory)"
            } else {
                $errMsg += "`nЦелевой exe изменён или недоступен для проверки; страховая копия сохранена: $($safety.Directory)"
            }
        }
        Stop-WithError $errMsg 3
    }

    try {
        $nowHash = Get-Sha256 -Path $targetPath
    } catch {
        $msg = "Не удалось проверить восстановленный exe: " + $_.Exception.Message + "`nЗакройте Modrinth App вручную и проверьте файл через verify.cmd."
        if ($safety) { $msg += "`nСтраховая копия сохранена: $($safety.Directory)" }
        Stop-WithError $msg 3
    }
    if ($nowHash -ine $backupHash) {
        $rolledBack = $false
        if ($safety) {
            try {
                Copy-Item -LiteralPath $safety.ExePath -Destination $targetPath -Force -ErrorAction Stop
                $checkHash = Get-Sha256 -Path $targetPath
                if ($checkHash -ieq $curState.Hash -and (Remove-SafetyBackup -Backup $safety)) {
                    $rolledBack = $true
                }
            } catch { $rolledBack = $false }
            if ($rolledBack) {
                Stop-WithError 'После восстановления SHA-256 не совпал. Выполнен откат к предыдущему exe; проверьте файл через verify.cmd.' 3
            }
            Stop-WithError ("После восстановления SHA-256 не совпал. Автоматический откат не подтверждён; страховая копия сохранена: " + $safety.Directory + ". Проверьте файл через verify.cmd.") 3
        }
        Stop-WithError 'После восстановления SHA-256 не совпал. Проверьте файл через verify.cmd.' 3
    }

    Write-Head 'Готово'
    Write-Ok "Восстановлен $kind ($($selected.id))."
    Write-Detail "Целевой exe: $targetPath"
    Write-Detail "SHA-256: $nowHash"
    if ($safety) { Write-Detail "Предыдущий exe сохранён: $($safety.Directory)" }
}

# ------------------------------ argument parsing ------------------------------

$Command = 'help'
$TargetSpec = $null
$BackupId = $null
$Yes = $false
$Force = $false
$DryRun = $false
$Original = $false
$Latest = $false
$ListOnly = $false
$NoLaunch = $false
$NoPause = $false

$argv = @($args)
$i = 0
if ($argv.Count -gt 0 -and (-not ([string]$argv[0]).StartsWith('-'))) {
    $Command = ([string]$argv[0]).ToLowerInvariant()
    $i = 1
}
while ($i -lt $argv.Count) {
    $arg = ([string]$argv[$i]).ToLowerInvariant()
    if ($arg -eq '--target') {
        if ($i + 1 -ge $argv.Count) { Stop-WithError 'После --target нужен путь.' 64 }
        $TargetSpec = [string]$argv[$i + 1]
        $i += 2
    } elseif ($arg -eq '--backup') {
        if ($i + 1 -ge $argv.Count) { Stop-WithError 'После --backup нужен id резервной копии.' 64 }
        $BackupId = [string]$argv[$i + 1]
        if ($BackupId -notmatch '^[A-Za-z0-9._-]+$' -or $BackupId -eq '.' -or $BackupId -eq '..') {
            Stop-WithError 'Некорректный id резервной копии.' 64
        }
        $i += 2
    } elseif ($arg -eq '--yes') {
        $Yes = $true; $i++
    } elseif ($arg -eq '--force') {
        $Force = $true; $i++
    } elseif ($arg -eq '--dry-run') {
        $DryRun = $true; $i++
    } elseif ($arg -eq '--original') {
        $Original = $true; $i++
    } elseif ($arg -eq '--latest') {
        $Latest = $true; $i++
    } elseif ($arg -eq '--list') {
        $ListOnly = $true; $i++
    } elseif ($arg -eq '--no-launch') {
        $NoLaunch = $true; $i++
    } elseif ($arg -eq '--no-pause') {
        $NoPause = $true; $i++
    } elseif ($arg -eq '--help' -or $arg -eq '-h') {
        $Command = 'help'; $i++
    } else {
        Stop-WithError "Неизвестный параметр: $arg. Запустите install.cmd --help." 64
    }
}

try {
    switch ($Command) {
        'install' { Invoke-Install }
        'verify'  { Invoke-Verify }
        'restore' {
            if ($ListOnly) { Invoke-List } else { Invoke-Restore }
        }
        'list'    { Invoke-List }
        'help'    { Show-Help }
        default   { Stop-WithError "Неизвестная команда: $Command. Запустите install.cmd --help." 64 }
    }
} catch {
    $ex = $_.Exception
    if ($ex -is [System.UnauthorizedAccessException] -or $ex -is [System.IO.IOException]) {
        Write-Err ('Ошибка доступа к файлу: ' + $ex.Message + "`nЗакройте Modrinth App вручную и повторите; если файл помечен «Только чтение», снимите этот атрибут.")
        Wait-IfInteractive
        exit 3
    }
    Write-Err ('Непредвиденная ошибка: ' + $ex.Message)
    Wait-IfInteractive
    exit 1
}
Wait-IfInteractive
