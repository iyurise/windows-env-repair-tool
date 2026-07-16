#requires -version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Interactive', 'Scan', 'Repair', 'Restore', 'SelfTest')]
    [string]$Mode = 'Interactive'
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:ToolName = 'Windows 环境变量修复工具'
$script:Version = '1.0.0'
$script:ToolRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:LogFile = $null

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Start-ElevatedCopy {
    param([string]$RequestedMode)

    $powerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = @(
        '-NoProfile'
        '-ExecutionPolicy', 'Bypass'
        '-File', ('"{0}"' -f $PSCommandPath)
        '-Mode', $RequestedMode
    )

    try {
        Start-Process -FilePath $powerShellExe -ArgumentList $arguments -Verb RunAs | Out-Null
        return $true
    }
    catch {
        Write-Host "`n未获得管理员权限，未执行任何修改。" -ForegroundColor Yellow
        return $false
    }
}

function Get-DataRoot {
    $preferred = $script:ToolRoot
    try {
        $probe = Join-Path $preferred ('.write-test-{0}.tmp' -f ([guid]::NewGuid().ToString('N')))
        [IO.File]::WriteAllText($probe, 'test')
        Remove-Item -LiteralPath $probe -Force
        return $preferred
    }
    catch {
        $fallback = Join-Path $env:LOCALAPPDATA 'EnvironmentRepairTool'
        if (-not (Test-Path -LiteralPath $fallback)) {
            New-Item -ItemType Directory -Path $fallback -Force | Out-Null
        }
        return $fallback
    }
}

function Initialize-DataFolders {
    $script:DataRoot = Get-DataRoot
    $script:BackupRoot = Join-Path $script:DataRoot 'backups'
    $script:LogRoot = Join-Path $script:DataRoot 'logs'
    foreach ($folder in @($script:BackupRoot, $script:LogRoot)) {
        if (-not (Test-Path -LiteralPath $folder)) {
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
        }
    }
    $script:LogFile = Join-Path $script:LogRoot ('repair-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )
    if (-not $script:LogFile) { return }
    $line = '{0} [{1}] {2}{3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message, [Environment]::NewLine
    try {
        [IO.File]::AppendAllText($script:LogFile, $line, (New-Object Text.UTF8Encoding($true)))
    }
    catch { }
}

function Show-Header {
    Clear-Host
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
    Write-Host ("  {0}  v{1}" -f $script:ToolName, $script:Version) -ForegroundColor Cyan
    Write-Host '  Windows 10/11 · 完全离线 · 修改前自动备份' -ForegroundColor DarkGray
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
    if ($script:DataRoot -ne $script:ToolRoot) {
        Write-Host "日志与备份目录不可写，已改用：$script:DataRoot" -ForegroundColor Yellow
    }
}

function Show-ProgressStep {
    param([int]$Step, [int]$Total, [string]$Text)
    $percent = [math]::Min(100, [math]::Round(($Step / [double]$Total) * 100))
    Write-Progress -Activity '正在检查环境变量' -Status $Text -PercentComplete $percent
}

function Get-RegistryKeyInfo {
    param(
        [ValidateSet('Machine', 'User')][string]$Scope,
        [switch]$Writable
    )
    $subKey = if ($Scope -eq 'Machine') {
        'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
    } else {
        'Environment'
    }
    $hive = if ($Scope -eq 'Machine') {
        [Microsoft.Win32.Registry]::LocalMachine
    } else {
        [Microsoft.Win32.Registry]::CurrentUser
    }
    $key = $hive.OpenSubKey($subKey, [bool]$Writable)
    if (-not $key) { throw "无法打开 $Scope 环境变量注册表项。" }
    return $key
}

function Get-PersistentVariable {
    param([ValidateSet('Machine', 'User')][string]$Scope, [string]$Name)
    return [Environment]::GetEnvironmentVariable($Name, $Scope)
}

function Set-PersistentVariable {
    param(
        [ValidateSet('Machine', 'User')][string]$Scope,
        [string]$Name,
        [AllowEmptyString()][string]$Value
    )
    $key = Get-RegistryKeyInfo -Scope $Scope -Writable
    try {
        $kind = [Microsoft.Win32.RegistryValueKind]::String
        try { $kind = $key.GetValueKind($Name) } catch { }
        if ($Value -match '%[^%]+%') {
            $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        }
        elseif ($kind -notin @([Microsoft.Win32.RegistryValueKind]::String, [Microsoft.Win32.RegistryValueKind]::ExpandString)) {
            $kind = [Microsoft.Win32.RegistryValueKind]::String
        }
        $key.SetValue($Name, $Value, $kind)
    }
    finally {
        $key.Close()
    }
}

function Get-ComparisonPath {
    param([AllowEmptyString()][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $value = $Path.Trim().Trim('"')
    try { $value = [Environment]::ExpandEnvironmentVariables($value) } catch { }
    return $value.TrimEnd('\').ToLowerInvariant()
}

function Test-PathEntryPresent {
    param([AllowEmptyString()][string]$PathValue, [string]$Entry)
    $wanted = Get-ComparisonPath $Entry
    foreach ($part in @($PathValue -split ';')) {
        if ((Get-ComparisonPath $part) -eq $wanted) { return $true }
    }
    return $false
}

function Get-CleanPathState {
    param([AllowEmptyString()][string]$PathValue)

    $clean = New-Object Collections.Generic.List[string]
    $seen = @{}
    $emptyCount = 0
    $duplicateCount = 0
    $quoteCount = 0

    foreach ($rawPart in @($PathValue -split ';')) {
        $part = $rawPart.Trim()
        if ([string]::IsNullOrWhiteSpace($part)) {
            $emptyCount++
            continue
        }
        if ($part.Length -ge 2 -and $part.StartsWith('"') -and $part.EndsWith('"')) {
            $part = $part.Substring(1, $part.Length - 2).Trim()
            $quoteCount++
        }
        if ([string]::IsNullOrWhiteSpace($part)) {
            $emptyCount++
            continue
        }
        $comparison = Get-ComparisonPath $part
        if ($seen.ContainsKey($comparison)) {
            $duplicateCount++
            continue
        }
        $seen[$comparison] = $true
        $clean.Add($part)
    }

    [pscustomobject]@{
        CleanValue     = ($clean -join ';')
        EmptyCount     = $emptyCount
        DuplicateCount = $duplicateCount
        QuoteCount     = $quoteCount
        Changed        = (($clean -join ';') -cne $PathValue)
    }
}

function Get-MissingPathEntries {
    param([AllowEmptyString()][string]$PathValue)
    $missing = New-Object Collections.Generic.List[string]
    foreach ($rawPart in @($PathValue -split ';')) {
        $part = $rawPart.Trim().Trim('"')
        if ([string]::IsNullOrWhiteSpace($part)) { continue }
        $expanded = [Environment]::ExpandEnvironmentVariables($part)
        if ($expanded -match '%[^%]+%') { continue }
        if ($expanded.StartsWith('\\')) { continue }
        if (-not [IO.Path]::IsPathRooted($expanded)) { continue }
        if (-not (Test-Path -LiteralPath $expanded)) { $missing.Add($part) }
    }
    return $missing.ToArray()
}

function New-RepairAction {
    param(
        [string]$Category,
        [ValidateSet('Machine', 'User')][string]$Scope,
        [ValidateSet('SetVariable', 'AddPath', 'RemovePath')][string]$Operation,
        [string]$Name,
        [AllowEmptyString()][string]$Value,
        [string]$Description,
        [ValidateSet('Safe', 'Suggested', 'Aggressive')][string]$Risk
    )
    [pscustomobject]@{
        Category    = $Category
        Scope       = $Scope
        Operation   = $Operation
        Name        = $Name
        Value       = $Value
        Description = $Description
        Risk        = $Risk
    }
}

function Add-CorePathActions {
    param([Collections.Generic.List[object]]$Actions)

    $machinePath = [string](Get-PersistentVariable Machine 'Path')
    $userPath = [string](Get-PersistentVariable User 'Path')
    $machineRequired = @(
        '%SystemRoot%',
        '%SystemRoot%\System32',
        '%SystemRoot%\System32\Wbem',
        '%SystemRoot%\System32\WindowsPowerShell\v1.0\'
    )
    $openSsh = Join-Path $env:SystemRoot 'System32\OpenSSH'
    if (Test-Path -LiteralPath $openSsh) { $machineRequired += '%SystemRoot%\System32\OpenSSH\' }

    foreach ($entry in $machineRequired) {
        if (-not (Test-PathEntryPresent $machinePath $entry)) {
            $Actions.Add((New-RepairAction -Category 'Core' -Scope Machine -Operation AddPath -Name 'Path' -Value $entry -Description "补充 Windows 核心路径：$entry" -Risk Safe))
        }
    }

    $windowsApps = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    if ((Test-Path -LiteralPath $windowsApps) -and -not (Test-PathEntryPresent $userPath '%LOCALAPPDATA%\Microsoft\WindowsApps')) {
        $Actions.Add((New-RepairAction -Category 'Core' -Scope User -Operation AddPath -Name 'Path' -Value '%LOCALAPPDATA%\Microsoft\WindowsApps' -Description '补充当前用户的 WindowsApps 路径' -Risk Safe))
    }
}

function Add-CoreVariableActions {
    param([Collections.Generic.List[object]]$Actions)

    $comSpec = Get-PersistentVariable Machine 'ComSpec'
    if ([string]::IsNullOrWhiteSpace($comSpec) -or -not (Test-Path -LiteralPath ([Environment]::ExpandEnvironmentVariables($comSpec)))) {
        $Actions.Add((New-RepairAction -Category 'Core' -Scope Machine -Operation SetVariable -Name 'ComSpec' -Value '%SystemRoot%\System32\cmd.exe' -Description '恢复命令解释器 ComSpec' -Risk Safe))
    }

    $pathExt = [string](Get-PersistentVariable Machine 'PATHEXT')
    $requiredExtensions = @('.COM', '.EXE', '.BAT', '.CMD', '.VBS', '.VBE', '.JS', '.JSE', '.WSF', '.WSH', '.MSC')
    $existing = @($pathExt -split ';' | ForEach-Object { $_.Trim().ToUpperInvariant() } | Where-Object { $_ })
    $missing = @($requiredExtensions | Where-Object { $_ -notin $existing })
    if ($missing.Count -gt 0) {
        $newPathExt = (@($existing) + @($missing) | Select-Object -Unique) -join ';'
        $Actions.Add((New-RepairAction -Category 'Core' -Scope Machine -Operation SetVariable -Name 'PATHEXT' -Value $newPathExt -Description ('补充 PATHEXT：' + ($missing -join ', ')) -Risk Safe))
    }

    foreach ($scope in @('Machine', 'User')) {
        $fallback = if ($scope -eq 'Machine') { '%SystemRoot%\Temp' } else { '%USERPROFILE%\AppData\Local\Temp' }
        $fallbackExpanded = [Environment]::ExpandEnvironmentVariables($fallback)
        foreach ($name in @('TEMP', 'TMP')) {
            $current = Get-PersistentVariable $scope $name
            $invalid = [string]::IsNullOrWhiteSpace($current)
            if (-not $invalid) {
                $expanded = [Environment]::ExpandEnvironmentVariables($current)
                $invalid = ($expanded -notmatch '%[^%]+%' -and -not (Test-Path -LiteralPath $expanded))
            }
            if ($invalid -and (Test-Path -LiteralPath $fallbackExpanded)) {
                $Actions.Add((New-RepairAction -Category 'Core' -Scope $scope -Operation SetVariable -Name $name -Value $fallback -Description "恢复 $scope 级 $name 临时目录" -Risk Safe))
            }
        }
    }
}

function Get-ExistingDirectories {
    param([string[]]$Patterns)
    $items = New-Object Collections.Generic.List[object]
    foreach ($pattern in @($Patterns)) {
        if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
        try {
            foreach ($item in @(Get-Item -Path $pattern -ErrorAction SilentlyContinue)) {
                if ($item.PSIsContainer) { $items.Add($item) }
            }
        }
        catch { }
    }
    return @($items | Sort-Object FullName -Descending | Select-Object -Unique FullName)
}

function Get-ToolDefinitions {
    $pf = $env:ProgramFiles
    $pfx86 = ${env:ProgramFiles(x86)}
    $local = $env:LOCALAPPDATA
    $roaming = $env:APPDATA
    $profile = $env:USERPROFILE
    $programData = $env:ProgramData

    @(
        [pscustomobject]@{ Name='Python'; HomeVariable=$null; RootPatterns=@("$local\Programs\Python\Python*", "$pf\Python*", "$pfx86\Python*"); Suffixes=@('', 'Scripts'); Scope='User'; UseAllRoots=$false },
        [pscustomobject]@{ Name='Java/JDK'; HomeVariable='JAVA_HOME'; RootPatterns=@("$pf\Java\jdk*", "$pf\Eclipse Adoptium\jdk*", "$pf\Microsoft\jdk-*", "$pfx86\Java\jdk*"); Suffixes=@('bin'); Scope='Machine'; UseAllRoots=$false },
        [pscustomobject]@{ Name='Node.js/npm'; HomeVariable=$null; RootPatterns=@("$pf\nodejs", "$pfx86\nodejs", "$roaming\npm"); Suffixes=@(''); Scope='User'; UseAllRoots=$true },
        [pscustomobject]@{ Name='Git'; HomeVariable=$null; RootPatterns=@("$pf\Git\cmd", "$pfx86\Git\cmd"); Suffixes=@(''); Scope='Machine'; UseAllRoots=$false },
        [pscustomobject]@{ Name='ADB/Android SDK'; HomeVariable='ANDROID_HOME'; RootPatterns=@("$local\Android\Sdk"); Suffixes=@('platform-tools', 'emulator', 'cmdline-tools\latest\bin'); Scope='User'; UseAllRoots=$false },
        [pscustomobject]@{ Name='Go'; HomeVariable=$null; RootPatterns=@("$pf\Go", "$profile\go"); Suffixes=@('bin'); Scope='User'; UseAllRoots=$true },
        [pscustomobject]@{ Name='Rust/Cargo'; HomeVariable=$null; RootPatterns=@("$profile\.cargo"); Suffixes=@('bin'); Scope='User'; UseAllRoots=$false },
        [pscustomobject]@{ Name='PHP'; HomeVariable=$null; RootPatterns=@('C:\php', 'C:\xampp\php', "$pf\PHP", "$pfx86\PHP"); Suffixes=@(''); Scope='User'; UseAllRoots=$false },
        [pscustomobject]@{ Name='Composer'; HomeVariable=$null; RootPatterns=@("$roaming\Composer\vendor", "$programData\ComposerSetup"); Suffixes=@('bin'); Scope='User'; UseAllRoots=$true },
        [pscustomobject]@{ Name='Ruby'; HomeVariable=$null; RootPatterns=@('C:\Ruby*', "$pf\Ruby*", "$pfx86\Ruby*"); Suffixes=@('bin'); Scope='User'; UseAllRoots=$false },
        [pscustomobject]@{ Name='Maven'; HomeVariable='MAVEN_HOME'; RootPatterns=@("$pf\Apache\maven*", "$pf\apache-maven-*", 'C:\apache-maven-*'); Suffixes=@('bin'); Scope='Machine'; UseAllRoots=$false },
        [pscustomobject]@{ Name='Gradle'; HomeVariable='GRADLE_HOME'; RootPatterns=@("$pf\Gradle\gradle-*", 'C:\Gradle\gradle-*'); Suffixes=@('bin'); Scope='Machine'; UseAllRoots=$false },
        [pscustomobject]@{ Name='CMake'; HomeVariable=$null; RootPatterns=@("$pf\CMake", "$pfx86\CMake"); Suffixes=@('bin'); Scope='Machine'; UseAllRoots=$false },
        [pscustomobject]@{ Name='PowerShell 7'; HomeVariable=$null; RootPatterns=@("$pf\PowerShell\7"); Suffixes=@(''); Scope='Machine'; UseAllRoots=$false },
        [pscustomobject]@{ Name='VS Code'; HomeVariable=$null; RootPatterns=@("$local\Programs\Microsoft VS Code", "$pf\Microsoft VS Code", "$pfx86\Microsoft VS Code"); Suffixes=@('bin'); Scope='User'; UseAllRoots=$false }
    )
}

function Add-ThirdPartyActions {
    param([Collections.Generic.List[object]]$Actions)

    $machinePath = [string](Get-PersistentVariable Machine 'Path')
    $userPath = [string](Get-PersistentVariable User 'Path')
    $combinedPath = $machinePath + ';' + $userPath

    foreach ($tool in Get-ToolDefinitions) {
        $roots = @()
        if ($tool.HomeVariable) {
            foreach ($scope in @('User', 'Machine')) {
                $candidateHome = Get-PersistentVariable $scope $tool.HomeVariable
                if (-not [string]::IsNullOrWhiteSpace($candidateHome)) {
                    $expandedHome = [Environment]::ExpandEnvironmentVariables($candidateHome)
                    if (Test-Path -LiteralPath $expandedHome -PathType Container) {
                        $roots = @([pscustomobject]@{ FullName = $expandedHome })
                        break
                    }
                }
            }
        }
        if ($roots.Count -eq 0) { $roots = @(Get-ExistingDirectories $tool.RootPatterns) }
        if ($roots.Count -eq 0) { continue }

        $root = $roots[0].FullName
        if ($tool.HomeVariable) {
            $machineHome = Get-PersistentVariable Machine $tool.HomeVariable
            $userHome = Get-PersistentVariable User $tool.HomeVariable
            if ([string]::IsNullOrWhiteSpace($machineHome) -and [string]::IsNullOrWhiteSpace($userHome)) {
                $Actions.Add((New-RepairAction -Category 'Tool' -Scope $tool.Scope -Operation SetVariable -Name $tool.HomeVariable -Value $root -Description "检测到 $($tool.Name)，设置 $($tool.HomeVariable)" -Risk Suggested))
            }
        }

        $rootsToInspect = if ($tool.UseAllRoots) { @($roots) } else { @($roots[0]) }
        foreach ($selectedRoot in $rootsToInspect) {
            foreach ($suffix in $tool.Suffixes) {
                $candidate = if ([string]::IsNullOrEmpty($suffix)) { $selectedRoot.FullName } else { Join-Path $selectedRoot.FullName $suffix }
                if ((Test-Path -LiteralPath $candidate -PathType Container) -and -not (Test-PathEntryPresent $combinedPath $candidate)) {
                    $Actions.Add((New-RepairAction -Category 'Tool' -Scope $tool.Scope -Operation AddPath -Name 'Path' -Value $candidate -Description "检测到 $($tool.Name)，补充路径：$candidate" -Risk Suggested))
                    $combinedPath += ';' + $candidate
                }
            }
        }
    }
}

function Get-ScanResult {
    $actions = New-Object Collections.Generic.List[object]
    $findings = New-Object Collections.Generic.List[object]
    $total = 7
    $step = 0

    foreach ($scope in @('Machine', 'User')) {
        $step++
        Show-ProgressStep $step $total "整理 $scope 级 Path"
        $pathValue = [string](Get-PersistentVariable $scope 'Path')
        $state = Get-CleanPathState $pathValue
        if ($state.Changed) {
            $description = '清理 {0} 级 Path（空项 {1}、重复项 {2}、多余引号 {3}）' -f $scope, $state.EmptyCount, $state.DuplicateCount, $state.QuoteCount
            $actions.Add((New-RepairAction -Category 'Hygiene' -Scope $scope -Operation SetVariable -Name 'Path' -Value $state.CleanValue -Description $description -Risk Safe))
        }
        foreach ($missing in @(Get-MissingPathEntries $state.CleanValue)) {
            $findings.Add([pscustomobject]@{ Scope=$scope; Type='MissingPath'; Text=$missing })
            $actions.Add((New-RepairAction -Category 'Missing' -Scope $scope -Operation RemovePath -Name 'Path' -Value $missing -Description "删除不存在的 $scope 级路径：$missing" -Risk Aggressive))
        }
    }

    $step++; Show-ProgressStep $step $total '检查 Windows 核心路径'
    Add-CorePathActions $actions
    $step++; Show-ProgressStep $step $total '检查核心变量'
    Add-CoreVariableActions $actions
    $step++; Show-ProgressStep $step $total '识别常见开发工具'
    Add-ThirdPartyActions $actions
    $step++; Show-ProgressStep $step $total '检查变量长度'

    foreach ($scope in @('Machine', 'User')) {
        $pathValue = [string](Get-PersistentVariable $scope 'Path')
        if ($pathValue.Length -gt 30000) {
            $findings.Add([pscustomobject]@{ Scope=$scope; Type='LongPath'; Text="Path 长度为 $($pathValue.Length)，已接近 Windows 环境块限制" })
        }
    }

    $step++; Show-ProgressStep $step $total '生成修复计划'
    Write-Progress -Activity '正在检查环境变量' -Completed
    Write-Log "扫描完成：动作 $($actions.Count)，提示 $($findings.Count)"
    [pscustomobject]@{ Actions=$actions.ToArray(); Findings=$findings.ToArray() }
}

function Show-ScanResult {
    param($Result)
    Write-Host "`n扫描结果" -ForegroundColor Cyan
    Write-Host ('-' * 68) -ForegroundColor DarkGray

    $safe = @($Result.Actions | Where-Object Risk -eq 'Safe')
    $suggested = @($Result.Actions | Where-Object Risk -eq 'Suggested')
    $aggressive = @($Result.Actions | Where-Object Risk -eq 'Aggressive')

    if (($safe.Count + $suggested.Count + $aggressive.Count) -eq 0) {
        Write-Host '未发现需要处理的问题。' -ForegroundColor Green
    }
    if ($safe.Count -gt 0) {
        Write-Host "`n推荐修复（$($safe.Count) 项）" -ForegroundColor Green
        foreach ($action in $safe) { Write-Host "  [安全] $($action.Description)" }
    }
    if ($suggested.Count -gt 0) {
        Write-Host "`n检测到已安装工具（$($suggested.Count) 项）" -ForegroundColor Cyan
        foreach ($action in $suggested) { Write-Host "  [可选] $($action.Description)" }
    }
    if ($aggressive.Count -gt 0) {
        Write-Host "`n不存在的本地路径（$($aggressive.Count) 项，默认保留）" -ForegroundColor Yellow
        foreach ($action in $aggressive) { Write-Host "  [谨慎] $($action.Description)" }
    }
    foreach ($finding in @($Result.Findings | Where-Object Type -eq 'LongPath')) {
        Write-Host "  [提示] $($finding.Text)" -ForegroundColor Yellow
    }
}

function Select-RepairActions {
    param($Result)
    $safe = @($Result.Actions | Where-Object Risk -eq 'Safe')
    $tools = @($Result.Actions | Where-Object Risk -eq 'Suggested')
    $missing = @($Result.Actions | Where-Object Risk -eq 'Aggressive')

    if (($safe.Count + $tools.Count + $missing.Count) -eq 0) { return @() }

    Write-Host "`n请选择修复方案：" -ForegroundColor Cyan
    Write-Host '  [1] 推荐修复：安全修复 + 已确认安装的常见工具（推荐）'
    Write-Host '  [2] 仅修复 Windows 核心变量和 Path 格式'
    Write-Host '  [3] 自定义选择'
    Write-Host '  [0] 取消'
    $choice = Read-Host '请输入数字'

    switch ($choice) {
        '1' { return @($safe + $tools) }
        '2' { return @($safe) }
        '3' {
            $selected = New-Object Collections.Generic.List[object]
            foreach ($item in $safe) { $selected.Add($item) }
            if ($tools.Count -gt 0) {
                $answer = Read-Host '是否补充已确认安装的第三方工具变量？[Y/n]'
                if ([string]::IsNullOrWhiteSpace($answer) -or $answer -match '^[Yy]') {
                    foreach ($item in $tools) { $selected.Add($item) }
                }
            }
            if ($missing.Count -gt 0) {
                Write-Host '警告：某些目录可能暂时离线、位于未挂载磁盘，或仍被软件需要。' -ForegroundColor Yellow
                $answer = Read-Host '是否删除扫描到的不存在路径？[y/N]'
                if ($answer -match '^[Yy]') {
                    foreach ($item in $missing) { $selected.Add($item) }
                }
            }
            return $selected.ToArray()
        }
        default { return @() }
    }
}

function Get-RegistrySnapshot {
    param([ValidateSet('Machine', 'User')][string]$Scope)
    $key = Get-RegistryKeyInfo $Scope
    try {
        $values = New-Object Collections.Generic.List[object]
        foreach ($name in $key.GetValueNames()) {
            $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $kind = $key.GetValueKind($name).ToString()
            $values.Add([pscustomobject]@{ Name=$name; Value=$value; Kind=$kind })
        }
        return $values.ToArray()
    }
    finally { $key.Close() }
}

function New-EnvironmentBackup {
    param([string]$Reason = 'BeforeRepair')
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $path = Join-Path $script:BackupRoot ("env-backup-$timestamp.json")
    $snapshot = [ordered]@{
        FormatVersion = 1
        ToolVersion = $script:Version
        CreatedAt = (Get-Date).ToString('o')
        ComputerName = $env:COMPUTERNAME
        UserName = [Environment]::UserName
        Reason = $Reason
        Machine = @(Get-RegistrySnapshot Machine)
        User = @(Get-RegistrySnapshot User)
    }
    $snapshot | ConvertTo-Json -Depth 6 | Out-File -LiteralPath $path -Encoding UTF8
    Write-Log "已创建备份：$path"
    return $path
}

function Restore-RegistrySnapshot {
    param([ValidateSet('Machine', 'User')][string]$Scope, [object[]]$Values)
    $key = Get-RegistryKeyInfo -Scope $Scope -Writable
    try {
        $wantedNames = @($Values | ForEach-Object { [string]$_.Name })
        foreach ($existingName in $key.GetValueNames()) {
            if ($existingName -notin $wantedNames) { $key.DeleteValue($existingName, $false) }
        }
        foreach ($entry in @($Values)) {
            $kind = [Microsoft.Win32.RegistryValueKind]([Enum]::Parse([Microsoft.Win32.RegistryValueKind], [string]$entry.Kind))
            $key.SetValue([string]$entry.Name, $entry.Value, $kind)
        }
    }
    finally { $key.Close() }
}

function Broadcast-EnvironmentChange {
    try {
        if (-not ('EnvironmentNotifier' -as [type])) {
            Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class EnvironmentNotifier {
    [DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
    public static extern IntPtr SendMessageTimeout(
        IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam,
        uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
}
'@
        }
        $result = [UIntPtr]::Zero
        [void][EnvironmentNotifier]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
    }
    catch {
        Write-Log "广播环境变量更新失败：$($_.Exception.Message)" 'WARN'
    }
}

function Add-PathEntry {
    param([string]$Scope, [string]$Entry)
    $current = [string](Get-PersistentVariable $Scope 'Path')
    if (Test-PathEntryPresent $current $Entry) { return }
    $newValue = if ([string]::IsNullOrWhiteSpace($current)) { $Entry } else { $current.TrimEnd(';') + ';' + $Entry }
    Set-PersistentVariable -Scope $Scope -Name 'Path' -Value $newValue
}

function Remove-PathEntry {
    param([string]$Scope, [string]$Entry)
    $wanted = Get-ComparisonPath $Entry
    $current = [string](Get-PersistentVariable $Scope 'Path')
    $kept = @($current -split ';' | Where-Object { (Get-ComparisonPath $_) -ne $wanted })
    Set-PersistentVariable -Scope $Scope -Name 'Path' -Value ($kept -join ';')
}

function Invoke-RepairActions {
    param([object[]]$Actions)
    if ($Actions.Count -eq 0) { return }

    Write-Host "`n即将执行以下修改：" -ForegroundColor Cyan
    $index = 1
    foreach ($action in $Actions) {
        Write-Host ("  {0,2}. {1}" -f $index, $action.Description)
        $index++
    }
    $confirm = Read-Host "`n已了解修改内容，输入 YES 继续"
    if ($confirm -cne 'YES') {
        Write-Host '已取消，未修改任何变量。' -ForegroundColor Yellow
        return
    }

    $backupPath = New-EnvironmentBackup -Reason 'BeforeRepair'
    Write-Host "备份已保存：$backupPath" -ForegroundColor DarkGray

    $ordered = @($Actions | Sort-Object @{Expression={ switch ($_.Category) { 'Hygiene' {0}; 'Core' {1}; 'Tool' {2}; default {3} } }})
    $done = 0
    try {
        foreach ($action in $ordered) {
            $done++
            $percent = [math]::Round(($done / [double]$ordered.Count) * 100)
            Write-Progress -Activity '正在修复环境变量' -Status $action.Description -PercentComplete $percent
            switch ($action.Operation) {
                'SetVariable' { Set-PersistentVariable -Scope $action.Scope -Name $action.Name -Value $action.Value }
                'AddPath' { Add-PathEntry -Scope $action.Scope -Entry $action.Value }
                'RemovePath' { Remove-PathEntry -Scope $action.Scope -Entry $action.Value }
            }
            Write-Log "已执行：$($action.Description)"
        }
        Write-Progress -Activity '正在修复环境变量' -Completed
        Broadcast-EnvironmentChange
        Write-Host "`n修复完成，共处理 $done 项。" -ForegroundColor Green
        Write-Host '新打开的命令提示符和应用会读取新变量；已打开的程序可能需要重启。' -ForegroundColor Cyan
        Write-Host "日志：$script:LogFile" -ForegroundColor DarkGray
    }
    catch {
        Write-Progress -Activity '正在修复环境变量' -Completed
        Write-Log "修复失败：$($_.Exception.Message)" 'ERROR'
        Write-Host "`n修复中止：$($_.Exception.Message)" -ForegroundColor Red
        Write-Host "可从菜单使用备份恢复：$backupPath" -ForegroundColor Yellow
    }
}

function Invoke-ScanOnly {
    Show-Header
    $result = Get-ScanResult
    Show-ScanResult $result
    Write-Host "`n只读扫描已完成，未修改任何变量。" -ForegroundColor Green
    Write-Host "日志：$script:LogFile" -ForegroundColor DarkGray
    return $result
}

function Invoke-RepairFlow {
    Show-Header
    $result = Get-ScanResult
    Show-ScanResult $result
    $selected = @(Select-RepairActions $result)
    if ($selected.Count -eq 0) {
        Write-Host "`n没有选择任何修改。" -ForegroundColor Yellow
        return
    }
    Invoke-RepairActions $selected
}

function Invoke-RestoreFlow {
    Show-Header
    $files = @(Get-ChildItem -LiteralPath $script:BackupRoot -Filter 'env-backup-*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($files.Count -eq 0) {
        Write-Host "`n没有找到可用备份。" -ForegroundColor Yellow
        return
    }
    Write-Host "`n可用备份：" -ForegroundColor Cyan
    for ($i = 0; $i -lt $files.Count; $i++) {
        Write-Host ("  [{0}] {1}  {2}" -f ($i + 1), $files[$i].LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'), $files[$i].Name)
    }
    $choice = Read-Host '请输入备份编号，或输入 0 取消'
    $number = 0
    if (-not [int]::TryParse($choice, [ref]$number) -or $number -lt 1 -or $number -gt $files.Count) {
        Write-Host '已取消恢复。' -ForegroundColor Yellow
        return
    }
    $selectedFile = $files[$number - 1]
    $confirm = Read-Host "将完整恢复用户级和系统级变量。输入 RESTORE 继续"
    if ($confirm -cne 'RESTORE') {
        Write-Host '已取消恢复。' -ForegroundColor Yellow
        return
    }
    $safetyBackup = New-EnvironmentBackup -Reason 'BeforeRestore'
    try {
        $snapshot = Get-Content -LiteralPath $selectedFile.FullName -Raw | ConvertFrom-Json
        if ($snapshot.FormatVersion -ne 1) { throw '不支持的备份格式。' }
        Restore-RegistrySnapshot Machine @($snapshot.Machine)
        Restore-RegistrySnapshot User @($snapshot.User)
        Broadcast-EnvironmentChange
        Write-Log "已恢复备份：$($selectedFile.FullName)"
        Write-Host "`n恢复完成。恢复前状态另存为：$safetyBackup" -ForegroundColor Green
    }
    catch {
        Write-Log "恢复失败：$($_.Exception.Message)" 'ERROR'
        Write-Host "`n恢复失败：$($_.Exception.Message)" -ForegroundColor Red
        Write-Host "恢复前安全备份：$safetyBackup" -ForegroundColor Yellow
    }
}

function Invoke-SelfTest {
    $failures = New-Object Collections.Generic.List[string]
    $sample = 'C:\Windows;;"C:\Tools";c:\tools\;%SystemRoot%\System32;'
    $state = Get-CleanPathState $sample
    if ($state.EmptyCount -ne 2) { $failures.Add('空 Path 项计数错误') }
    if ($state.DuplicateCount -ne 1) { $failures.Add('重复 Path 项检测错误') }
    if ($state.QuoteCount -ne 1) { $failures.Add('引号清理检测错误') }
    if ($state.CleanValue -ne 'C:\Windows;C:\Tools;%SystemRoot%\System32') { $failures.Add('Path 清理结果错误') }
    if (-not (Test-PathEntryPresent 'C:\Windows;%SystemRoot%\System32' "$env:SystemRoot\System32")) { $failures.Add('环境变量路径等价比较错误') }
    if ((Get-ToolDefinitions).Count -lt 15) { $failures.Add('第三方工具定义不完整') }

    if ($failures.Count -gt 0) {
        Write-Host 'SELFTEST FAILED' -ForegroundColor Red
        foreach ($failure in $failures) { Write-Host " - $failure" }
        exit 1
    }
    Write-Host 'SELFTEST PASSED - no environment variables were modified.' -ForegroundColor Green
    exit 0
}

function Show-HelpText {
    Show-Header
    Write-Host @'

工作原则
  1. 先扫描，再展示修改计划，最后由用户确认。
  2. 修改前完整备份系统级和用户级环境变量。
  3. 不会联网，不会上传信息，也不会下载软件。
  4. 不存在的目录默认保留，避免误删离线磁盘或临时路径。
  5. 第三方工具必须检测到真实安装目录，才会建议加入 Path。

命令行模式
  -Mode Scan       只读扫描，不需要管理员权限
  -Mode Repair     扫描并进入修复流程
  -Mode Restore    恢复备份
  -Mode SelfTest   运行隔离自测，不读写持久环境变量
'@
}

function Invoke-InteractiveMenu {
    while ($true) {
        Show-Header
        Write-Host "`n  [1] 扫描并修复（推荐）"
        Write-Host '  [2] 仅扫描，不修改'
        Write-Host '  [3] 从备份恢复'
        Write-Host '  [4] 查看安全说明'
        Write-Host '  [0] 退出'
        $choice = Read-Host "`n请选择"
        switch ($choice) {
            '1' { Invoke-RepairFlow; Read-Host "`n按 Enter 返回主菜单" | Out-Null }
            '2' { Invoke-ScanOnly | Out-Null; Read-Host "`n按 Enter 返回主菜单" | Out-Null }
            '3' { Invoke-RestoreFlow; Read-Host "`n按 Enter 返回主菜单" | Out-Null }
            '4' { Show-HelpText; Read-Host "`n按 Enter 返回主菜单" | Out-Null }
            '0' { return }
            default { Write-Host '输入无效。' -ForegroundColor Yellow; Start-Sleep -Seconds 1 }
        }
    }
}

try {
    [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
    Initialize-DataFolders
    Write-Log "启动 $script:ToolName v$script:Version，模式：$Mode"

    if ($Mode -eq 'SelfTest') { Invoke-SelfTest }

    if ($Mode -in @('Interactive', 'Repair', 'Restore') -and -not (Test-IsAdministrator)) {
        Write-Host '需要管理员权限才能安全修改系统级环境变量，正在请求授权…' -ForegroundColor Cyan
        if (-not (Start-ElevatedCopy $Mode)) { exit 1 }
        exit 0
    }

    switch ($Mode) {
        'Interactive' { Invoke-InteractiveMenu }
        'Scan' { Invoke-ScanOnly | Out-Null }
        'Repair' { Invoke-RepairFlow }
        'Restore' { Invoke-RestoreFlow }
    }
}
catch {
    Write-Log $_.Exception.ToString() 'ERROR'
    Write-Host "`n程序遇到错误：$($_.Exception.Message)" -ForegroundColor Red
    if ($script:LogFile) { Write-Host "日志：$script:LogFile" -ForegroundColor Yellow }
    exit 1
}
