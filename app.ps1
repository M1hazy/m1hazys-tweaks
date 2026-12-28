#Requires -Version 5.1
<#
.SYNOPSIS
    M1hazys Tweaks - Optimizer - analyze your PC, apply a few well-known Windows tweaks, and undo them.

.DESCRIPTION
    * Analyze     : read-only. Hardware, OS, disk space, power plan, startup programs, tweak status.
    * Tweaks      : each tweak is explained and confirmed individually. A System Restore point is
                    requested first, and every registry change is recorded (old value -> new value)
                    in a JSON session file so it can be undone from the menu.
    * Temp cleanup: previews, then deletes only files older than 7 days inside Temp/Tmp folders.
    * Restore     : puts back the exact previous values from the most recent session.

    What it does NOT do: no downloads, no network calls, no services disabled, no Defender or
    Windows Update changes, no game files touched, no "RAM cleaner" or placebo network tweaks.

.NOTES
    Run from an elevated Windows PowerShell (5.1):
        powershell.exe -ExecutionPolicy Bypass -File .\Simple-Optimizer.ps1
    Data folder: %ProgramData%\m1hazysOptimizer  (log.txt, Backups\)
#>

[CmdletBinding()]
param()

trap {
    Add-Type -AssemblyName PresentationFramework
    [void][Windows.MessageBox]::Show("$($_.Exception.Message)`nLine $($_.InvocationInfo.ScriptLineNumber)", 'M1hazys Tweaks error')
    exit 0
}
$ErrorActionPreference = 'Stop'

# ============================================================================
#  STATE
# ============================================================================
$Script:Root        = Join-Path $env:ProgramData 'm1hazysOptimizer'
$Script:BackupDir   = Join-Path $Script:Root 'Backups'
$Script:RestoredDir = Join-Path $Script:BackupDir 'Restored'
$Script:LogFile     = Join-Path $Script:Root 'log.txt'
$Script:IsAdmin     = $false
$Script:RPDone      = $false
$Script:NeedReboot  = $false
$Script:NeedSignOut = $false

# ============================================================================
#  TWEAK CATALOG  (add your own here: same shape, nothing else to change)
# ============================================================================
$Script:Tweaks = @(
    @{ Label = 'Windows Game Mode on'; Admin = $false
       Reason = 'Windows prioritizes the foreground game and delays driver installs and restart prompts while it runs.'
       Items = @(
           @{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'AutoGameModeEnabled'; Value = 1; Kind = 'DWord' }
           @{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'AllowAutoGameMode';   Value = 1; Kind = 'DWord' }
       ) }

    @{ Label = 'Xbox Game Bar background capture off'; Admin = $false
       Reason = 'Stops background "record what happened" capture, which uses GPU encoder time, CPU and disk while you play. Manual recording still works.'
       Items = @(
           @{ Path = 'HKCU:\System\GameConfigStore';                          Name = 'GameDVR_Enabled';  Value = 0; Kind = 'DWord' }
           @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; Name = 'AppCaptureEnabled'; Value = 0; Kind = 'DWord' }
       ) }

    @{ Label = 'Mouse pointer acceleration off'; Admin = $false; SignOut = $true
       Reason = 'Turns off "Enhance pointer precision" on the desktop. Most games use raw input and are unaffected. Applies after you sign out and back in.'
       Items = @(
           @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseSpeed';      Value = '0'; Kind = 'String' }
           @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseThreshold1'; Value = '0'; Kind = 'String' }
           @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseThreshold2'; Value = '0'; Kind = 'String' }
       ) }

    @{ Label = 'Windows Update downloads: HTTP only (no upload to other PCs)'; Admin = $true
       Reason = 'Stops Windows from sharing update data with other PCs, saving upload bandwidth. Updates still install normally.'
       Items = @(
           @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'; Name = 'DODownloadMode'; Value = 0; Kind = 'DWord' }
       ) }

    @{ Label = 'Hardware-accelerated GPU scheduling (restart needed)'; Admin = $true; Reboot = $true
       Reason = 'Lets the GPU manage its own memory scheduling. Benefit varies by system, so test it in-game. Only offered when your system already exposes the setting.'
       Condition = { (Get-RegState 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode').Existed }
       Items = @(
           @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'; Name = 'HwSchMode'; Value = 2; Kind = 'DWord' }
       ) }

    @{ Label = 'Keyboard + mouse: 0 input delay'; Admin = $false; SignOut = $true
       Reason = 'Keyboard: removes the pause before a held key starts repeating, and sets the fastest repeat rate. Mouse: same as the acceleration tweak (0 speed, 0 thresholds), included here so you can apply it on its own. Applies after you sign out and back in.'
       Items = @(
           @{ Path = 'HKCU:\Control Panel\Keyboard'; Name = 'KeyboardDelay'; Value = '0';  Kind = 'String' }
           @{ Path = 'HKCU:\Control Panel\Keyboard'; Name = 'KeyboardSpeed'; Value = '31'; Kind = 'String' }
           @{ Path = 'HKCU:\Control Panel\Mouse';    Name = 'MouseSpeed';      Value = '0'; Kind = 'String' }
           @{ Path = 'HKCU:\Control Panel\Mouse';    Name = 'MouseThreshold1'; Value = '0'; Kind = 'String' }
           @{ Path = 'HKCU:\Control Panel\Mouse';    Name = 'MouseThreshold2'; Value = '0'; Kind = 'String' }
       ) }

    @{ Label = 'Game input lag: prioritize games (0 delay for your game)'; Admin = $true
       Reason = 'Tells Windows''s multimedia scheduler to reserve less CPU time for background tasks and gives the foreground game''s audio/graphics thread higher scheduling priority. Can reduce stutter and input lag; background apps may feel slightly slower while a game is focused.'
       Items = @(
           @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile';       Name = 'SystemResponsiveness'; Value = 10;     Kind = 'DWord' }
           @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name = 'GPU Priority';   Value = 8;      Kind = 'DWord' }
           @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name = 'Priority';       Value = 6;      Kind = 'DWord' }
           @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name = 'Scheduling Category'; Value = 'High'; Kind = 'String' }
           @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'; Name = 'SFIO Priority';  Value = 'High'; Kind = 'String' }
       ) }
)

# ============================================================================
#  HELPERS
# ============================================================================
function Write-Log {
    param([string]$Message, [ValidateSet('INFO', 'OK', 'WARN', 'FAIL', 'SET', 'SKIP')][string]$Level = 'INFO')
    $line = '{0} [{1,-4}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $Script:LogFile -Value $line -Encoding UTF8 } catch { }
    $color = switch ($Level) { 'OK' { 'Green' } 'WARN' { 'Yellow' } 'FAIL' { 'Red' } 'SET' { 'Cyan' } default { 'Gray' } }
    Write-Host ('  [{0,-4}] {1}' -f $Level, $Message) -ForegroundColor $color
}

function Confirm-Action {
    param([string]$Prompt)
    while ($true) {
        $a = (Read-Host ('  {0} [Y/N]' -f $Prompt)).Trim().ToLower()
        if ($a -in @('y', 'yes')) { return $true }
        if ($a -in @('n', 'no'))  { return $false }
    }
}

function Test-IsAdmin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Initialize-Folders {
    foreach ($p in @($Script:Root, $Script:BackupDir, $Script:RestoredDir)) {
        if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
    }
}

function Get-RegState {
    param([string]$Path, [string]$Name)
    $s = @{ KeyExists = $false; Existed = $false; Value = $null; Kind = $null }
    if (-not (Test-Path -LiteralPath $Path)) { return $s }
    $s.KeyExists = $true
    $key = Get-Item -LiteralPath $Path
    if ($key.GetValueNames() -contains $Name) {
        $s.Existed = $true
        $s.Value   = $key.GetValue($Name)
        $s.Kind    = $key.GetValueKind($Name).ToString()
    }
    return $s
}

function Get-TweakState {
    param($Tweak)
    $n = 0; $on = 0
    foreach ($i in $Tweak.Items) {
        $n++
        $s = Get-RegState $i.Path $i.Name
        if ($s.Existed -and ("$($s.Value)" -eq "$($i.Value)")) { $on++ }
    }
    if ($on -eq $n) { return 'already set' }
    if ($on -gt 0)  { return 'partly set' }
    return 'not set'
}

# ============================================================================
#  RESTORE POINT + SESSION RECORDING
# ============================================================================
function Ensure-RestorePoint {
    if ($Script:RPDone) { return $true }
    Write-Log 'Requesting a System Restore point...' 'INFO'
    try {
        Checkpoint-Computer -Description 'M1hazys Tweaks - Optimizer' -RestorePointType 'MODIFY_SETTINGS'
        $Script:RPDone = $true
        Write-Log 'Restore point created.' 'OK'
        return $true
    }
    catch {
        Write-Log ('Could not create a restore point: {0}' -f $_.Exception.Message) 'WARN'
        Write-Log 'Common reasons: System Protection is off, or Windows allows one restore point per 24 hours.' 'INFO'
        if (Confirm-Action 'Continue anyway? (changes are still recorded and undoable from the menu)') { $Script:RPDone = $true; return $true }
        return $false
    }
}

function Set-RegSafe {
    # Sets one value, verifies it, and appends the before-state to the session.
    param($Item, $Session)
    $st = Get-RegState $Item.Path $Item.Name
    if ($st.Existed -and ("$($st.Value)" -eq "$($Item.Value)")) { return 'SKIP' }

    if (-not $st.KeyExists) { New-Item -Path $Item.Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Item.Path -Name $Item.Name -Value $Item.Value -PropertyType $Item.Kind -Force | Out-Null

    $chk = Get-RegState $Item.Path $Item.Name
    if (-not $chk.Existed -or ("$($chk.Value)" -ne "$($Item.Value)")) {
        throw ('Verification failed for {0}\{1}' -f $Item.Path, $Item.Name)
    }

    $Session.Changes += @{
        Path = $Item.Path; Name = $Item.Name
        Existed = $st.Existed; OldValue = $st.Value; OldKind = $st.Kind
        NewValue = $Item.Value
    }
    return 'OK'
}

function Save-Session {
    param($Session)
    if (@($Session.Changes).Count -eq 0) { return }
    $file = Join-Path $Script:BackupDir ('session-{0}.json' -f $Session.Id)
    $Session | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file -Encoding UTF8
    Write-Log ('Session saved: {0}' -f $file) 'INFO'
}

# ============================================================================
#  1. ANALYZE (read-only)
# ============================================================================
function Show-Analysis {
    Write-Host ''
    Write-Host '  === System ===' -ForegroundColor White
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $os  = Get-CimInstance Win32_OperatingSystem
    $ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
    Write-Host ('  CPU    : {0}' -f $cpu.Name.Trim())
    foreach ($g in @(Get-CimInstance Win32_VideoController)) { Write-Host ('  GPU    : {0} (driver {1})' -f $g.Name, $g.DriverVersion) }
    Write-Host ('  RAM    : {0} GB' -f $ram)
    Write-Host ('  OS     : {0}, build {1}' -f $os.Caption, $os.BuildNumber)
    $up = (Get-Date) - $os.LastBootUpTime
    Write-Host ('  Uptime : {0} day(s) {1} h' -f $up.Days, $up.Hours)

    Write-Host ''
    Write-Host '  === Storage ===' -ForegroundColor White
    foreach ($d in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3')) {
        $pct = 0
        if ($d.Size -gt 0) { $pct = [math]::Round(100 * $d.FreeSpace / $d.Size) }
        $line = '  {0} {1} GB free of {2} GB ({3}% free)' -f $d.DeviceID, [math]::Round($d.FreeSpace / 1GB, 1), [math]::Round($d.Size / 1GB, 1), $pct
        if ($pct -lt 15) { Write-Host $line -ForegroundColor Yellow } else { Write-Host $line }
    }

    Write-Host ''
    Write-Host '  === Power plan ===' -ForegroundColor White
    $pp = & powercfg.exe /getactivescheme 2>&1
    Write-Host ('  {0}' -f ($pp -join ' '))

    Write-Host ''
    Write-Host '  === Startup programs (read-only list) ===' -ForegroundColor White
    $start = @(Get-CimInstance Win32_StartupCommand)
    if ($start.Count -eq 0) { Write-Host '  none found' }
    foreach ($s in $start) { Write-Host ('  - {0}  [{1}]' -f $s.Name, $s.Location) }
    Write-Host '  (Manage these in Task Manager > Startup apps.)' -ForegroundColor Gray

    Write-Host ''
    Write-Host '  === Tweak status ===' -ForegroundColor White
    foreach ($t in $Script:Tweaks) { Write-Host ('  {0,-12} {1}' -f ('[' + (Get-TweakState $t) + ']'), $t.Label) }
}

# ============================================================================
#  2. APPLY TWEAKS
# ============================================================================
function Invoke-Tweaks {
    Write-Host ''
    $chosen = @()
    foreach ($t in $Script:Tweaks) {
        if ((Get-TweakState $t) -eq 'already set') { Write-Log ('{0}: already set.' -f $t.Label) 'SKIP'; continue }
        if ($t.Admin -and -not $Script:IsAdmin)    { Write-Log ('{0}: needs Administrator, skipped.' -f $t.Label) 'SKIP'; continue }
        if ($t.Condition -and -not (& $t.Condition)) { Write-Log ('{0}: not supported on this system, skipped.' -f $t.Label) 'SKIP'; continue }
        Write-Host ''
        Write-Host ('  {0}' -f $t.Label) -ForegroundColor White
        Write-Host ('  {0}' -f $t.Reason) -ForegroundColor Gray
        if (Confirm-Action 'Apply this tweak?') { $chosen += $t }
    }
    if ($chosen.Count -eq 0) { Write-Log 'Nothing selected.' 'INFO'; return }
    if (-not (Ensure-RestorePoint)) { Write-Log 'Cancelled.' 'WARN'; return }

    $session = @{ Id = (Get-Date -Format 'yyyyMMdd-HHmmss'); Changes = @() }
    try {
        foreach ($t in $chosen) {
            $ok = $true
            foreach ($i in $t.Items) {
                try {
                    $r = Set-RegSafe $i $session
                    if ($r -eq 'OK') { Write-Log ('{0}\{1} = {2}' -f $i.Path, $i.Name, $i.Value) 'SET' }
                }
                catch { $ok = $false; Write-Log ('{0}: {1}' -f $t.Label, $_.Exception.Message) 'FAIL' }
            }
            if ($ok) {
                Write-Log ('{0}: done.' -f $t.Label) 'OK'
                if ($t.Reboot)  { $Script:NeedReboot  = $true }
                if ($t.SignOut) { $Script:NeedSignOut = $true }
            }
        }
    }
    finally { Save-Session $session }

    if ($Script:NeedReboot)  { Write-Host '  A restart is needed for GPU scheduling to take effect.' -ForegroundColor Yellow }
    if ($Script:NeedSignOut) { Write-Host '  Sign out and back in for the mouse setting to take effect.' -ForegroundColor Yellow }
}

# ============================================================================
#  3. TEMP CLEANUP
# ============================================================================
function Invoke-TempCleanup {
    Write-Host ''
    $cutoff  = (Get-Date).AddDays(-7)
    $targets = @()
    foreach ($p in @($env:TEMP, (Join-Path $env:windir 'Temp'))) {
        if (-not $p -or -not (Test-Path -LiteralPath $p)) { continue }
        $full = (Resolve-Path -LiteralPath $p).ProviderPath.TrimEnd('\')
        if ((Split-Path -Leaf $full) -notmatch '^(?i)(temp|tmp)$') { Write-Log ('Skipped {0}: not a Temp/Tmp folder.' -f $full) 'WARN'; continue }
        if ($targets -notcontains $full) { $targets += $full }
    }

    $plan = @(); $count = 0; $bytes = [int64]0
    foreach ($t in $targets) {
        Write-Host ('  scanning {0}...' -f $t) -ForegroundColor Gray
        $old = @(Get-ChildItem -LiteralPath $t -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cutoff })
        foreach ($f in $old) { $bytes += $f.Length }
        $count += $old.Count
        $plan += ,$old
        Write-Host ('  {0}: {1} file(s) older than 7 days' -f $t, $old.Count)
    }
    Write-Host ('  Total reclaimable: {0} file(s), {1} MB' -f $count, [math]::Round($bytes / 1MB, 1)) -ForegroundColor White
    Write-Host '  Deleting temp files cannot be undone (they are disposable by design).' -ForegroundColor Yellow
    if ($count -eq 0) { Write-Log 'Nothing to clean.' 'OK'; return }
    if (-not (Confirm-Action 'Delete these files now?')) { Write-Log 'Cleanup cancelled.' 'SKIP'; return }

    $deleted = 0; $freed = [int64]0; $skipped = 0
    foreach ($list in $plan) {
        foreach ($f in $list) {
            try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $deleted++; $freed += $f.Length }
            catch { $skipped++ }
        }
    }
    Write-Log ('Deleted {0} file(s), freed {1} MB; {2} in use or protected were skipped.' -f $deleted, [math]::Round($freed / 1MB, 1), $skipped) 'OK'
}

# ============================================================================
#  4. RESTORE
# ============================================================================
function Invoke-Restore {
    Write-Host ''
    $files = @(Get-ChildItem -LiteralPath $Script:BackupDir -Filter 'session-*.json' -File | Sort-Object Name -Descending)
    if ($files.Count -eq 0) { Write-Log 'No saved sessions to restore.' 'INFO'; return }

    $f = $files[0]
    $d = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json
    $changes = @($d.Changes)
    Write-Host ('  Most recent session: {0} ({1} change(s))' -f $d.Id, $changes.Count) -ForegroundColor White
    foreach ($c in $changes) {
        $was = '(not set)'
        if ($c.Existed) { $was = "$($c.OldValue)" }
        Write-Host ('  - {0}\{1}: {2} -> back to {3}' -f $c.Path, $c.Name, $c.NewValue, $was)
    }
    if (-not (Confirm-Action 'Undo all of these changes?')) { return }

    [array]::Reverse($changes)
    $failed = 0
    foreach ($c in $changes) {
        try {
            if ($c.Existed) {
                $val = $c.OldValue
                if ($c.OldKind -eq 'DWord') { $val = [int]$val }
                if (-not (Test-Path -LiteralPath $c.Path)) { New-Item -Path $c.Path -Force | Out-Null }
                New-ItemProperty -LiteralPath $c.Path -Name $c.Name -Value $val -PropertyType $c.OldKind -Force | Out-Null
            }
            else {
                Remove-ItemProperty -LiteralPath $c.Path -Name $c.Name -ErrorAction Stop
            }
            Write-Log ('Restored {0}\{1}' -f $c.Path, $c.Name) 'OK'
        }
        catch { $failed++; Write-Log ('Could not restore {0}\{1}: {2}' -f $c.Path, $c.Name, $_.Exception.Message) 'FAIL' }
    }

    if ($failed -eq 0) {
        Move-Item -LiteralPath $f.FullName -Destination (Join-Path $Script:RestoredDir $f.Name) -Force
        Write-Log 'Session restored.' 'OK'
    }
    else { Write-Log 'Some values could not be restored (HKLM items need Administrator). Session kept so you can retry.' 'WARN' }
    Write-Host '  A restart or sign-out may be needed for everything to take effect.' -ForegroundColor Gray
}


# ===== GUI =====
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName Microsoft.VisualBasic
$Script:ThemeHex = @{ Green='#00E5FF'; Cyan='#00E5FF'; Blue='#4FC3F7'; Magenta='#E040FB'; Red='#FF5252'; Yellow='#FFD740'; White='#FFFFFF' }
$Script:Fonts    = 'Segoe UI', 'Consolas', 'Verdana', 'Georgia', 'Trebuchet MS', 'Comic Sans MS', 'Impact'
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="M1hazys Tweaks" Width="1080" Height="760" MinWidth="860" MinHeight="600" WindowStartupLocation="CenterScreen" Background="#0D0F17" Foreground="#E8EAF6">
<Window.Resources>
 <SolidColorBrush x:Key="Accent" Color="#00E5FF"/><SolidColorBrush x:Key="Btn" Color="#22273D"/>
 <Style x:Key="B" TargetType="Button"><Setter Property="Foreground" Value="White"/><Setter Property="Background" Value="{DynamicResource Btn}"/><Setter Property="Padding" Value="20,11"/><Setter Property="Margin" Value="0,0,10,10"/><Setter Property="Cursor" Value="Hand"/><Setter Property="HorizontalAlignment" Value="Left"/>
  <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
   <Border Name="b" Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}" CornerRadius="8" BorderThickness="2" BorderBrush="Transparent" RenderTransformOrigin="0.5,0.5"><Border.RenderTransform><ScaleTransform/></Border.RenderTransform><ContentPresenter HorizontalAlignment="Center"/></Border>
   <ControlTemplate.Triggers>
    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger>
    <EventTrigger RoutedEvent="MouseEnter"><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="b" Storyboard.TargetProperty="RenderTransform.ScaleX" To="1.05" Duration="0:0:0.12"/><DoubleAnimation Storyboard.TargetName="b" Storyboard.TargetProperty="RenderTransform.ScaleY" To="1.05" Duration="0:0:0.12"/></Storyboard></BeginStoryboard></EventTrigger>
    <EventTrigger RoutedEvent="MouseLeave"><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="b" Storyboard.TargetProperty="RenderTransform.ScaleX" To="1" Duration="0:0:0.12"/><DoubleAnimation Storyboard.TargetName="b" Storyboard.TargetProperty="RenderTransform.ScaleY" To="1" Duration="0:0:0.12"/></Storyboard></BeginStoryboard></EventTrigger>
   </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
 <Style x:Key="Swatch" TargetType="Button"><Setter Property="Width" Value="30"/><Setter Property="Height" Value="30"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Ellipse Fill="{TemplateBinding Background}" Stroke="White"/></ControlTemplate></Setter.Value></Setter></Style>
 <Style TargetType="TabItem"><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TabItem">
<Grid Width="176" Height="54" Margin="0,0,16,10" Background="Transparent">
 <Border Name="hover" CornerRadius="12" Background="#2A3050" Opacity="0"/>
 <Border Name="on" CornerRadius="12" Background="{DynamicResource Accent}" Opacity="0" RenderTransformOrigin="0,0.5"><Border.RenderTransform><ScaleTransform x:Name="grow" ScaleX="0"/></Border.RenderTransform></Border>
 <Border Name="edge" Width="5" CornerRadius="3" Margin="0,12" HorizontalAlignment="Left" Background="{DynamicResource Accent}" Opacity="0"/>
 <StackPanel Name="row" Orientation="Horizontal" VerticalAlignment="Center" Margin="18,0,0,0"><StackPanel.RenderTransform><TranslateTransform x:Name="nudge"/></StackPanel.RenderTransform>
  <TextBlock Text="{TemplateBinding Tag}" FontFamily="Segoe MDL2 Assets" FontSize="20" VerticalAlignment="Center" Width="34"/>
  <TextBlock Text="{TemplateBinding Header}" FontSize="16" FontWeight="Bold" FontStyle="Italic" VerticalAlignment="Center"/></StackPanel>
</Grid>
<ControlTemplate.Triggers>
 <Trigger Property="IsMouseOver" Value="True"><Trigger.EnterActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="hover" Storyboard.TargetProperty="Opacity" To="0.8" Duration="0:0:0.2"/><DoubleAnimation Storyboard.TargetName="nudge" Storyboard.TargetProperty="X" To="8" Duration="0:0:0.2"/></Storyboard></BeginStoryboard></Trigger.EnterActions><Trigger.ExitActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="hover" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/><DoubleAnimation Storyboard.TargetName="nudge" Storyboard.TargetProperty="X" To="0" Duration="0:0:0.2"/></Storyboard></BeginStoryboard></Trigger.ExitActions></Trigger>
 <Trigger Property="IsSelected" Value="True"><Trigger.EnterActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="on" Storyboard.TargetProperty="Opacity" To="0.28" Duration="0:0:0.2"/><DoubleAnimation Storyboard.TargetName="grow" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.2"/><DoubleAnimation Storyboard.TargetName="edge" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.2"/></Storyboard></BeginStoryboard></Trigger.EnterActions><Trigger.ExitActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="on" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/><DoubleAnimation Storyboard.TargetName="grow" Storyboard.TargetProperty="ScaleX" To="0" Duration="0:0:0.2"/><DoubleAnimation Storyboard.TargetName="edge" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/></Storyboard></BeginStoryboard></Trigger.ExitActions></Trigger>
</ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
<Style x:Key="Tweak" TargetType="CheckBox"><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
<Border Name="card" Background="#C0171A28" CornerRadius="12" Padding="16,12" BorderThickness="2" BorderBrush="#2C3250"><DockPanel>
 <Grid DockPanel.Dock="Right" Width="58" Height="30" Margin="14,0,0,0"><Border Name="track" CornerRadius="15" Background="#2C3250"/><Border Name="fill" CornerRadius="15" Background="{DynamicResource Accent}" Opacity="0"/><Ellipse Width="22" Height="22" Fill="White" HorizontalAlignment="Left" Margin="4,0"><Ellipse.RenderTransform><TranslateTransform x:Name="knob"/></Ellipse.RenderTransform></Ellipse></Grid>
 <ContentPresenter VerticalAlignment="Center"/></DockPanel></Border>
<ControlTemplate.Triggers>
 <Trigger Property="IsChecked" Value="True"><Setter TargetName="card" Property="BorderBrush" Value="{DynamicResource Accent}"/>
  <Trigger.EnterActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="knob" Storyboard.TargetProperty="X" To="28" Duration="0:0:0.2" /><DoubleAnimation Storyboard.TargetName="fill" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.2" /></Storyboard></BeginStoryboard></Trigger.EnterActions><Trigger.ExitActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="knob" Storyboard.TargetProperty="X" To="0" Duration="0:0:0.2" /><DoubleAnimation Storyboard.TargetName="fill" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2" /></Storyboard></BeginStoryboard></Trigger.ExitActions></Trigger>
 <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="card" Property="Background" Value="#E022273D"/></Trigger>
 <Trigger Property="IsEnabled" Value="False"><Setter TargetName="card" Property="Opacity" Value="0.45"/></Trigger>
</ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
<Style TargetType="ComboBoxItem"><Setter Property="Foreground" Value="Black"/></Style></Window.Resources>
<Grid>
 <Image Name="Pic" Stretch="UniformToFill" Opacity="0.3" IsHitTestVisible="False"/>
 <Canvas Name="Stripes" IsHitTestVisible="False" ClipToBounds="True"><Rectangle Canvas.Left="80" Canvas.Top="-200" Width="60" Height="1400" Fill="{DynamicResource Accent}" Opacity="0.05" RenderTransformOrigin="0.5,0.5"><Rectangle.RenderTransform><TransformGroup><RotateTransform Angle="24"/><TranslateTransform/></TransformGroup></Rectangle.RenderTransform></Rectangle><Rectangle Canvas.Left="330" Canvas.Top="-200" Width="14" Height="1400" Fill="{DynamicResource Accent}" Opacity="0.05" RenderTransformOrigin="0.5,0.5"><Rectangle.RenderTransform><TransformGroup><RotateTransform Angle="24"/><TranslateTransform/></TransformGroup></Rectangle.RenderTransform></Rectangle><Rectangle Canvas.Left="560" Canvas.Top="-200" Width="120" Height="1400" Fill="{DynamicResource Accent}" Opacity="0.05" RenderTransformOrigin="0.5,0.5"><Rectangle.RenderTransform><TransformGroup><RotateTransform Angle="24"/><TranslateTransform/></TransformGroup></Rectangle.RenderTransform></Rectangle><Rectangle Canvas.Left="850" Canvas.Top="-200" Width="30" Height="1400" Fill="{DynamicResource Accent}" Opacity="0.05" RenderTransformOrigin="0.5,0.5"><Rectangle.RenderTransform><TransformGroup><RotateTransform Angle="24"/><TranslateTransform/></TransformGroup></Rectangle.RenderTransform></Rectangle><Rectangle Canvas.Left="1100" Canvas.Top="-200" Width="70" Height="1400" Fill="{DynamicResource Accent}" Opacity="0.05" RenderTransformOrigin="0.5,0.5"><Rectangle.RenderTransform><TransformGroup><RotateTransform Angle="24"/><TranslateTransform/></TransformGroup></Rectangle.RenderTransform></Rectangle></Canvas>
 <Grid Margin="22"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="150"/></Grid.RowDefinitions>
  <TextBlock Name="Logo1" Text="M1HAZYS TWEAKS" FontSize="30" FontWeight="Black" FontStyle="Italic" Margin="0,0,0,10"/>
  <TabControl Name="Tabs" TabStripPlacement="Left" Grid.Row="1" Background="Transparent" BorderThickness="0" Padding="0">
   <TabItem Header="HOME" Tag="&#xE80F;"><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><StackPanel Grid.Row="1"><StackPanel Orientation="Horizontal"><Border Background="#171A28" CornerRadius="12" Padding="16" Margin="0,0,12,0" Width="220"><StackPanel><TextBlock Text="CPU USAGE" Foreground="#8A90B5"/><TextBlock Name="CpuText" Text="--%" FontSize="28" FontWeight="Bold"/></StackPanel></Border><Border Background="#171A28" CornerRadius="12" Padding="16" Margin="0,0,12,0" Width="220"><StackPanel><TextBlock Text="MEMORY" Foreground="#8A90B5"/><TextBlock Name="RamText" Text="-- GB" FontSize="28" FontWeight="Bold"/></StackPanel></Border></StackPanel><Canvas Name="Chart" Height="90" Margin="0,18" ClipToBounds="True"><Polyline Name="ChartLine" StrokeThickness="2"/></Canvas><Button Name="Analyze" Content="Check my PC" Style="{StaticResource B}" /></StackPanel><StackPanel Margin="0,0,0,14"><TextBlock Text="HOME" FontSize="26" FontWeight="Black" FontStyle="Italic"/><TextBlock Text="Your PC at a glance" Foreground="#8A90B5"/></StackPanel></Grid></TabItem>
   <TabItem Header="TWEAKS" Tag="&#xE945;"><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><DockPanel Grid.Row="1"><WrapPanel DockPanel.Dock="Top"><Button Name="All" Content="Tick all" Style="{StaticResource B}" /><Button Name="None" Content="Untick all" Style="{StaticResource B}" /><Button Name="Apply" Content="Apply ticked tweaks" Style="{StaticResource B}" Background="#5E35B1"/><Button Name="Undo" Content="Undo last changes" Style="{StaticResource B}" /></WrapPanel><ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Name="List"/></ScrollViewer></DockPanel><StackPanel Margin="0,0,0,14"><TextBlock Text="TWEAKS" FontSize="26" FontWeight="Black" FontStyle="Italic"/><TextBlock Text="Flip the switches, then press Apply" Foreground="#8A90B5"/></StackPanel></Grid></TabItem>
   <TabItem Header="TOOLS" Tag="&#xE90F;"><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><WrapPanel Grid.Row="1" VerticalAlignment="Top"><Button Name="Clean" Style="{StaticResource B}" Width="230" Height="110" Margin="0,0,14,14"><StackPanel><TextBlock Text="&#xE74D;" FontFamily="Segoe MDL2 Assets" FontSize="28" HorizontalAlignment="Center" Foreground="{DynamicResource Accent}"/><TextBlock Text="Clean temp files" FontSize="15" FontWeight="Bold" HorizontalAlignment="Center" Margin="0,8,0,2"/><TextBlock Text="Free up disk space" FontSize="11" Opacity="0.65" HorizontalAlignment="Center"/></StackPanel></Button><Button Name="Mem" Style="{StaticResource B}" Width="230" Height="110" Margin="0,0,14,14"><StackPanel><TextBlock Text="&#xE950;" FontFamily="Segoe MDL2 Assets" FontSize="28" HorizontalAlignment="Center" Foreground="{DynamicResource Accent}"/><TextBlock Text="Memory optimizer" FontSize="15" FontWeight="Bold" HorizontalAlignment="Center" Margin="0,8,0,2"/><TextBlock Text="See and trim RAM use" FontSize="11" Opacity="0.65" HorizontalAlignment="Center"/></StackPanel></Button><Button Name="Mac" Style="{StaticResource B}" Width="230" Height="110" Margin="0,0,14,14"><StackPanel><TextBlock Text="&#xE839;" FontFamily="Segoe MDL2 Assets" FontSize="28" HorizontalAlignment="Center" Foreground="{DynamicResource Accent}"/><TextBlock Text="MAC changer" FontSize="15" FontWeight="Bold" HorizontalAlignment="Center" Margin="0,8,0,2"/><TextBlock Text="Change or restore an adapter" FontSize="11" Opacity="0.65" HorizontalAlignment="Center"/></StackPanel></Button><Button Name="Potato" Style="{StaticResource B}" Width="230" Height="110" Margin="0,0,14,14"><StackPanel><TextBlock Text="&#xE7FC;" FontFamily="Segoe MDL2 Assets" FontSize="28" HorizontalAlignment="Center" Foreground="{DynamicResource Accent}"/><TextBlock Text="Potato graphics" FontSize="15" FontWeight="Bold" HorizontalAlignment="Center" Margin="0,8,0,2"/><TextBlock Text="Fortnite on lowest settings" FontSize="11" Opacity="0.65" HorizontalAlignment="Center"/></StackPanel></Button><Button Name="Unpotato" Style="{StaticResource B}" Width="230" Height="110" Margin="0,0,14,14"><StackPanel><TextBlock Text="&#xE777;" FontFamily="Segoe MDL2 Assets" FontSize="28" HorizontalAlignment="Center" Foreground="{DynamicResource Accent}"/><TextBlock Text="Restore graphics" FontSize="15" FontWeight="Bold" HorizontalAlignment="Center" Margin="0,8,0,2"/><TextBlock Text="Put Fortnite settings back" FontSize="11" Opacity="0.65" HorizontalAlignment="Center"/></StackPanel></Button><StackPanel Orientation="Horizontal" Width="900" Margin="0,8,0,0"><TextBlock Text="Auto memory clean (while this app is open):  " VerticalAlignment="Center"/><ComboBox Name="Auto" Width="140" Height="30" SelectedIndex="0"><ComboBoxItem Content="Off"/><ComboBoxItem Content="Every 5 min"/><ComboBoxItem Content="Every 10 min"/><ComboBoxItem Content="Every 30 min"/></ComboBox></StackPanel></WrapPanel><StackPanel Margin="0,0,0,14"><TextBlock Text="TOOLS" FontSize="26" FontWeight="Black" FontStyle="Italic"/><TextBlock Text="Cleanup and extras" Foreground="#8A90B5"/></StackPanel></Grid></TabItem>
   <TabItem Header="SETTINGS" Tag="&#xE713;"><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto"><WrapPanel><Border Width="360" Margin="0,0,14,14" Padding="18" CornerRadius="14" Background="#C0171A28" BorderThickness="0,3,0,0" BorderBrush="{DynamicResource Accent}"><StackPanel><TextBlock Text="THEMES" FontSize="18" FontWeight="Bold" FontStyle="Italic"/><WrapPanel Name="Swatches" Orientation="Horizontal" Margin="0,12,0,0"/><TextBlock Text="Your accent color" Margin="0,10,0,2" Foreground="#8A90B5"/><Slider Name="HueA" Minimum="0" Maximum="360" Value="0" IsMoveToPointEnabled="True"/><TextBlock Text="Your background" Margin="0,10,0,2" Foreground="#8A90B5"/><Slider Name="HueB" Minimum="0" Maximum="360" Value="0" IsMoveToPointEnabled="True"/></StackPanel></Border><Border Width="360" Margin="0,0,14,14" Padding="18" CornerRadius="14" Background="#C0171A28" BorderThickness="0,3,0,0" BorderBrush="{DynamicResource Accent}"><StackPanel><TextBlock Text="LOOK" FontSize="18" FontWeight="Bold" FontStyle="Italic"/><TextBlock Text="Button color" Margin="0,10,0,2" Foreground="#8A90B5"/><Slider Name="BtnHue" Minimum="0" Maximum="360" Value="230" IsMoveToPointEnabled="True"/><TextBlock Text="Text tint" Margin="0,10,0,2" Foreground="#8A90B5"/><Slider Name="TextHue" Minimum="0" Maximum="360" Value="230" IsMoveToPointEnabled="True"/><TextBlock Text="Interface size" Margin="0,10,0,2" Foreground="#8A90B5"/><Slider Name="Zoom" Minimum="0.8" Maximum="1.3" Value="1" IsMoveToPointEnabled="True"/><TextBlock Text="Font" Margin="0,10,0,4" Foreground="#8A90B5"/><ComboBox Name="FontPicker" Height="30"/><WrapPanel Margin="0,12,0,0"><Button Name="Pick" Content="Background picture" Style="{StaticResource B}"/><Button Name="NoPic" Content="Remove picture" Style="{StaticResource B}"/></WrapPanel></StackPanel></Border><Border Width="360" Margin="0,0,14,14" Padding="18" CornerRadius="14" Background="#C0171A28" BorderThickness="0,3,0,0" BorderBrush="{DynamicResource Accent}"><StackPanel><TextBlock Text="MOUSE &amp; MOTION" FontSize="18" FontWeight="Bold" FontStyle="Italic"/><CheckBox Name="MouseFx" Content="Mouse effects" IsChecked="True" Style="{StaticResource Tweak}" Margin="0,8,0,0"/><TextBlock Text="Mouse effect" Margin="0,10,0,0" Foreground="#8A90B5"/><ComboBox Name="MouseStyle" Height="30" Margin="0,4,0,0" SelectedIndex="0"><ComboBoxItem Content="Comet"/><ComboBoxItem Content="Spark shower"/><ComboBoxItem Content="Constellation"/><ComboBoxItem Content="Orbit"/><ComboBoxItem Content="Bubbles"/><ComboBoxItem Content="Lightning"/></ComboBox><TextBlock Text="Effect amount" Margin="0,10,0,0" Foreground="#8A90B5"/><Slider Name="Amount" Minimum="0.5" Maximum="2" Value="1" IsMoveToPointEnabled="True"/><TextBlock Text="Background animation" Margin="0,10,0,0" Foreground="#8A90B5"/><ComboBox Name="BackStyle" Height="30" Margin="0,4,0,0" SelectedIndex="0"><ComboBoxItem Content="Aurora"/><ComboBoxItem Content="Warp stars"/><ComboBoxItem Content="Synth grid"/><ComboBoxItem Content="Digital rain"/><ComboBoxItem Content="None"/></ComboBox><CheckBox Name="ShowStripes" Content="Moving stripes" IsChecked="True" Style="{StaticResource Tweak}" Margin="0,8,0,0"/><TextBlock Text="Stripe strength" Margin="0,10,0,2" Foreground="#8A90B5"/><Slider Name="StripeFade" Minimum="0" Maximum="0.25" Value="0.05" IsMoveToPointEnabled="True"/><TextBlock Text="Stripe speed" Margin="0,10,0,2" Foreground="#8A90B5"/><Slider Name="StripeSpeed" Minimum="0" Maximum="4" Value="1" IsMoveToPointEnabled="True"/><CheckBox Name="ShowGlow" Content="Title glow" IsChecked="True" Style="{StaticResource Tweak}" Margin="0,8,0,0"/></StackPanel></Border><Border Width="360" Margin="0,0,14,14" Padding="18" CornerRadius="14" Background="#C0171A28" BorderThickness="0,3,0,0" BorderBrush="{DynamicResource Accent}"><StackPanel><TextBlock Text="APP" FontSize="18" FontWeight="Bold" FontStyle="Italic"/><CheckBox Name="ShowSplash" Content="Loading screen" IsChecked="True" Style="{StaticResource Tweak}" Margin="0,8,0,0"/><CheckBox Name="ShowLog" Content="Log box" IsChecked="True" Style="{StaticResource Tweak}" Margin="0,8,0,0"/><CheckBox Name="OnTop" Content="Keep window on top" IsChecked="False" Style="{StaticResource Tweak}" Margin="0,8,0,0"/><WrapPanel Margin="0,14,0,0"><Button Name="Reset" Content="Reset all" Style="{StaticResource B}"/></WrapPanel></StackPanel></Border></WrapPanel></ScrollViewer><StackPanel Margin="0,0,0,14"><TextBlock Text="SETTINGS" FontSize="26" FontWeight="Black" FontStyle="Italic"/><TextBlock Text="Make it yours" Foreground="#8A90B5"/></StackPanel></Grid></TabItem>
  </TabControl>
  <TextBox Name="Out" Grid.Row="2" Margin="0,12,0,0" Padding="10" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" Background="#07080D" BorderBrush="#2C3250"/>
 </Grid>
 <Grid Name="Splash" Background="#07080D" ClipToBounds="True">
 <Grid><Ellipse Width="520" Height="520" Stroke="{DynamicResource Accent}" StrokeThickness="5" StrokeDashArray="30 12" Opacity="0.25" RenderTransformOrigin="0.5,0.5"><Ellipse.RenderTransform><RotateTransform/></Ellipse.RenderTransform><Ellipse.Triggers><EventTrigger RoutedEvent="Loaded"><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetProperty="RenderTransform.Angle" From="0" To="360" Duration="0:0:9" RepeatBehavior="Forever"/></Storyboard></BeginStoryboard></EventTrigger></Ellipse.Triggers></Ellipse><Ellipse Width="450" Height="450" Stroke="{DynamicResource Accent}" StrokeThickness="5" StrokeDashArray="8 6" Opacity="0.5" RenderTransformOrigin="0.5,0.5"><Ellipse.RenderTransform><RotateTransform/></Ellipse.RenderTransform><Ellipse.Triggers><EventTrigger RoutedEvent="Loaded"><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetProperty="RenderTransform.Angle" From="0" To="-360" Duration="0:0:6" RepeatBehavior="Forever"/></Storyboard></BeginStoryboard></EventTrigger></Ellipse.Triggers></Ellipse><Ellipse Width="390" Height="390" Stroke="{DynamicResource Accent}" StrokeThickness="5" StrokeDashArray="60 25" Opacity="0.9" RenderTransformOrigin="0.5,0.5"><Ellipse.RenderTransform><RotateTransform/></Ellipse.RenderTransform><Ellipse.Triggers><EventTrigger RoutedEvent="Loaded"><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetProperty="RenderTransform.Angle" From="0" To="360" Duration="0:0:2.5" RepeatBehavior="Forever"/></Storyboard></BeginStoryboard></EventTrigger></Ellipse.Triggers></Ellipse></Grid>
 <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" Width="300">
  <TextBlock Name="Title" Text="M1HAZYS" FontSize="62" FontWeight="Black" FontStyle="Italic" HorizontalAlignment="Center"><TextBlock.RenderTransform><TranslateTransform/></TextBlock.RenderTransform></TextBlock>
  <TextBlock Text="T W E A K S" FontSize="20" Foreground="{DynamicResource Accent}" HorizontalAlignment="Center"/>
  <TextBlock Text="{Binding Value, ElementName=Bar, StringFormat={}{0:0}%}" FontSize="34" FontWeight="Bold" HorizontalAlignment="Center" Margin="0,14"/>
  <ProgressBar Name="Bar" Height="6" Maximum="100" BorderThickness="0" Background="#22273D" Foreground="{DynamicResource Accent}"/>
  <TextBlock Name="Step" Text="Starting" Foreground="#8A90B5" HorizontalAlignment="Center" Margin="0,10"/>
 </StackPanel>
</Grid>
<Canvas Name="Fx" IsHitTestVisible="False" ClipToBounds="True"/>
</Grid></Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$out = $win.FindName('Out'); $list = $win.FindName('List'); $logo1 = $win.FindName('Logo1'); $sw = $win.FindName('Swatches')
$fontPicker = $win.FindName('FontPicker'); $cpuText = $win.FindName('CpuText'); $ramText = $win.FindName('RamText')
$chartLine = $win.FindName('ChartLine'); $chart = $win.FindName('Chart')

function Write-Host {
    param($Object = '', $ForegroundColor)
    $out.Dispatcher.Invoke([Action]{
        $out.AppendText("$Object`r`n"); $out.ScrollToEnd()
    })
}
function Confirm-Action {
    param([string]$Prompt)
    return ([Windows.MessageBox]::Show($win, $Prompt, "M1hazys Tweaks", 'YesNo', 'Question') -eq 'Yes')
}
function Set-Accent([string]$name) {
    $Script:Accent = $name
    Save-Prefs
    if ($name -eq 'Custom') {
        Set-Colors (ConvertFrom-Hue $win.FindName('HueA').Value 1) (ConvertFrom-Hue $win.FindName('HueB').Value 0.11)
    } else {
        Set-Colors $Script:ThemeHex[$name] $Script:ThemeBg[$name]
    }
}
function ConvertFrom-Hue([double]$h, [double]$v) {
    $c = foreach ($n in 5, 3, 1) {
        $k = ($n + $h / 60) % 6
        [int](255 * $v * (1 - 0.85 * [math]::Max(0, [math]::Min([math]::Min($k, 4 - $k), 1))))
    }
    '#{0:X2}{1:X2}{2:X2}' -f $c[0], $c[1], $c[2]
}
function Set-Colors([string]$accent, [string]$back) {
    $conv = [Windows.Media.BrushConverter]::new()
    $win.Resources['Accent'] = $conv.ConvertFromString($accent)
    $win.Background = $conv.ConvertFromString($back)
    $win.FindName('Splash').Background = $win.Background
    $logo1.Foreground = $accent; $out.Foreground = $accent; $chartLine.Stroke = $accent
    $glow = New-Object Windows.Media.Effects.DropShadowEffect
    $glow.Color = [Windows.Media.ColorConverter]::ConvertFromString($accent)
    $glow.ShadowDepth = 0; $glow.BlurRadius = 10
    $logo1.Effect = $(if ($win.FindName('ShowGlow').IsChecked) { $glow } else { $null })
    $pulse = New-Object Windows.Media.Animation.DoubleAnimation(4, 28, [Windows.Duration][TimeSpan]::FromSeconds(1.4))
    $pulse.AutoReverse = $true
    $pulse.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    $glow.BeginAnimation([Windows.Media.Effects.DropShadowEffect]::BlurRadiusProperty, $pulse)
}
function Set-Font([string]$name) {
    $Script:FontName = $name
    Save-Prefs
    $win.FontFamily = $name
}
function Save-Prefs {
    Set-Content -LiteralPath (Join-Path $Script:Root 'theme.txt') -Value @($Script:Accent, $Script:FontName)
}
$Script:ThemeHex = [ordered]@{ Cyan='#00E5FF'; Ember='#FF9433'; Toxic='#7CFF4F'; Synthwave='#FF3DCD'; Blood='#FF3B52'; Royal='#A78BFA'; Ice='#BFE3FF'; Gold='#FFD447' }
$Script:ThemeBg = @{ Cyan='#0D0F17'; Ember='#120C07'; Toxic='#081008'; Synthwave='#150A22'; Blood='#14080A'; Royal='#0F0B1E'; Ice='#0A121C'; Gold='#121006' }
$Script:Colors = @($Script:ThemeHex.Keys)
$saved = @(Get-Content -LiteralPath (Join-Path $Script:Root 'custom.txt') -ErrorAction SilentlyContinue)
if ($saved.Count -eq 2) { $win.FindName('HueA').Value = [double]$saved[0]; $win.FindName('HueB').Value = [double]$saved[1] }
foreach ($name in $Script:Colors) {
    $b = New-Object Windows.Controls.Button
    $b.Style = $win.FindResource('Swatch'); $b.Background = $Script:ThemeHex[$name]; $b.ToolTip = $name
    $b.Add_Click({ param($s,$e) Set-Accent $s.ToolTip }.GetNewClosure())
    [void]$sw.Children.Add($b)
}
foreach ($f in $Script:Fonts) { [void]$fontPicker.Items.Add($f) }
$fontPicker.Add_SelectionChanged({ if ($fontPicker.SelectedItem) { Set-Font $fontPicker.SelectedItem } })

function Update-List {
    $list.Children.Clear()
    foreach ($t in $Script:Tweaks) {
        $state = Get-TweakState $t
        $cb = New-Object Windows.Controls.CheckBox
        $text = New-Object Windows.Controls.TextBlock
        $text.TextWrapping = 'Wrap'
        $text.Inlines.Add((New-Object Windows.Documents.Run(('{0}   [{1}]' -f $t.Label, $state))))
        $text.Inlines.Add((New-Object Windows.Documents.LineBreak))
        $why = New-Object Windows.Documents.Run($t.Reason)
        $why.FontSize = 11; $why.Foreground = '#9AA0C3'
        $text.Inlines.Add($why)
        $cb.Content = $text
        $cb.Tag = $t
        $cb.Style = $win.FindResource('Tweak')
        $cb.Foreground = [Windows.Media.Brushes]::White
        $cb.Margin = '0,4,0,4'
        $cb.IsEnabled = ($state -ne 'already set') -and ($Script:IsAdmin -or -not $t.Admin) -and (-not $t.Condition -or (& $t.Condition))
        [void]$list.Children.Add($cb)
    }
}
function Invoke-SelectedTweaks {
    $chosen = @($list.Children | Where-Object { $_.IsChecked } | ForEach-Object { $_.Tag })
    if ($chosen.Count -eq 0) { Write-Host '  Tick at least one tweak first.'; return }
    $text = ($chosen | ForEach-Object { "{0}`n{1}" -f $_.Label, $_.Reason }) -join "`n`n"
    if (-not (Confirm-Action "$text`n`nApply these?")) { return }
    if (-not (Ensure-RestorePoint)) { Write-Host '  Cancelled.'; return }
    $session = @{ Id = (Get-Date -Format 'yyyyMMdd-HHmmss'); Changes = @() }
    try {
        foreach ($t in $chosen) {
            try {
                foreach ($i in $t.Items) { [void](Set-RegSafe $i $session) }
                Write-Host ('  {0}: checked after writing -> {1}' -f $t.Label, (Get-TweakState $t))
                if ($t.Reboot)  { Write-Host '  Restart the PC for this to take effect.' }
                if ($t.SignOut) { Write-Host '  Sign out and back in for this to take effect.' }
            }
            catch { Write-Host ('  {0}: {1}' -f $t.Label, $_.Exception.Message) }
        }
    }
    finally { Save-Session $session }
}
function Invoke-MacGui {
    if (-not $Script:IsAdmin) { Write-Host '  Needs Administrator.'; return }
    $nics = @(Get-NetAdapter -Physical | Sort-Object Name)
    if ($nics.Count -eq 0) { Write-Host '  No network adapters found.'; return }
    $menu = ($nics | ForEach-Object -Begin { $i = 0 } -Process { $i++; "[$i] $($_.Name)  $($_.MacAddress)" })
    $pick = [Microsoft.VisualBasic.Interaction]::InputBox(($menu -join "`n") + "`n`nType the adapter number:", "M1hazys Tweaks", '1')
    $n = 0
    if (-not [int]::TryParse($pick, [ref]$n) -or $n -lt 1 -or $n -gt $nics.Count) { return }
    $name = $nics[$n - 1].Name
    $mode = [Microsoft.VisualBasic.Interaction]::InputBox("Type R for a random MAC, or O to restore the original:", "M1hazys Tweaks", 'R').Trim().ToLower()
    if ($mode -ne 'r' -and $mode -ne 'o') { return }
    if (-not (Confirm-Action 'Your connection will drop for a few seconds. Continue?')) { return }
    try {
    if ($mode -eq 'r') {
        $bytes = @('02') + (1..5 | ForEach-Object { '{0:X2}' -f (Get-Random -Maximum 256) })
        Set-NetAdapter -Name $name -MacAddress ($bytes -join '-') -Confirm:$false
    } else {
        Reset-NetAdapterAdvancedProperty -Name $name -RegistryKeyword 'NetworkAddress'
        Restart-NetAdapter -Name $name -Confirm:$false
    }
    } catch {
        Write-Host ('  {0} does not allow its MAC to be changed this way (driver limit).' -f $name)
        Write-Host '  For Wi-Fi, use Windows Settings > Network & internet > Wi-Fi > Random hardware addresses.'
        return
    }
    Start-Sleep -Seconds 3
    Write-Host ('  MAC is now {0}' -f (Get-NetAdapter -Name $name).MacAddress)
}
function Get-FreeMB {
    [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB)
}
function Invoke-MemoryOptimizer {
    Write-Host ''
    Write-Host ('  Free RAM: {0} MB' -f (Get-FreeMB)) -ForegroundColor $Script:Accent
    Write-Host '  Biggest RAM users:'
    Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 8 | ForEach-Object {
        Write-Host ('    {0,-30} {1,7:N0} MB' -f $_.ProcessName, ($_.WorkingSet64 / 1MB))
    }
    if (-not (Confirm-Action 'Free RAM now? Apps may be slow for a moment afterwards.')) { return }
    if (-not ('M1Hazys.Mem' -as [type])) {
        Add-Type -Namespace M1Hazys -Name Mem -MemberDefinition '[DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr h);'
    }
    foreach ($p in Get-Process) {
        try { [void][M1Hazys.Mem]::EmptyWorkingSet($p.Handle) } catch { }
    }
    Start-Sleep -Seconds 2
    Write-Host ('  Free RAM now: {0} MB' -f (Get-FreeMB)) -ForegroundColor $Script:Accent
}
$Script:FnIni = Join-Path $env:LOCALAPPDATA 'FortniteGame\Saved\Config\WindowsClient\GameUserSettings.ini'
function Set-Potato {
    if (-not (Test-Path -LiteralPath $Script:FnIni)) { Write-Host '  Fortnite settings not found. Open Fortnite once, then close it.'; return }
    if (Get-Process -Name 'FortniteClient*' -ErrorAction SilentlyContinue) { Write-Host '  Close Fortnite first.'; return }
    if (-not (Confirm-Action 'Set Fortnite graphics to the lowest, with 3D resolution at 70%? Your current settings are backed up.')) { return }
    $backup = "$($Script:FnIni).m1backup"
    if (-not (Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $Script:FnIni -Destination $backup }
    $count = 0
    $lines = foreach ($line in [IO.File]::ReadAllLines($Script:FnIni)) {
        if ($line -match '^sg\.ResolutionQuality=') { $count++; 'sg.ResolutionQuality=70' }
        elseif ($line -match '^(sg\.\w+Quality)=') { $count++; "$($Matches[1])=0" }
        else { $line }
    }
    if ($count -eq 0) { Write-Host '  No graphics settings found in the file. Nothing changed.'; return }
    [IO.File]::WriteAllLines($Script:FnIni, [string[]]$lines)
    Write-Host ('  Potato mode on: {0} graphics settings lowered. Start Fortnite to see it.' -f $count)
}
function Restore-Potato {
    $backup = "$($Script:FnIni).m1backup"
    if (-not (Test-Path -LiteralPath $backup)) { Write-Host '  No Fortnite backup to restore.'; return }
    if (Get-Process -Name 'FortniteClient*' -ErrorAction SilentlyContinue) { Write-Host '  Close Fortnite first.'; return }
    Move-Item -LiteralPath $backup -Destination $Script:FnIni -Force
    Write-Host '  Your old Fortnite graphics are back.'
}
function Invoke-Button {
    param([scriptblock]$Action)
    $win.IsEnabled = $false
    try { & $Action; Update-List }
    catch { Write-Host ('  Unexpected error: {0}' -f $_.Exception.Message) }
    finally { $win.IsEnabled = $true }
}

# ---- live CPU/RAM dashboard (updates once a second) ----
$Script:CpuSamples = New-Object System.Collections.Generic.List[double]
$Script:CpuCounter = $null
try { $Script:CpuCounter = New-Object System.Diagnostics.PerformanceCounter('Processor', '% Processor Time', '_Total') } catch { }
function Update-Dashboard {
    try {
        $cpu = if ($Script:CpuCounter) { [math]::Round($Script:CpuCounter.NextValue(), 0) } else { 0 }
        $os = Get-CimInstance Win32_OperatingSystem
        $usedGb  = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)
        $totalGb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        $cpuText.Text = "$cpu%"
        $ramText.Text = "$usedGb / $totalGb GB"
        $Script:CpuSamples.Add($cpu)
        if ($Script:CpuSamples.Count -gt 40) { $Script:CpuSamples.RemoveAt(0) }
        $w = $chart.ActualWidth; $h = $chart.ActualHeight
        if ($w -gt 0 -and $Script:CpuSamples.Count -gt 1) {
            $pts = New-Object Windows.Media.PointCollection
            $step = $w / 39
            for ($i = 0; $i -lt $Script:CpuSamples.Count; $i++) {
                $x = $i * $step
                $y = $h - ($Script:CpuSamples[$i] / 100 * $h)
                [void]$pts.Add((New-Object Windows.Point $x, $y))
            }
            $chartLine.Points = $pts
        }
    } catch { }
}
$Script:Timer = New-Object Windows.Threading.DispatcherTimer
$Script:Timer.Interval = [TimeSpan]::FromSeconds(3)
$Script:Timer.Add_Tick({ if ($win.FindName('Tabs').SelectedIndex -eq 0) { Update-Dashboard } })

Initialize-Folders
$Script:IsAdmin = Test-IsAdmin
$prefs = @(Get-Content -LiteralPath (Join-Path $Script:Root 'theme.txt') -ErrorAction SilentlyContinue)
$savedColor = $prefs | Select-Object -First 1
$savedFont  = $prefs | Select-Object -Skip 1 -First 1
Set-Accent $(if (@($Script:Colors) + 'Custom' -contains $savedColor) { $savedColor } else { 'Cyan' })
$Script:FontName = $(if ($Script:Fonts -contains $savedFont) { $savedFont } else { 'Segoe UI' })
$win.FontFamily = $Script:FontName
$fontPicker.SelectedItem = $Script:FontName
$win.FindName('Analyze').Add_Click({ Invoke-Button { $out.Clear(); Show-Analysis } })
$win.FindName('Apply').Add_Click({ Invoke-Button { Invoke-SelectedTweaks } })
$win.FindName('Clean').Add_Click({ Invoke-Button { Invoke-TempCleanup } })
$win.FindName('Mem').Add_Click({ Invoke-Button { Invoke-MemoryOptimizer } })
$win.FindName('Mac').Add_Click({ Invoke-Button { Invoke-MacGui } })
$win.FindName('Potato').Add_Click({ Invoke-Button { Set-Potato } })
$win.FindName('Unpotato').Add_Click({ Invoke-Button { Restore-Potato } })
$win.FindName('Undo').Add_Click({ Invoke-Button { Invoke-Restore } })
Write-Host "  Ready. Tick the tweaks you want, then press Apply."
$win.FindName('All').Add_Click({ foreach ($c in $list.Children) { if ($c.IsEnabled) { $c.IsChecked = $true } } })
$win.FindName('None').Add_Click({ foreach ($c in $list.Children) { $c.IsChecked = $false } })
try {
    Add-Type -Name Shell -Namespace M1 -MemberDefinition '[DllImport("shell32.dll", CharSet=CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);'
    [void][M1.Shell]::SetCurrentProcessExplicitAppUserModelID('M1hazys.Tweaks')
    $win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri((Join-Path $env:M1_DIR 'icon.ico'))))
} catch { }
$win.Add_Loaded({ $Script:Timer.Start(); Update-Dashboard })
function Start-Anim($el, $prop, $from, $to, $ms) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation($from, $to, [Windows.Duration][TimeSpan]::FromMilliseconds($ms))
    $a.EasingFunction = New-Object Windows.Media.Animation.CubicEase
    $el.BeginAnimation($prop, $a)
}
$tabs = $win.FindName('Tabs')
$tabs.Add_SelectionChanged({
    param($src, $e)
    if ($e.OriginalSource -ne $tabs) { return }
    $page = $tabs.SelectedItem.Content
    $page.RenderTransform = New-Object Windows.Media.TranslateTransform
    Start-Anim $page ([Windows.UIElement]::OpacityProperty) 0 1 300
    Start-Anim $page.RenderTransform ([Windows.Media.TranslateTransform]::XProperty) 40 0 300
})
foreach ($id in 'HueA', 'HueB') {
    $win.FindName($id).Add_ValueChanged({
        Set-Content -LiteralPath (Join-Path $Script:Root 'custom.txt') -Value @($win.FindName('HueA').Value, $win.FindName('HueB').Value)
        Set-Accent 'Custom'
    })
}
$i = 0
foreach ($r in $win.FindName('Stripes').Children) {
    $move = New-Object Windows.Media.Animation.DoubleAnimation(-90, 90, [Windows.Duration][TimeSpan]::FromSeconds(5 + $i))
    $move.AutoReverse = $true
    $move.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    $r.RenderTransform.Children[1].BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $move)
    $i++
}
# tweak rows slide in one after another when the Tweaks tab opens
$tabs.Add_SelectionChanged({
    param($src, $e)
    if ($e.OriginalSource -ne $tabs -or $tabs.SelectedIndex -ne 1) { return }
    $delay = 0
    foreach ($row in $list.Children) {
        $row.RenderTransform = New-Object Windows.Media.TranslateTransform
        $a = New-Object Windows.Media.Animation.DoubleAnimation(300, 0, [Windows.Duration][TimeSpan]::FromMilliseconds(350 + $delay))
        $a.EasingFunction = New-Object Windows.Media.Animation.CubicEase
        $row.RenderTransform.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $a)
        $delay += 80
    }
})
function Clear-Ram {
    if (-not ('M1Hazys.Mem' -as [type])) {
        Add-Type -Namespace M1Hazys -Name Mem -MemberDefinition '[DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr h);'
    }
    foreach ($p in Get-Process) { try { [void][M1Hazys.Mem]::EmptyWorkingSet($p.Handle) } catch { } }
    Write-Host ('  {0:HH:mm} auto clean done. Free RAM: {1} MB' -f (Get-Date), (Get-FreeMB))
}
$Script:AutoTimer = New-Object Windows.Threading.DispatcherTimer
$Script:AutoTimer.Add_Tick({ Clear-Ram })
$ui = @{}
$extra = 'BtnHue', 'TextHue', 'StripeFade', 'StripeSpeed', 'ShowLog', 'ShowSplash'
foreach ($id in $extra) { $ui[$id] = $win.FindName($id) }
$Script:Picture = ''
foreach ($id in 'Zoom', 'ShowStripes', 'ShowGlow', 'OnTop', 'Auto') { $ui[$id] = $win.FindName($id) }
$Script:SettingsFile = Join-Path $Script:Root 'settings.json'
function Use-Settings {
    $conv = [Windows.Media.BrushConverter]::new()
    $win.Resources['Btn'] = $conv.ConvertFromString($(if ($ui.BtnHue.Value -eq 230) { '#22273D' } else { ConvertFrom-Hue $ui.BtnHue.Value 0.35 }))
    $win.Foreground = $conv.ConvertFromString($(if ($ui.TextHue.Value -eq 230) { '#E8EAF6' } else { ConvertFrom-Hue $ui.TextHue.Value 1 }))
    foreach ($r in $win.FindName('Stripes').Children) { $r.Opacity = $ui.StripeFade.Value }
    $out.Visibility = $(if ($ui.ShowLog.IsChecked) { 'Visible' } else { 'Collapsed' })
    $out.Parent.RowDefinitions[2].Height = New-Object Windows.GridLength($(if ($ui.ShowLog.IsChecked) { 150 } else { 0 }))
    $pic = $win.FindName('Pic'); $pic.Source = $null
    if ($Script:Picture -and (Test-Path -LiteralPath $Script:Picture)) {
        try { $pic.Source = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri($Script:Picture))) } catch { }
    }
    $win.FindName('Stripes').Visibility = $(if ($ui.ShowStripes.IsChecked) { 'Visible' } else { 'Collapsed' })
    $win.Topmost = [bool]$ui.OnTop.IsChecked
    $win.Content.LayoutTransform = New-Object Windows.Media.ScaleTransform($ui.Zoom.Value, $ui.Zoom.Value)
    $minutes = @(0, 5, 10, 30)[$ui.Auto.SelectedIndex]
    if ($minutes -eq 0) { $Script:AutoTimer.Stop() }
    elseif (-not $Script:AutoTimer.IsEnabled -or $Script:AutoTimer.Interval.TotalMinutes -ne $minutes) {
        $Script:AutoTimer.Stop()
        $Script:AutoTimer.Interval = [TimeSpan]::FromMinutes($minutes)
        $Script:AutoTimer.Start()
        Write-Host ('  Auto memory clean every {0} minutes.' -f $minutes)
    }
}
function Save-Settings {
    Use-Settings
    @{ BtnHue = $ui.BtnHue.Value; TextHue = $ui.TextHue.Value; Fade = $ui.StripeFade.Value; Speed = $ui.StripeSpeed.Value
       Log = [bool]$ui.ShowLog.IsChecked; Splash = [bool]$ui.ShowSplash.IsChecked; Picture = $Script:Picture; Zoom = $ui.Zoom.Value; Stripes = [bool]$ui.ShowStripes.IsChecked; Glow = [bool]$ui.ShowGlow.IsChecked
       OnTop = [bool]$ui.OnTop.IsChecked; Auto = $ui.Auto.SelectedIndex } | ConvertTo-Json | Set-Content -LiteralPath $Script:SettingsFile
}
try {
    $cfg = Get-Content -LiteralPath $Script:SettingsFile -Raw | ConvertFrom-Json
    $ui.Zoom.Value = $cfg.Zoom; $ui.ShowStripes.IsChecked = $cfg.Stripes
    $ui.ShowGlow.IsChecked = $cfg.Glow; $ui.OnTop.IsChecked = $cfg.OnTop; $ui.Auto.SelectedIndex = $cfg.Auto
    if ($null -ne $cfg.BtnHue) {
        $ui.BtnHue.Value = $cfg.BtnHue; $ui.TextHue.Value = $cfg.TextHue; $ui.StripeFade.Value = $cfg.Fade; $ui.StripeSpeed.Value = $cfg.Speed
        $ui.ShowLog.IsChecked = $cfg.Log; $ui.ShowSplash.IsChecked = $cfg.Splash; $Script:Picture = $cfg.Picture
    }
} catch { }
Use-Settings
if (-not $ui.ShowSplash.IsChecked) { $win.FindName('Splash').Visibility = 'Collapsed' }
function Set-StripeSpeed {
    $i = 0
    foreach ($r in $win.FindName('Stripes').Children) {
        $move = $null
        if ($ui.StripeSpeed.Value -gt 0.1) {
            $move = New-Object Windows.Media.Animation.DoubleAnimation(-90, 90, [Windows.Duration][TimeSpan]::FromSeconds((5 + $i) / $ui.StripeSpeed.Value))
            $move.AutoReverse = $true
            $move.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
        }
        $r.RenderTransform.Children[1].BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $move)
        $i++
    }
}
Set-StripeSpeed
foreach ($id in 'BtnHue', 'TextHue', 'StripeFade') { $ui[$id].Add_ValueChanged({ Save-Settings }) }
$ui.StripeSpeed.Add_ValueChanged({ Set-StripeSpeed; Save-Settings })
foreach ($c in $ui.ShowLog, $ui.ShowSplash) { $c.Add_Click({ Save-Settings }) }
$win.FindName('Pick').Add_Click({
    $d = New-Object Microsoft.Win32.OpenFileDialog
    $d.Filter = 'Pictures|*.png;*.jpg;*.jpeg;*.bmp'
    if ($d.ShowDialog()) { $Script:Picture = $d.FileName; Save-Settings }
})
$win.FindName('NoPic').Add_Click({ $Script:Picture = ''; Save-Settings })
$win.FindName('Reset').Add_Click({
    $ui.BtnHue.Value = 230; $ui.TextHue.Value = 230; $ui.StripeFade.Value = 0.05; $ui.StripeSpeed.Value = 1; $ui.Zoom.Value = 1
    foreach ($c in $ui.ShowStripes, $ui.ShowGlow, $ui.ShowLog, $ui.ShowSplash) { $c.IsChecked = $true }
    $ui.OnTop.IsChecked = $false; $ui.Auto.SelectedIndex = 0; $Script:Picture = ''
    Save-Settings; Set-Accent 'Cyan'
})
Set-Accent $Script:Accent
$ui.Zoom.Add_ValueChanged({ Save-Settings })
$ui.Auto.Add_SelectionChanged({ param($src, $e) Save-Settings; $e.Handled = $true })
foreach ($c in $ui.ShowStripes, $ui.OnTop) { $c.Add_Click({ Save-Settings }) }
$ui.ShowGlow.Add_Click({ Save-Settings; Set-Accent $Script:Accent })
$fx = $win.FindName('Fx')
$mouseBox = $win.FindName('MouseFx')
$fxFile = Join-Path $Script:Root 'nomousefx'
$mouseBox.IsChecked = -not (Test-Path -LiteralPath $fxFile)
try {
Add-Type -ReferencedAssemblies PresentationCore, PresentationFramework, WindowsBase, System.Xaml -TypeDefinition (Get-Content -LiteralPath (Join-Path $env:M1_DIR 'fx.cs') -Raw)
$mouseLayer = New-Object M1Fx
$backLayer = New-Object M1Fx
$backLayer.Back = $true
$mainGrid = $win.Content
$mainGrid.Children.Insert(1, $backLayer)
[void]$mainGrid.Children.Add($mouseLayer)
$styleBox = $win.FindName('MouseStyle'); $backBox = $win.FindName('BackStyle'); $amount = $win.FindName('Amount')
$fxSettings = Join-Path $Script:Root 'effects.txt'
$v = @(Get-Content -LiteralPath $fxSettings -ErrorAction SilentlyContinue)
if ($v.Count -eq 3) { $styleBox.SelectedIndex = [int]$v[0]; $backBox.SelectedIndex = [int]$v[1]; $amount.Value = [double]$v[2] }
function Use-Effects {
    $mouseLayer.Mode = $styleBox.SelectedIndex; $mouseLayer.Amount = $amount.Value; $backLayer.Mode = $backBox.SelectedIndex
    $mouseLayer.Visibility = $(if ($mouseBox.IsChecked) { 'Visible' } else { 'Collapsed' })
}
function Save-Effects { Use-Effects; Set-Content -LiteralPath $fxSettings -Value @($styleBox.SelectedIndex, $backBox.SelectedIndex, $amount.Value) }
Use-Effects
foreach ($box in $styleBox, $backBox) { $box.Add_DropDownClosed({ param($src, $e) Write-Host ('  Effect set to {0}' -f $src.SelectedItem.Content) }); $box.Add_SelectionChanged({ param($src, $e) Save-Effects; $e.Handled = $true }) }
$amount.Add_ValueChanged({ Save-Effects })
$mouseBox.Add_Click({ Use-Effects })
$win.FindName('Reset').Add_Click({ $styleBox.SelectedIndex = 0; $backBox.SelectedIndex = 0; $amount.Value = 1; $mouseBox.IsChecked = $true; Use-Effects })
# effects follow the theme color
$Script:TintTimer = New-Object Windows.Threading.DispatcherTimer
$Script:TintTimer.Interval = [TimeSpan]::FromMilliseconds(300)
$Script:TintTimer.Add_Tick({ $mouseLayer.Tint = $win.Resources['Accent'].Color; $backLayer.Tint = $mouseLayer.Tint })
$Script:TintTimer.Start()
} catch { Write-Host ('  Effects could not load: ' + $_.Exception.Message) }
# tab change: zoom in, stagger the contents, wipe an accent bar across
$tabs.Add_SelectionChanged({
    param($src, $e)
    if ($e.OriginalSource -ne $tabs) { return }
    $page = $tabs.SelectedItem.Content
    $zoom = New-Object Windows.Media.ScaleTransform
    $page.RenderTransformOrigin = New-Object Windows.Point 0.5, 0.5
    $page.RenderTransform = $zoom
    Start-Anim $zoom ([Windows.Media.ScaleTransform]::ScaleXProperty) 0.85 1 450
    Start-Anim $zoom ([Windows.Media.ScaleTransform]::ScaleYProperty) 0.85 1 450
    $inner = $page.Children[0]
    if ($inner -is [Windows.Controls.ScrollViewer]) { $inner = $inner.Content }
    if ($tabs.SelectedIndex -ne 1) {
        $wait = 0
        foreach ($kid in $inner.Children) {
            $move = New-Object Windows.Media.TranslateTransform
            $kid.RenderTransform = $move
            Start-Anim $move ([Windows.Media.TranslateTransform]::YProperty) (60 + $wait) 0 (400 + $wait)
            $wait += 90
        }
    }
    $wipe = New-Object Windows.Shapes.Rectangle
    $wipe.Width = 160; $wipe.Height = 1600; $wipe.Opacity = 0.22; $wipe.Tag = 'burst'
    $wipe.SetResourceReference([Windows.Shapes.Shape]::FillProperty, 'Accent')
    $group = New-Object Windows.Media.TransformGroup
    $group.Children.Add((New-Object Windows.Media.RotateTransform 20))
    $slide = New-Object Windows.Media.TranslateTransform
    $group.Children.Add($slide); $wipe.RenderTransform = $group
    [Windows.Controls.Canvas]::SetTop($wipe, -200)
    $fx.Children.Clear()
    [void]$fx.Children.Add($wipe)
    Start-Anim $slide ([Windows.Media.TranslateTransform]::XProperty) -300 ($fx.ActualWidth + 700) 600
    Start-Anim $wipe ([Windows.UIElement]::OpacityProperty) 0.3 0 600
})
$mouseBox.Add_Click({
    if ($mouseBox.IsChecked) { Remove-Item -LiteralPath $fxFile -ErrorAction SilentlyContinue }
    else { Set-Content -LiteralPath $fxFile -Value 'off' }
})
# loading screen: each step is shown while that part really loads
$Script:Step = 0
$Script:Loader = New-Object Windows.Threading.DispatcherTimer
$Script:Loader.Interval = [TimeSpan]::FromMilliseconds(900)
$Script:Loader.Add_Tick({
    $bar = $win.FindName('Bar'); $label = $win.FindName('Step')
    $to = { param($v) Start-Anim $bar ([Windows.Controls.Primitives.RangeBase]::ValueProperty) $bar.Value $v 500 }
    $Script:Step++
    switch ($Script:Step) {
        1 { $label.Text = 'Reading system info'; & $to 35; Update-Dashboard }
        2 { $label.Text = 'Checking your tweaks'; & $to 75; Update-List }
        3 { $label.Text = 'Ready'; & $to 100 }
        default {
            $Script:Loader.Stop()
            $splash = $win.FindName('Splash')
            $splash.IsHitTestVisible = $false
            Start-Anim $splash ([Windows.UIElement]::OpacityProperty) 1 0 500
        }
    }
})
$win.Add_ContentRendered({
    $title = $win.FindName('Title')
    Start-Anim $title ([Windows.UIElement]::OpacityProperty) 0 1 700
    Start-Anim $title.RenderTransform ([Windows.Media.TranslateTransform]::XProperty) -120 0 700
    $Script:Loader.Start()
})
$win.Add_Closed({ $Script:Timer.Stop() })
# show each dropdown as a button: click to go to the next choice
foreach ($name in 'MouseStyle', 'BackStyle', 'Auto') {
    $box = $win.FindName($name)
    if (-not $box) { continue }
    $btn = New-Object Windows.Controls.Button
    $btn.Style = $win.FindResource('B')
    $btn.Margin = '0,4,0,0'
    $btn.Content = '{0}   >' -f $box.SelectedItem.Content
    $btn.Tag = $box
    $parent = $box.Parent
    $parent.Children.Insert($parent.Children.IndexOf($box), $btn)
    $box.Visibility = 'Collapsed'
    $btn.Add_Click({
        param($src, $e)
        $b = $src.Tag
        $b.SelectedIndex = ($b.SelectedIndex + 1) % $b.Items.Count
        $src.Content = '{0}   >' -f $b.Items[$b.SelectedIndex].Content
    })
}
# keep the window open if something fails, and record what it was
$win.Dispatcher.add_UnhandledException({
    param($src, $e)
    $e.Handled = $true
    $msg = $e.Exception.GetBaseException().Message
    try { Add-Content -LiteralPath (Join-Path $Script:Root 'crash.txt') -Value ('{0}  {1}' -f (Get-Date), $msg) } catch { }
    $out.AppendText("  ERROR: $msg`r`n"); $out.ScrollToEnd()
})
[void]$win.ShowDialog()
