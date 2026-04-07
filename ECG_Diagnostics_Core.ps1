<#
.SYNOPSIS
    ECG Diagnostics Core - ferramenta unificada para diagnostico e correcao do ambiente ECG/BDE.
.DESCRIPTION
    Modos:
      Fix          : corrige NETDIR (HKLM/HKCU), IDAPI32.CFG + timeline + relatorio HTML/JSON
      Auto         : somente diagnostico (sem correcoes) + timeline + relatorio HTML/JSON
      Compare      : compara dois laudos JSON
      Rollback     : restaura backup .reg do BDE
      Monitor      : monitoramento prolongado com grafico, hipoteses e score
      CollectStatic: coleta estatica de informacoes (JSON)
.NOTES
    Versao: 5.2.1-unified-stable
#>

[CmdletBinding()]
param(
    [ValidateSet('Fix','Auto','Compare','Rollback','Monitor','CollectStatic')]
    [string]$Mode = 'Auto',

    [string]$ProfilePath = '',
    [string]$OutDir = 'C:\ECG\FieldKit\out',
    [string]$RollbackFile = '',
    [string]$CompareLeftReport = '',
    [string]$CompareRightReport = '',
    [switch]$OpenReport
)

$ErrorActionPreference = 'Stop'
$script:ToolName = 'ECG Diagnostics Core'
$script:ToolVersion = '5.2.1-unified-stable'
$script:ToolVersionShort = 'v5.2.1'
$script:HostName = $env:COMPUTERNAME
$script:ScriptPath = $MyInvocation.MyCommand.Path
$script:LogLines = New-Object System.Collections.ArrayList
$script:RunId = (Get-Date -Format 'yyyyMMdd_HHmmss') + '_' + $script:HostName
$script:CurrentRunRoot = ''
$script:CliOutDirProvided = $PSBoundParameters.ContainsKey('OutDir')

if ([string]::IsNullOrWhiteSpace($ProfilePath)) {
    try {
        $scriptDir = Split-Path -Parent $script:ScriptPath
        $candidateProfile = Join-Path $scriptDir 'ECG_FieldKit.ini'
        if (Test-Path $candidateProfile) { $ProfilePath = $candidateProfile }
    }
    catch {}
}

function Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    [void]$script:LogLines.Add($line)
    Write-Host $line
}

function Write-Utf8File {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Path $Path -Parent
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch {
        return $false
    }
}

function Get-RegistryValueSafe {
    param([string]$Path, [string]$Name)
    try {
        $item = Get-ItemProperty -LiteralPath $Path -ErrorAction Stop
        return $item.$Name
    }
    catch {
        return $null
    }
}

function Set-RegistryValueSafe {
    param([string]$Path, [string]$Name, [string]$Value)
    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            New-Item -Path $Path -Force | Out-Null
        }
        $existing = Get-RegistryValueSafe -Path $Path -Name $Name
        if ($null -ne $existing) {
            Set-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -ErrorAction Stop
        }
        else {
            New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType String -Force -ErrorAction Stop | Out-Null
        }
        return $true
    }
    catch {
        return $false
    }
}

function Read-ProfileIni {
    param([string]$Path)
    $profile = @{}
    if ($Path -and (Test-Path $Path)) {
        foreach ($line in (Get-Content -Path $Path -ErrorAction Stop)) {
            if ($line -match '^\s*([^#=;]+)\s*=\s*(.*)\s*$') {
                $profile[$matches[1].Trim()] = $matches[2].Trim()
            }
        }
    }
    return $profile
}

function Get-ProfileString {
    param($Profile, [string]$Name, [string]$Default = '')
    if ($Profile -and $Profile.ContainsKey($Name)) {
        $value = [string]$Profile[$Name]
        if (-not [string]::IsNullOrWhiteSpace($value)) { return $value.Trim() }
    }
    return $Default
}

function Get-ProfileInt {
    param($Profile, [string]$Name, [int]$Default)
    $raw = Get-ProfileString -Profile $Profile -Name $Name -Default ''
    $tmp = 0
    if ([int]::TryParse($raw, [ref]$tmp)) { return $tmp }
    return $Default
}

function Get-ProfileBool {
    param($Profile, [string]$Name, [bool]$Default = $false)
    $raw = (Get-ProfileString -Profile $Profile -Name $Name -Default '').ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }
    if (@('1','true','yes','sim','y','on') -contains $raw) { return $true }
    if (@('0','false','no','nao','não','off') -contains $raw) { return $false }
    return $Default
}

function Get-MachineTypeFromProfileOrName {
    param(
        [string]$ComputerName,
        $Profile
    )

    $computerUpper = ([string]$ComputerName).ToUpperInvariant()
    $stationRole = (Get-ProfileString -Profile $Profile -Name 'StationRole' -Default 'AUTO').ToUpperInvariant()
    $stationAlias = (Get-ProfileString -Profile $Profile -Name 'StationAlias' -Default '').ToUpperInvariant()

    switch ($stationRole) {
        'EXECUTANTE' { return 'Estação de exames' }
        'VIEWER'     { return 'Estação de visualização' }
        'HOST_XP'    { return 'Host XP legado' }
    }

    if ($computerUpper -match 'SRVVM1-FS01') { return 'Servidor de arquivos' }
    if ($computerUpper -match '(^|[-_])ECG([0-9A-Z_-]*$)') { return 'Estação de exames' }
    if ($computerUpper -match '(^|[-_])(CST|CON|VIEW)([0-9A-Z_-]*$)') { return 'Estação de visualização' }

    switch ($stationAlias) {
        'EXECUTANTE' { return 'Estação de exames' }
        'VIEWER'     { return 'Estação de visualização' }
        'HOST_XP'    { return 'Host XP legado' }
    }

    return 'Estação de trabalho'
}

function Resolve-EffectiveOutDir {
    param($Profile)
    if ($script:CliOutDirProvided -and -not [string]::IsNullOrWhiteSpace($OutDir)) { return $OutDir }
    $profileOutDir = Get-ProfileString -Profile $Profile -Name 'OutDir' -Default ''
    if (-not [string]::IsNullOrWhiteSpace($profileOutDir)) { return $profileOutDir }
    return $OutDir
}

function Normalize-PathString {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $p = ($Path -replace '/', '\').Trim()
    while ($p.Length -gt 3 -and $p.EndsWith('\')) { $p = $p.Substring(0, $p.Length - 1) }
    return $p
}

function Test-IsUncPath {
    param([string]$Path)
    $p = Normalize-PathString $Path
    return ($p -and $p.StartsWith('\\'))
}

function ConvertTo-RegEscapedString {
    param([string]$Value)
    if ($null -eq $Value) { return $null }
    return ($Value -replace '\\', '\\\\' -replace '"', '\\"')
}

function Export-BdeRollbackFile {
    param([string]$Path)
    $entries = @(
        @{ PsPath = 'HKLM:\SOFTWARE\Borland\Database Engine\Settings\SYSTEM\INIT'; RegPath = 'HKEY_LOCAL_MACHINE\SOFTWARE\Borland\Database Engine\Settings\SYSTEM\INIT' },
        @{ PsPath = 'HKLM:\SOFTWARE\WOW6432Node\Borland\Database Engine\Settings\SYSTEM\INIT'; RegPath = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Borland\Database Engine\Settings\SYSTEM\INIT' },
        @{ PsPath = 'HKCU:\Software\Borland\Database Engine\Settings\SYSTEM\INIT'; RegPath = 'HKEY_CURRENT_USER\Software\Borland\Database Engine\Settings\SYSTEM\INIT' }
    )
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add('Windows Registry Editor Version 5.00')
    [void]$lines.Add('')
    foreach ($entry in $entries) {
        [void]$lines.Add("[$($entry.RegPath)]")
        $current = Get-RegistryValueSafe -Path $entry.PsPath -Name 'NETDIR'
        if ($null -eq $current -or [string]::IsNullOrWhiteSpace([string]$current)) {
            [void]$lines.Add('"NETDIR"=-')
        }
        else {
            $escaped = ConvertTo-RegEscapedString -Value ([string]$current)
            [void]$lines.Add('"NETDIR"="' + $escaped + '"')
        }
        [void]$lines.Add('')
    }
    Write-Utf8File -Path $Path -Text ($lines -join [Environment]::NewLine)
    return $Path
}

function Set-HwCaminhoDbSafe {
    param([string]$Value)
    $changes = @()
    try {
        $env:HW_CAMINHO_DB = $Value
        $changes += 'HW_CAMINHO_DB ajustado no processo atual'
    }
    catch {}
    try {
        [Environment]::SetEnvironmentVariable('HW_CAMINHO_DB', $Value, 'User')
        $changes += 'HW_CAMINHO_DB ajustado para o usuário atual'
    }
    catch {}
    if (Test-IsAdmin) {
        try {
            [Environment]::SetEnvironmentVariable('HW_CAMINHO_DB', $Value, 'Machine')
            $changes += 'HW_CAMINHO_DB ajustado em nível de máquina'
        }
        catch {}
    }
    return ,$changes
}

function Get-WmiSafe {
    param([string]$ClassName)
    try { return @(Get-WmiObject -Class $ClassName -ErrorAction Stop) } catch { return @() }
}

function Get-LocalShares { return @(Get-WmiSafe -ClassName 'Win32_Share' | Select-Object Name, Path) }
function Get-NetworkConnections { return @(Get-WmiSafe -ClassName 'Win32_NetworkConnection') }

function Test-CommandExists {
    param([string]$Name)
    try { return $null -ne (Get-Command -Name $Name -ErrorAction Stop) } catch { return $false }
}

function ConvertTo-DoubleSafe {
    param([object]$Value)
    if ($null -eq $Value) { return $null }
    try { return [double]$Value } catch { return $null }
}

function Get-ArrayStats {
    param([object[]]$Values)
    $nums = New-Object System.Collections.Generic.List[double]
    foreach ($v in @($Values)) {
        $d = ConvertTo-DoubleSafe -Value $v
        if ($null -ne $d) { [void]$nums.Add([double]$d) }
    }
    if ($nums.Count -eq 0) {
        return [PSCustomObject]@{ Count = 0; Average = $null; Maximum = $null; Minimum = $null }
    }
    $sum = 0.0
    $max = $nums[0]
    $min = $nums[0]
    foreach ($n in $nums) {
        $sum += $n
        if ($n -gt $max) { $max = $n }
        if ($n -lt $min) { $min = $n }
    }
    return [PSCustomObject]@{
        Count = $nums.Count
        Average = [math]::Round(($sum / $nums.Count), 2)
        Maximum = [math]::Round($max, 2)
        Minimum = [math]::Round($min, 2)
    }
}

function Get-UncHostFromPath {
    param([string]$Path)
    $p = Normalize-PathString $Path
    if ($p -and $p -match '^\\\\([^\\]+)\\') { return $matches[1] }
    return $null
}

function Get-CpuPercentSafe {
    try {
        $sample = (Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction Stop).CounterSamples[0].CookedValue
        return [math]::Round([double]$sample, 2)
    }
    catch {
        try {
            if (Test-CommandExists -Name 'Get-CimInstance') {
                $cpu = (Get-CimInstance Win32_Processor -ErrorAction Stop | ForEach-Object { $_.LoadPercentage } | Measure-Object -Average).Average
                if ($null -ne $cpu) { return [math]::Round([double]$cpu, 2) }
            }
        }
        catch {}
        try {
            $cpu2 = (Get-WmiObject Win32_Processor -ErrorAction Stop | ForEach-Object { $_.LoadPercentage } | Measure-Object -Average).Average
            if ($null -ne $cpu2) { return [math]::Round([double]$cpu2, 2) }
        }
        catch {}
        return $null
    }
}

function Get-SmbMetricsSafe {
    param($MachineType, [string]$DbHost = '', [string]$NetDirHost = '')
    $result = [ordered]@{
        SmbConnectionCount = $null
        SmbSessionCount = $null
        RelevantOpenFileCount = $null
        RelevantNetDirOpenFileCount = $null
        SmbQueryTimedOut = $false
    }

    $hosts = @()
    foreach ($h in @($DbHost, $NetDirHost, 'SRVVM1-FS01', '192.168.1.57')) {
        if (-not [string]::IsNullOrWhiteSpace($h) -and ($hosts -notcontains $h)) { $hosts += $h }
    }
    $normalizedHosts = @($hosts | ForEach-Object { ([string]$_).ToUpperInvariant() })

    try {
        if ($MachineType -eq 'Servidor de arquivos') {
            if (Test-CommandExists -Name 'Get-SmbSession') {
                $sessions = @(Get-SmbSession -ErrorAction SilentlyContinue)
                $result.SmbSessionCount = $sessions.Count
            }
            if (Test-CommandExists -Name 'Get-SmbOpenFile') {
                $openFiles = @(Get-SmbOpenFile -ErrorAction SilentlyContinue)
                $result.RelevantOpenFileCount = @($openFiles | Where-Object { $_.Path -like '*\Database*' }).Count
                $result.RelevantNetDirOpenFileCount = @($openFiles | Where-Object { $_.Path -like '*\NetDir*' -or $_.Path -like '*\Netdir*' }).Count
            }
        }
        else {
            if (Test-CommandExists -Name 'Get-SmbConnection') {
                $allConnections = @(Get-SmbConnection -ErrorAction SilentlyContinue)
                if ($normalizedHosts.Count -gt 0) {
                    $connections = @($allConnections | Where-Object {
                        $serverName = ''
                        if ($null -ne $_.ServerName) { $serverName = ([string]$_.ServerName).ToUpperInvariant() }
                        $serverShort = if ($serverName -match '^([^\.]+)\.') { $matches[1] } else { $serverName }
                        ($normalizedHosts -contains $serverName) -or ($normalizedHosts -contains $serverShort)
                    })
                }
                else {
                    $connections = $allConnections
                }
                $result.SmbConnectionCount = $connections.Count
            }
        }
    }
    catch {
        $result.SmbQueryTimedOut = $true
    }

    return [PSCustomObject]$result
}

function Get-LockFileCountSafe {
    param([string]$NetDirPath)
    try {
        if (Test-Path $NetDirPath) {
            return @(Get-ChildItem -Path $NetDirPath -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'PDOXUSRS|\.LCK$|\.NET$' }).Count
        }
    }
    catch {}
    return $null
}

function Get-KnownMachineInfo {
    param(
        [string]$ComputerName,
        $Profile = $null
    )
    $machineType = Get-MachineTypeFromProfileOrName -ComputerName $ComputerName -Profile $Profile
    $executedBy = try { [Security.Principal.WindowsIdentity]::GetCurrent().Name } catch { $env:USERNAME }
    return [PSCustomObject]@{
        ComputerName = $ComputerName
        MachineType = $machineType
        ExecutedBy = $executedBy
    }
}

function Resolve-EcgPaths {
    param($Profile)
    $officialDb = Normalize-PathString (Get-ProfileString -Profile $Profile -Name 'ExpectedDbPath' -Default '\\192.168.1.57\Database')
    $officialNetDir = Normalize-PathString (Get-ProfileString -Profile $Profile -Name 'ExpectedNetDir' -Default (Join-Path $officialDb 'NetDir'))
    $officialExe = Normalize-PathString (Get-ProfileString -Profile $Profile -Name 'ExpectedExePath' -Default 'C:\HW\ECG\ECGV6.exe')

    $effectiveDb = $officialDb
    $effectiveNetDir = $officialNetDir
    $dbSource = if (Test-IsUncPath $officialDb) { 'UNC oficial (INI)' } else { 'INI/valor oficial' }
    $netDirSource = if (Test-IsUncPath $officialNetDir) { 'UNC oficial (INI)' } else { 'INI/valor oficial' }

    $hwDb = Normalize-PathString $env:HW_CAMINHO_DB
    if ($hwDb -and (Test-Path $hwDb)) {
        if ($effectiveDb -ne $hwDb -and -not (Test-Path $effectiveDb)) {
            $effectiveDb = $hwDb
            $dbSource = 'Variável HW_CAMINHO_DB'
        }
        $candidateNet = Normalize-PathString (Join-Path $hwDb 'NetDir')
        if (-not (Test-Path $effectiveNetDir) -and $candidateNet -and (Test-Path $candidateNet)) {
            $effectiveNetDir = $candidateNet
            $netDirSource = 'Variável HW_CAMINHO_DB'
        }
    }

    $regCandidates = @(
        @{ Path = 'HKCU:\Software\Borland\Database Engine\Settings\SYSTEM\INIT'; Source = 'Registro BDE (HKCU)' },
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Borland\Database Engine\Settings\SYSTEM\INIT'; Source = 'Registro BDE (HKLM WOW6432Node)' },
        @{ Path = 'HKLM:\SOFTWARE\Borland\Database Engine\Settings\SYSTEM\INIT'; Source = 'Registro BDE (HKLM)' }
    )
    foreach ($candidate in $regCandidates) {
        $regNet = Normalize-PathString (Get-RegistryValueSafe -Path $candidate.Path -Name 'NETDIR')
        if ($regNet -and (Test-Path $regNet)) {
            $effectiveNetDir = $regNet
            $netDirSource = $candidate.Source
            break
        }
    }

    return [PSCustomObject]@{
        ExePath = $officialExe
        ExeAccessible = (Test-Path $officialExe)
        DatabasePath = $effectiveDb
        DatabasePathSource = $dbSource
        DatabaseAccessible = (Test-Path $effectiveDb)
        NetDirPath = $effectiveNetDir
        NetDirSource = $netDirSource
        NetDirAccessible = (Test-Path $effectiveNetDir)
        DesiredDbPath = $officialDb
        DesiredNetDir = $officialNetDir
        DesiredExePath = $officialExe
        DatabaseHost = Get-UncHostFromPath -Path $effectiveDb
        NetDirHost = Get-UncHostFromPath -Path $effectiveNetDir
    }
}

function Get-TimelineSample {
    param($MachineType, $Paths, $SampleIndex)
    $sampleTime = Get-Date
    $dbOk = Test-Path $Paths.DatabasePath
    $netDirOk = Test-Path $Paths.NetDirPath
    $exeOk = Test-Path $Paths.ExePath
    $cpu = Get-CpuPercentSafe
    $lockCount = Get-LockFileCountSafe -NetDirPath $Paths.NetDirPath
    $smb = Get-SmbMetricsSafe -MachineType $MachineType -DbHost $Paths.DatabaseHost -NetDirHost $Paths.NetDirHost
    return [PSCustomObject]@{
        SampleIndex = $SampleIndex
        Timestamp = $sampleTime.ToString('HH:mm:ss')
        CpuPercent = $cpu
        DatabaseAccessible = $dbOk
        NetDirAccessible = $netDirOk
        ExeAccessible = $exeOk
        LockFileCount = $lockCount
        SmbConnectionCount = $smb.SmbConnectionCount
        SmbSessionCount = $smb.SmbSessionCount
        RelevantOpenFileCount = $smb.RelevantOpenFileCount
        RelevantNetDirOpenFileCount = $smb.RelevantNetDirOpenFileCount
        SmbQueryTimedOut = $smb.SmbQueryTimedOut
    }
}

function Collect-Timeline {
    param($MachineType, $Paths, [int]$Minutes, [int]$IntervalSeconds)
    $samples = @()
    $started = Get-Date
    $targetSamples = [Math]::Max(1, [Math]::Floor(($Minutes * 60) / $IntervalSeconds))
    for ($i = 1; $i -le $targetSamples; $i++) {
        $sample = Get-TimelineSample -MachineType $MachineType -Paths $Paths -SampleIndex $i
        $samples += $sample
        Log ("Amostra {0}/{1} | CPU={2}% | Locks={3} | DB={4} | NetDir={5}" -f $i, $targetSamples, $sample.CpuPercent, $sample.LockFileCount, $sample.DatabaseAccessible, $sample.NetDirAccessible)
        if ($i -lt $targetSamples) { Start-Sleep -Seconds $IntervalSeconds }
    }
    $ended = Get-Date
    return [PSCustomObject]@{
        StartedAt = $started.ToString('dd/MM/yyyy HH:mm:ss')
        EndedAt = $ended.ToString('dd/MM/yyyy HH:mm:ss')
        ObservationMinutes = $Minutes
        IntervalSeconds = $IntervalSeconds
        SampleCount = $samples.Count
        Samples = $samples
    }
}

function Build-PassiveBenchmark {
    param($Timeline, $StagePriority, $SymptomCode)
    $samples = @($Timeline.Samples)
    $sampleCount = $samples.Count

    $cpuStats = Get-ArrayStats -Values @($samples | ForEach-Object { $_.CpuPercent })
    $lockStats = Get-ArrayStats -Values @($samples | ForEach-Object { $_.LockFileCount })

    $avgCpu = $cpuStats.Average
    $maxCpu = $cpuStats.Maximum
    $peakLocks = $lockStats.Maximum

    $dbUnavailable = @($samples | Where-Object { -not $_.DatabaseAccessible }).Count
    $netUnavailable = @($samples | Where-Object { -not $_.NetDirAccessible }).Count
    $smbTimeout = @($samples | Where-Object { $_.SmbQueryTimedOut }).Count

    $severity = 0
    if ($dbUnavailable -gt 0) { $severity += [math]::Min(40, $dbUnavailable * 10) }
    if ($netUnavailable -gt 0) { $severity += [math]::Min(35, $netUnavailable * 10) }
    if ($null -ne $avgCpu) {
        if ($avgCpu -ge 85) { $severity += 25 }
        elseif ($avgCpu -ge 70) { $severity += 15 }
        elseif ($avgCpu -ge 55) { $severity += 5 }
    }
    if ($null -ne $maxCpu) {
        if ($maxCpu -ge 95) { $severity += 15 }
        elseif ($maxCpu -ge 80) { $severity += 8 }
    }
    if ($null -ne $peakLocks) {
        if ($peakLocks -ge 5) { $severity += 18 }
        elseif ($peakLocks -ge 1) { $severity += 10 }
    }
    if ($smbTimeout -gt 0) { $severity += [math]::Min(10, $smbTimeout * 3) }
    $severity = [math]::Min(100, $severity)
    $pressure = if ($severity -ge 60) { 'Pressionado' } elseif ($severity -ge 30) { 'Atenção' } else { 'Estável' }

    return [PSCustomObject]@{
        Mode = 'Sem interação'
        PressureLabel = $pressure
        SeverityScore = $severity
        SampleCount = $sampleCount
        AverageCpuPercent = $avgCpu
        PeakCpuPercent = $maxCpu
        PeakLockFileCount = $peakLocks
        DatabaseUnavailableSamples = $dbUnavailable
        NetDirUnavailableSamples = $netUnavailable
        SmbTimeoutSamples = $smbTimeout
    }
}

function Build-AnalysisModel {
    param($MachineInfo, $Paths, $Timeline, $PassiveBenchmark, $StagePriority, $SymptomCode)

    $avgCpu = $PassiveBenchmark.AverageCpuPercent
    $peakLocks = $PassiveBenchmark.PeakLockFileCount
    $dbUnavail = $PassiveBenchmark.DatabaseUnavailableSamples
    $netUnavail = $PassiveBenchmark.NetDirUnavailableSamples
    $smbTimeout = $PassiveBenchmark.SmbTimeoutSamples
    $severity = $PassiveBenchmark.SeverityScore

    $findings = @()
    $hypothesisSupport = @()
    $counterEvidence = @()
    $inconclusive = @()
    $discarded = @()
    $scores = @{ LOCAL = 0; SHARE = 0; LOCK = 0; SOFTWARE = 0 }

    if (-not $Paths.ExeAccessible) {
        $findings += 'Executável oficial do ECG não foi localizado no caminho padrão da ferramenta.'
        $scores.LOCAL += 4
        $hypothesisSupport += 'Executável oficial inacessível na estação durante a rodada.'
    }
    else {
        $discarded += 'Executável oficial localizado no caminho padrão.'
        $counterEvidence += 'Executável oficial acessível no caminho padrão.'
    }

    if (-not $Paths.DatabaseAccessible) {
        $findings += 'Banco do ECG inacessível no caminho efetivo da rodada.'
        $scores.SHARE += 5
        $hypothesisSupport += 'Banco inacessível no caminho efetivo durante a rodada.'
    }
    else {
        $discarded += 'Banco do ECG acessível no caminho efetivo da rodada.'
        $counterEvidence += 'Banco acessível no caminho efetivo nesta rodada.'
    }

    if (-not $Paths.NetDirAccessible) {
        $findings += 'NetDir inacessível no caminho efetivo da rodada.'
        $scores.SHARE += 5
        $hypothesisSupport += 'NetDir inacessível no caminho efetivo durante a rodada.'
    }
    else {
        $discarded += 'NetDir acessível no caminho efetivo da rodada.'
        $counterEvidence += 'NetDir acessível no caminho efetivo nesta rodada.'
    }

    $dbPathMatchesDesired = (Normalize-PathString $Paths.DatabasePath) -eq (Normalize-PathString $Paths.DesiredDbPath)
    if (-not $dbPathMatchesDesired) {
        $findings += 'A rodada não conseguiu operar com o caminho oficial do banco; foi necessário caminho alternativo.'
        $scores.LOCAL += 3
        $hypothesisSupport += 'Houve fallback de caminho para o banco, divergente do caminho oficial configurado.'
    }
    else {
        $discarded += 'Banco operando a partir do caminho oficial configurado nesta rodada.'
        $counterEvidence += 'Banco operando no caminho oficial configurado, sem fallback.'
    }

    $netDirMatchesDesired = (Normalize-PathString $Paths.NetDirPath) -eq (Normalize-PathString $Paths.DesiredNetDir)
    if (-not $netDirMatchesDesired) {
        $findings += 'NetDir efetivo divergente do caminho oficial configurado.'
        $scores.LOCAL += 2
        $hypothesisSupport += 'NetDir efetivo divergente do caminho oficial configurado.'
    }
    else {
        $discarded += 'NetDir operando no caminho oficial configurado nesta rodada.'
        $counterEvidence += 'NetDir operando no caminho oficial configurado.'
    }

    if ($dbUnavail -gt 0) {
        $findings += "Houve indisponibilidade do banco em $dbUnavail amostra(s) da rodada."
        $scores.SHARE += [math]::Min(4, $dbUnavail)
        $hypothesisSupport += "Banco instável em $dbUnavail amostra(s) da rodada."
    }
    else {
        $discarded += 'Sem indisponibilidade observada do banco durante a janela coletada.'
        $counterEvidence += 'Sem indisponibilidade de banco na janela observada.'
    }

    if ($netUnavail -gt 0) {
        $findings += "Houve indisponibilidade do NetDir em $netUnavail amostra(s) da rodada."
        $scores.SHARE += [math]::Min(4, $netUnavail)
        $hypothesisSupport += "NetDir instável em $netUnavail amostra(s) da rodada."
    }
    else {
        $discarded += 'Sem indisponibilidade observada do NetDir durante a janela coletada.'
        $counterEvidence += 'Sem indisponibilidade de NetDir na janela observada.'
    }

    if ($null -ne $peakLocks -and $peakLocks -ge 1) {
        $findings += "Arquivos de lock/controle foram observados no NetDir durante a janela (pico: $peakLocks)."
        $scores.LOCK += [math]::Min(5, $peakLocks + 1)
        $hypothesisSupport += "Atividade de lock/controle observada no NetDir (pico: $peakLocks)."
    }
    else {
        $discarded += 'Sem lock/controle relevante observado no NetDir durante a janela.'
        $counterEvidence += 'Sem lock/controle relevante no NetDir durante a janela observada.'
    }

    if ($null -ne $avgCpu) {
        if ($avgCpu -ge 70) {
            $findings += "CPU média da rodada em faixa elevada ($avgCpu%)."
            $scores.SOFTWARE += 3
            $hypothesisSupport += "CPU média elevada na rodada ($avgCpu%)."
        }
        elseif ($avgCpu -lt 55) {
            $discarded += "CPU média da rodada sem pressão sustentada relevante ($avgCpu%)."
            $counterEvidence += "CPU média sem pressão sustentada relevante ($avgCpu%)."
        }
        else {
            $inconclusive += 'CPU média ficou em faixa intermediária; o sinal isolado não fecha hipótese por si só.'
        }
    }

    if ($smbTimeout -gt 0) {
        $findings += 'Parte das consultas SMB excedeu timeout; leitura de compartilhamento deve ser interpretada com cautela.'
        $scores.SHARE += [math]::Min(3, $smbTimeout)
        $inconclusive += 'Consultas SMB com timeout reduzem a força de alguns descartes de compartilhamento.'
    }
    else {
        $discarded += 'Sem timeout observado nas consultas SMB executadas pela ferramenta.'
        $counterEvidence += 'Sem timeout observado nas consultas SMB executadas pela ferramenta.'
    }

    $primary = 'SHARE'
    $maxScore = -1
    foreach ($k in $scores.Keys) {
        if ($scores[$k] -gt $maxScore) { $maxScore = $scores[$k]; $primary = $k }
    }
    if ($maxScore -le 0) { $primary = 'OK' }

    $status = if ($maxScore -ge 8 -or (-not $Paths.ExeAccessible)) { 'CRÍTICO' } elseif ($maxScore -ge 4 -or ($null -ne $peakLocks -and $peakLocks -ge 1) -or ($null -ne $avgCpu -and $avgCpu -ge 65)) { 'LENTO' } elseif ($maxScore -eq 0 -and $Paths.ExeAccessible -and $Paths.DatabaseAccessible -and $Paths.NetDirAccessible) { 'NORMAL' } else { 'INCONCLUSIVO' }

    $confidence = 'Baixa'
    if ($status -eq 'NORMAL' -and $maxScore -eq 0) { $confidence = 'Média' }
    elseif ($maxScore -ge 8 -and $hypothesisSupport.Count -ge 2) { $confidence = 'Alta' }
    elseif ($maxScore -ge 4 -and $hypothesisSupport.Count -ge 1) { $confidence = 'Média' }

    $hypothesisMap = @{
        LOCAL = 'Configuração local'
        SHARE = 'Compartilhamento/acesso'
        LOCK = 'Contenção/lock'
        SOFTWARE = 'Software/arquivo'
        OK = 'Ambiente íntegro'
    }

    $primaryHypothesis = $hypothesisMap[$primary]
    $impactScope = if ($primary -eq 'SHARE' -or $primary -eq 'LOCK') { 'Sistema compartilhado' } else { 'Somente este computador' }
    $recommendedAction = switch ($primary) {
        'SHARE'   { 'Validar disponibilidade do caminho do banco/NetDir, latência do compartilhamento e permissões antes de atuar no software.' }
        'LOCAL'   { 'Conferir configuração local do ECG/BDE, mapeamentos e aderência aos caminhos oficiais da aplicação.' }
        'LOCK'    { 'Repetir a rodada durante o sintoma e revisar concorrência de acesso, locks e fluxo de gravação no NetDir.' }
        'SOFTWARE'{ 'Revisar saúde do software do ECG e comportamento local da estação, priorizando logs e estado do aplicativo.' }
        default   { 'Executar nova rodada durante o sintoma e cruzar com observação do operador.' }
    }
    $summaryPhrase = "A rodada indica condição $($status.ToLowerInvariant()) com hipótese principal em $($primaryHypothesis.ToLowerInvariant())."
    $probablePerception = if ($status -eq 'CRÍTICO') { 'Usuário tende a perceber falha evidente, demora anormal ou impossibilidade prática de continuar o fluxo do ECG.' } else { 'Usuário pode ter percebido oscilação anterior, mas a rodada atual não reuniu evidência forte de degradação ativa.' }

    $secondary = @()
    foreach ($k in $scores.Keys) {
        if ($k -ne $primary -and $scores[$k] -gt 0) {
            $secondary += [PSCustomObject]@{
                Name = $hypothesisMap[$k]
                Score = $scores[$k]
                MainReasons = @()
            }
        }
    }

    return [PSCustomObject]@{
        Status = $status
        StatusCode = $status
        Confidence = $confidence
        PrimaryHypothesis = $primaryHypothesis
        ImpactScope = $impactScope
        SummaryPhrase = $summaryPhrase
        ProbablePerception = $probablePerception
        RecommendedAction = $recommendedAction
        Findings = $findings
        HypothesisSupport = $hypothesisSupport
        HypothesisCounterpoints = $counterEvidence
        InconclusivePoints = $inconclusive
        WhatDidNotIndicateFailure = $discarded
        SecondaryHypotheses = $secondary
        Metrics = [PSCustomObject]@{
            SeverityScore = $severity
            PressureLabel = $PassiveBenchmark.PressureLabel
            SampleCount = $Timeline.SampleCount
            AverageCpuPercent = $avgCpu
            PeakCpuPercent = $PassiveBenchmark.PeakCpuPercent
            PeakLockFileCount = $peakLocks
            DatabaseUnavailableSamples = $dbUnavail
            NetDirUnavailableSamples = $netUnavail
            SmbTimeoutSamples = $smbTimeout
        }
    }
}

function Get-ChartDefinition {
    param($Timeline)
    $samples = @($Timeline.Samples)
    $labels = @($samples | ForEach-Object { $_.Timestamp })
    $cpuValues = @($samples | ForEach-Object { if ($null -ne $_.CpuPercent) { [double]$_.CpuPercent } else { $null } })
    $lockValues = @($samples | ForEach-Object { if ($null -ne $_.LockFileCount) { [double]$_.LockFileCount } else { 0 } })
    $lockStats = Get-ArrayStats -Values $lockValues
    $maxLock = if ($null -ne $lockStats.Maximum -and $lockStats.Maximum -gt 0) { $lockStats.Maximum } else { 1 }
    return [PSCustomObject]@{
        labels = $labels
        series = @(
            [PSCustomObject]@{ name = 'CPU %'; values = $cpuValues; max = 100; color = '#2563eb' },
            [PSCustomObject]@{ name = 'Locks'; values = $lockValues; max = $maxLock; color = '#dc2626' }
        )
    }
}

function Build-HtmlReport {
    param($Analysis, $MachineInfo, $Paths, $Timeline, $PassiveBenchmark, $StagePriority, $SymptomCode)
    $statusClass = switch ($Analysis.StatusCode) {
        'NORMAL' { 'normal' }
        'LENTO' { 'lento' }
        'CRÍTICO' { 'critico' }
        default { 'inconclusivo' }
    }

    $supportItems = if ($Analysis.HypothesisSupport.Count) { ($Analysis.HypothesisSupport | ForEach-Object { "<li>$([System.Net.WebUtility]::HtmlEncode($_))</li>" }) -join '' } else { '<li>Ainda sem evidência dominante suficiente.</li>' }
    $counterItems = if ($Analysis.HypothesisCounterpoints.Count) { ($Analysis.HypothesisCounterpoints | ForEach-Object { "<li>$([System.Net.WebUtility]::HtmlEncode($_))</li>" }) -join '' } else { '<li>Ainda sem contrapontos fortes.</li>' }
    $findingItems = if ($Analysis.Findings.Count) { ($Analysis.Findings | ForEach-Object { "<li>$([System.Net.WebUtility]::HtmlEncode($_))</li>" }) -join '' } else { '<li>Sem achado principal adicional.</li>' }
    $discardItems = if ($Analysis.WhatDidNotIndicateFailure.Count) { ($Analysis.WhatDidNotIndicateFailure | ForEach-Object { "<li>$([System.Net.WebUtility]::HtmlEncode($_))</li>" }) -join '' } else { '<li>Ainda sem descarte confiável.</li>' }
    $inconclusiveItems = if ($Analysis.InconclusivePoints.Count) { ($Analysis.InconclusivePoints | ForEach-Object { "<li>$([System.Net.WebUtility]::HtmlEncode($_))</li>" }) -join '' } else { '<li>Sem ponto inconclusivo adicional.</li>' }
    $secondaryRows = if ($Analysis.SecondaryHypotheses.Count) { ($Analysis.SecondaryHypotheses | ForEach-Object { "<tr><td>$([System.Net.WebUtility]::HtmlEncode($_.Name))</td><td>$($_.Score)</td><td>Sem evidência relevante</td></tr>" }) -join '' } else { '<tr><td colspan="3">Sem hipótese secundária relevante.</td></tr>' }
    $timelineRows = ($Timeline.Samples | ForEach-Object {
        "<tr><td>$($_.Timestamp)</td><td>$($_.CpuPercent)</td><td>$($_.LockFileCount)</td><td>$(if ($null -ne $_.SmbConnectionCount) { $_.SmbConnectionCount } else { 'N/A' })</td><td>$(if ($null -ne $_.SmbSessionCount) { $_.SmbSessionCount } else { 'N/A' })</td><td>$(if ($null -ne $_.RelevantOpenFileCount) { $_.RelevantOpenFileCount } else { 'N/A' })</td><td>$(if ($null -ne $_.RelevantNetDirOpenFileCount) { $_.RelevantNetDirOpenFileCount } else { 'N/A' })</td><td>$(if ($_.DatabaseAccessible) { 'Sim' } else { 'Não' })</td><td>$(if ($_.NetDirAccessible) { 'Sim' } else { 'Não' })</td><td>$(if ($_.SmbQueryTimedOut) { 'Sim' } else { 'Não' })</td></tr>"
    }) -join ''

    $chartDef = Get-ChartDefinition -Timeline $Timeline
    $chartJson = $chartDef | ConvertTo-Json -Depth 10 -Compress
    $summaryJson = [PSCustomObject]@{
        Status = $Analysis.Status
        Confidence = $Analysis.Confidence
        PrimaryHypothesis = $Analysis.PrimaryHypothesis
        ImpactScope = $Analysis.ImpactScope
        SummaryPhrase = $Analysis.SummaryPhrase
        RecommendedAction = $Analysis.RecommendedAction
        HypothesisSupport = $Analysis.HypothesisSupport
        InconclusivePoints = $Analysis.InconclusivePoints
    } | ConvertTo-Json -Depth 5

    return @"
<!DOCTYPE html>
<html lang="pt-BR">
<head><meta charset="UTF-8"><title>ECG Diagnostics Report</title>
<style>
body{font-family:Segoe UI,Arial,sans-serif;margin:0;background:#f3f6fb;color:#1f2937}
.wrapper{max-width:1220px;margin:0 auto;padding:24px}
.card,details{background:#fff;border-radius:14px;box-shadow:0 2px 8px rgba(15,23,42,0.08);margin-bottom:16px}
.card{padding:20px}
details{padding:16px 20px}
summary{cursor:pointer;font-weight:700}
h1,h2,h3{margin-top:0}
.badge{display:inline-block;padding:8px 14px;border-radius:999px;font-weight:700;font-size:13px}
.badge.normal{background:#dcfce7;color:#166534}
.badge.lento{background:#fef3c7;color:#92400e}
.badge.critico{background:#fee2e2;color:#991b1b}
.badge.inconclusivo{background:#e5e7eb;color:#374151}
.grid{display:grid;gap:12px;grid-template-columns:repeat(2,1fr)}
.kv{border:1px solid #e5e7eb;border-radius:12px;padding:10px 12px;background:#fafbfd}
.kv strong{display:block;font-size:12px;color:#6b7280}
.note{border-left:4px solid #2563eb;padding:10px 12px;background:#eff6ff;border-radius:8px}
.muted{color:#6b7280;font-size:12px}
table{width:100%;border-collapse:collapse;font-size:13px}
th,td{border:1px solid #e5e7eb;padding:8px 10px;text-align:left;vertical-align:top}
th{background:#f9fafb}
canvas{width:100%;height:320px;border:1px solid #e5e7eb;border-radius:10px;background:#fff}
.legend{display:flex;flex-wrap:wrap;gap:12px;margin-top:12px}
.legend-item{display:flex;align-items:center;gap:8px;font-size:12px}
.legend-color{width:12px;height:12px;border-radius:999px}
.pre-summary{white-space:pre-wrap;background:#0f172a;color:#e2e8f0;padding:14px;border-radius:10px}
@media (max-width:960px){.grid{grid-template-columns:1fr}}
</style>
</head>
<body>
<div class="wrapper">
<div class="card"><div class="badge $statusClass">$($Analysis.Status)</div><h1>ECG Diagnostics Core</h1><p>$($Analysis.SummaryPhrase)</p><div class="muted">Versão $script:ToolVersion</div>
<div class="grid">
<div class="kv"><strong>Máquina analisada</strong>$($MachineInfo.ComputerName) — $($MachineInfo.MachineType)</div>
<div class="kv"><strong>Data/hora da coleta</strong>$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')</div>
<div class="kv"><strong>Hipótese principal</strong>$($Analysis.PrimaryHypothesis)</div>
<div class="kv"><strong>Confiança</strong>$($Analysis.Confidence)</div>
<div class="kv"><strong>Tempo de observação</strong>$($Timeline.ObservationMinutes) minuto(s)</div>
<div class="kv"><strong>Executado por</strong>$($MachineInfo.ExecutedBy)</div>
</div></div>

<div class="card"><h2>Diagnóstico executivo</h2><p><strong>Leitura operacional:</strong> $($Analysis.ProbablePerception)</p><p><strong>Próxima ação:</strong> $($Analysis.RecommendedAction)</p><div class="note"><strong>Uso correto:</strong> a conclusão prioriza a melhor hipótese desta rodada com base nos sinais observados.</div></div>

<div class="grid"><div class="card"><h2>Evidências que sustentam a hipótese principal</h2><ul>$supportItems</ul></div>
<div class="card"><h2>O que enfraqueceu hipóteses rivais</h2><ul>$counterItems</ul></div></div>

<div class="grid"><div class="card"><h2>O que não indicou falha relevante</h2><ul>$discardItems</ul></div>
<div class="card"><h2>Pontos ainda inconclusivos</h2><ul>$inconclusiveItems</ul></div></div>

<div class="card"><h2>Hipóteses secundárias</h2><table><tr><th>Hipótese</th><th>Score</th><th>Principais razões</th></tr>$secondaryRows</table></div>

<details open><summary>Seção técnica</summary><div style="margin-top:16px;">
<div class="card"><h3>Achados principais</h3><ul>$findingItems</ul></div>
<div class="card"><h3>Índice observacional</h3><div class="grid"><div class="kv"><strong>Pressão</strong>$($PassiveBenchmark.PressureLabel)</div><div class="kv"><strong>Score severidade</strong>$($PassiveBenchmark.SeverityScore)/100</div><div class="kv"><strong>Amostras</strong>$($PassiveBenchmark.SampleCount)</div><div class="kv"><strong>CPU média</strong>$($PassiveBenchmark.AverageCpuPercent)%</div><div class="kv"><strong>CPU pico</strong>$($PassiveBenchmark.PeakCpuPercent)%</div><div class="kv"><strong>Pico locks</strong>$($PassiveBenchmark.PeakLockFileCount)</div><div class="kv"><strong>Banco indisponível</strong>$($PassiveBenchmark.DatabaseUnavailableSamples)</div><div class="kv"><strong>NetDir indisponível</strong>$($PassiveBenchmark.NetDirUnavailableSamples)</div><div class="kv"><strong>Timeout SMB</strong>$($PassiveBenchmark.SmbTimeoutSamples)</div></div></div>
<div class="card"><h3>Gráfico temporal</h3><canvas id="timelineChart" width="1100" height="320"></canvas><div id="timelineLegend" class="legend"></div><p class="muted">Séries normalizadas por escala própria.</p></div>
<div class="card"><h3>Contexto e paths</h3><table><tr><th>Campo</th><th>Valor</th></tr><tr><td>Tipo da máquina</td><td>$($MachineInfo.MachineType)</td></tr><tr><td>Executável oficial</td><td>$($Paths.ExePath) (acessível: $($Paths.ExeAccessible))</td></tr><tr><td>Banco efetivo</td><td>$($Paths.DatabasePath) ($($Paths.DatabasePathSource)) - acessível: $($Paths.DatabaseAccessible)</td></tr><tr><td>NetDir efetivo</td><td>$($Paths.NetDirPath) ($($Paths.NetDirSource)) - acessível: $($Paths.NetDirAccessible)</td></tr></table></div>
<div class="card"><h3>Timeline detalhada</h3><table><tr><th>Hora</th><th>CPU%</th><th>Locks</th><th>Conexões SMB</th><th>Sessões SMB</th><th>Open DB</th><th>Open NetDir</th><th>DB OK</th><th>NetDir OK</th><th>Timeout SMB</th></tr>$timelineRows</table></div>
<div class="card"><h3>Resumo estruturado</h3><div class="pre-summary">$([System.Net.WebUtility]::HtmlEncode($summaryJson))</div></div>
</div></details>
</div>
<script>
(function(){
var chartData = $chartJson || {};
chartData.labels = chartData.labels || [];
chartData.series = chartData.series || [];
chartData.series = chartData.series.map(function(s){return{name:s.name,values:s.values,max:s.max,color:s.color};});
if(!chartData.series.length)return;
var canvas=document.getElementById('timelineChart'),legend=document.getElementById('timelineLegend');
if(!canvas||!canvas.getContext)return;
var ctx=canvas.getContext('2d'),w=canvas.width,h=canvas.height,padding={left:56,right:16,top:16,bottom:42},pw=w-padding.left-padding.right,ph=h-padding.top-padding.bottom,points=chartData.labels.length;
function xPos(i){if(points<=1)return padding.left;return padding.left+pw*i/(points-1);}
function yPos(n){return padding.top+ph-ph*n;}
ctx.clearRect(0,0,w,h);ctx.fillStyle='#fff';ctx.fillRect(0,0,w,h);ctx.strokeStyle='#e5e7eb';ctx.lineWidth=1;
for(var i=0;i<=4;i++){var y=padding.top+ph*i/4;ctx.beginPath();ctx.moveTo(padding.left,y);ctx.lineTo(w-padding.right,y);ctx.stroke();}
ctx.beginPath();ctx.moveTo(padding.left,padding.top);ctx.lineTo(padding.left,h-padding.bottom);ctx.lineTo(w-padding.right,h-padding.bottom);ctx.strokeStyle='#94a3b8';ctx.stroke();
ctx.fillStyle='#475569';ctx.font='11px Segoe UI';ctx.fillText('Normalizado',padding.left,12);ctx.fillText('0',24,h-padding.bottom+4);ctx.fillText('1',24,padding.top+4);
chartData.series.forEach(function(s){
var max=Number(s.max)||(s.name==='CPU %'?100:1);
ctx.beginPath();var started=false;
for(var idx=0;idx<s.values.length;idx++){
var v=s.values[idx];if(v===null||v===undefined)continue;
var norm=Number(v)/max;if(norm<0)norm=0;if(norm>1)norm=1;
var x=xPos(idx),y=yPos(norm);
if(!started){ctx.moveTo(x,y);started=true;}else{ctx.lineTo(x,y);}
}
ctx.strokeStyle=s.color;ctx.lineWidth=2;ctx.stroke();
});
chartData.labels.forEach(function(l,i){if(i%3===0||i===chartData.labels.length-1){var x=xPos(i);ctx.save();ctx.translate(x,h-padding.bottom+14);ctx.rotate(-0.45);ctx.fillStyle='#475569';ctx.font='10px Segoe UI';ctx.fillText(l,0,0);ctx.restore();}});
chartData.series.forEach(function(s){
var leg=document.createElement('div');leg.className='legend-item';
var cb=document.createElement('span');cb.className='legend-color';cb.style.backgroundColor=s.color;
var txt=document.createElement('span');txt.textContent=s.name+' (máx='+s.max+')';
leg.appendChild(cb);leg.appendChild(txt);legend.appendChild(leg);
});
})();
</script>
</body>
</html>
"@
}

function Build-JsonReport {
    param($Analysis, $MachineInfo, $Paths, $Timeline, $PassiveBenchmark, $Profile, [string]$ModeName, [string[]]$AppliedChanges = @(), [string]$RollbackFile = '')
    $stationRole = Get-ProfileString -Profile $Profile -Name 'StationRole' -Default 'AUTO'
    $stationAlias = Get-ProfileString -Profile $Profile -Name 'StationAlias' -Default ''
    return [PSCustomObject]@{
        Metadata = [PSCustomObject]@{
            ToolName = $script:ToolName
            ToolVersion = $script:ToolVersion
            RunId = $script:RunId
            Mode = $ModeName
            GeneratedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            ComputerName = $MachineInfo.ComputerName
            MachineType = $MachineInfo.MachineType
            ExecutedBy = $MachineInfo.ExecutedBy
            StationRole = $stationRole
            StationAlias = $stationAlias
            CoreScriptPath = $script:ScriptPath
            ProfilePath = $ProfilePath
        }
        Context = [PSCustomObject]@{
            DesiredDbPath = $Paths.DesiredDbPath
            EffectiveDbPath = $Paths.DatabasePath
            DesiredNetDir = $Paths.DesiredNetDir
            EffectiveNetDir = $Paths.NetDirPath
            DesiredExePath = $Paths.DesiredExePath
            EffectiveExePath = $Paths.ExePath
            DatabaseAccessible = $Paths.DatabaseAccessible
            NetDirAccessible = $Paths.NetDirAccessible
            ExeAccessible = $Paths.ExeAccessible
            DatabasePathSource = $Paths.DatabasePathSource
            NetDirSource = $Paths.NetDirSource
        }
        PassiveBenchmark = $PassiveBenchmark
        Analysis = $Analysis
        Timeline = $Timeline
        AppliedChanges = @($AppliedChanges)
        RollbackFile = $RollbackFile
        Logs = @($script:LogLines)
    }
}

function Get-CompareSourceFiles {
    param([string]$RootPath)
    if (-not (Test-Path $RootPath)) { throw "OutDir não encontrado: $RootPath" }
    $files = Get-ChildItem -Path $RootPath -Recurse -Filter 'ECG_Report.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
    if ($files.Count -lt 2) { throw "Preciso de pelo menos 2 relatórios JSON em $RootPath" }
    return @($files[0].FullName, $files[1].FullName)
}

function Normalize-CompareValue {
    param([string]$Value)
    return Normalize-PathString $Value
}

function Build-CompareHtml {
    param($LeftData, $RightData, [string]$LeftPath, [string]$RightPath, $Rows, [string]$Status)
    $rowHtml = ($Rows | ForEach-Object {
        $css = if ($_.Match) { 'ok' } else { 'drift' }
        "<tr class='$css'><td>$([System.Net.WebUtility]::HtmlEncode($_.Field))</td><td>$([System.Net.WebUtility]::HtmlEncode([string]$_.Left))</td><td>$([System.Net.WebUtility]::HtmlEncode([string]$_.Right))</td><td>$([System.Net.WebUtility]::HtmlEncode($_.Result))</td></tr>"
    }) -join ''
    $statusCss = if ($Status -eq 'CONVERGENTE') { 'ok' } else { 'drift' }

    return @"
<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="UTF-8">
<title>ECG Compare Report</title>
<style>
body{font-family:Segoe UI,Arial,sans-serif;background:#f3f6fb;color:#1f2937;margin:0}
.wrapper{max-width:1100px;margin:0 auto;padding:24px}
.card{background:#fff;border-radius:14px;box-shadow:0 2px 8px rgba(15,23,42,.08);padding:20px;margin-bottom:16px}
.badge{display:inline-block;padding:8px 14px;border-radius:999px;font-weight:700;font-size:13px}
.badge.ok{background:#dcfce7;color:#166534}.badge.drift{background:#fee2e2;color:#991b1b}
table{width:100%;border-collapse:collapse;font-size:13px}th,td{border:1px solid #e5e7eb;padding:8px 10px;text-align:left;vertical-align:top}th{background:#f9fafb}tr.ok{background:#f0fdf4}tr.drift{background:#fef2f2}.muted{color:#6b7280;font-size:12px}
</style>
</head>
<body>
<div class="wrapper">
<div class="card">
<div class="badge $statusCss">$Status</div>
<h1>ECG Diagnostics Compare</h1>
<p>Comparação de convergência entre dois laudos JSON.</p>
<p class="muted"><strong>Esquerda:</strong> $([System.Net.WebUtility]::HtmlEncode($LeftPath))<br><strong>Direita:</strong> $([System.Net.WebUtility]::HtmlEncode($RightPath))</p>
</div>
<div class="card">
<h2>Campos críticos</h2>
<table>
<tr><th>Campo</th><th>Esquerda</th><th>Direita</th><th>Status</th></tr>
$rowHtml
</table>
</div>
</div>
</body>
</html>
"@
}

function Invoke-FixAutoMode {
    param([bool]$ApplyFixes)
    Log "Modo $Mode - Iniciado" 'STEP'

    $profile = Read-ProfileIni -Path $ProfilePath
    $effectiveOutDir = Resolve-EffectiveOutDir -Profile $profile
    $expectedDb = Normalize-PathString (Get-ProfileString -Profile $profile -Name 'ExpectedDbPath' -Default '\\192.168.1.57\Database')
    $expectedNetDir = Normalize-PathString (Get-ProfileString -Profile $profile -Name 'ExpectedNetDir' -Default (Join-Path $expectedDb 'NetDir'))
    $observeMinutes = [Math]::Max(1, (Get-ProfileInt -Profile $profile -Name 'MonitorMinutes' -Default 3))
    $sampleInterval = [Math]::Max(5, (Get-ProfileInt -Profile $profile -Name 'SampleIntervalSeconds' -Default 15))
    $setHwPath = Get-ProfileBool -Profile $profile -Name 'SetMachineHwPath' -Default $false

    if ($ApplyFixes -and -not (Test-IsAdmin)) {
        throw 'Modo Fix requer execução elevada (Administrador) para alterar HKLM/IDAPI32.CFG com segurança.'
    }

    $machineInfo = Get-KnownMachineInfo -ComputerName $script:HostName -Profile $profile
    $runRoot = Join-Path $effectiveOutDir $script:RunId
    $script:CurrentRunRoot = $runRoot
    New-Item -ItemType Directory -Path $runRoot -Force | Out-Null

    $appliedChanges = @()
    $rollbackFile = ''

    if ($ApplyFixes) {
        $rollbackFile = Join-Path $runRoot 'BDE_Rollback.reg'
        Export-BdeRollbackFile -Path $rollbackFile | Out-Null
        $appliedChanges += "Backup de rollback do registro gerado em $rollbackFile"

        $regPaths = @(
            'HKLM:\SOFTWARE\Borland\Database Engine\Settings\SYSTEM\INIT',
            'HKLM:\SOFTWARE\WOW6432Node\Borland\Database Engine\Settings\SYSTEM\INIT',
            'HKCU:\Software\Borland\Database Engine\Settings\SYSTEM\INIT'
        )

        foreach ($rp in $regPaths) {
            $current = Normalize-PathString (Get-RegistryValueSafe -Path $rp -Name 'NETDIR')
            if ($current -ne $expectedNetDir) {
                if (Set-RegistryValueSafe -Path $rp -Name 'NETDIR' -Value $expectedNetDir) {
                    $appliedChanges += "NETDIR ajustado em $rp para $expectedNetDir"
                }
                else {
                    throw "Falha ao ajustar NETDIR em $rp"
                }
            }
            else {
                $appliedChanges += "NETDIR já estava aderente em $rp"
            }
        }

        if ($setHwPath) {
            $hwChanges = @(Set-HwCaminhoDbSafe -Value $expectedDb)
            if ($hwChanges.Count -gt 0) { $appliedChanges += $hwChanges }
        }

        $idapiPaths = @(
            'C:\Program Files (x86)\Common Files\Borland Shared\BDE\IDAPI32.CFG',
            'C:\Program Files\Common Files\Borland Shared\BDE\IDAPI32.CFG'
        )

        foreach ($idapi in $idapiPaths) {
            if (-not (Test-Path $idapi)) { continue }
            $content = [System.IO.File]::ReadAllText($idapi, [System.Text.Encoding]::Default)
            $updated = $content

            if ($content -match '(?im)^\s*NET\s+DIR\s*=\s*(.*)$') {
                $old = Normalize-PathString $matches[1].Trim()
                if ($old -ne $expectedNetDir) {
                    $updated = [regex]::Replace($content, '(?im)^\s*NET\s+DIR\s*=.*$', "NET DIR = $expectedNetDir")
                }
            }
            elseif ($content -match '(?im)^\s*NETDIR\s*=\s*(.*)$') {
                $old = Normalize-PathString $matches[1].Trim()
                if ($old -ne $expectedNetDir) {
                    $updated = [regex]::Replace($content, '(?im)^\s*NETDIR\s*=.*$', "NETDIR = $expectedNetDir")
                }
            }
            else {
                $updated = $content + [Environment]::NewLine + "NET DIR = $expectedNetDir" + [Environment]::NewLine
            }

            if ($updated -ne $content) {
                Copy-Item -Path $idapi -Destination "$idapi.bak" -Force
                [System.IO.File]::WriteAllText($idapi, $updated, [System.Text.Encoding]::Default)
                $appliedChanges += "IDAPI32.CFG corrigido (backup em $idapi.bak)"
            }
            else {
                $appliedChanges += "IDAPI32.CFG já aderente em $idapi"
            }
        }
    }

    $paths = Resolve-EcgPaths -Profile $profile
    $timeline = Collect-Timeline -MachineType $machineInfo.MachineType -Paths $paths -Minutes $observeMinutes -IntervalSeconds $sampleInterval
    $benchmark = Build-PassiveBenchmark -Timeline $timeline -StagePriority 'ABRIR_EXAME' -SymptomCode 'LENTIDAO_TRAVAMENTO'
    $analysis = Build-AnalysisModel -MachineInfo $machineInfo -Paths $paths -Timeline $timeline -PassiveBenchmark $benchmark -StagePriority 'ABRIR_EXAME' -SymptomCode 'LENTIDAO_TRAVAMENTO'

    $html = Build-HtmlReport -Analysis $analysis -MachineInfo $machineInfo -Paths $paths -Timeline $timeline -PassiveBenchmark $benchmark -StagePriority 'ABRIR_EXAME' -SymptomCode 'LENTIDAO_TRAVAMENTO'
    $modeLabel = if ($ApplyFixes) { 'Fix' } else { 'Auto' }
    $jsonData = Build-JsonReport -Analysis $analysis -MachineInfo $machineInfo -Paths $paths -Timeline $timeline -PassiveBenchmark $benchmark -Profile $profile -ModeName $modeLabel -AppliedChanges $appliedChanges -RollbackFile $rollbackFile

    $htmlPath = Join-Path $runRoot 'ECG_Report.html'
    $jsonPath = Join-Path $runRoot 'ECG_Report.json'
    Write-Utf8File -Path $htmlPath -Text $html
    Write-Utf8File -Path $jsonPath -Text ($jsonData | ConvertTo-Json -Depth 10)

    if ($OpenReport) { Start-Process $htmlPath }
    Log "Relatório HTML salvo em $htmlPath" 'STEP'
    Log "Relatório JSON salvo em $jsonPath" 'STEP'
}

function Invoke-CompareMode {
    $profile = Read-ProfileIni -Path $ProfilePath
    $effectiveOutDir = Resolve-EffectiveOutDir -Profile $profile
    $script:CurrentRunRoot = $effectiveOutDir

    $left = ''
    $right = ''

    if (-not [string]::IsNullOrWhiteSpace($CompareLeftReport) -and -not [string]::IsNullOrWhiteSpace($CompareRightReport)) {
        $left = $CompareLeftReport
        $right = $CompareRightReport
    }
    else {
        $pair = Get-CompareSourceFiles -RootPath $effectiveOutDir
        $left = $pair[0]
        $right = $pair[1]
    }

    if (-not (Test-Path $left)) { throw "Relatório esquerdo não encontrado: $left" }
    if (-not (Test-Path $right)) { throw "Relatório direito não encontrado: $right" }

    Log "Comparando $left com $right" 'STEP'
    $leftData = Get-Content -Path $left -Raw | ConvertFrom-Json
    $rightData = Get-Content -Path $right -Raw | ConvertFrom-Json

    $rows = @(
        [PSCustomObject]@{ Field = 'DesiredDbPath'; Left = $leftData.Context.DesiredDbPath; Right = $rightData.Context.DesiredDbPath },
        [PSCustomObject]@{ Field = 'EffectiveDbPath'; Left = $leftData.Context.EffectiveDbPath; Right = $rightData.Context.EffectiveDbPath },
        [PSCustomObject]@{ Field = 'DesiredNetDir'; Left = $leftData.Context.DesiredNetDir; Right = $rightData.Context.DesiredNetDir },
        [PSCustomObject]@{ Field = 'EffectiveNetDir'; Left = $leftData.Context.EffectiveNetDir; Right = $rightData.Context.EffectiveNetDir }
    ) | ForEach-Object {
        $leftNorm = Normalize-CompareValue -Value ([string]$_.Left)
        $rightNorm = Normalize-CompareValue -Value ([string]$_.Right)
        $match = ($leftNorm -eq $rightNorm)
        $resultLabel = if ($match) { 'OK' } else { 'DRIFT' }
        [PSCustomObject]@{ Field = $_.Field; Left = $_.Left; Right = $_.Right; Match = $match; Result = $resultLabel }
    }

    $status = if (@($rows | Where-Object { -not $_.Match }).Count -eq 0) { 'CONVERGENTE' } else { 'DRIFT_CRITICO' }
    $html = Build-CompareHtml -LeftData $leftData -RightData $rightData -LeftPath $left -RightPath $right -Rows $rows -Status $status
    $outHtml = Join-Path $effectiveOutDir ("Compare_{0}.html" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Write-Utf8File -Path $outHtml -Text $html

    if ($OpenReport) { Start-Process $outHtml }
    Log "Comparação concluída: $status" 'STEP'
    Log "Relatório de comparação salvo em $outHtml" 'STEP'
}

function Invoke-RollbackMode {
    if (-not $RollbackFile) { throw 'Parâmetro -RollbackFile obrigatório' }
    if (-not (Test-Path $RollbackFile)) { throw "Arquivo $RollbackFile não encontrado" }
    if (-not (Test-IsAdmin)) { throw 'Rollback requer privilégios administrativos' }
    $script:CurrentRunRoot = Split-Path -Parent $RollbackFile
    $process = Start-Process -FilePath 'reg.exe' -ArgumentList @('import', $RollbackFile) -Wait -NoNewWindow -PassThru
    if ($process.ExitCode -ne 0) { throw "reg import retornou código $($process.ExitCode)" }
    Log "Rollback executado a partir de $RollbackFile" 'STEP'
}

function Invoke-MonitorMode {
    Log 'Modo Monitor - Coleta prolongada (leitura apenas)' 'STEP'
    $profile = Read-ProfileIni -Path $ProfilePath
    $effectiveOutDir = Resolve-EffectiveOutDir -Profile $profile
    $monitorMinutes = [Math]::Max(1, (Get-ProfileInt -Profile $profile -Name 'MonitorMinutes' -Default 10))
    $sampleInterval = [Math]::Max(5, (Get-ProfileInt -Profile $profile -Name 'SampleIntervalSeconds' -Default 20))

    $runRoot = Join-Path $effectiveOutDir $script:RunId
    $script:CurrentRunRoot = $runRoot
    New-Item -ItemType Directory -Path $runRoot -Force | Out-Null

    $paths = Resolve-EcgPaths -Profile $profile
    $machineInfo = Get-KnownMachineInfo -ComputerName $script:HostName -Profile $profile
    $timeline = Collect-Timeline -MachineType $machineInfo.MachineType -Paths $paths -Minutes $monitorMinutes -IntervalSeconds $sampleInterval
    $benchmark = Build-PassiveBenchmark -Timeline $timeline -StagePriority 'ABRIR_EXAME' -SymptomCode 'LENTIDAO_TRAVAMENTO'
    $analysis = Build-AnalysisModel -MachineInfo $machineInfo -Paths $paths -Timeline $timeline -PassiveBenchmark $benchmark -StagePriority 'ABRIR_EXAME' -SymptomCode 'LENTIDAO_TRAVAMENTO'

    $html = Build-HtmlReport -Analysis $analysis -MachineInfo $machineInfo -Paths $paths -Timeline $timeline -PassiveBenchmark $benchmark -StagePriority 'ABRIR_EXAME' -SymptomCode 'LENTIDAO_TRAVAMENTO'
    $jsonData = Build-JsonReport -Analysis $analysis -MachineInfo $machineInfo -Paths $paths -Timeline $timeline -PassiveBenchmark $benchmark -Profile $profile -ModeName 'Monitor'

    $htmlPath = Join-Path $runRoot 'ECG_Report.html'
    $jsonPath = Join-Path $runRoot 'ECG_Report.json'
    Write-Utf8File -Path $htmlPath -Text $html
    Write-Utf8File -Path $jsonPath -Text ($jsonData | ConvertTo-Json -Depth 10)

    if ($OpenReport) { Start-Process $htmlPath }
    Log "Relatório de monitoramento salvo em $htmlPath" 'STEP'
    Log "Relatório JSON de monitoramento salvo em $jsonPath" 'STEP'
}

function Invoke-CollectStaticMode {
    Log 'Coletando informações estáticas' 'STEP'
    $profile = Read-ProfileIni -Path $ProfilePath
    $effectiveOutDir = Resolve-EffectiveOutDir -Profile $profile
    $outDir = Join-Path $effectiveOutDir 'static'
    $script:CurrentRunRoot = $outDir
    if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $hostName = $env:COMPUTERNAME
    $user = try { [Security.Principal.WindowsIdentity]::GetCurrent().Name } catch { $env:USERNAME }
    $shares = Get-LocalShares
    $netConns = Get-NetworkConnections
    $envVars = Get-ChildItem Env: | Sort-Object Name | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Value = $_.Value } }
    $regValues = [PSCustomObject]@{
        HKLM = Get-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Borland\Database Engine\Settings\SYSTEM\INIT' -Name 'NETDIR'
        HKLM_WOW6432 = Get-RegistryValueSafe -Path 'HKLM:\SOFTWARE\WOW6432Node\Borland\Database Engine\Settings\SYSTEM\INIT' -Name 'NETDIR'
        HKCU = Get-RegistryValueSafe -Path 'HKCU:\Software\Borland\Database Engine\Settings\SYSTEM\INIT' -Name 'NETDIR'
    }

    $summary = [PSCustomObject]@{
        Timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        Host = $hostName
        User = $user
        IsAdmin = (Test-IsAdmin)
        ProfilePath = $ProfilePath
        CoreScriptPath = $script:ScriptPath
        ExpectedDbPath = Get-ProfileString -Profile $profile -Name 'ExpectedDbPath' -Default '\\192.168.1.57\Database'
        ExpectedNetDir = Get-ProfileString -Profile $profile -Name 'ExpectedNetDir' -Default '\\192.168.1.57\Database\NetDir'
        HW_CAMINHO_DB_Process = $env:HW_CAMINHO_DB
        NETDIR_Registry = $regValues
        Shares = $shares
        NetworkConnections = $netConns
        EnvironmentVariables = $envVars
    }

    $jsonFile = Join-Path $outDir ("ECG_State_{0}_{1}.json" -f $hostName, $stamp)
    Write-Utf8File -Path $jsonFile -Text ($summary | ConvertTo-Json -Depth 8)
    Log "Coleta estática concluída: $jsonFile" 'STEP'
}

try {
    switch ($Mode) {
        'Fix'           { Invoke-FixAutoMode -ApplyFixes $true }
        'Auto'          { Invoke-FixAutoMode -ApplyFixes $false }
        'Compare'       { Invoke-CompareMode }
        'Rollback'      { Invoke-RollbackMode }
        'Monitor'       { Invoke-MonitorMode }
        'CollectStatic' { Invoke-CollectStaticMode }
        default         { throw "Modo inválido: $Mode" }
    }
    exit 0
}
catch {
    Log "ERRO FATAL: $($_.Exception.Message)" 'ERROR'
    try {
        if (-not [string]::IsNullOrWhiteSpace($script:CurrentRunRoot)) {
            if (-not (Test-Path $script:CurrentRunRoot)) { New-Item -ItemType Directory -Path $script:CurrentRunRoot -Force | Out-Null }
            $fatalPath = Join-Path $script:CurrentRunRoot 'ECG_Fatal_Error.log'
            $fatalText = @(
                "ToolVersion=$($script:ToolVersion)"
                "CoreScriptPath=$($script:ScriptPath)"
                "ProfilePath=$ProfilePath"
                "RunId=$($script:RunId)"
                ($script:LogLines -join [Environment]::NewLine)
            ) -join [Environment]::NewLine
            Write-Utf8File -Path $fatalPath -Text $fatalText
        }
    }
    catch {}
    exit 1
}
