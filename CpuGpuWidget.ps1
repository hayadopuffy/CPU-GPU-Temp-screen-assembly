#Requires -Version 5.1
<#
    CPU / GPU 温度桌面组件
    ------------------------------------------------------
    依赖：lib\LibreHardwareMonitorLib.dll（读取硬件传感器）
    读取 CPU 温度需要管理员权限（内核驱动）
#>

$ErrorActionPreference = 'Stop'

$script:AppDir     = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:LibDir     = Join-Path $script:AppDir 'lib'
$script:ConfigPath = Join-Path $script:AppDir 'config.json'
$script:LogPath    = Join-Path $script:AppDir 'widget.log'
$script:TaskName   = 'CpuGpuTempWidget'
$script:SkipSave   = $false

# ---------------------------------------------------------------- 基础工具

function Write-Log {
    param([string]$Message)
    try {
        if ((Test-Path $script:LogPath) -and ((Get-Item $script:LogPath).Length -gt 256KB)) {
            Remove-Item $script:LogPath -Force -ErrorAction SilentlyContinue
        }
        ('{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) |
            Out-File -FilePath $script:LogPath -Append -Encoding utf8
    } catch { }
}

$script:BrushCache = @{}
function Get-Brush {
    param([string]$Hex)
    if (-not $script:BrushCache.ContainsKey($Hex)) {
        $b = [System.Windows.Media.SolidColorBrush]::new(
            [System.Windows.Media.ColorConverter]::ConvertFromString($Hex))
        $b.Freeze()
        $script:BrushCache[$Hex] = $b
    }
    return $script:BrushCache[$Hex]
}

function Get-TempColor {
    param($t)
    if ($null -eq $t) { return '#59FFFFFF' }
    if ($t -ge 90) { return '#FF6961' }
    elseif ($t -ge 78) { return '#FF9F0A' }
    elseif ($t -ge 65) { return '#FFD60A' }
    else { return '#32D74B' }
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---------------------------------------------------------------- 单实例

$script:Mutex = $null
try {
    $script:Mutex = [System.Threading.Mutex]::new($false, 'Local\CpuGpuTempWidget_v1')
    if (-not $script:Mutex.WaitOne(0)) { exit 0 }
} catch { }

# ---------------------------------------------------------------- 配置

$script:Config = @{
    X          = $null
    Y          = $null
    Topmost    = $true
    Compact    = $false
    Opacity    = 0.97
    IntervalMs = 1000
    Scale      = 1.0
}

$script:RefreshIntervals = @(500, 1000, 2000, 5000)
$script:ScaleMin = 0.6
$script:ScaleMax = 2.4

function Test-ConfigNumber {
    param($Value)
    if ($Value -isnot [int] -and $Value -isnot [long] -and $Value -isnot [double] -and $Value -isnot [decimal]) {
        return $false
    }
    return (-not [double]::IsNaN($Value) -and -not [double]::IsInfinity($Value))
}

function Import-Config {
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) { return }
    try {
        $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($raw -isnot [pscustomobject]) { throw '配置必须是 JSON 对象' }
        foreach ($k in @('X', 'Y', 'Topmost', 'Compact', 'Opacity', 'IntervalMs', 'Scale')) {
            if ($null -eq $raw.PSObject.Properties[$k]) { continue }
            $value = $raw.$k
            if ($k -in @('Topmost', 'Compact')) {
                if ($value -is [bool]) { $script:Config[$k] = $value; continue }
            } elseif ($null -eq $value -and $k -in @('X', 'Y')) {
                $script:Config[$k] = $null
                continue
            } elseif ((Test-ConfigNumber $value) -and ($k -ne 'IntervalMs' -or $value -in $script:RefreshIntervals)) {
                switch ($k) {
                    'Opacity' { $script:Config[$k] = [math]::Min([math]::Max([double]$value, 0.4), 1.0) }
                    'Scale' { $script:Config[$k] = [math]::Min([math]::Max([double]$value, $script:ScaleMin), $script:ScaleMax) }
                    'IntervalMs' { $script:Config[$k] = [int]$value }
                    default { $script:Config[$k] = [double]$value }
                }
                continue
            }
            Write-Log ("忽略无效配置: " + $k)
        }
    } catch { Write-Log ("读取配置失败: " + $_.Exception.Message) }
}

function Export-Config {
    $tempPath = $script:ConfigPath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $json = $script:Config | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($tempPath, $json, [Text.UTF8Encoding]::new($true))
        if ([IO.File]::Exists($script:ConfigPath)) {
            [IO.File]::Replace($tempPath, $script:ConfigPath, [NullString]::Value)
        } else {
            [IO.File]::Move($tempPath, $script:ConfigPath)
        }
    } catch { Write-Log ("保存配置失败: " + $_.Exception.Message) }
    finally { Remove-Item -LiteralPath $tempPath -ErrorAction SilentlyContinue }
}

# ---------------------------------------------------------------- 传感器

$script:Computer = $null
$script:HwCpu = $null
$script:HwGpu = $null
$script:HwBoard = $null
$script:S = @{}

function Get-SensorByName {
    param($Hardware, [string]$Type, [string[]]$Names)
    if (-not $Hardware) { return $null }
    foreach ($n in $Names) {
        $hit = $Hardware.Sensors | Where-Object { $_.SensorType.ToString() -eq $Type -and $_.Name -eq $n } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

function Get-SensorByLike {
    param($Hardware, [string]$Type, [string]$Pattern)
    if (-not $Hardware) { return $null }
    return ($Hardware.Sensors | Where-Object { $_.SensorType.ToString() -eq $Type -and $_.Name -match $Pattern } | Select-Object -First 1)
}

function Select-MonitoredGpu {
    param([object[]]$Gpus)
    $nvidia = $Gpus | Where-Object { $_.HardwareType.ToString() -eq 'GpuNvidia' } | Select-Object -First 1
    if ($nvidia) { return $nvidia }

    # 没有 NVIDIA 时优先选择已报告较大专用显存的设备；这不是独显判定。
    $best = $null
    $bestMemory = 0
    foreach ($gpu in $Gpus) {
        foreach ($name in @('D3D Dedicated Memory Total', 'GPU Memory Total')) {
            $sensor = Get-SensorByName $gpu 'SmallData' @($name)
            $memory = Read-Sensor $sensor 2
            if ($null -eq $memory -or $memory -le 0) { continue }
            if ($memory -gt $bestMemory) {
                $best = $gpu
                $bestMemory = $memory
            }
            break
        }
    }
    if ($best) { return $best }
    if ($Gpus.Count -gt 0) { return $Gpus[0] }
}

function Initialize-Sensors {
    foreach ($dll in @('HidSharp.dll', 'LibreHardwareMonitorLib.dll')) {
        $p = Join-Path $script:LibDir $dll
        if (-not (Test-Path $p)) { throw "缺少文件: $p" }
        Add-Type -Path $p
    }

    $c = [LibreHardwareMonitor.Hardware.Computer]::new()
    $c.IsCpuEnabled         = $true
    $c.IsGpuEnabled         = $true
    $c.IsMotherboardEnabled = $true
    $c.IsControllerEnabled  = $false
    $c.IsMemoryEnabled      = $false
    $c.IsStorageEnabled     = $false
    $c.IsNetworkEnabled     = $false
    $c.IsPsuEnabled         = $false
    $c.Open()
    $script:Computer = $c

    $all = @($c.Hardware)
    foreach ($hw in $all) { try { $hw.Update() } catch { } }

    $script:HwCpu = $all | Where-Object { $_.HardwareType.ToString() -eq 'Cpu' } | Select-Object -First 1

    $gpus = @($all | Where-Object { $_.HardwareType.ToString() -like 'Gpu*' })
    $script:HwGpu = Select-MonitoredGpu $gpus

    $script:HwBoard = $all | Where-Object { $_.HardwareType.ToString() -eq 'Motherboard' } | Select-Object -First 1

    $script:S.cpuTemp  = Get-SensorByName $script:HwCpu 'Temperature' @('Core (Tctl/Tdie)', 'CPU Package', 'Core Max', 'Core Average', 'CPU Cores')
    if (-not $script:S.cpuTemp) { $script:S.cpuTemp = Get-SensorByLike $script:HwCpu 'Temperature' '(?i)package|tctl|core' }
    $script:S.cpuLoad  = Get-SensorByName $script:HwCpu 'Load' @('CPU Total')

    $script:S.gpuTemp  = Get-SensorByName $script:HwGpu 'Temperature' @('GPU Core', 'GPU Temperature', 'GPU Diode')
    $script:S.gpuLoad  = Get-SensorByName $script:HwGpu 'Load' @('GPU Core', 'GPU Total')

    Write-Log ('传感器就绪 CPU={0} GPU={1} CPUTemp={2} GPUTemp={3}' -f `
        $(if ($script:HwCpu) { $script:HwCpu.Name } else { '无' }), `
        $(if ($script:HwGpu) { $script:HwGpu.Name } else { '无' }), `
        $(if ($script:S.cpuTemp) { $script:S.cpuTemp.Name } else { '无' }), `
        $(if ($script:S.gpuTemp) { $script:S.gpuTemp.Name } else { '无' }))
}

function Read-Sensor {
    param($Sensor, [int]$Digits = 0)
    if (-not $Sensor) { return $null }
    $v = $Sensor.Value
    if ($null -eq $v) { return $null }
    $d = [double]$v
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d)) { return $null }
    return [math]::Round($d, $Digits)
}

function Update-Hardware {
    foreach ($hw in @($script:HwCpu, $script:HwGpu, $script:HwBoard)) {
        if ($hw) { try { $hw.Update() } catch { } }
    }
}

# ---------------------------------------------------------------- 界面

$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="CPU GPU 温度"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ShowInTaskbar="False" Topmost="True" ResizeMode="NoResize"
        SizeToContent="WidthAndHeight" SnapsToDevicePixels="True" UseLayoutRounding="True"
        FontFamily="Microsoft YaHei UI, Segoe UI" TextOptions.TextFormattingMode="Display">

  <Border x:Name="Card" Width="252" Margin="10" CornerRadius="14"
          Background="#FA13161C" BorderBrush="#26FFFFFF" BorderThickness="1">
    <Border.Effect>
      <DropShadowEffect Color="#000000" BlurRadius="18" ShadowDepth="2" Direction="270" Opacity="0.55"/>
    </Border.Effect>

    <Grid>
    <StackPanel Margin="15,13,15,13">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <StackPanel Grid.Column="0" Margin="0,0,12,0">
          <StackPanel Orientation="Horizontal" Margin="0,0,0,1">
            <Ellipse Width="5" Height="5" Fill="#64D2FF" VerticalAlignment="Center" Margin="0,0,4,0"/>
            <TextBlock Text="CPU" FontSize="9.5" Foreground="#8AFFFFFF" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal">
            <TextBlock x:Name="CpuVal" Text="--" FontSize="27" FontWeight="Normal" Foreground="#F2FFFFFF"/>
            <TextBlock Text="°" FontSize="13" Foreground="#8AFFFFFF" VerticalAlignment="Bottom" Margin="1,0,0,6"/>
          </StackPanel>
          <Border x:Name="CpuTrack" Height="3" CornerRadius="1.5" Background="#1FFFFFFF" Margin="0,3,0,0">
            <Border x:Name="CpuBar" Height="3" CornerRadius="1.5" HorizontalAlignment="Left" Background="#32D74B" Width="0"/>
          </Border>
          <TextBlock x:Name="CpuDetail" Text=" " FontSize="9.5" Foreground="#73FFFFFF" Margin="0,5,0,0"/>
        </StackPanel>

        <Border Grid.Column="1" Width="1" Background="#1AFFFFFF"/>

        <StackPanel Grid.Column="2" Margin="12,0,0,0">
          <StackPanel Orientation="Horizontal" Margin="0,0,0,1">
            <Ellipse Width="5" Height="5" Fill="#FF9F0A" VerticalAlignment="Center" Margin="0,0,4,0"/>
            <TextBlock Text="GPU" FontSize="9.5" Foreground="#8AFFFFFF" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal">
            <TextBlock x:Name="GpuVal" Text="--" FontSize="27" FontWeight="Normal" Foreground="#F2FFFFFF"/>
            <TextBlock Text="°" FontSize="13" Foreground="#8AFFFFFF" VerticalAlignment="Bottom" Margin="1,0,0,6"/>
          </StackPanel>
          <Border x:Name="GpuTrack" Height="3" CornerRadius="1.5" Background="#1FFFFFFF" Margin="0,3,0,0">
            <Border x:Name="GpuBar" Height="3" CornerRadius="1.5" HorizontalAlignment="Left" Background="#32D74B" Width="0"/>
          </Border>
          <TextBlock x:Name="GpuDetail" Text=" " FontSize="9.5" Foreground="#73FFFFFF" Margin="0,5,0,0"/>
        </StackPanel>
      </Grid>
    </StackPanel>

    <Thumb x:Name="Grip" Width="15" Height="15" Margin="0,0,4,4"
           HorizontalAlignment="Right" VerticalAlignment="Bottom" Cursor="SizeNWSE">
      <Thumb.Template>
        <ControlTemplate TargetType="Thumb">
          <Grid Background="Transparent">
            <Canvas>
              <Line X1="13" Y1="5" X2="5" Y2="13" Stroke="#3DFFFFFF" StrokeThickness="1.3"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="13" Y1="9.5" X2="9.5" Y2="13" Stroke="#3DFFFFFF" StrokeThickness="1.3"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            </Canvas>
          </Grid>
        </ControlTemplate>
      </Thumb.Template>
    </Thumb>
    </Grid>
  </Border>
</Window>
'@

function Enable-DpiAware {
    try {
        if (-not ('Win32.DpiHelper' -as [type])) {
            Add-Type -Namespace Win32 -Name DpiHelper -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
'@
        }
        [void][Win32.DpiHelper]::SetProcessDPIAware()
    } catch { }
}

Enable-DpiAware
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$script:Window = [Windows.Markup.XamlReader]::Parse($script:Xaml)
foreach ($name in @('Card', 'CpuVal', 'CpuBar', 'CpuTrack', 'CpuDetail', 'Grip',
                    'GpuVal', 'GpuBar', 'GpuTrack', 'GpuDetail')) {
    Set-Variable -Name ('ui_' + $name) -Value $script:Window.FindName($name) -Scope Script
}

# ---------------------------------------------------------------- 刷新

function Set-TempDisplay {
    param($Value, $ValueBox, $BarBox, $TrackBox, $DetailBox, [string]$Detail)
    if ($null -eq $Value) {
        $ValueBox.Text = '--'
        $ValueBox.Foreground = Get-Brush '#59FFFFFF'
        $BarBox.Width = 0
        $DetailBox.Text = if ($Detail) { $Detail } else { '无数据' }
        return
    }
    $ValueBox.Text = ('{0:0}' -f $Value)
    $color = Get-TempColor $Value
    $ValueBox.Foreground = Get-Brush $color
    $BarBox.Background = Get-Brush $color
    $pct = [math]::Min([math]::Max((($Value - 20) / 80), 0.03), 1)
    $trackW = $TrackBox.ActualWidth
    if ($trackW -le 0) { $trackW = 100 }
    $BarBox.Width = [math]::Round($trackW * $pct, 1)
    $DetailBox.Text = if ($Detail) { $Detail } else { ' ' }
}

function Update-Widget {
    Update-Hardware

    $cpuT = Read-Sensor $script:S.cpuTemp 0
    $gpuT = Read-Sensor $script:S.gpuTemp 0

    $cpuLoad = Read-Sensor $script:S.cpuLoad 0
    $gpuLoad = Read-Sensor $script:S.gpuLoad 0
    $cpuDetail = if ($null -ne $cpuLoad) { ('{0:0}%' -f $cpuLoad) } else { ' ' }
    $gpuDetail = if ($null -ne $gpuLoad) { ('{0:0}%' -f $gpuLoad) } else { ' ' }

    Set-TempDisplay $cpuT $script:ui_CpuVal $script:ui_CpuBar $script:ui_CpuTrack $script:ui_CpuDetail $cpuDetail
    Set-TempDisplay $gpuT $script:ui_GpuVal $script:ui_GpuBar $script:ui_GpuTrack $script:ui_GpuDetail $gpuDetail
}

# ---------------------------------------------------------------- 交互

function Apply-Opacity {
    param([double]$Value, [switch]$NoSave)
    $Value = [math]::Round([math]::Min([math]::Max($Value, 0.4), 1.0), 3)
    $script:Config.Opacity = $Value
    $script:Window.Opacity = $Value
    if (-not $NoSave) { Export-Config }
}

function Apply-Compact {
    param([bool]$On)
    $script:Config.Compact = $On
    $vis = if ($On) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
    $script:ui_CpuDetail.Visibility = $vis
    $script:ui_GpuDetail.Visibility = $vis
    $script:ui_CpuTrack.Visibility = $vis
    $script:ui_GpuTrack.Visibility = $vis
    Export-Config
}

$script:DesignWidth = 252

function Set-UiScale {
    param([double]$Value, [switch]$NoSave)
    $Value = [math]::Round([math]::Min([math]::Max($Value, $script:ScaleMin), $script:ScaleMax), 2)
    $script:Config.Scale = $Value
    $script:ui_Card.LayoutTransform = [System.Windows.Media.ScaleTransform]::new($Value, $Value)
    $pad = [math]::Round(10 * $Value, 1)
    $script:ui_Card.Margin = [System.Windows.Thickness]::new($pad, $pad, $pad, $pad)
    if (-not $NoSave) { Export-Config }

    [void]$script:Window.Dispatcher.BeginInvoke([action]{
        $wa = [System.Windows.SystemParameters]::WorkArea
        $right = [double]$script:Window.Left + [double]$script:Window.ActualWidth
        $bottom = [double]$script:Window.Top + [double]$script:Window.ActualHeight
        if ($right -gt $wa.Right - 4) {
            $script:Window.Left = [math]::Max($wa.Left + 4, $wa.Right - $script:Window.ActualWidth - 4)
        }
        if ($bottom -gt $wa.Bottom - 4) {
            $script:Window.Top = [math]::Max($wa.Top + 4, $wa.Bottom - $script:Window.ActualHeight - 4)
        }
    })
}

function Cycle-Scale {
    $list = @(0.8, 1.0, 1.25, 1.5)
    $cur = [double]$script:Config.Scale
    $idx = -1
    for ($k = 0; $k -lt $list.Count; $k++) { if ([math]::Abs($list[$k] - $cur) -lt 0.02) { $idx = $k; break } }
    Set-UiScale $list[(($idx + 1) % $list.Count)]
}

function Set-Interval {
    param([int]$Ms)
    $script:Config.IntervalMs = $Ms
    $script:Timer.Interval = [TimeSpan]::FromMilliseconds($Ms)
    Export-Config
}

function Invoke-SchTasks {
    param([string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    $null = & schtasks.exe @Arguments 2>&1
    return $LASTEXITCODE
}

function Test-Autostart {
    return ((Invoke-SchTasks @('/Query', '/TN', $script:TaskName)) -eq 0)
}

function Set-Autostart {
    param([bool]$Enable)
    $vbs = Join-Path $script:AppDir 'start-hidden.vbs'
    if ($Enable) {
        # 保留传给 schtasks 的内层引号，任务执行时才能识别包含空格的脚本路径。
        $tr = 'wscript.exe \"' + $vbs + '\"'
        $exitCode = Invoke-SchTasks @('/Create', '/F', '/TN', $script:TaskName, '/SC', 'ONLOGON', '/RL', 'HIGHEST', '/TR', $tr)
    } else {
        $exitCode = Invoke-SchTasks @('/Delete', '/F', '/TN', $script:TaskName)
    }
    $enabled = Test-Autostart
    $ok = ($exitCode -eq 0 -and $enabled -eq $Enable)
    Write-Log ("开机自启：目标={0} 当前={1} 命令退出码={2} 成功={3}" -f $Enable, $enabled, $exitCode, $ok)
    return $ok
}

function Restart-Elevated {
    $exe = $null
    try { $exe = (Get-Process -Id $PID).Path } catch { }
    if (-not $exe) { $exe = 'powershell.exe' }
    $self = Join-Path $script:AppDir 'CpuGpuWidget.ps1'
    $script:SkipSave = $true
    try { $script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } catch { }
    Start-Process -FilePath $exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $self) | Out-Null
    $script:Window.Close()
}

function Show-Message {
    param([string]$Text, [string]$Title = '温度组件')
    try { [void][System.Windows.MessageBox]::Show($Text, $Title, 'OK', 'Information') } catch { Write-Log "$Title : $Text" }
}

# ---------------------------------------------------------------- 右键菜单

function New-MenuRow {
    param(
        [string]$Label,
        [string]$Value = '',
        [string]$ValueColor = '#66FFFFFF',
        $Action,
        [bool]$KeepOpen = $false
    )
    $row = [System.Windows.Controls.Border]::new()
    $row.CornerRadius = [System.Windows.CornerRadius]::new(6)
    $row.Padding = [System.Windows.Thickness]::new(9, 5, 9, 5)
    $row.Background = [System.Windows.Media.Brushes]::Transparent
    $row.Cursor = [System.Windows.Input.Cursors]::Hand

    $grid = [System.Windows.Controls.Grid]::new()
    $c1 = [System.Windows.Controls.ColumnDefinition]::new()
    $c1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    $c2 = [System.Windows.Controls.ColumnDefinition]::new()
    $c2.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Auto)
    [void]$grid.ColumnDefinitions.Add($c1)
    [void]$grid.ColumnDefinitions.Add($c2)

    $tb = [System.Windows.Controls.TextBlock]::new()
    $tb.Text = $Label
    $tb.FontSize = 12
    $tb.Foreground = Get-Brush '#E4FFFFFF'
    $tb.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($tb, 0)
    [void]$grid.Children.Add($tb)

    if ($Value) {
        $vb = [System.Windows.Controls.TextBlock]::new()
        $vb.Text = $Value
        $vb.FontSize = 11.5
        $vb.Foreground = Get-Brush $ValueColor
        $vb.VerticalAlignment = 'Center'
        $vb.Margin = [System.Windows.Thickness]::new(18, 0, 0, 0)
        [System.Windows.Controls.Grid]::SetColumn($vb, 1)
        [void]$grid.Children.Add($vb)
    }

    $row.Child = $grid
    $row.Tag = @{ Action = $Action; KeepOpen = $KeepOpen }

    $row.Add_MouseEnter({ $this.Background = Get-Brush '#18FFFFFF' })
    $row.Add_MouseLeave({ $this.Background = [System.Windows.Media.Brushes]::Transparent })
    $row.Add_MouseLeftButtonUp({
        $info = $this.Tag
        if (-not $info) { return }
        if ($info.KeepOpen) {
            if ($info.Action) { & $info.Action }
            Show-Menu
        } else {
            $script:Popup.IsOpen = $false
            if ($info.Action) { & $info.Action }
        }
    })
    return $row
}

function New-OpacityRow {
    $row = [System.Windows.Controls.Border]::new()
    $row.CornerRadius = [System.Windows.CornerRadius]::new(6)
    $row.Padding = [System.Windows.Thickness]::new(9, 5, 9, 7)
    $row.Background = [System.Windows.Media.Brushes]::Transparent
    $row.Cursor = [System.Windows.Input.Cursors]::SizeWE

    $grid = [System.Windows.Controls.Grid]::new()
    $r1 = [System.Windows.Controls.RowDefinition]::new()
    $r1.Height = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Auto)
    $r2 = [System.Windows.Controls.RowDefinition]::new()
    $r2.Height = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Auto)
    [void]$grid.RowDefinitions.Add($r1)
    [void]$grid.RowDefinitions.Add($r2)
    $c1 = [System.Windows.Controls.ColumnDefinition]::new()
    $c1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    $c2 = [System.Windows.Controls.ColumnDefinition]::new()
    $c2.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Auto)
    [void]$grid.ColumnDefinitions.Add($c1)
    [void]$grid.ColumnDefinitions.Add($c2)

    $tb = [System.Windows.Controls.TextBlock]::new()
    $tb.Text = '不透明度'
    $tb.FontSize = 12
    $tb.Foreground = Get-Brush '#E4FFFFFF'
    $tb.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($tb, 0)
    [void]$grid.Children.Add($tb)

    $vb = [System.Windows.Controls.TextBlock]::new()
    $vb.Text = ('{0:0}%' -f ($script:Config.Opacity * 100))
    $vb.FontSize = 11.5
    $vb.Foreground = Get-Brush '#B3FFFFFF'
    $vb.VerticalAlignment = 'Center'
    $vb.Margin = [System.Windows.Thickness]::new(18, 0, 0, 0)
    [System.Windows.Controls.Grid]::SetColumn($vb, 1)
    [void]$grid.Children.Add($vb)

    $track = [System.Windows.Controls.Grid]::new()
    $track.Height = 2
    $track.Margin = [System.Windows.Thickness]::new(0, 6, 0, 0)
    $track.Background = Get-Brush '#1FFFFFFF'
    [System.Windows.Controls.Grid]::SetRow($track, 1)
    [System.Windows.Controls.Grid]::SetColumnSpan($track, 2)
    [void]$grid.Children.Add($track)

    $colA = [System.Windows.Controls.ColumnDefinition]::new()
    $colB = [System.Windows.Controls.ColumnDefinition]::new()
    [void]$track.ColumnDefinitions.Add($colA)
    [void]$track.ColumnDefinitions.Add($colB)

    $fill = [System.Windows.Controls.Border]::new()
    $fill.Background = Get-Brush '#8AFFFFFF'
    [void]$track.Children.Add($fill)

    $pct = [math]::Min([math]::Max(($script:Config.Opacity - 0.4) / 0.6, 0), 1)
    $colA.Width = [System.Windows.GridLength]::new($pct, [System.Windows.GridUnitType]::Star)
    $colB.Width = [System.Windows.GridLength]::new((1 - $pct), [System.Windows.GridUnitType]::Star)

    $row.Child = $grid
    $row.Tag = @{ Dragging = $false; StartX = 0.0; StartOpacity = 0.0; Value = $vb; ColA = $colA; ColB = $colB }

    $row.Add_MouseEnter({ $this.Background = Get-Brush '#18FFFFFF' })
    $row.Add_MouseLeave({ if (-not $this.Tag.Dragging) { $this.Background = [System.Windows.Media.Brushes]::Transparent } })

    $row.Add_MouseLeftButtonDown({
        $e = $args[1]
        $info = $this.Tag
        $info.Dragging = $true
        $info.StartX = $e.GetPosition($this).X
        $info.StartOpacity = [double]$script:Config.Opacity
        $this.Background = Get-Brush '#22FFFFFF'
        [void]$this.CaptureMouse()
        $e.Handled = $true
    })

    $row.Add_MouseMove({
        $info = $this.Tag
        if (-not $info.Dragging) { return }
        if ([System.Windows.Input.Mouse]::LeftButton.ToString() -ne 'Pressed') { return }
        $e = $args[1]
        $delta = ($e.GetPosition($this).X - $info.StartX) / 150.0 * 0.6
        $op = [math]::Min([math]::Max($info.StartOpacity + $delta, 0.4), 1.0)
        Apply-Opacity $op -NoSave
        $info.Value.Text = ('{0:0}%' -f ($op * 100))
        $p = ($op - 0.4) / 0.6
        $info.ColA.Width = [System.Windows.GridLength]::new($p, [System.Windows.GridUnitType]::Star)
        $info.ColB.Width = [System.Windows.GridLength]::new((1 - $p), [System.Windows.GridUnitType]::Star)
        $e.Handled = $true
    })

    $row.Add_MouseLeftButtonUp({
        $info = $this.Tag
        if (-not $info.Dragging) { return }
        $info.Dragging = $false
        [void]$this.ReleaseMouseCapture()
        $this.Background = [System.Windows.Media.Brushes]::Transparent
        Export-Config
        $script:Popup.IsOpen = $false
        $args[1].Handled = $true
    })

    return $row
}

function New-MenuSeparator {
    $sep = [System.Windows.Controls.Border]::new()
    $sep.Height = 1
    $sep.Margin = [System.Windows.Thickness]::new(7, 4, 7, 4)
    $sep.Background = Get-Brush '#1AFFFFFF'
    return $sep
}

function Cycle-Interval {
    $list = $script:RefreshIntervals
    $idx = -1
    for ($k = 0; $k -lt $list.Count; $k++) { if ($list[$k] -eq [int]$script:Config.IntervalMs) { $idx = $k; break } }
    Set-Interval $list[(($idx + 1) % $list.Count)]
}

function Initialize-Menu {
    $border = [System.Windows.Controls.Border]::new()
    $border.Background = Get-Brush '#F5181C23'
    $border.BorderBrush = Get-Brush '#2BFFFFFF'
    $border.BorderThickness = [System.Windows.Thickness]::new(1)
    $border.CornerRadius = [System.Windows.CornerRadius]::new(10)
    $border.Padding = [System.Windows.Thickness]::new(5)
    $border.MinWidth = 188

    $shadow = [System.Windows.Media.Effects.DropShadowEffect]::new()
    $shadow.BlurRadius = 16
    $shadow.ShadowDepth = 3
    $shadow.Direction = 270
    $shadow.Opacity = 0.5
    $shadow.Color = [System.Windows.Media.Colors]::Black
    $border.Effect = $shadow

    $panel = [System.Windows.Controls.StackPanel]::new()
    $border.Child = $panel

    $popup = [System.Windows.Controls.Primitives.Popup]::new()
    $popup.AllowsTransparency = $true
    $popup.StaysOpen = $false
    $popup.PopupAnimation = 'Fade'
    $popup.Placement = 'Mouse'
    $popup.PlacementTarget = $script:Window
    $popup.HorizontalOffset = 6
    $popup.VerticalOffset = 4
    $popup.Child = $border

    $script:MenuPanel = $panel
    $script:Popup = $popup
}

function Show-Menu {
    $panel = $script:MenuPanel
    $panel.Children.Clear()

    $check = if ($script:Config.Topmost) { '✓' } else { '' }
    [void]$panel.Children.Add((New-MenuRow '窗口置顶' $check '#32D74B' {
        $script:Config.Topmost = -not $script:Config.Topmost
        $script:Window.Topmost = [bool]$script:Config.Topmost
        Export-Config
    }))

    $check = if ($script:Config.Compact) { '✓' } else { '' }
    [void]$panel.Children.Add((New-MenuRow '紧凑模式' $check '#32D74B' {
        Apply-Compact (-not $script:Config.Compact)
    }))

    [void]$panel.Children.Add((New-MenuSeparator))

    [void]$panel.Children.Add((New-MenuRow '刷新间隔' ('{0}s' -f [math]::Round($script:Config.IntervalMs / 1000.0, 1)) '#B3FFFFFF' { Cycle-Interval } $true))
    [void]$panel.Children.Add((New-OpacityRow))
    [void]$panel.Children.Add((New-MenuRow '界面大小' ('{0:0}%' -f ($script:Config.Scale * 100)) '#B3FFFFFF' { Cycle-Scale } $true))

    [void]$panel.Children.Add((New-MenuSeparator))

    $check = if (Test-Autostart) { '✓' } else { '' }
    [void]$panel.Children.Add((New-MenuRow '开机自启' $check '#32D74B' {
        $target = -not (Test-Autostart)
        if (-not (Set-Autostart $target)) { Show-Message '设置失败，请确认组件以管理员身份运行。' }
    }))

    if (-not (Test-IsAdmin)) {
        [void]$panel.Children.Add((New-MenuRow '以管理员身份重启' '' '#66FFFFFF' { Restart-Elevated }))
    }

    [void]$panel.Children.Add((New-MenuSeparator))
    [void]$panel.Children.Add((New-MenuRow '退出组件' '' '#66FFFFFF' { $script:Window.Close() }))
}

# ---------------------------------------------------------------- 启动

$script:Timer = [System.Windows.Threading.DispatcherTimer]::new()
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(1000)
$script:Timer.Add_Tick({ try { Update-Widget } catch { Write-Log ("刷新失败: " + $_.Exception.Message) } })

$script:Loaded = $false
$script:Window.Add_Loaded({
    if ($script:Loaded) { return }
    $script:Loaded = $true

    $script:Window.Topmost = [bool]$script:Config.Topmost
    $script:Window.Opacity = [double]$script:Config.Opacity
    $script:Timer.Interval = [TimeSpan]::FromMilliseconds([int]$script:Config.IntervalMs)

    $wa = [System.Windows.SystemParameters]::WorkArea
    $ww = $script:Window.ActualWidth
    $x = if ($null -ne $script:Config.X) { [double]$script:Config.X } else { $wa.Right - $ww - 24 }
    $y = if ($null -ne $script:Config.Y) { [double]$script:Config.Y } else { $wa.Top + 24 }
    $script:Window.Left = [math]::Min([math]::Max($x, $wa.Left - 4), $wa.Right - 40)
    $script:Window.Top = [math]::Min([math]::Max($y, $wa.Top - 4), $wa.Bottom - 40)

    if ($script:Config.Compact) { Apply-Compact $true }
    Set-UiScale ([double]$script:Config.Scale) -NoSave
    Update-Widget
    $script:Timer.Start()
    Export-Config
})

$script:Window.Add_MouseRightButtonUp({
    if (-not $script:Popup) { return }
    try {
        Show-Menu
        $script:Popup.IsOpen = $true
    } catch { Write-Log ("打开菜单失败: " + $_.Exception.Message) }
})

$script:Window.Add_MouseLeftButtonDown({
    $e = $args[1]
    if ($e -and $e.OriginalSource -is [System.Windows.Controls.Primitives.Thumb]) { return }
    if ($e -and $e.ClickCount -eq 2) { Apply-Compact (-not $script:Config.Compact); return }
    try { $script:Window.DragMove() } catch { }
})

# 右下角拖拽调节界面大小
$script:ui_Grip.Add_DragDelta({
    $e = $args[1]
    $baseH = [double]$script:Window.ActualHeight
    if ($baseH -lt 40) { $baseH = 130 }
    $delta = (($e.HorizontalChange / $script:DesignWidth) + ($e.VerticalChange / $baseH)) / 2
    Set-UiScale ([double]$script:Config.Scale + $delta) -NoSave
})
$script:ui_Grip.Add_DragCompleted({
    $script:Config.X = [math]::Round($script:Window.Left, 0)
    $script:Config.Y = [math]::Round($script:Window.Top, 0)
    Export-Config
})

# Ctrl + 滚轮缩放
$script:Window.Add_MouseWheel({
    $e = $args[1]
    if (-not ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control)) { return }
    if ($e.Delta -gt 0) { Set-UiScale ([double]$script:Config.Scale + 0.1) }
    else { Set-UiScale ([double]$script:Config.Scale - 0.1) }
    $e.Handled = $true
})

$script:Window.Add_LocationChanged({
    if ($script:Loaded) {
        $script:Config.X = [math]::Round($script:Window.Left, 0)
        $script:Config.Y = [math]::Round($script:Window.Top, 0)
    }
})

$script:Window.Add_Closed({
    if (-not $script:SkipSave) { Export-Config }
    try { $script:Timer.Stop() } catch { }
    try { if ($script:Computer) { $script:Computer.Close() } } catch { }
    Write-Log '组件已退出'
})

Import-Config

try {
    Initialize-Sensors
} catch {
    Write-Log ("传感器初始化失败: " + $_.Exception.ToString())
}

try {
    Initialize-Menu
} catch {
    Write-Log ("菜单构造失败: " + $_.Exception.ToString())
}

$app = [System.Windows.Application]::new()
$app.ShutdownMode = 'OnMainWindowClose'
$app.Add_DispatcherUnhandledException({
    $ex = $args[1].Exception
    Write-Log ("界面异常: " + $ex.ToString())
})

Write-Log ("组件启动 admin={0}" -f (Test-IsAdmin))

[void]$app.Run($script:Window)

try { if ($script:Mutex) { $script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } } catch { }
