# TheKit - Portable Windows Diagnostic & Repair Toolkit
# Copyright (C) 2026 Cabrel (github.com/cabreltech/TheKit)
# Licensed under the GNU General Public License v3.0 (see LICENSE)
#Requires -Version 5.1
<#
.SYNOPSIS
    TheKit v2.0 - Portable Windows Diagnostic & Repair Toolkit
.DESCRIPTION
    Zero-install Windows diagnostics, crash/SMART forensics, network repair,
    startup/bloatware control, driver backup, Android ADB/Fastboot toolbox,
    and standalone dark-mode HTML health reports.
#>

$ErrorActionPreference = 'SilentlyContinue'
$ToolkitRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$UsbRoot     = Split-Path -Parent $ToolkitRoot
$BinRoot     = Join-Path $ToolkitRoot 'Bin'
$ReportsDir    = Join-Path $ToolkitRoot 'Reports'
$BackupsDir    = Join-Path $ToolkitRoot 'Backups'
$QuarantineDir = Join-Path $ToolkitRoot 'Quarantine'
foreach ($d in @($ReportsDir, $BackupsDir, $QuarantineDir)) {
    New-Item -ItemType Directory -Path $d -Force | Out-Null
}

# Prepend bundled portable tools (adb, fastboot, aria2c, 7z) to PATH
$env:PATH = "$BinRoot\platform-tools;$BinRoot\aria2;$BinRoot\7zip;$env:PATH"

$IsAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$ToolkitVersion = '2.1'

# Fast C# directory size scanner (skips junctions/reparse points to avoid loops)
if (-not ([System.Management.Automation.PSTypeName]'ToolkitDiskScan').Type) {
    Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Collections.Generic;
public class ToolkitFileHit {
    public string FullPath;
    public long SizeBytes;
}
public class ToolkitDiskScan {
    public static long GetDirSize(string path) {
        long total = 0;
        var stack = new Stack<string>();
        stack.Push(path);
        while (stack.Count > 0) {
            string cur = stack.Pop();
            try {
                var di = new DirectoryInfo(cur);
                if ((di.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                foreach (var fi in di.EnumerateFiles()) { try { total += fi.Length; } catch {} }
                foreach (var sub in di.EnumerateDirectories()) {
                    try { if ((sub.Attributes & FileAttributes.ReparsePoint) == 0) stack.Push(sub.FullName); } catch {}
                }
            } catch {}
        }
        return total;
    }

    public static List<ToolkitFileHit> FindLargeFiles(string root, long minBytes, int maxResults) {
        var hits = new List<ToolkitFileHit>();
        var stack = new Stack<string>();
        stack.Push(root);
        while (stack.Count > 0) {
            string cur = stack.Pop();
            try {
                var di = new DirectoryInfo(cur);
                if ((di.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                string upper = cur.ToUpperInvariant();
                if (upper.StartsWith(@"C:\WINDOWS") || upper.Contains(@"\$RECYCLE.BIN") || upper.Contains(@"\SYSTEM VOLUME INFORMATION")) continue;
                foreach (var fi in di.EnumerateFiles()) {
                    try {
                        if (fi.Length >= minBytes) {
                            string fn = fi.Name.ToUpperInvariant();
                            if (fn == "PAGEFILE.SYS" || fn == "HIBERFIL.SYS" || fn == "SWAPFILE.SYS") continue;
                            hits.Add(new ToolkitFileHit { FullPath = fi.FullName, SizeBytes = fi.Length });
                        }
                    } catch {}
                }
                foreach (var sub in di.EnumerateDirectories()) {
                    try {
                        if ((sub.Attributes & FileAttributes.ReparsePoint) == 0) stack.Push(sub.FullName);
                    } catch {}
                }
            } catch {}
        }
        hits.Sort((a, b) => b.SizeBytes.CompareTo(a.SizeBytes));
        if (hits.Count > maxResults) hits.RemoveRange(maxResults, hits.Count - maxResults);
        return hits;
    }
}
"@
}

function Pause-Key {
    Write-Host "`n[Enter] back" -ForegroundColor DarkGray
    [void](Read-Host)
}

function Write-Section([string]$Title) {
    Write-Host "`n  $Title" -ForegroundColor Cyan
    Write-Host ("  " + ("-" * 60)) -ForegroundColor DarkGray
}

function Require-Admin([string]$FeatureName) {
    if (-not $IsAdmin) {
        Write-Host "`n  Needs Admin for $FeatureName. Press [A] on the main menu." -ForegroundColor Yellow
        Pause-Key
        return $false
    }
    return $true
}

function Html-Escape([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function Format-Bytes([long]$Bytes) {
    if ($Bytes -ge 1GB) { return ("{0:N2} GB" -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ("{0:N1} MB" -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ("{0:N0} KB" -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function Get-AllBrowserCacheDirs {
    $dirs = @()
    $chromiumRoots = @(
        "$env:LOCALAPPDATA\Google\Chrome\User Data",
        "$env:LOCALAPPDATA\Microsoft\Edge\User Data",
        "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data"
    )
    foreach ($root in $chromiumRoots) {
        if (-not (Test-Path $root)) { continue }
        $profiles = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' }
        foreach ($prof in $profiles) {
            foreach ($sub in @('Cache\Cache_Data', 'Code Cache', 'GPUCache')) {
                $p = Join-Path $prof.FullName $sub
                if (Test-Path $p) { $dirs += $p }
            }
        }
    }
    Get-ChildItem "$env:LOCALAPPDATA\Mozilla\Firefox\Profiles" -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $p = Join-Path $_.FullName 'cache2'
        if (Test-Path $p) { $dirs += $p }
    }
    return $dirs
}

function Measure-DirsBytes([string[]]$Paths) {
    [long]$sum = 0
    foreach ($p in $Paths) {
        if ($p -and (Test-Path -LiteralPath $p)) {
            $sum += [ToolkitDiskScan]::GetDirSize($p)
        }
    }
    return $sum
}

# ==============================================================================
# DATA COLLECTOR (shared by Live Dashboard & HTML Report)
# ==============================================================================
function Collect-SystemSnapshot {
    $os   = Get-CimInstance Win32_OperatingSystem
    $cs   = Get-CimInstance Win32_ComputerSystem
    $bios = Get-CimInstance Win32_BIOS
    $cpu  = Get-CimInstance Win32_Processor | Select-Object -First 1
    $gpus = @(Get-CimInstance Win32_VideoController)
    $up   = (Get-Date) - $os.LastBootUpTime

    $totRAM  = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $freeRAM = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $usedRAM = [math]::Round($totRAM - $freeRAM, 2)
    $ramPct  = if ($totRAM -gt 0) { [math]::Round(($usedRAM / $totRAM) * 100, 1) } else { 0 }

    # OEM Product Key (BIOS ACPI table) & Activation
    $oemKey = (Get-CimInstance -Query 'SELECT OA3xOriginalProductKey FROM SoftwareLicensingService' -ErrorAction SilentlyContinue).OA3xOriginalProductKey
    if (-not $oemKey) { $oemKey = 'Not embedded in BIOS / Retail or Digital' }
    $lic = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" | Select-Object -First 1
    $licStatus = switch ($lic.LicenseStatus) {
        1 { 'Licensed (Activated)' }
        2 { 'OOB Grace' }
        5 { 'Notification (Unlicensed)' }
        default { 'Unknown' }
    }

    # Battery wear
    $batInfo = 'Desktop / No battery'
    $batHealthPct = $null
    $bat = Get-CimInstance Win32_Battery | Select-Object -First 1
    if ($bat) {
        $tmpXml = Join-Path $env:TEMP 'toolkit_bat.xml'
        powercfg /batteryreport /xml /output "$tmpXml" 2>$null | Out-Null
        if (Test-Path $tmpXml) {
            [xml]$xml = Get-Content $tmpXml
            $b = $xml.BatteryReport.Batteries.Battery | Select-Object -First 1
            if ($b -and [double]$b.DesignCapacity -gt 0) {
                $batHealthPct = [math]::Round(([double]$b.FullChargeCapacity / [double]$b.DesignCapacity) * 100, 1)
                $batInfo = "$($bat.EstimatedChargeRemaining)% charge | Health: ${batHealthPct}% ($($b.FullChargeCapacity) / $($b.DesignCapacity) mWh) | Cycles: $($b.CycleCount)"
            }
            Remove-Item $tmpXml -Force -ErrorAction SilentlyContinue
        } else {
            $batInfo = "$($bat.EstimatedChargeRemaining)% ($($bat.Status))"
        }
    }

    # Physical Disks + SMART Reliability Counters
    $disks = @()
    foreach ($d in (Get-PhysicalDisk)) {
        $rel = $d | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
        $disks += [PSCustomObject]@{
            Id          = $d.DeviceId
            Name        = $d.FriendlyName
            Media       = $d.MediaType
            Bus         = $d.BusType
            SizeGB      = [math]::Round($d.Size / 1GB, 1)
            Health      = $d.HealthStatus
            Status      = $d.OperationalStatus
            TempC       = if ($rel -and $rel.Temperature) { "$($rel.Temperature) C" } else { 'N/A' }
            WearPct     = if ($rel -and $null -ne $rel.Wear) { "$($rel.Wear)%" } else { 'N/A' }
            ReadErrs    = if ($rel -and $null -ne $rel.ReadErrorsTotal) { $rel.ReadErrorsTotal } else { 'N/A' }
            PowerOnHrs  = if ($rel -and $rel.PowerOnHours) { $rel.PowerOnHours } else { 'N/A' }
        }
    }

    # Logical Drives
    $drives = @()
    foreach ($drv in (Get-PSDrive -PSProvider FileSystem | Where-Object { $null -ne $_.Used -and ($_.Used + $_.Free) -gt 0 })) {
        $tot  = [math]::Round(($drv.Used + $drv.Free) / 1GB, 2)
        $free = [math]::Round($drv.Free / 1GB, 2)
        $pct  = [math]::Round(($drv.Used / ($drv.Used + $drv.Free)) * 100, 1)
        $drives += [PSCustomObject]@{ Drive = "$($drv.Name):\"; FreeGB = $free; TotalGB = $tot; UsedPct = $pct }
    }

    # Device Manager Issues
    $badDevs = @(Get-PnpDevice -PresentOnly | Where-Object { $_.Status -ne 'OK' } | Select-Object Status, Class, FriendlyName)

    # Defender & BitLocker
    $mp = Get-MpComputerStatus
    $secInfo = if ($mp) {
        "Defender AV: $($mp.AntivirusEnabled) | Real-Time: $($mp.RealTimeProtectionEnabled) | Sigs: $($mp.AntivirusSignatureLastUpdated)"
    } else { 'Windows Defender status unavailable' }

    $bitlocker = 'Unknown (requires Admin)'
    if ($IsAdmin) {
        $bl = Get-BitLockerVolume -MountPoint 'C:' -ErrorAction SilentlyContinue
        if ($bl) { $bitlocker = "$($bl.ProtectionStatus) ($($bl.VolumeStatus), $($bl.EncryptionPercentage)%)" }
        else { $bitlocker = 'Not enabled / Unavailable' }
    }

    # Recent Critical Crashes (14 days)
    $since = (Get-Date).AddDays(-14)
    $crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = @(41, 1001, 6008); StartTime = $since } -MaxEvents 15 -ErrorAction SilentlyContinue |
        Select-Object TimeCreated, Id, ProviderName, @{N='Summary';E={ ($_.Message -split "`r?`n")[0] }})
    $diskErrs = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = @(7, 11, 51, 55, 153, 154); StartTime = $since } -MaxEvents 15 -ErrorAction SilentlyContinue |
        Select-Object TimeCreated, Id, ProviderName, @{N='Summary';E={ ($_.Message -split "`r?`n")[0] }})
    $minidumps = @(Get-ChildItem 'C:\Windows\Minidump\*.dmp' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 10 Name, LastWriteTime, @{N='KB';E={[math]::Round($_.Length/1KB,1)}})

    return [PSCustomObject]@{
        Timestamp    = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        Hostname     = $env:COMPUTERNAME
        User         = $env:USERNAME
        Model        = "$($cs.Manufacturer) $($cs.Model)"
        Serial       = $bios.SerialNumber
        BiosVersion  = "$($bios.SMBIOSBIOSVersion) ($($bios.ReleaseDate.ToString('yyyy-MM-dd')))"
        OS           = "$($os.Caption) (Build $($os.BuildNumber))"
        Uptime       = "$($up.Days)d $($up.Hours)h $($up.Minutes)m"
        CPU          = "$($cpu.Name) ($($cpu.NumberOfCores)C/$($cpu.NumberOfLogicalProcessors)T, Load: $($cpu.LoadPercentage)%)"
        GPUs         = $gpus
        RAM          = "$usedRAM / $totRAM GB ($ramPct% used, $freeRAM GB free)"
        RamPct       = $ramPct
        Battery      = $batInfo
        BatHealthPct = $batHealthPct
        OemKey       = $oemKey
        License      = $licStatus
        BitLocker    = $bitlocker
        Security     = $secInfo
        Disks        = $disks
        Drives       = $drives
        BadDevices   = $badDevs
        Crashes      = $crashes
        DiskErrors   = $diskErrs
        Minidumps    = $minidumps
    }
}

# ==============================================================================
# [1] DEEP PC HEALTH, SMART & HARDWARE DASHBOARD
# ==============================================================================
function Run-HealthCheck {
    Clear-Host
    Write-Host "Collecting hardware, SMART, battery, license & security telemetry..." -ForegroundColor Cyan
    $s = Collect-SystemSnapshot

    Write-Section "SYSTEM OVERVIEW ($($s.Hostname))"
    Write-Host "  Model     : $($s.Model)"
    Write-Host "  Serial    : $($s.Serial)  |  BIOS: $($s.BiosVersion)"
    Write-Host "  OS        : $($s.OS)  |  Uptime: $($s.Uptime)"
    Write-Host "  License   : $($s.License)"
    Write-Host "  OEM Key   : $($s.OemKey)"
    Write-Host "  CPU       : $($s.CPU)"
    foreach ($g in $s.GPUs) {
        Write-Host "  GPU       : $($g.Name) (Driver: $($g.DriverVersion), $($g.CurrentHorizontalResolution)x$($g.CurrentVerticalResolution))"
    }
    $ramCol = if ($s.RamPct -ge 85) { 'Red' } elseif ($s.RamPct -ge 70) { 'Yellow' } else { 'Green' }
    Write-Host "  RAM       : $($s.RAM)" -ForegroundColor $ramCol
    $batCol = if ($null -ne $s.BatHealthPct -and $s.BatHealthPct -lt 50) { 'Red' } elseif ($null -ne $s.BatHealthPct -and $s.BatHealthPct -lt 75) { 'Yellow' } else { 'Green' }
    Write-Host "  Battery   : $($s.Battery)" -ForegroundColor $batCol
    Write-Host "  BitLocker : $($s.BitLocker)"
    Write-Host "  Security  : $($s.Security)"

    Write-Section "PHYSICAL DISKS & SMART TELEMETRY"
    $s.Disks | Format-Table Id, Name, Media, Bus, SizeGB, Health, TempC, WearPct, ReadErrs, PowerOnHrs -AutoSize

    Write-Section "LOGICAL DRIVES"
    $s.Drives | Format-Table Drive, FreeGB, TotalGB, UsedPct -AutoSize

    Write-Section "DEVICE MANAGER WARNINGS"
    if ($s.BadDevices.Count -gt 0) {
        $s.BadDevices | Format-Table -AutoSize
    } else {
        Write-Host "  All present hardware devices report OK." -ForegroundColor Green
    }

    Write-Section "RECENT CRASH / DISK ERROR SUMMARY (14 DAYS)"
    Write-Host ("  Unexpected Shutdowns / BSOD Events : {0}" -f $s.Crashes.Count) -ForegroundColor $(if ($s.Crashes.Count -gt 0) { 'Yellow' } else { 'Green' })
    Write-Host ("  Minidump Files (C:\Windows\Minidump): {0}" -f $s.Minidumps.Count) -ForegroundColor $(if ($s.Minidumps.Count -gt 0) { 'Yellow' } else { 'Green' })
    Write-Host ("  Disk / Storage I/O Error Events    : {0}" -f $s.DiskErrors.Count) -ForegroundColor $(if ($s.DiskErrors.Count -gt 0) { 'Red' } else { 'Green' })

    Pause-Key
}

# ==============================================================================
# [2] BSOD, CRASH & DISK ERROR FORENSICS
# ==============================================================================
function Run-CrashForensics {
    Clear-Host
    Write-Section "BSOD, CRASH & DISK ERROR FORENSICS (LAST 14 DAYS)"
    $since = (Get-Date).AddDays(-14)

    Write-Host "`n--- Minidump Files (C:\Windows\Minidump) ---" -ForegroundColor Yellow
    $dumps = Get-ChildItem 'C:\Windows\Minidump\*.dmp' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
    if ($dumps) {
        $dumps | Select-Object Name, LastWriteTime, @{N='SizeKB';E={[math]::Round($_.Length/1KB,1)}} | Format-Table -AutoSize
    } else {
        Write-Host "  No BSOD minidump files found." -ForegroundColor Green
    }

    Write-Host "`n--- Kernel-Power (41), BugCheck (1001) & Unexpected Shutdowns (6008) ---" -ForegroundColor Yellow
    $sysEvents = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = @(41, 1001, 6008); StartTime = $since } -MaxEvents 15 -ErrorAction SilentlyContinue
    if ($sysEvents) {
        $sysEvents | Select-Object TimeCreated, Id, ProviderName, @{N='Message';E={ ($_.Message -split "`r?`n")[0] }} | Format-Table -AutoSize -Wrap
    } else {
        Write-Host "  No critical crash/shutdown events in the last 14 days." -ForegroundColor Green
    }

    Write-Host "`n--- Disk / Controller / NTFS Errors (IDs 7, 11, 51, 55, 153, 154) ---" -ForegroundColor Yellow
    $diskEvents = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = @(7, 11, 51, 55, 153, 154); StartTime = $since } -MaxEvents 15 -ErrorAction SilentlyContinue
    if ($diskEvents) {
        $diskEvents | Select-Object TimeCreated, Id, ProviderName, @{N='Message';E={ ($_.Message -split "`r?`n")[0] }} | Format-Table -AutoSize -Wrap
    } else {
        Write-Host "  No disk/controller I/O errors in the last 14 days." -ForegroundColor Green
    }

    Write-Host "`n--- Recent Application Crashes (Event ID 1000) ---" -ForegroundColor Yellow
    $appEvents = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $since } -MaxEvents 10 -ErrorAction SilentlyContinue
    if ($appEvents) {
        $appEvents | Select-Object TimeCreated, @{N='FaultingApp';E={ if ($_.Message -match 'Faulting application name:\s*([^,\r\n]+)') { $matches[1] } else { ($_.Message -split "`r?`n")[0] } }} | Format-Table -AutoSize
    } else {
        Write-Host "  No application crashes logged in the last 14 days." -ForegroundColor Green
    }

    Pause-Key
}

# ==============================================================================
# [2] SLOW PC SCAN & AUTO-FIX
# ==============================================================================
function Run-SlownessDoctor {
    while ($true) {
        Clear-Host
        Write-Section "SLOW PC SCAN"
        Write-Host "  Checking CPU, RAM, disk, startup, power plan & visual settings..." -ForegroundColor DarkGray

        $issues = @()
        $fixes  = @()
        $fixId  = 1

        # 1. CPU & Top Hog
        $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
        $topRam = Get-Process | Group-Object ProcessName | ForEach-Object {
            [PSCustomObject]@{ Name=$_.Name; MB=[math]::Round((($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB), 0) }
        } | Sort-Object MB -Descending | Select-Object -First 3

        # 2. RAM pressure
        $os = Get-CimInstance Win32_OperatingSystem
        $totRAM  = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        $freeRAM = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
        $ramPct  = [math]::Round((($totRAM - $freeRAM) / $totRAM) * 100, 0)
        if ($ramPct -ge 80) {
            $hog = $topRam[0]
            $issues += [PSCustomObject]@{ Level='SLOW'; Area='RAM'; Detail="$ramPct% used ($freeRAM GB free) - top: $($hog.Name) ($($hog.MB) MB)" }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Kill top memory hog ($($hog.Name), $($hog.MB) MB)"; Action='KillProc'; Data=$hog.Name }
            $fixId++
        } else {
            $issues += [PSCustomObject]@{ Level='OK'; Area='RAM'; Detail="$ramPct% used ($freeRAM / $totRAM GB free)" }
        }

        # 3. C:\ free space
        $cDrv  = Get-PSDrive C
        $cFree = [math]::Round($cDrv.Free / 1GB, 1)
        $cPct  = [math]::Round(($cDrv.Free / ($cDrv.Used + $cDrv.Free)) * 100, 0)
        if ($cFree -lt 15 -or $cPct -lt 12) {
            $issues += [PSCustomObject]@{ Level='SLOW'; Area='C: Space'; Detail="Only $cFree GB free ($cPct%) - low space slows SSD & pagefile" }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Open Space Hunter to clean junk / move large files"; Action='SpaceHunter'; Data=$null }
            $fixId++
        } else {
            $issues += [PSCustomObject]@{ Level='OK'; Area='C: Space'; Detail="$cFree GB free ($cPct%)" }
        }

        # 4. Boot Disk type (HDD vs SSD) & Disk Errors
        $sysDisk = Get-PhysicalDisk | Where-Object { $_.DeviceId -eq '0' } | Select-Object -First 1
        if ($sysDisk -and $sysDisk.MediaType -eq 'HDD') {
            $issues += [PSCustomObject]@{ Level='SLOW'; Area='Boot Disk'; Detail="Mechanical HDD ($($sysDisk.FriendlyName)) - biggest hardware bottleneck" }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Advice: Clone HDD to SSD using Clonezilla on this USB"; Action='Advice'; Data='Boot this USB -> Clonezilla Live to clone the HDD onto an SSD.' }
            $fixId++
        } elseif ($sysDisk) {
            $issues += [PSCustomObject]@{ Level='OK'; Area='Boot Disk'; Detail="$($sysDisk.MediaType) ($($sysDisk.FriendlyName)) - $($sysDisk.HealthStatus)" }
        }

        # 5. Power Plan
        $pwr = (powercfg /getactivescheme) -join ' '
        if ($pwr -match 'Power saver|a1841308') {
            $issues += [PSCustomObject]@{ Level='SLOW'; Area='Power Plan'; Detail="Stuck on Power Saver (throttles CPU speed)" }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Switch Power Plan to Balanced / High Performance"; Action='PowerPlan'; Data=$null }
            $fixId++
        } else {
            $schemeName = if ($pwr -match '\((.+)\)') { $matches[1] } else { 'Active' }
            $issues += [PSCustomObject]@{ Level='OK'; Area='Power Plan'; Detail=$schemeName }
        }

        # 6. Startup Bloat
        $startupCount = 0
        foreach ($rk in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')) {
            if (Test-Path $rk) {
                $startupCount += ((Get-ItemProperty $rk).PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' }).Count
            }
        }
        if ($startupCount -ge 6) {
            $issues += [PSCustomObject]@{ Level='WARN'; Area='Startup'; Detail="$startupCount apps auto-start at boot (slows login & uses RAM)" }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Open Startup Manager to disable unneeded apps"; Action='StartupMgr'; Data=$null }
            $fixId++
        } else {
            $issues += [PSCustomObject]@{ Level='OK'; Area='Startup'; Detail="$startupCount startup entries" }
        }

        # 7. Uptime / Pending Reboot
        $up = (Get-Date) - $os.LastBootUpTime
        $pendingReboot = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
                         (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
        if ($up.Days -ge 7 -or $pendingReboot) {
            $why = if ($pendingReboot) { "Windows Update reboot pending (uptime $($up.Days)d)" } else { "Running $($up.Days) days without restart" }
            $issues += [PSCustomObject]@{ Level='WARN'; Area='Uptime'; Detail=$why }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Restart PC cleanly now (shutdown /r /t 10)"; Action='Reboot'; Data=$null }
            $fixId++
        } else {
            $issues += [PSCustomObject]@{ Level='OK'; Area='Uptime'; Detail="$($up.Days)d $($up.Hours)h" }
        }

        # 8. Visual Transparency & Animations
        $trans = (Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name EnableTransparency -ErrorAction SilentlyContinue).EnableTransparency
        if ($trans -eq 1) {
            $issues += [PSCustomObject]@{ Level='WARN'; Area='UI Effects'; Detail="Window transparency enabled (extra GPU/RAM load on integrated GPU)" }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Disable Windows transparency & heavy animations (faster UI)"; Action='TuneUI'; Data=$null }
            $fixId++
        } else {
            $issues += [PSCustomObject]@{ Level='OK'; Area='UI Effects'; Detail="Transparency already off" }
        }

        # 9. Reclaimable Junk Check
        $browserDirs = Get-AllBrowserCacheDirs
        $junkBytes = (Measure-DirsBytes @($env:TEMP, 'C:\$Recycle.Bin', "$env:LOCALAPPDATA\D3DSCache", "$env:LOCALAPPDATA\CrashDumps")) + (Measure-DirsBytes $browserDirs)
        if ($junkBytes -ge 300MB) {
            $issues += [PSCustomObject]@{ Level='WARN'; Area='Temp/Cache'; Detail="$(Format-Bytes $junkBytes) of temp & browser cache sitting on C:" }
            $fixes  += [PSCustomObject]@{ Id=$fixId; Label="Clean temp, Recycle Bin & browser caches now ($(Format-Bytes $junkBytes))"; Action='QuickClean'; Data=$null }
            $fixId++
        } else {
            $issues += [PSCustomObject]@{ Level='OK'; Area='Temp/Cache'; Detail="$(Format-Bytes $junkBytes) (clean)" }
        }

        # Display findings
        Write-Host ""
        foreach ($i in $issues) {
            $col = switch ($i.Level) { 'SLOW' { 'Red' } 'WARN' { 'Yellow' } default { 'Green' } }
            Write-Host ("  [{0,-4}] " -f $i.Level) -ForegroundColor $col -NoNewline
            Write-Host ("{0,-12} " -f $i.Area) -ForegroundColor White -NoNewline
            Write-Host $i.Detail -ForegroundColor Gray
        }

        if ($fixes.Count -gt 0) {
            Write-Section "RECOMMENDED FIXES"
            foreach ($f in $fixes) {
                Write-Host ("  {0}  {1}" -f $f.Id, $f.Label)
            }
            Write-Host "  R  Rescan    B  Back" -ForegroundColor DarkGray
            $pick = Read-Host "`n  Run fix # (or R / B)"
            if ($pick -match '^[Bb]$') { return }
            if ($pick -match '^[Rr]$') { continue }
            if ($pick -match '^\d+$') {
                $sel = $fixes | Where-Object { $_.Id -eq [int]$pick }
                if ($sel) {
                    switch ($sel.Action) {
                        'KillProc' {
                            if ((Read-Host "  Kill all '$($sel.Data)' processes? (Y/N)") -match '^[Yy]') {
                                Stop-Process -Name $sel.Data -Force -ErrorAction SilentlyContinue
                                Write-Host "  Stopped $($sel.Data)." -ForegroundColor Green
                            }
                            Pause-Key
                        }
                        'SpaceHunter' { Run-SpaceHunter }
                        'StartupMgr'  { Run-StartupAndProcesses }
                        'PowerPlan' {
                            powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e 2>$null
                            Write-Host "  Switched to Balanced power plan." -ForegroundColor Green
                            Pause-Key
                        }
                        'TuneUI' {
                            Set-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name EnableTransparency -Value 0 -Force -ErrorAction SilentlyContinue
                            Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop\WindowMetrics' -Name MinAnimate -Value '0' -Force -ErrorAction SilentlyContinue
                            Write-Host "  Transparency & minimize animations disabled." -ForegroundColor Green
                            Pause-Key
                        }
                        'QuickClean' {
                            $freed = Invoke-CleanJunkSafe
                            Write-Host "  Cleaned $(Format-Bytes $freed) of temp & cache." -ForegroundColor Green
                            Pause-Key
                        }
                        'Reboot' {
                            if ((Read-Host "  Restart this PC in 10 seconds? (Y/N)") -match '^[Yy]') {
                                shutdown /r /t 10
                            }
                            Pause-Key
                        }
                        'Advice' {
                            Write-Host "`n  Tip: $($sel.Data)" -ForegroundColor Cyan
                            Pause-Key
                        }
                    }
                }
            }
        } else {
            Write-Host "`n  No major slowdowns detected." -ForegroundColor Green
            Pause-Key
            return
        }
    }
}

function Invoke-CleanJunkSafe {
    $browserDirs = Get-AllBrowserCacheDirs
    $runningBrowsers = @(Get-Process -Name chrome, msedge, brave, firefox -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ProcessName -Unique)
    if ($runningBrowsers.Count -gt 0) {
        Write-Host "  Note: $($runningBrowsers -join ', ') running - active cache files will be skipped." -ForegroundColor Yellow
    }

    $targets = @(
        $env:TEMP,
        "$env:LOCALAPPDATA\npm-cache",
        "$env:LOCALAPPDATA\uv\cache",
        "$env:LOCALAPPDATA\pip\cache",
        "$env:LOCALAPPDATA\D3DSCache",
        "$env:LOCALAPPDATA\CrashDumps",
        "$env:ProgramData\Microsoft\Windows\WER\ReportArchive"
    ) + $browserDirs
    if ($IsAdmin) { $targets += 'C:\Windows\Temp' }

    [long]$beforeBytes = (Measure-DirsBytes $targets) + [ToolkitDiskScan]::GetDirSize('C:\$Recycle.Bin')

    foreach ($p in $targets) {
        if ($p -and (Test-Path -LiteralPath $p)) {
            Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Clear-RecycleBin -DriveLetter C -Force -ErrorAction SilentlyContinue

    # Clean abandoned partial downloads older than 1 day
    $partials = Get-ChildItem "$env:USERPROFILE\Downloads" -Recurse -Depth 2 -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in '.crdownload','.part','.tmp','.partial','.wafdl' -and $_.LastWriteTime -lt (Get-Date).AddDays(-1) }
    [long]$partialFreed = 0
    foreach ($pf in $partials) {
        $sz = $pf.Length
        Remove-Item -LiteralPath $pf.FullName -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $pf.FullName)) { $partialFreed += $sz }
    }

    [long]$afterBytes = (Measure-DirsBytes $targets) + [ToolkitDiskScan]::GetDirSize('C:\$Recycle.Bin')
    return [math]::Max(0, ($beforeBytes - $afterBytes)) + $partialFreed
}

# ==============================================================================
# [3] SPACE HUNTER (USELESS JUNK + LARGE USEFUL FILES WITH ACTIONS)
# ==============================================================================
function Run-SpaceHunter {
    while ($true) {
        Clear-Host
        Write-Section "SPACE HUNTER (JUNK + LARGE FILES)"
        Write-Host "  Scanning junk caches and largest files/folders..." -ForegroundColor DarkGray

        # Part A: Safe-to-delete junk (exact bytes)
        $browserDirs = Get-AllBrowserCacheDirs
        $junkList = @(
            @{ Name='User Temp (%TEMP%)';        Bytes=(Measure-DirsBytes @($env:TEMP)) },
            @{ Name='Recycle Bin (C:\)';         Bytes=[ToolkitDiskScan]::GetDirSize('C:\$Recycle.Bin') },
            @{ Name='Browser Caches (All Prof)'; Bytes=(Measure-DirsBytes $browserDirs) },
            @{ Name='Dev Caches (npm/uv/pip)';   Bytes=(Measure-DirsBytes @("$env:LOCALAPPDATA\npm-cache","$env:LOCALAPPDATA\uv\cache","$env:LOCALAPPDATA\pip\cache")) },
            @{ Name='Shader / Crash / WER';      Bytes=(Measure-DirsBytes @("$env:LOCALAPPDATA\D3DSCache","$env:LOCALAPPDATA\CrashDumps","$env:ProgramData\Microsoft\Windows\WER\ReportArchive")) },
            @{ Name='Windows Update Cache';      Bytes=(Measure-DirsBytes @('C:\Windows\SoftwareDistribution\Download')) }
        )
        [long]$junkTotal = ($junkList | Measure-Object Bytes -Sum).Sum

        Write-Host "`n  SAFE JUNK (RECLAIMABLE: $(Format-Bytes $junkTotal))" -ForegroundColor Yellow
        foreach ($j in $junkList) {
            if ($j.Bytes -ge 1MB) {
                Write-Host ("   - {0,-28} {1}" -f $j.Name, (Format-Bytes $j.Bytes))
            }
        }

        # Part B: Large Useful / Personal Files & Folders (>= 100 MB)
        $bigItems = @()
        $scanRoots = @(
            @{ Path="$env:USERPROFILE\Downloads"; Depth=2 },
            @{ Path="$env:USERPROFILE\Desktop";   Depth=2 },
            @{ Path="$env:USERPROFILE\Documents"; Depth=2 },
            @{ Path="$env:USERPROFILE\Videos";    Depth=2 }
        )
        foreach ($sr in $scanRoots) {
            if (-not (Test-Path $sr.Path)) { continue }
            Get-ChildItem -LiteralPath $sr.Path -Recurse -Depth $sr.Depth -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Length -ge 100MB } | ForEach-Object {
                    $bigItems += [PSCustomObject]@{ Kind='FILE'; Bytes=$_.Length; Path=$_.FullName; Label=$_.Name }
                }
        }
        # Top large folders in UserProfile & AppData\Local (>= 500 MB)
        foreach ($base in @($env:USERPROFILE, $env:LOCALAPPDATA)) {
            if (-not (Test-Path $base)) { continue }
            Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                if ($_.Name -in @('AppData','Desktop','Downloads','Documents','Videos','Temp') -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return }
                $sz = [ToolkitDiskScan]::GetDirSize($_.FullName)
                if ($sz -ge 500MB) {
                    $bigItems += [PSCustomObject]@{ Kind='DIR'; Bytes=$sz; Path=$_.FullName; Label="$($_.Name)\" }
                }
            }
        }

        $topBig = @($bigItems | Sort-Object Bytes -Descending | Select-Object -First 15)
        Write-Host "`n  LARGE FILES & FOLDERS (>= 100 MB)" -ForegroundColor Cyan
        if ($topBig.Count -gt 0) {
            for ($i = 0; $i -lt $topBig.Count; $i++) {
                $it = $topBig[$i]
                Write-Host ("  {0,2}  [{1,-4}] {2,9}  {3}" -f ($i + 1), $it.Kind, (Format-Bytes $it.Bytes), $it.Path)
            }
        } else {
            Write-Host "  No files >= 100 MB found in standard user folders." -ForegroundColor Green
        }

        Write-Host ""
        Write-Host "  ACTIONS:" -ForegroundColor DarkGray
        Write-Host "   C        Clean safe junk now     |  W        Clean Windows Update cache [Admin]"
        Write-Host "   M <#>    Move item to other drive|  O <#>    Open item folder in Explorer"
        Write-Host "   X <#>    Delete item (confirm)   |  F        Full Drive Scan (C:, D:, ...)"
        Write-Host "   R        Rescan                  |  B        Back"
        $cmd = (Read-Host "`n  >").Trim()

        if ($cmd -match '^[Bb]$') { return }
        if ($cmd -match '^[Rr]$') { continue }
        if ($cmd -match '^[Ff]$') { Run-FullDriveScan; continue }
        if ($cmd -match '^[Cc]$') {
            $freed = Invoke-CleanJunkSafe
            Write-Host "`n  Exact space freed: $(Format-Bytes $freed)" -ForegroundColor Green
            Pause-Key
            continue
        }
        if ($cmd -match '^[Ww]$') {
            if (-not (Require-Admin "Windows Update Cache cleanup")) { continue }
            $wuPath = 'C:\Windows\SoftwareDistribution\Download'
            [long]$b = Measure-DirsBytes @($wuPath)
            Stop-Service wuauserv, bits -Force -ErrorAction SilentlyContinue
            Remove-Item "$wuPath\*" -Recurse -Force -ErrorAction SilentlyContinue
            Start-Service bits, wuauserv -ErrorAction SilentlyContinue
            [long]$a = Measure-DirsBytes @($wuPath)
            Write-Host "`n  Exact space freed from Windows Update cache: $(Format-Bytes ([math]::Max(0, $b - $a)))" -ForegroundColor Green
            Pause-Key
            continue
        }
        if ($cmd -match '^([MmOoXx])\s+(\d+)$') {
            $op  = $matches[1].ToUpper()
            $idx = [int]$matches[2] - 1
            if ($idx -lt 0 -or $idx -ge $topBig.Count) { continue }
            $target = $topBig[$idx]

            if ($op -eq 'O') {
                Start-Process explorer.exe -ArgumentList "/select,`"$($target.Path)`""
            } elseif ($op -eq 'M') {
                $destRoot = (Read-Host "  Move to folder (e.g. D:\Archive)").Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($destRoot)) {
                    New-Item -ItemType Directory -Path $destRoot -Force | Out-Null
                    Write-Host "  Moving $($target.Label) -> $destRoot ..." -ForegroundColor Yellow
                    Move-Item -LiteralPath $target.Path -Destination $destRoot -Force
                    Write-Host "  Moved!" -ForegroundColor Green
                    Pause-Key
                }
            } elseif ($op -eq 'X') {
                Write-Host "  Target: $($target.Path) ($(Format-Bytes $target.Bytes))" -ForegroundColor Red
                if ((Read-Host "  Permanently delete? Type YES to confirm") -eq 'YES') {
                    Remove-Item -LiteralPath $target.Path -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Host "  Deleted." -ForegroundColor Green
                    Pause-Key
                }
            }
        }
    }
}

function Run-FullDriveScan {
    Clear-Host
    Write-Section "FULL DRIVE SCAN"
    $drvs = @(Get-PSDrive -PSProvider FileSystem | Where-Object { $null -ne $_.Used -and ($_.Used + $_.Free) -gt 0 })
    foreach ($d in $drvs) {
        $free = [math]::Round($d.Free / 1GB, 1)
        $tot  = [math]::Round(($d.Used + $d.Free) / 1GB, 1)
        Write-Host ("  {0}:\   {1} GB free / {2} GB total" -f $d.Name, $free, $tot)
    }
    $letter = (Read-Host "`n  Drive letter to scan (e.g. C or D, or B to go back)").Trim().TrimEnd(':','\').ToUpper()
    if ($letter -eq 'B' -or -not (Test-Path "${letter}:\")) { return }
    $root = "${letter}:\"

    while ($true) {
        Clear-Host
        Write-Section "FULL DRIVE SCAN: $root"
        Write-Host "  Scanning all files >= 200 MB on $root (skipping C:\Windows)..." -ForegroundColor DarkGray
        $hits = [ToolkitDiskScan]::FindLargeFiles($root, 200MB, 25)

        Write-Host "`n  TOP LARGEST FILES ON $root (>= 200 MB)" -ForegroundColor Cyan
        if ($hits.Count -gt 0) {
            for ($i = 0; $i -lt $hits.Count; $i++) {
                $h = $hits[$i]
                Write-Host ("  {0,2}  {1,9}  {2}" -f ($i + 1), (Format-Bytes $h.SizeBytes), $h.FullPath)
            }
        } else {
            Write-Host "  No files >= 200 MB found on $root." -ForegroundColor Green
        }

        Write-Host "`n  ACTIONS:  M <#> Move  |  O <#> Open in Explorer  |  X <#> Delete  |  R Rescan  |  B Back" -ForegroundColor DarkGray
        $cmd = (Read-Host "`n  >").Trim()
        if ($cmd -match '^[Bb]$') { return }
        if ($cmd -match '^[Rr]$') { continue }
        if ($cmd -match '^([MmOoXx])\s+(\d+)$') {
            $op  = $matches[1].ToUpper()
            $idx = [int]$matches[2] - 1
            if ($idx -lt 0 -or $idx -ge $hits.Count) { continue }
            $fp = $hits[$idx].FullPath
            $sz = $hits[$idx].SizeBytes

            if ($op -eq 'O') {
                Start-Process explorer.exe -ArgumentList "/select,`"$fp`""
            } elseif ($op -eq 'M') {
                if ($fp -match '^C:\\(Windows|Program Files)') {
                    Write-Host "  Protected system/program path - move blocked for safety." -ForegroundColor Red
                    Pause-Key
                    continue
                }
                $dest = (Read-Host "  Move to folder (e.g. D:\Archive)").Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($dest)) {
                    New-Item -ItemType Directory -Path $dest -Force | Out-Null
                    Write-Host "  Moving -> $dest ..." -ForegroundColor Yellow
                    Move-Item -LiteralPath $fp -Destination $dest -Force
                    Write-Host "  Moved!" -ForegroundColor Green
                    Pause-Key
                }
            } elseif ($op -eq 'X') {
                if ($fp -match '^C:\\(Windows|Program Files)') {
                    Write-Host "  Protected system/program path - delete blocked for safety." -ForegroundColor Red
                    Pause-Key
                    continue
                }
                Write-Host "  Target: $fp ($(Format-Bytes $sz))" -ForegroundColor Red
                if ((Read-Host "  Permanently delete? Type YES to confirm") -eq 'YES') {
                    Remove-Item -LiteralPath $fp -Force -ErrorAction SilentlyContinue
                    Write-Host "  Deleted." -ForegroundColor Green
                    Pause-Key
                }
            }
        }
    }
}

# ==============================================================================
# [5] NETWORK, DNS, WIFI & STACK REPAIR SUITE
# ==============================================================================
function Run-NetworkSuite {
    while ($true) {
        Clear-Host
        Write-Section "NETWORK TOOLS"
        Write-Host "  1  Speed, ping & DNS check"
        Write-Host "  2  Active connections & open ports"
        Write-Host "  3  Wi-Fi status & saved profiles"
        Write-Host "  4  Change DNS (1.1.1.1 / 8.8.8.8 / Auto) [Admin]"
        Write-Host "  5  Reset network stack (Winsock / IP / DNS) [Admin]"
        Write-Host "  B  Back" -ForegroundColor DarkGray
        $c = Read-Host "`n  >"

        switch ($c.ToUpper()) {
            '1' {
                Clear-Host
                Write-Section "BANDWIDTH, LATENCY & DNS CHECK"
                foreach ($a in (Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })) {
                    $s1 = Get-NetAdapterStatistics -Name $a.Name
                    Start-Sleep -Seconds 2
                    $s2 = Get-NetAdapterStatistics -Name $a.Name
                    $rx = [math]::Round(($s2.ReceivedBytes - $s1.ReceivedBytes)/2/1KB, 1)
                    $tx = [math]::Round(($s2.SentBytes - $s1.SentBytes)/2/1KB, 1)
                    Write-Host ("  {0} ({1}) | Down: {2} KB/s (~{3} Mbps) | Up: {4} KB/s" -f $a.Name, $a.LinkSpeed, $rx, [math]::Round($rx*8/1024,2), $tx) -ForegroundColor Green
                }

                $gw = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Sort-Object RouteMetric | Select-Object -First 1).NextHop
                Write-Host "`n--- Latency & Packet Loss (4 pings each) ---" -ForegroundColor Yellow
                foreach ($target in @(@{N="Gateway ($gw)";H=$gw}, @{N='Cloudflare (1.1.1.1)';H='1.1.1.1'}, @{N='Google (8.8.8.8)';H='8.8.8.8'})) {
                    if (-not $target.H) { continue }
                    $pings = Test-Connection -ComputerName $target.H -Count 4 -ErrorAction SilentlyContinue
                    if ($pings) {
                        $avg = [math]::Round(($pings | Measure-Object ResponseTime -Average).Average, 1)
                        $loss = [math]::Round(((4 - $pings.Count) / 4) * 100, 0)
                        Write-Host ("  [OK] {0,-24} Avg: {1} ms | Loss: {2}%" -f $target.N, $avg, $loss) -ForegroundColor Green
                    } else {
                        Write-Host ("  [FAIL] {0,-22} 100% packet loss" -f $target.N) -ForegroundColor Red
                    }
                }

                Write-Host "`n--- DNS Resolution Check (google.com) ---" -ForegroundColor Yellow
                foreach ($dns in @(
                    @{ Name='System Default'; Server=$null },
                    @{ Name='Cloudflare (1.1.1.1)'; Server='1.1.1.1' },
                    @{ Name='Google DNS (8.8.8.8)'; Server='8.8.8.8' },
                    @{ Name='OpenDNS (208.67.222.222)'; Server='208.67.222.222' }
                )) {
                    try {
                        $res = if ($dns.Server) { Resolve-DnsName 'google.com' -Server $dns.Server -Type A -ErrorAction Stop } else { Resolve-DnsName 'google.com' -Type A -ErrorAction Stop }
                        $ip = ($res | Where-Object IPAddress | Select-Object -First 1).IPAddress
                        Write-Host "  [OK] $($dns.Name) -> $ip" -ForegroundColor Green
                    } catch {
                        Write-Host "  [FAIL] $($dns.Name)" -ForegroundColor Red
                    }
                }
                Pause-Key
            }
            '2' {
                Clear-Host
                Write-Section "ACTIVE EXTERNAL CONNECTIONS (BY PROCESS)"
                $conns = Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
                    Where-Object { $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0|192\.168\.|10\.|fe80:)' }
                $conns | Group-Object OwningProcess | ForEach-Object {
                    $p = Get-Process -Id ([int]$_.Name) -ErrorAction SilentlyContinue
                    [PSCustomObject]@{ Process=if($p){$p.ProcessName}else{"PID $($_.Name)"}; PID=$_.Name; Connections=$_.Count }
                } | Sort-Object Connections -Descending | Select-Object -First 12 | Format-Table -AutoSize

                Write-Section "OPEN LISTENING TCP PORTS"
                Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
                    Where-Object { $_.LocalAddress -in @('0.0.0.0','::','127.0.0.1') } |
                    ForEach-Object {
                        $p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
                        [PSCustomObject]@{ Port=$_.LocalPort; Bind=$_.LocalAddress; Process=if($p){$p.ProcessName}else{"PID $($_.OwningProcess)"} }
                    } | Sort-Object Port -Unique | Select-Object -First 20 | Format-Table -AutoSize
                Pause-Key
            }
            '3' {
                Clear-Host
                Write-Section "CURRENT WI-FI INTERFACE"
                netsh wlan show interfaces
                Write-Section "SAVED WI-FI PROFILES & PASSWORDS"
                $rawProfiles = netsh wlan show profiles 2>$null
                $names = @()
                foreach ($line in $rawProfiles) {
                    if ($line -match ':\s+(.+)$') {
                        $val = $matches[1].Trim()
                        if ($val -and $line -match '(?i)(All User Profile|Profil Tous les utilisateurs|User Profile)') {
                            $names += $val
                        }
                    }
                }
                if ($names.Count -gt 0) {
                    $rows = foreach ($n in ($names | Sort-Object -Unique)) {
                        $detail = netsh wlan show profile name="$n" key=clear 2>$null
                        $auth = 'Unknown'
                        $pass = '(Open / None)'
                        foreach ($dl in $detail) {
                            if ($dl -match '(?i)(Authentication|Authentification)\s*:\s*(.+)$') { $auth = $matches[2].Trim() }
                            if ($dl -match '(?i)(Key Content|Contenu de la cl)\S*\s*:\s*(.+)$') { $pass = $matches[2].Trim() }
                        }
                        [PSCustomObject]@{ SSID = $n; Security = $auth; Password = $pass }
                    }
                    $rows | Format-Table -AutoSize
                } else {
                    Write-Host "  No saved Wi-Fi profiles found." -ForegroundColor DarkGray
                }
                Pause-Key
            }
            '4' {
                if (-not (Require-Admin "DNS Switcher")) { continue }
                $upAdapters = @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })
                if ($upAdapters.Count -eq 0) { Write-Host "No active adapters found." -ForegroundColor Red; Pause-Key; continue }
                Write-Host "`nActive Adapters:" -ForegroundColor Yellow
                for ($i = 0; $i -lt $upAdapters.Count; $i++) {
                    Write-Host "  [$($i+1)] $($upAdapters[$i].Name) ($($upAdapters[$i].InterfaceDescription))"
                }
                $idx = [int](Read-Host "Pick adapter number") - 1
                if ($idx -lt 0 -or $idx -ge $upAdapters.Count) { continue }
                $alias = $upAdapters[$idx].Name
                Write-Host "`n  [1] Cloudflare (1.1.1.1, 1.0.0.1)"
                Write-Host "  [2] Google (8.8.8.8, 8.8.4.4)"
                Write-Host "  [3] OpenDNS (208.67.222.222, 208.67.220.220)"
                Write-Host "  [4] Reset to Automatic (DHCP)"
                switch (Read-Host "Choose DNS") {
                    '1' { Set-DnsClientServerAddress -InterfaceAlias $alias -ServerAddresses ('1.1.1.1','1.0.0.1') }
                    '2' { Set-DnsClientServerAddress -InterfaceAlias $alias -ServerAddresses ('8.8.8.8','8.8.4.4') }
                    '3' { Set-DnsClientServerAddress -InterfaceAlias $alias -ServerAddresses ('208.67.222.222','208.67.220.220') }
                    '4' { Set-DnsClientServerAddress -InterfaceAlias $alias -ResetServerAddresses }
                }
                ipconfig /flushdns | Out-Null
                Write-Host "DNS updated on $alias and cache flushed!" -ForegroundColor Green
                Pause-Key
            }
            '5' {
                if (-not (Require-Admin "Network Stack Repair")) { continue }
                if ((Read-Host "Reset DNS cache, Winsock & TCP/IP stack? (Y/N)") -notmatch '^[Yy]') { continue }
                ipconfig /flushdns
                ipconfig /release
                ipconfig /renew
                netsh winsock reset
                netsh int ip reset
                Write-Host "`nNetwork stack reset complete. A reboot is recommended." -ForegroundColor Green
                Pause-Key
            }
            'B' { return }
        }
    }
}

# ==============================================================================
# [6] STARTUP, PROCESSES & INSTALLED APPS MANAGER
# ==============================================================================
function Run-StartupAndProcesses {
    while ($true) {
        Clear-Host
        Write-Section "STARTUP & PROCESSES"
        Write-Host "  1  Top RAM / CPU processes (with kill)"
        Write-Host "  2  Startup items (view / remove)"
        Write-Host "  3  Installed apps"
        Write-Host "  B  Back" -ForegroundColor DarkGray
        $c = Read-Host "`n  >"

        switch ($c.ToUpper()) {
            '1' {
                Clear-Host
                Write-Section "TOP 15 RAM CONSUMERS"
                Get-Process | Group-Object ProcessName | ForEach-Object {
                    [PSCustomObject]@{
                        Process   = $_.Name
                        Instances = $_.Count
                        RAM_MB    = [math]::Round((($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB), 1)
                        CPU_Sec   = [math]::Round((($_.Group | Measure-Object CPU -Sum).Sum), 1)
                    }
                } | Sort-Object RAM_MB -Descending | Select-Object -First 15 | Format-Table -AutoSize

                $killName = Read-Host "Enter a Process name to kill (or press Enter to skip)"
                if (-not [string]::IsNullOrWhiteSpace($killName)) {
                    Stop-Process -Name $killName -Force -ErrorAction SilentlyContinue
                    Write-Host "Sent kill signal to '$killName'." -ForegroundColor Yellow
                    Pause-Key
                }
            }
            '2' {
                Clear-Host
                Write-Section "STARTUP PROGRAMS"
                $entries = @()
                $idx = 1
                foreach ($rk in @(
                    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
                    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
                    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
                )) {
                    if (Test-Path $rk) {
                        $props = Get-ItemProperty $rk
                        foreach ($p in ($props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' })) {
                            $entries += [PSCustomObject]@{ Id=$idx; Hive=$rk; Name=$p.Name; Command=$p.Value }
                            $idx++
                        }
                    }
                }
                if ($entries.Count -gt 0) {
                    $entries | Select-Object Id, Name, @{N='Scope';E={ if ($_.Hive -like 'HKCU*') {'User'} else {'System'} }}, Command | Format-Table -AutoSize -Wrap
                    $del = Read-Host "Enter ID number to REMOVE from startup (or Enter to cancel)"
                    if ($del -match '^\d+$') {
                        $pick = $entries | Where-Object { $_.Id -eq [int]$del }
                        if ($pick) {
                            if ($pick.Hive -like 'HKLM*' -and -not $IsAdmin) {
                                Write-Host "Admin required to remove System (HKLM) startup entries." -ForegroundColor Red
                            } else {
                                $bak = Join-Path $BackupsDir "StartupBackup_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
                                "$($pick.Hive) | $($pick.Name) = $($pick.Command)" | Out-File $bak -Append
                                Remove-ItemProperty -Path $pick.Hive -Name $pick.Name -Force -ErrorAction SilentlyContinue
                                Write-Host "Removed '$($pick.Name)' from startup (backup saved to $bak)." -ForegroundColor Green
                            }
                        }
                    }
                } else {
                    Write-Host "  No registry Run entries found." -ForegroundColor DarkGray
                }
                Pause-Key
            }
            '3' {
                Clear-Host
                $q = Read-Host "Filter apps by name (or press Enter for all)"
                $apps = foreach ($path in @(
                    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
                    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
                )) {
                    Get-ItemProperty $path -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName }
                }
                if (-not [string]::IsNullOrWhiteSpace($q)) {
                    $apps = $apps | Where-Object { $_.DisplayName -match [regex]::Escape($q) }
                }
                $apps | Sort-Object DisplayName -Unique | Select-Object DisplayName, DisplayVersion, Publisher | Format-Table -AutoSize
                Pause-Key
            }
            'B' { return }
        }
    }
}

# ==============================================================================
# [7] WINDOWS SYSTEM REPAIR & DRIVER BACKUP
# ==============================================================================
function Run-RepairAndBackup {
    while ($true) {
        Clear-Host
        Write-Section "WINDOWS REPAIR & DRIVERS"
        Write-Host "  1  DISM RestoreHealth + SFC /scannow [Admin]"
        Write-Host "  2  Export 3rd-party drivers to USB [Admin]"
        Write-Host "  3  Schedule chkdsk C: /f on reboot [Admin]"
        Write-Host "  4  WinSxS cleanup (DISM /StartComponentCleanup) [Admin]"
        Write-Host "  5  Create System Restore Point [Admin]"
        Write-Host "  B  Back" -ForegroundColor DarkGray
        $c = Read-Host "`n  >"

        switch ($c.ToUpper()) {
            '1' {
                if (-not (Require-Admin "DISM + SFC")) { continue }
                if ((Read-Host "  Run DISM RestoreHealth + SFC /scannow (5-15 min)? (Y/N)") -notmatch '^[Yy]') { continue }
                Write-Host "`n  [1/2] DISM /Online /Cleanup-Image /RestoreHealth ..." -ForegroundColor Yellow
                DISM.exe /Online /Cleanup-Image /RestoreHealth
                Write-Host "`n  [2/2] sfc /scannow ..." -ForegroundColor Yellow
                sfc.exe /scannow
                Pause-Key
            }
            '2' {
                if (-not (Require-Admin "Driver Backup")) { continue }
                $dest = Join-Path $BackupsDir "$($env:COMPUTERNAME)_Drivers_$(Get-Date -Format 'yyyyMMdd')"
                New-Item -ItemType Directory -Path $dest -Force | Out-Null
                Write-Host "`n  Exporting 3rd-party drivers to $dest ..." -ForegroundColor Yellow
                DISM.exe /Online /Export-Driver /Destination:"$dest"
                Write-Host "`n  Saved to: $dest" -ForegroundColor Green
                Pause-Key
            }
            '3' {
                if (-not (Require-Admin "chkdsk")) { continue }
                if ((Read-Host "  Schedule chkdsk C: /f for next reboot? (Y/N)") -notmatch '^[Yy]') { continue }
                "Y" | chkdsk C: /f
                Pause-Key
            }
            '4' {
                if (-not (Require-Admin "WinSxS cleanup")) { continue }
                DISM.exe /Online /Cleanup-Image /StartComponentCleanup
                Pause-Key
            }
            '5' {
                if (-not (Require-Admin "Restore Point")) { continue }
                $desc = "TheKit_$(Get-Date -Format 'yyyyMMdd_HHmm')"
                Enable-ComputerRestore -Drive 'C:\' -ErrorAction SilentlyContinue
                Checkpoint-Computer -Description $desc -RestorePointType 'MODIFY_SETTINGS' -ErrorAction SilentlyContinue
                Write-Host "  Restore point created: $desc" -ForegroundColor Green
                Pause-Key
            }
            'B' { return }
        }
    }
}

# ==============================================================================
# [8] INTERACTIVE ANDROID (ADB / FASTBOOT) & USB TOOLBOX
# ==============================================================================
function Run-MobileUsbToolbox {
    while ($true) {
        Clear-Host
        Write-Section "USB & ANDROID (ADB / FASTBOOT)"
        Write-Host "  1  List USB drives, ADB, Fastboot & mobile devices"
        Write-Host "  2  Android device info (model, battery, storage)"
        Write-Host "  3  Reboot Android (normal / recovery / bootloader)"
        Write-Host "  4  Install APK (adb install)"
        Write-Host "  5  Dump logcat to USB"
        Write-Host "  B  Back" -ForegroundColor DarkGray
        $c = Read-Host "`n  >"

        switch ($c.ToUpper()) {
            '1' {
                Clear-Host
                Write-Host "--- USB Drives ---" -ForegroundColor Yellow
                Get-Disk | Where-Object { $_.BusType -eq 'USB' } | Select-Object Number, FriendlyName, PartitionStyle, @{N='SizeGB';E={[math]::Round($_.Size/1GB,2)}}, OperationalStatus | Format-Table -AutoSize
                Write-Host "--- Android ADB Devices ---" -ForegroundColor Yellow
                if (Get-Command adb -ErrorAction SilentlyContinue) { adb devices -l } else { Write-Host "adb not found." }
                Write-Host "`n--- Android Fastboot Devices ---" -ForegroundColor Yellow
                if (Get-Command fastboot -ErrorAction SilentlyContinue) { fastboot devices -l } else { Write-Host "fastboot not found." }
                Write-Host "`n--- Mobile USB Devices (PnP) ---" -ForegroundColor Yellow
                $mob = Get-PnpDevice -PresentOnly | Where-Object { $_.FriendlyName -match '(?i)(apple|iphone|ipad|android|fastboot|adb|qualcomm|mtk|samsung|xiaomi|asus)' }
                if ($mob) { $mob | Select-Object Status, Class, FriendlyName | Format-Table -AutoSize -Wrap }
                else { Write-Host "  No mobile USB devices detected." -ForegroundColor DarkGray }
                Pause-Key
            }
            '2' {
                Clear-Host
                Write-Section "ANDROID DEVICE INFO (ADB)"
                Write-Host "  Manufacturer : $(adb shell getprop ro.product.manufacturer)"
                Write-Host "  Model        : $(adb shell getprop ro.product.model)"
                Write-Host "  Android Ver  : $(adb shell getprop ro.build.version.release) (SDK $(adb shell getprop ro.build.version.sdk))"
                Write-Host "  SecurityPatch: $(adb shell getprop ro.build.version.security_patch)"
                Write-Host "  Serial       : $(adb get-serialno)"
                Write-Host "`n--- Battery ---" -ForegroundColor Yellow
                adb shell dumpsys battery | Select-String 'level:|status:|health:|temperature:'
                Write-Host "`n--- Storage (/data) ---" -ForegroundColor Yellow
                adb shell df -h /data
                Pause-Key
            }
            '3' {
                Write-Host "`n  [1] Reboot Normal   [2] Reboot Recovery   [3] Reboot Bootloader   [4] Reboot Fastbootd"
                switch (Read-Host "Target") {
                    '1' { adb reboot }
                    '2' { adb reboot recovery }
                    '3' { adb reboot bootloader }
                    '4' { adb reboot fastboot }
                }
                Pause-Key
            }
            '4' {
                $apk = (Read-Host "Full path to .apk file").Trim('"')
                if (Test-Path -LiteralPath $apk) {
                    adb install -r "$apk"
                } else {
                    Write-Host "File not found: $apk" -ForegroundColor Red
                }
                Pause-Key
            }
            '5' {
                $logFile = Join-Path $ReportsDir "logcat_$(Get-Date -Format 'yyyyMMdd_HHmm').txt"
                Write-Host "Capturing logcat to $logFile ..." -ForegroundColor Yellow
                adb logcat -d > "$logFile"
                Write-Host "Saved logcat snapshot!" -ForegroundColor Green
                Pause-Key
            }
            'B' { return }
        }
    }
}

# ==============================================================================
# [9] EXPORT STANDALONE DARK-MODE HTML HEALTH REPORT
# ==============================================================================
function Run-ExportHtmlReport {
    Clear-Host
    Write-Host "Collecting full telemetry and generating HTML report..." -ForegroundColor Cyan
    $s = Collect-SystemSnapshot
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm'
    $outPath = Join-Path $ReportsDir "$($s.Hostname)_Report_$stamp.html"

    $diskRows = ($s.Disks | ForEach-Object {
        $hc = if ($_.Health -eq 'Healthy') { 'ok' } else { 'bad' }
        "<tr><td>$($_.Id)</td><td>$(Html-Escape $_.Name)</td><td>$($_.Media) ($($_.Bus))</td><td>$($_.SizeGB) GB</td><td class='$hc'>$($_.Health)</td><td>$($_.TempC)</td><td>$($_.WearPct)</td><td>$($_.ReadErrs)</td></tr>"
    }) -join "`n"

    $driveRows = ($s.Drives | ForEach-Object {
        $dc = if ($_.UsedPct -ge 90) { 'bad' } elseif ($_.UsedPct -ge 75) { 'warn' } else { 'ok' }
        "<tr><td>$($_.Drive)</td><td>$($_.FreeGB) GB</td><td>$($_.TotalGB) GB</td><td class='$dc'>$($_.UsedPct)%</td></tr>"
    }) -join "`n"

    $crashRows = if ($s.Crashes.Count -gt 0) {
        ($s.Crashes | ForEach-Object { "<tr><td>$($_.TimeCreated)</td><td>$($_.Id)</td><td>$(Html-Escape $_.Summary)</td></tr>" }) -join "`n"
    } else { "<tr><td colspan='3' class='ok'>No BSOD or unexpected shutdown events in the last 14 days.</td></tr>" }

    $diskErrRows = if ($s.DiskErrors.Count -gt 0) {
        ($s.DiskErrors | ForEach-Object { "<tr><td>$($_.TimeCreated)</td><td>$($_.Id)</td><td>$(Html-Escape $_.Summary)</td></tr>" }) -join "`n"
    } else { "<tr><td colspan='3' class='ok'>No disk/controller I/O errors in the last 14 days.</td></tr>" }

    $badDevRows = if ($s.BadDevices.Count -gt 0) {
        ($s.BadDevices | ForEach-Object { "<tr><td class='warn'>$($_.Status)</td><td>$(Html-Escape $_.Class)</td><td>$(Html-Escape $_.FriendlyName)</td></tr>" }) -join "`n"
    } else { "<tr><td colspan='3' class='ok'>All present Device Manager hardware reports OK.</td></tr>" }

    $gpuList = ($s.GPUs | ForEach-Object { "$(Html-Escape $_.Name) (Driver $($_.DriverVersion))" }) -join '<br>'

    $html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>IT Health Report - $(Html-Escape $s.Hostname)</title>
<style>
  body { font-family: 'Segoe UI', system-ui, sans-serif; background: #0f172a; color: #e2e8f0; margin: 0; padding: 24px; }
  .wrap { max-width: 1000px; margin: auto; }
  h1 { color: #38bdf8; margin-bottom: 4px; }
  .sub { color: #94a3b8; margin-bottom: 24px; font-size: 14px; }
  .card { background: #1e293b; border: 1px solid #334155; border-radius: 10px; padding: 18px 20px; margin-bottom: 18px; }
  .card h2 { margin: 0 0 12px 0; font-size: 16px; color: #7dd3fc; text-transform: uppercase; letter-spacing: 0.5px; }
  table { width: 100%; border-collapse: collapse; font-size: 13.5px; }
  th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid #334155; }
  th { color: #94a3b8; font-weight: 600; }
  .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 8px 20px; font-size: 14px; }
  .k { color: #94a3b8; }
  .ok { color: #4ade80; font-weight: 600; }
  .warn { color: #facc15; font-weight: 600; }
  .bad { color: #f87171; font-weight: 600; }
</style>
</head>
<body>
<div class="wrap">
  <h1>PC Diagnostic Report: $(Html-Escape $s.Hostname)</h1>
  <div class="sub">Generated $($s.Timestamp) by TheKit v$ToolkitVersion &bull; User: $(Html-Escape $s.User)</div>

  <div class="card">
    <h2>Hardware &amp; OS Summary</h2>
    <div class="grid">
      <div><span class="k">Model:</span> $(Html-Escape $s.Model)</div>
      <div><span class="k">Serial:</span> $(Html-Escape $s.Serial)</div>
      <div><span class="k">OS:</span> $(Html-Escape $s.OS)</div>
      <div><span class="k">BIOS:</span> $(Html-Escape $s.BiosVersion)</div>
      <div><span class="k">Uptime:</span> $($s.Uptime)</div>
      <div><span class="k">License:</span> $(Html-Escape $s.License)</div>
      <div><span class="k">CPU:</span> $(Html-Escape $s.CPU)</div>
      <div><span class="k">RAM:</span> $(Html-Escape $s.RAM)</div>
      <div><span class="k">GPU:</span> $gpuList</div>
      <div><span class="k">Battery:</span> $(Html-Escape $s.Battery)</div>
      <div><span class="k">BitLocker:</span> $(Html-Escape $s.BitLocker)</div>
      <div><span class="k">Security:</span> $(Html-Escape $s.Security)</div>
    </div>
  </div>

  <div class="card">
    <h2>Physical Disks &amp; SMART Telemetry</h2>
    <table><tr><th>ID</th><th>Model</th><th>Type</th><th>Size</th><th>Health</th><th>Temp</th><th>Wear</th><th>Read Errs</th></tr>$diskRows</table>
  </div>

  <div class="card">
    <h2>Logical Volumes</h2>
    <table><tr><th>Drive</th><th>Free</th><th>Total</th><th>Used</th></tr>$driveRows</table>
  </div>

  <div class="card">
    <h2>Crash &amp; Unexpected Shutdown Log (14 Days)</h2>
    <table><tr><th>Time</th><th>Event ID</th><th>Summary</th></tr>$crashRows</table>
  </div>

  <div class="card">
    <h2>Disk &amp; Storage I/O Errors (14 Days)</h2>
    <table><tr><th>Time</th><th>Event ID</th><th>Summary</th></tr>$diskErrRows</table>
  </div>

  <div class="card">
    <h2>Device Manager Warnings</h2>
    <table><tr><th>Status</th><th>Class</th><th>Device</th></tr>$badDevRows</table>
  </div>
</div>
</body>
</html>
"@

    [System.IO.File]::WriteAllText($outPath, $html, [System.Text.UTF8Encoding]::new($false))
    Write-Host "`nSaved standalone HTML report to:" -ForegroundColor Green
    Write-Host "  $outPath" -ForegroundColor White
    $open = Read-Host "`nOpen report in browser now? (Y/N)"
    if ($open -match '^[Yy]') { Start-Process $outPath }
    Pause-Key
}

# ==============================================================================
# [V] VIRUS, MALWARE, PUA & MEMORY-HOG SCANNER
# ==============================================================================
function Get-ThreatBehavior([string]$ThreatName, [string]$Category) {
    $n = ($ThreatName + ' ' + $Category).ToLowerInvariant()
    if ($n -match 'ransom|cryptolock|wannacry|lockbit') {
        return @{
            Impact = 'Encrypts personal files and demands ransom; can spread across drives/shares.'
            Action = 'QUARANTINE or DELETE immediately and disconnect from network.'
        }
    }
    if ($n -match 'trojanspy|stealer|keylog|infostealer|redline|raccoon|lumma|vidar') {
        return @{
            Impact = 'Silently captures keystrokes, browser passwords, cookies, and crypto wallets.'
            Action = 'DELETE immediately and change saved passwords afterward.'
        }
    }
    if ($n -match 'trojandownloader|trojandropper|dropper') {
        return @{
            Impact = 'Hidden loader that downloads and installs additional malware in the background.'
            Action = 'QUARANTINE or DELETE and re-scan after reboot.'
        }
    }
    if ($n -match 'backdoor|rat|remoteaccess|njrat|asyncrat|cobalt|meterpreter') {
        return @{
            Impact = 'Gives an attacker remote shell/screen control over this machine.'
            Action = 'KILL process + DELETE immediately.'
        }
    }
    if ($n -match 'coinminer|miner|xmrig|cryptominer') {
        return @{
            Impact = 'Hijacks CPU/GPU and RAM to mine cryptocurrency, causing severe lag and overheating.'
            Action = 'KILL process + DELETE immediately.'
        }
    }
    if ($n -match 'rootkit|bootkit') {
        return @{
            Impact = 'Hides malicious processes/files deep inside Windows to evade detection.'
            Action = 'QUARANTINE + run Windows Defender Offline scan.'
        }
    }
    if ($n -match 'worm') {
        return @{
            Impact = 'Self-replicates across USB drives and local network shares, slowing the system.'
            Action = 'DELETE immediately and scan connected USB drives.'
        }
    }
    if ($n -match 'adware|browsermodifier|hijack|toolbar|conduit|wavebrowser|onelaunch') {
        return @{
            Impact = 'Injects unwanted ads, redirects searches, tracks browsing, and consumes RAM.'
            Action = 'QUARANTINE or DELETE to restore browser speed.'
        }
    }
    if ($n -match 'pua|pup|potentially unwanted|unwanted|driverbooster|segurazo|bytefence|ravendpoint|bundl') {
        return @{
            Impact = 'Potentially Unwanted Program (PUP): runs background services/popups that slow down Windows.'
            Action = 'QUARANTINE or UNINSTALL to reclaim RAM and CPU.'
        }
    }
    if ($n -match 'hacktool|kms|crack|keygen|patcher|activator') {
        return @{
            Impact = 'Unlicensed activator/crack tool; often bundled with hidden trojans or disables Defender.'
            Action = 'QUARANTINE unless you explicitly trust this file.'
        }
    }
    if ($n -match 'trojan') {
        return @{
            Impact = 'Disguised malicious program that steals data, alters system settings, or opens backdoors.'
            Action = 'QUARANTINE or DELETE immediately.'
        }
    }
    if ($n -match 'virus') {
        return @{
            Impact = 'Infects legitimate executables/files, corrupting software and degrading stability.'
            Action = 'QUARANTINE or DELETE immediately.'
        }
    }
    if ($n -match 'double-ext|decoy') {
        return @{
            Impact = 'Uses a fake document/image extension (e.g. .pdf.exe) to trick users into running malware.'
            Action = 'QUARANTINE or DELETE immediately.'
        }
    }
    if ($n -match 'persistence|startup|scheduled') {
        return @{
            Impact = 'Auto-launches a suspicious script/binary on every boot from a temp/user folder.'
            Action = 'QUARANTINE file and remove startup entry.'
        }
    }
    if ($n -match 'script|temp-exec|unsigned') {
        return @{
            Impact = 'Unsigned executable or script sitting in a high-risk temp/drop folder; common malware vector.'
            Action = 'QUARANTINE if unrecognized, or inspect before deleting.'
        }
    }
    return @{
        Impact = 'Suspicious or potentially harmful file that may compromise security or slow down the PC.'
        Action = 'QUARANTINE first (safe reversible vault) or DELETE.'
    }
}

function Invoke-TheKitQuarantine([string]$FilePath, [string]$ThreatName, [string]$Reason) {
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        Write-Host "  File no longer exists on disk: $FilePath" -ForegroundColor DarkGray
        return $false
    }
    try {
        # Stop any running process holding this executable
        $normTarget = [System.IO.Path]::GetFullPath($FilePath).ToLowerInvariant()
        Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                if ($_.Path -and ([System.IO.Path]::GetFullPath($_.Path).ToLowerInvariant() -eq $normTarget)) {
                    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
                }
            } catch {}
        }

        $stamp    = Get-Date -Format 'yyyyMMdd_HHmmss'
        $baseName = Split-Path -Leaf $FilePath
        $qName    = "${stamp}_${baseName}.quarantined"
        $qPath    = Join-Path $QuarantineDir $qName

        Move-Item -LiteralPath $FilePath -Destination $qPath -Force -ErrorAction Stop

        # Update manifest.json
        $manifestPath = Join-Path $QuarantineDir 'manifest.json'
        $items = @()
        if (Test-Path $manifestPath) {
            try {
                $raw = Get-Content -Path $manifestPath -Raw
                if (-not [string]::IsNullOrWhiteSpace($raw)) {
                    $parsed = $raw | ConvertFrom-Json
                    if ($parsed -is [System.Array]) { $items = @($parsed) } else { $items = @($parsed) }
                }
            } catch {}
        }
        $items += [PSCustomObject]@{
            QuarantineFile = $qName
            OriginalPath   = $FilePath
            ThreatName     = $ThreatName
            Reason         = $Reason
            Timestamp      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        }
        $items | ConvertTo-Json -Depth 4 | Set-Content -Path $manifestPath -Encoding UTF8
        Write-Host "  [QUARANTINED] $baseName -> $qPath" -ForegroundColor Green
        return $true
    } catch {
        Write-Host "  [FAILED] Could not quarantine $FilePath : $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Invoke-TheKitDeleteThreat([string]$FilePath) {
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        Write-Host "  File already removed: $FilePath" -ForegroundColor DarkGray
        return $false
    }
    try {
        $normTarget = [System.IO.Path]::GetFullPath($FilePath).ToLowerInvariant()
        Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                if ($_.Path -and ([System.IO.Path]::GetFullPath($_.Path).ToLowerInvariant() -eq $normTarget)) {
                    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
                }
            } catch {}
        }
        Remove-Item -LiteralPath $FilePath -Force -ErrorAction Stop
        Write-Host "  [DELETED] $FilePath" -ForegroundColor Green
        return $true
    } catch {
        Write-Host "  [FAILED] Could not delete $FilePath : $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Run-ThreatScanEngine([string]$ScanMode, [string]$CustomPath) {
    Clear-Host
    Write-Section "VIRUS, MALWARE & RESOURCE-HOG SCAN ($ScanMode)"
    $findings = New-Object System.Collections.Generic.List[object]
    $seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    # 1. Windows Defender Scan + Threat History
    Write-Host "  [1/4] Checking Windows Defender engine & threat detections..." -ForegroundColor Cyan
    $hasDefender = [bool](Get-Command Start-MpScan -ErrorAction SilentlyContinue)
    if ($hasDefender) {
        try {
            $mpStatus = Get-MpComputerStatus -ErrorAction SilentlyContinue
            if ($mpStatus -and $mpStatus.AMServiceEnabled) {
                if ($ScanMode -eq 'QUICK') {
                    Write-Host "        Running Windows Defender Quick Scan (please wait)..." -ForegroundColor DarkGray
                    Start-MpScan -ScanType QuickScan -ErrorAction SilentlyContinue
                } elseif ($ScanMode -eq 'FULL') {
                    Write-Host "        Running Windows Defender Full Scan (this may take several minutes)..." -ForegroundColor DarkGray
                    Start-MpScan -ScanType FullScan -ErrorAction SilentlyContinue
                } elseif ($ScanMode -eq 'CUSTOM' -and (Test-Path $CustomPath)) {
                    Write-Host "        Running Windows Defender Custom Scan on $CustomPath ..." -ForegroundColor DarkGray
                    Start-MpScan -ScanType CustomScan -ScanPath $CustomPath -ErrorAction SilentlyContinue
                }
            } else {
                Write-Host "        Windows Defender service is disabled; relying on Heuristic + PUA + Process engines." -ForegroundColor Yellow
            }

            $catalog = @{}
            foreach ($t in @(Get-MpThreat -ErrorAction SilentlyContinue)) {
                $catalog[$t.ThreatID] = $t.ThreatName
            }
            $detections = @(Get-MpThreatDetection -ErrorAction SilentlyContinue | Select-Object -First 40)
            foreach ($d in $detections) {
                $tName = if ($catalog.ContainsKey($d.ThreatID)) { $catalog[$d.ThreatID] } else { "DefenderThreat_$($d.ThreatID)" }
                $resList = @($d.Resources)
                if ($resList.Count -eq 0) { $resList = @('(no file path reported)') }
                foreach ($res in $resList) {
                    $cleanPath = ($res -replace '^[a-zA-Z]+:_', '')
                    $key = "DEF|$tName|$cleanPath"
                    if ($seenPaths.Add($key)) {
                        $beh = Get-ThreatBehavior -ThreatName $tName -Category 'Defender'
                        $existsOnDisk = ($cleanPath -match '^[A-Za-z]:\\') -and (Test-Path -LiteralPath $cleanPath -PathType Leaf)
                        $findings.Add([PSCustomObject]@{
                            Source   = 'Defender'
                            Category = 'Malware/Virus'
                            Name     = $tName
                            Path     = $cleanPath
                            OnDisk   = $existsOnDisk
                            Impact   = $beh.Impact
                            Action   = $beh.Action
                            RegHive  = $null
                            RegName  = $null
                        })
                    }
                }
            }
        } catch {
            Write-Host "        Defender scan skipped: $($_.Exception.Message)" -ForegroundColor DarkGray
        }
    } else {
        Write-Host "        Defender cmdlets unavailable; running Heuristic + PUA + Memory engines." -ForegroundColor Yellow
    }

    # 2. Heuristic & PUA / Unwanted File Scanner
    Write-Host "  [2/4] Scanning high-risk folders for trojans, double-extensions & PUA..." -ForegroundColor Cyan
    $scanDirs = if ($ScanMode -eq 'CUSTOM' -and (Test-Path $CustomPath)) {
        @($CustomPath)
    } else {
        @(
            $env:TEMP,
            "$env:LOCALAPPDATA\Temp",
            $env:APPDATA,
            "$env:USERPROFILE\Downloads",
            'C:\Users\Public'
        ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
    }

    $puaRegex    = '(xmrig|coinminer|cryptominer|segurazo|bytefence|driverbooster|ravendpoint|onelaunch|wavebrowser|conduit|asktoolbar|kmspico|autokms|bonzi|adware|trojan|keylog|stealer)'
    $decoyRegex  = '\.(pdf|doc|docx|xls|xlsx|jpg|jpeg|png|mp3|mp4|txt|zip)\.(exe|scr|bat|vbs|vbe|js|jse|ps1|hta|pif|com)$'
    $scriptExts  = @('.vbs', '.vbe', '.jse', '.hta', '.scr', '.pif', '.com')

    foreach ($dir in $scanDirs) {
        $depthFiles = @(Get-ChildItem -Path $dir -File -ErrorAction SilentlyContinue)
        if ($ScanMode -eq 'CUSTOM') {
            $depthFiles = @(Get-ChildItem -Path $dir -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 2000)
        }
        foreach ($f in $depthFiles) {
            if ($f.FullName.StartsWith($ToolkitRoot, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $reason = $null
            $cat    = $null
            if ($f.Name -match $decoyRegex) {
                $cat    = 'Double-Ext Decoy'
                $reason = "Fake extension decoy ($($f.Name))"
            } elseif ($f.Name -match $puaRegex) {
                $cat    = 'PUA / Malware Match'
                $reason = "Matches known PUA/miner/adware signature ($($f.Name))"
            } elseif ($dir -match 'Temp|Public' -and ($scriptExts -contains $f.Extension.ToLowerInvariant())) {
                $cat    = 'Suspicious Script'
                $reason = "Executable script in Temp/Public drop folder ($($f.Name))"
            } elseif ($dir -match 'Temp|Public' -and $f.Extension.ToLowerInvariant() -eq '.exe') {
                $sig = Get-AuthenticodeSignature -FilePath $f.FullName -ErrorAction SilentlyContinue
                if (-not $sig -or $sig.Status -ne 'Valid') {
                    $cat    = 'Unsigned Temp EXE'
                    $reason = "Unsigned executable in Temp/Public folder ($($f.Name))"
                }
            }

            if ($reason -and $seenPaths.Add($f.FullName)) {
                $beh = Get-ThreatBehavior -ThreatName $f.Name -Category $cat
                $findings.Add([PSCustomObject]@{
                    Source   = 'Heuristic'
                    Category = $cat
                    Name     = $f.Name
                    Path     = $f.FullName
                    OnDisk   = $true
                    Impact   = $beh.Impact
                    Action   = $beh.Action
                    RegHive  = $null
                    RegName  = $null
                })
            }
        }
    }

    # 3. Suspicious Startup Persistence Scanner
    Write-Host "  [3/4] Auditing startup persistence for hidden scripts/loaders..." -ForegroundColor Cyan
    $susStartupRegex = '(\\temp\\|\\appdata\\roaming\\[^\\]+\.(exe|vbs|bat|js|ps1)|\\users\\public\\|powershell.*(-enc|-encodedcommand|-w\s+hidden|-windowstyle\s+hidden)|mshta\.exe|wscript\.exe|cscript\.exe)'
    foreach ($rk in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    )) {
        if (Test-Path $rk) {
            $props = Get-ItemProperty $rk -ErrorAction SilentlyContinue
            foreach ($p in ($props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' })) {
                $val = [string]$p.Value
                if ($val -match $susStartupRegex) {
                    $exePath = $val.Trim()
                    if ($exePath -match '^"([^"]+)"') { $exePath = $Matches[1] }
                    elseif ($exePath -match '^(\S+)') { $exePath = $Matches[1] }
                    $key = "RUN|$rk|$($p.Name)"
                    if ($seenPaths.Add($key)) {
                        $beh = Get-ThreatBehavior -ThreatName $p.Name -Category 'Persistence'
                        $findings.Add([PSCustomObject]@{
                            Source   = 'Startup'
                            Category = 'Suspicious Persistence'
                            Name     = "Startup: $($p.Name)"
                            Path     = $exePath
                            OnDisk   = (Test-Path -LiteralPath $exePath -PathType Leaf)
                            Impact   = $beh.Impact
                            Action   = $beh.Action
                            RegHive  = $rk
                            RegName  = $p.Name
                        })
                    }
                }
            }
        }
    }

    # 4. High-Memory & Suspicious Running Processes Scanner
    Write-Host "  [4/4] Inspecting running processes for memory hogs & unsigned/suspicious binaries..." -ForegroundColor Cyan
    $memProcs = New-Object System.Collections.Generic.List[object]
    $allProcs = @(Get-Process -ErrorAction SilentlyContinue | Sort-Object WorkingSet64 -Descending)
    foreach ($pr in $allProcs) {
        $ramMB = [math]::Round($pr.WorkingSet64 / 1MB, 1)
        $cpuS  = if ($pr.CPU) { [math]::Round($pr.CPU, 1) } else { 0 }
        $pPath = ''
        try { $pPath = $pr.Path } catch {}
        $isHighRam = ($ramMB -ge 150)
        $isSusPath = ($pPath -match '\\Temp\\|\\Users\\Public\\|\\AppData\\Roaming\\[^\\]+\.exe$')
        $isSusName = ($pr.ProcessName -match $puaRegex)

        if ($isHighRam -or $isSusPath -or $isSusName) {
            $sigStatus = 'System/Protected'
            if ($pPath -and (Test-Path -LiteralPath $pPath -PathType Leaf)) {
                $s = Get-AuthenticodeSignature -FilePath $pPath -ErrorAction SilentlyContinue
                $sigStatus = if ($s -and $s.Status -eq 'Valid') { 'Signed' } else { 'UNSIGNED' }
            }
            $flag = 'Memory Hog'
            $note = "Consuming $ramMB MB RAM"
            if ($isSusName) {
                $flag = 'THREAT/MINER'
                $note = 'Matches crypto-miner/PUA name; kill and quarantine immediately.'
            } elseif ($isSusPath -and $sigStatus -eq 'UNSIGNED') {
                $flag = 'SUSPICIOUS'
                $note = 'Unsigned process running from Temp/Public/Roaming folder.'
            } elseif ($sigStatus -eq 'UNSIGNED' -and $isHighRam) {
                $flag = 'CHECK (Unsigned)'
                $note = "Unsigned app using $ramMB MB RAM; verify you recognize it."
            }
            $memProcs.Add([PSCustomObject]@{
                PID     = $pr.Id
                Process = $pr.ProcessName
                RAM_MB  = $ramMB
                CPU_Sec = $cpuS
                Sig     = $sigStatus
                Flag    = $flag
                Path    = if ($pPath) { $pPath } else { '(protected/system)' }
                Note    = $note
            })
        }
    }

    # ==================== DISPLAY RESULTS ====================
    Clear-Host
    Write-Section "THREAT SCAN RESULTS ($ScanMode)"

    if ($findings.Count -eq 0) {
        Write-Host "  [CLEAN] No active viruses, trojans, PUA files, or suspicious startup loaders detected." -ForegroundColor Green
    } else {
        Write-Host "  Found $($findings.Count) potential threat(s) / unwanted item(s):" -ForegroundColor Red
        for ($i = 0; $i -lt $findings.Count; $i++) {
            $item = $findings[$i]
            $num  = $i + 1
            $diskTag = if ($item.OnDisk) { 'ON DISK' } else { 'HISTORY/CLEANED' }
            $c = if ($item.OnDisk) { 'Red' } else { 'Yellow' }
            Write-Host ""
            Write-Host ("  [{0}] {1}  ({2} | {3} | {4})" -f $num, $item.Name, $item.Category, $item.Source, $diskTag) -ForegroundColor $c
            Write-Host ("      Path   : {0}" -f $item.Path) -ForegroundColor Gray
            Write-Host ("      Impact : {0}" -f $item.Impact) -ForegroundColor White
            Write-Host ("      Action : {0}" -f $item.Action) -ForegroundColor Yellow
        }
    }

    Write-Section "MEMORY-RESOURCE CONSUMERS & SUSPICIOUS PROCESSES"
    if ($memProcs.Count -eq 0) {
        Write-Host "  No processes above 150 MB RAM or running from suspicious folders." -ForegroundColor Green
    } else {
        $topMem = $memProcs | Sort-Object @{E={ if ($_.Flag -match 'THREAT|SUSPICIOUS') {0} else {1} }}, @{E={$_.RAM_MB}; Descending=$true} | Select-Object -First 20
        $topMem | Select-Object PID, Process, RAM_MB, CPU_Sec, Sig, Flag | Format-Table -AutoSize
        $susRunning = @($topMem | Where-Object { $_.Flag -match 'THREAT|SUSPICIOUS|CHECK' })
        if ($susRunning.Count -gt 0) {
            Write-Host "  Flagged Processes Detail:" -ForegroundColor Yellow
            foreach ($sp in $susRunning) {
                Write-Host ("    PID {0} ({1}) [{2}] - {3}" -f $sp.PID, $sp.Process, $sp.Flag, $sp.Note) -ForegroundColor Red
                Write-Host ("      Path: {0}" -f $sp.Path) -ForegroundColor DarkGray
            }
        }
    }

    # ==================== INTERACTIVE REMEDIATION ====================
    while ($true) {
        Write-Host "`n  ACTIONS:" -ForegroundColor Cyan
        Write-Host "   Q <num> / Q ALL   Quarantine threat (safe reversible vault)"
        Write-Host "   D <num> / D ALL   Permanently delete threat"
        Write-Host "   K <pid>           Kill a memory-hog / suspicious process by PID"
        Write-Host "   R                 Save scan report to Reports folder"
        Write-Host "   B                 Back to Scanner Menu" -ForegroundColor DarkGray
        $act = (Read-Host "`n  >").Trim()
        if ([string]::IsNullOrWhiteSpace($act) -or $act -match '^[Bb]$') { return }

        if ($act -match '^[Qq]\s+ALL$') {
            foreach ($item in $findings) {
                if ($item.OnDisk) { Invoke-TheKitQuarantine -FilePath $item.Path -ThreatName $item.Name -Reason $item.Impact | Out-Null }
                if ($item.RegHive -and $item.RegName) {
                    Remove-ItemProperty -Path $item.RegHive -Name $item.RegName -Force -ErrorAction SilentlyContinue
                    Write-Host "  [REMOVED STARTUP] $($item.RegName)" -ForegroundColor Green
                }
            }
        } elseif ($act -match '^[Qq]\s+(\d+)$') {
            $idx = [int]$Matches[1] - 1
            if ($idx -ge 0 -and $idx -lt $findings.Count) {
                $item = $findings[$idx]
                if ($item.OnDisk) { Invoke-TheKitQuarantine -FilePath $item.Path -ThreatName $item.Name -Reason $item.Impact | Out-Null }
                else { Write-Host "  Item is history-only (file not on disk)." -ForegroundColor DarkGray }
                if ($item.RegHive -and $item.RegName) {
                    Remove-ItemProperty -Path $item.RegHive -Name $item.RegName -Force -ErrorAction SilentlyContinue
                    Write-Host "  [REMOVED STARTUP] $($item.RegName)" -ForegroundColor Green
                }
            }
        } elseif ($act -match '^[Dd]\s+ALL$') {
            if ((Read-Host "  Permanently delete ALL detected on-disk threats? (Y/N)") -match '^[Yy]') {
                foreach ($item in $findings) {
                    if ($item.OnDisk) { Invoke-TheKitDeleteThreat -FilePath $item.Path | Out-Null }
                    if ($item.RegHive -and $item.RegName) {
                        Remove-ItemProperty -Path $item.RegHive -Name $item.RegName -Force -ErrorAction SilentlyContinue
                        Write-Host "  [REMOVED STARTUP] $($item.RegName)" -ForegroundColor Green
                    }
                }
                if ($hasDefender -and $IsAdmin) { Remove-MpThreat -ErrorAction SilentlyContinue }
            }
        } elseif ($act -match '^[Dd]\s+(\d+)$') {
            $idx = [int]$Matches[1] - 1
            if ($idx -ge 0 -and $idx -lt $findings.Count) {
                $item = $findings[$idx]
                if ((Read-Host "  Permanently delete '$($item.Name)'? (Y/N)") -match '^[Yy]') {
                    if ($item.OnDisk) { Invoke-TheKitDeleteThreat -FilePath $item.Path | Out-Null }
                    if ($item.RegHive -and $item.RegName) {
                        Remove-ItemProperty -Path $item.RegHive -Name $item.RegName -Force -ErrorAction SilentlyContinue
                        Write-Host "  [REMOVED STARTUP] $($item.RegName)" -ForegroundColor Green
                    }
                }
            }
        } elseif ($act -match '^[Kk]\s+(\d+)$') {
            $targetPid = [int]$Matches[1]
            $procObj = Get-Process -Id $targetPid -ErrorAction SilentlyContinue
            if ($procObj) {
                $pName = $procObj.ProcessName
                $pFile = ''
                try { $pFile = $procObj.Path } catch {}
                Stop-Process -Id $targetPid -Force -ErrorAction SilentlyContinue
                Write-Host "  [KILLED] PID $targetPid ($pName)" -ForegroundColor Yellow
                if ($pFile -and (Test-Path -LiteralPath $pFile -PathType Leaf)) {
                    if ((Read-Host "  Also quarantine executable '$pFile'? (Y/N)") -match '^[Yy]') {
                        Invoke-TheKitQuarantine -FilePath $pFile -ThreatName "Process:$pName" -Reason "Killed memory/suspicious process" | Out-Null
                    }
                }
            } else {
                Write-Host "  PID $targetPid not found." -ForegroundColor Red
            }
        } elseif ($act -match '^[Rr]$') {
            $rPath = Join-Path $ReportsDir ("ThreatScan_{0}_{1}.txt" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyyMMdd_HHmmss'))
            $lines = @()
            $lines += "TheKit v$ToolkitVersion - Virus, Malware & Memory-Hog Scan Report"
            $lines += "Host: $env:COMPUTERNAME | Mode: $ScanMode | Date: $(Get-Date)"
            $lines += ("=" * 72)
            $lines += ""
            $lines += "DETECTED THREATS / PUA ($($findings.Count)):"
            foreach ($item in $findings) {
                $lines += "  - [$($item.Category)] $($item.Name) ($($item.Source))"
                $lines += "    Path  : $($item.Path)"
                $lines += "    Impact: $($item.Impact)"
                $lines += "    Action: $($item.Action)"
            }
            $lines += ""
            $lines += "HIGH-MEMORY & SUSPICIOUS PROCESSES ($($memProcs.Count)):"
            foreach ($mp in $memProcs) {
                $lines += ("  - PID {0,-6} {1,-24} {2,7} MB | {3,-10} | {4} | {5}" -f $mp.PID, $mp.Process, $mp.RAM_MB, $mp.Sig, $mp.Flag, $mp.Path)
            }
            $lines | Set-Content -Path $rPath -Encoding UTF8
            Write-Host "  Saved scan report: $rPath" -ForegroundColor Green
        }
    }
}

function Run-QuarantineManager {
    while ($true) {
        Clear-Host
        Write-Section "THEKIT QUARANTINE VAULT ($QuarantineDir)"
        $manifestPath = Join-Path $QuarantineDir 'manifest.json'
        $items = @()
        if (Test-Path $manifestPath) {
            try {
                $raw = Get-Content -Path $manifestPath -Raw
                if (-not [string]::IsNullOrWhiteSpace($raw)) {
                    $parsed = $raw | ConvertFrom-Json
                    if ($parsed -is [System.Array]) { $items = @($parsed) } else { $items = @($parsed) }
                }
            } catch {}
        }

        if ($items.Count -eq 0) {
            Write-Host "  Quarantine vault is empty." -ForegroundColor Green
            Pause-Key
            return
        }

        for ($i = 0; $i -lt $items.Count; $i++) {
            $q = $items[$i]
            Write-Host ("  [{0}] {1}  ({2})" -f ($i + 1), $q.ThreatName, $q.Timestamp) -ForegroundColor Yellow
            Write-Host ("      Original: {0}" -f $q.OriginalPath) -ForegroundColor Gray
            Write-Host ("      Vault   : {0}" -f $q.QuarantineFile) -ForegroundColor DarkGray
        }

        Write-Host "`n  R <num>  Restore file to original path"
        Write-Host "  D <num>  Permanently delete from vault"
        Write-Host "  P        Purge entire quarantine vault"
        Write-Host "  B        Back" -ForegroundColor DarkGray
        $c = (Read-Host "`n  >").Trim()
        if ([string]::IsNullOrWhiteSpace($c) -or $c -match '^[Bb]$') { return }

        if ($c -match '^[Rr]\s+(\d+)$') {
            $idx = [int]$Matches[1] - 1
            if ($idx -ge 0 -and $idx -lt $items.Count) {
                $q = $items[$idx]
                $src = Join-Path $QuarantineDir $q.QuarantineFile
                if (Test-Path -LiteralPath $src) {
                    $parent = Split-Path -Parent $q.OriginalPath
                    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                    Move-Item -LiteralPath $src -Destination $q.OriginalPath -Force -ErrorAction SilentlyContinue
                    Write-Host "  Restored to $($q.OriginalPath)" -ForegroundColor Green
                }
                $items = @($items | Where-Object { $_.QuarantineFile -ne $q.QuarantineFile })
                if ($items.Count -gt 0) { $items | ConvertTo-Json -Depth 4 | Set-Content -Path $manifestPath -Encoding UTF8 }
                else { Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath }
                Pause-Key
            }
        } elseif ($c -match '^[Dd]\s+(\d+)$') {
            $idx = [int]$Matches[1] - 1
            if ($idx -ge 0 -and $idx -lt $items.Count) {
                $q = $items[$idx]
                Remove-Item -LiteralPath (Join-Path $QuarantineDir $q.QuarantineFile) -Force -ErrorAction SilentlyContinue
                $items = @($items | Where-Object { $_.QuarantineFile -ne $q.QuarantineFile })
                if ($items.Count -gt 0) { $items | ConvertTo-Json -Depth 4 | Set-Content -Path $manifestPath -Encoding UTF8 }
                else { Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath }
                Write-Host "  Permanently deleted $($q.QuarantineFile)" -ForegroundColor Green
                Pause-Key
            }
        } elseif ($c -match '^[Pp]$') {
            if ((Read-Host "  Permanently delete ALL quarantined files? (Y/N)") -match '^[Yy]') {
                Get-ChildItem -Path $QuarantineDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
                Write-Host "  Quarantine vault purged." -ForegroundColor Green
                Pause-Key
            }
        }
    }
}

function Run-VirusMalwareScanner {
    while ($true) {
        Clear-Host
        Write-Section "VIRUS, MALWARE & MEMORY-HOG SCANNER"
        Write-Host "  1  Quick Threat Scan (Defender + Trojans/PUA + Startup + Memory Hogs)"
        Write-Host "  2  Full Deep Scan    (Full Defender + Heuristics + Memory Hogs)"
        Write-Host "  3  Custom Folder / Drive Scan"
        Write-Host "  4  Manage Quarantine Vault (Restore / Delete)"
        Write-Host "  B  Back" -ForegroundColor DarkGray
        $c = Read-Host "`n  >"

        switch ($c.ToUpper()) {
            '1' { Run-ThreatScanEngine -ScanMode 'QUICK' -CustomPath '' }
            '2' { Run-ThreatScanEngine -ScanMode 'FULL' -CustomPath '' }
            '3' {
                $p = (Read-Host "  Enter folder or drive path to scan (e.g. C:\Users\Public or E:\)").Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($p) -and (Test-Path $p)) {
                    Run-ThreatScanEngine -ScanMode 'CUSTOM' -CustomPath $p
                } else {
                    Write-Host "  Path not found: $p" -ForegroundColor Red
                    Pause-Key
                }
            }
            '4' { Run-QuarantineManager }
            'B' { return }
        }
    }
}

# ==============================================================================
# MAIN MENU
# ==============================================================================
while ($true) {
    Clear-Host
    $modeTag   = if ($IsAdmin) { "ADMIN" } else { "USER" }
    $modeColor = if ($IsAdmin) { "Green" } else { "Yellow" }
    $cFree     = [math]::Round((Get-PSDrive C).Free / 1GB, 1)

    Write-Host ""
    Write-Host ("  THEKIT v{0,-12} {1}  " -f $ToolkitVersion, $env:COMPUTERNAME) -ForegroundColor White -NoNewline
    Write-Host "[$modeTag]" -ForegroundColor $modeColor -NoNewline
    Write-Host "  C: ${cFree}GB free" -ForegroundColor DarkGray
    Write-Host "  ------------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  SCAN & FIX                            SYSTEM" -ForegroundColor Cyan
    Write-Host "   1  System & Disk Health               5  Network Tools"
    Write-Host "   2  Slow PC Scan & Fix                 6  Startup & Processes"
    Write-Host "   3  Space Hunter (Junk & Large)        7  Windows Repair & Drivers"
    Write-Host "   4  Crash & Disk Logs                  8  USB & Android (ADB)"
    Write-Host ""
    Write-Host "  OUTPUT & SECURITY" -ForegroundColor Cyan
    Write-Host "   9  Save HTML Report                   V  Virus & Malware Scanner"
    Write-Host "   T  Open Shell (adb/7z)"
    Write-Host ""
    Write-Host "  ------------------------------------------------------------------" -ForegroundColor DarkGray
    if (-not $IsAdmin) {
        Write-Host "   A  Run as Admin                       Q  Exit" -ForegroundColor DarkGray
    } else {
        Write-Host "   Q  Exit" -ForegroundColor DarkGray
    }
    Write-Host ""
    $choice = Read-Host "  >"

    switch ($choice.ToUpper()) {
        '1' { Run-HealthCheck }
        '2' { Run-SlownessDoctor }
        '3' { Run-SpaceHunter }
        '4' { Run-CrashForensics }
        '5' { Run-NetworkSuite }
        '6' { Run-StartupAndProcesses }
        '7' { Run-RepairAndBackup }
        '8' { Run-MobileUsbToolbox }
        '9' { Run-ExportHtmlReport }
        'V' { Run-VirusMalwareScanner }
        'T' {
            Start-Process powershell.exe -ArgumentList "-NoExit -NoProfile -Command `"Set-Location '$ToolkitRoot'; `$env:PATH='$BinRoot\platform-tools;$BinRoot\aria2;$BinRoot\7zip;' + `$env:PATH; Write-Host 'Portable Tech Shell Ready (adb, fastboot, 7z, aria2c)' -ForegroundColor Cyan`""
        }
        'A' {
            Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`""
            exit 0
        }
        'Q' { exit 0 }
    }
}
