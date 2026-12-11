# ServiceTool.psm1 - 本地开发服务管理模块
# 依据本地参考脚本归纳 MySQL / Redis / mosquitto / SeaweedFS 的启动与停止方式。
# 服务参数来自配置文件，不在代码中保留本机路径或凭据。

Import-Module (Join-Path $PSScriptRoot '..\lib\UiHelpers.psm1') -Force

$script:Ctx = $null
$script:Theme = $null
$script:Config = $null
$script:serviceList = $null
$script:logBox = $null
$script:statusLabel = $null
$script:configLabel = $null
$script:busy = $false
$script:buttons = @{}

function Get-ToolMeta {
    [pscustomobject]@{
        Id    = 'ServiceTool'
        Title = '服务管理'
        Order = 30
        Desc  = '检测 MySQL、Redis 等本地服务状态，并支持单个或全部启动、停止'
    }
}

function Initialize-ToolModule {
    param([hashtable]$Context)
    $script:Ctx = $Context
    $script:Theme = Get-ToolTheme
    $script:Config = Import-ServicesConfig -Root $Context.Root
}

function Stop-ToolModule {
    $script:busy = $false
}

function Test-ToolModule {
    if ($null -eq $script:Ctx -or [string]::IsNullOrWhiteSpace($script:Ctx.Root)) {
        throw 'ServiceTool context is not initialized.'
    }

    $expanded = Expand-ServiceValue '%ComSpec%'
    if ([string]::IsNullOrWhiteSpace($expanded) -or $expanded -eq '%ComSpec%') {
        throw 'Environment variable expansion self-test failed.'
    }

    $probe = [pscustomobject]@{
        id              = 'probe'
        name            = 'Probe'
        processName     = '__service_tool_probe__'
        ports           = @(65530)
        host            = '127.0.0.1'
        executable      = ''
        arguments       = @()
        workingDirectory = ''
        startTimeoutMs  = 100
        stopTimeoutMs   = 100
        stdoutLog       = ''
        stderrLog       = ''
    }
    $probeStatus = Get-ServiceStatus -Service $probe
    if ($probeStatus.State -ne '未运行') { throw 'Service status self-test failed.' }

    $examplePath = Join-Path $script:Ctx.Root 'config\services-config.example.json'
    $example = Read-ServicesConfig -Path $examplePath
    if ($example.services.Count -lt 4) { throw 'Example service config self-test failed.' }
    foreach ($service in $example.services) {
        if ([string]::IsNullOrWhiteSpace($service.id) -or
            [string]::IsNullOrWhiteSpace($service.name) -or
            [string]::IsNullOrWhiteSpace($service.processName) -or
            [string]::IsNullOrWhiteSpace($service.executable)) {
            throw "Invalid service definition in example config: $($service.id)"
        }
    }

    Write-Output ("ServiceTool self-test passed. Config: {0}" -f $script:Config.source)
}

# ---------------- 配置读取 ----------------
function Read-ServicesConfig {
    param([string]$Path)

    $result = @{
        services = @()
        source   = "未找到配置文件：$Path"
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }

    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        $services = @()
        foreach ($item in @($raw.services)) {
            if ($null -eq $item) { continue }
            $services += [pscustomobject]@{
                id               = [string]$item.id
                name             = [string]$item.name
                processName      = [string]$item.processName
                ports            = @($item.ports | ForEach-Object { [int]$_ })
                host             = if ([string]::IsNullOrWhiteSpace([string]$item.host)) { '127.0.0.1' } else { [string]$item.host }
                executable       = [string]$item.executable
                arguments        = @($item.arguments | ForEach-Object { [string]$_ })
                workingDirectory = [string]$item.workingDirectory
                startTimeoutMs   = if ($item.startTimeoutMs) { [int]$item.startTimeoutMs } else { 15000 }
                stopTimeoutMs    = if ($item.stopTimeoutMs) { [int]$item.stopTimeoutMs } else { 10000 }
                stdoutLog        = [string]$item.stdoutLog
                stderrLog        = [string]$item.stderrLog
            }
        }
        $result.services = $services
        $result.source = $Path
    } catch {
        $result.source = "配置读取失败，已使用空列表：$($_.Exception.Message)"
    }
    return $result
}

function Import-ServicesConfig {
    param([string]$Root)
    return Read-ServicesConfig -Path (Join-Path $Root 'config\services-config.json')
}

function Expand-ServiceValue {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    return [Environment]::ExpandEnvironmentVariables($Value)
}

# ---------------- 状态检测 ----------------
function Test-TcpPort {
    param(
        [string]$Host = '127.0.0.1',
        [int]$Port,
        [int]$TimeoutMs = 400
    )
    if ($Port -lt 1 -or $Port -gt 65535) { return $false }

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $async = $client.BeginConnect($Host, $Port, $null, $null)
        if ($async.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $client.Connected }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Get-ServiceStatus {
    param([object]$Service)

    $processes = @()
    if (-not [string]::IsNullOrWhiteSpace([string]$Service.processName)) {
        $processes = @(Get-Process -Name $Service.processName -ErrorAction SilentlyContinue)
    }
    $pids = @($processes | ForEach-Object { $_.Id })
    $ports = @($Service.ports)
    $openPorts = @()
    foreach ($port in $ports) {
        if (Test-TcpPort -Host ([string]$Service.host) -Port ([int]$port)) { $openPorts += $port }
    }

    $portsReady = ($ports.Count -eq 0) -or ($openPorts.Count -eq $ports.Count)
    if ($processes.Count -eq 0) {
        $state = '未运行'
    } elseif ($portsReady) {
        $state = '运行中'
    } else {
        $state = '启动中'
    }

    $portText = if ($ports.Count -eq 0) { '未配置端口' } else { "端口 $($openPorts.Count)/$($ports.Count)" }
    $pidText = if ($pids.Count -eq 0) { '-' } else { $pids -join ', ' }
    return [pscustomobject]@{
        State        = $state
        ProcessCount = $processes.Count
        Pids         = $pids
        OpenPorts    = $openPorts
        PortText     = $portText
        PidText      = $pidText
    }
}

# ---------------- 启动与停止 ----------------
function Start-ServiceItem {
    param([object]$Service)

    $status = Get-ServiceStatus -Service $Service
    if ($status.State -eq '运行中') {
        return [pscustomobject]@{ Success = $true; Message = "$($Service.name) 已在运行（PID: $($status.PidText)）。" }
    }

    $executable = Expand-ServiceValue $Service.executable
    if ([string]::IsNullOrWhiteSpace($executable) -or -not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        return [pscustomobject]@{ Success = $false; Message = "$($Service.name) 找不到可执行文件：$executable" }
    }

    $arguments = @($Service.arguments | ForEach-Object { Expand-ServiceValue $_ })
    $startArgs = @{
        FilePath     = $executable
        ArgumentList = $arguments
        WindowStyle  = 'Hidden'
        PassThru     = $true
    }
    $workingDirectory = Expand-ServiceValue $Service.workingDirectory
    if (-not [string]::IsNullOrWhiteSpace($workingDirectory)) { $startArgs.WorkingDirectory = $workingDirectory }

    foreach ($key in @('stdoutLog', 'stderrLog')) {
        $logPath = Expand-ServiceValue $Service.$key
        if ([string]::IsNullOrWhiteSpace($logPath)) { continue }
        $logParent = Split-Path -Parent $logPath
        if ($logParent -and -not (Test-Path -LiteralPath $logParent -PathType Container)) {
            New-Item -ItemType Directory -Path $logParent -Force | Out-Null
        }
        if ($key -eq 'stdoutLog') { $startArgs.RedirectStandardOutput = $logPath } else { $startArgs.RedirectStandardError = $logPath }
    }

    try {
        $process = Start-Process @startArgs
    } catch {
        return [pscustomobject]@{ Success = $false; Message = "$($Service.name) 启动失败：$($_.Exception.Message)" }
    }

    $deadline = (Get-Date).AddMilliseconds([int]$Service.startTimeoutMs)
    while ((Get-Date) -lt $deadline) {
        $current = Get-ServiceStatus -Service $Service
        if ($current.State -eq '运行中') { break }
        Start-Sleep -Milliseconds 300
    }
    $current = Get-ServiceStatus -Service $Service
    if ($current.State -eq '运行中') {
        return [pscustomobject]@{ Success = $true; Message = "$($Service.name) 启动成功（PID: $($current.PidText)，$($current.PortText)）。" }
    }

    $process.Refresh()
    if ($process.HasExited) {
        return [pscustomobject]@{ Success = $false; Message = "$($Service.name) 启动失败，进程已退出（退出码 $($process.ExitCode)）。" }
    }
    return [pscustomobject]@{ Success = $false; Message = "$($Service.name) 启动超时，当前状态 $($current.State)（PID: $($current.PidText)，$($current.PortText)）。" }
}

function Stop-ServiceItem {
    param([object]$Service)

    $processes = @(Get-Process -Name $Service.processName -ErrorAction SilentlyContinue)
    if ($processes.Count -eq 0) {
        return [pscustomobject]@{ Success = $true; Message = "$($Service.name) 未在运行。" }
    }

    $failed = @()
    foreach ($process in $processes) {
        try {
            Stop-Process -Id $process.Id -Force -ErrorAction Stop
        } catch {
            $failed += "PID $($process.Id): $($_.Exception.Message)"
        }
    }

    $deadline = (Get-Date).AddMilliseconds([int]$Service.stopTimeoutMs)
    do {
        Start-Sleep -Milliseconds 300
        $left = @(Get-Process -Name $Service.processName -ErrorAction SilentlyContinue)
    } while ($left.Count -gt 0 -and (Get-Date) -lt $deadline)

    if ($left.Count -gt 0 -or $failed.Count -gt 0) {
        $detail = @($left | ForEach-Object { "PID $($_.Id)" }) + $failed
        return [pscustomobject]@{ Success = $false; Message = "$($Service.name) 未完全停止：$($detail -join '; ')" }
    }
    return [pscustomobject]@{ Success = $true; Message = "$($Service.name) 已停止。" }
}

# ---------------- 界面辅助 ----------------
function Add-Log {
    param([string]$Text)
    $script:logBox.Items.Add(('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text)) | Out-Null
    $script:logBox.TopIndex = $script:logBox.Items.Count - 1
}

function Set-Status {
    param([string]$Text, [switch]$IsError, [switch]$IsSuccess)
    $script:statusLabel.Text = $Text
    if ($IsError) {
        $script:statusLabel.ForeColor = $script:Theme.Error
    } elseif ($IsSuccess) {
        $script:statusLabel.ForeColor = $script:Theme.Ok
    } else {
        $script:statusLabel.ForeColor = $script:Theme.Muted
    }
}

function Set-Busy {
    param([bool]$Value)
    $script:busy = $Value
    foreach ($button in $script:buttons.Values) { $button.Enabled = -not $Value }
    $script:Ctx.MainForm.UseWaitCursor = $Value
    $script:Ctx.MainForm.Refresh()
}

function Refresh-ServiceList {
    $selectedId = $null
    if ($null -ne $script:serviceList -and $script:serviceList.SelectedItems.Count -gt 0) {
        $selectedId = $script:serviceList.SelectedItems[0].Tag.id
    }

    $script:serviceList.Items.Clear()
    foreach ($service in $script:Config.services) {
        $status = Get-ServiceStatus -Service $service
        $item = [System.Windows.Forms.ListViewItem]::new([string]$service.name)
        $item.SubItems.Add($status.State) | Out-Null
        $item.SubItems.Add([string]$service.processName) | Out-Null
        $item.SubItems.Add($status.PidText) | Out-Null
        $item.SubItems.Add($status.PortText) | Out-Null
        $readyPortsText = if ($status.OpenPorts.Count -eq 0) { '-' } else { $status.OpenPorts -join ', ' }
        $item.SubItems.Add($readyPortsText) | Out-Null
        $item.Tag = $service
        if ($status.State -eq '运行中') {
            $item.ForeColor = $script:Theme.Ok
        } elseif ($status.State -eq '启动中') {
            $item.ForeColor = $script:Theme.Warn
        } else {
            $item.ForeColor = $script:Theme.Muted
        }
        [void]$script:serviceList.Items.Add($item)
    }

    if ($selectedId) {
        foreach ($item in $script:serviceList.Items) {
            if ($item.Tag.id -eq $selectedId) { $item.Selected = $true; break }
        }
    }
    Set-Status ("已刷新 {0} 个服务" -f $script:Config.services.Count)
}

function Get-SelectedService {
    if ($null -eq $script:serviceList -or $script:serviceList.SelectedItems.Count -eq 0) { return $null }
    return $script:serviceList.SelectedItems[0].Tag
}

function Invoke-ServiceAction {
    param(
        [ValidateSet('start', 'stop')][string]$Mode,
        [object[]]$Services
    )

    if ($script:busy) { Add-Log '已有操作正在执行，请稍候。'; return }
    $targets = @($Services | Where-Object { $null -ne $_ })
    if ($targets.Count -eq 0) {
        Add-Log "$(if ($Mode -eq 'start') { '启动' } else { '停止' })：没有选中服务。"
        return
    }

    Set-Busy $true
    try {
        foreach ($service in $targets) {
            if ($Mode -eq 'start') {
                $result = Start-ServiceItem -Service $service
                Add-Log ("启动 {0}：{1}" -f $service.name, $result.Message)
            } else {
                $result = Stop-ServiceItem -Service $service
                Add-Log ("停止 {0}：{1}" -f $service.name, $result.Message)
            }
        }
        Refresh-ServiceList
        Set-Status ("已处理 {0} 个服务" -f $targets.Count) -IsSuccess
    } catch {
        Add-Log "操作出错：$($_.Exception.Message)"
        Set-Status "操作出错：$($_.Exception.Message)" -IsError
    } finally {
        Set-Busy $false
    }
}

# ---------------- 面板构建 ----------------
function Get-ToolPanel {
    $panel = [System.Windows.Forms.Panel]::new()
    $panel.BackColor = $script:Theme.Bg
    $panel.Size = [System.Drawing.Size]::new(760, 738)

    $null = New-ToolLabel $panel '服务管理' 24 18 710 34 -Font $script:Theme.Title -Color $script:Theme.Text
    $null = New-ToolLabel $panel '检测 MySQL、Redis、mosquitto、SeaweedFS 等本地服务的运行状态，并支持启动与停止。' 24 54 710 22

    $listGroup = New-ToolGroup $panel '服务状态' 24 86 712 330
    $script:serviceList = [System.Windows.Forms.ListView]::new()
    $script:serviceList.View = [System.Windows.Forms.View]::Details
    $script:serviceList.FullRowSelect = $true
    $script:serviceList.MultiSelect = $false
    $script:serviceList.Location = [System.Drawing.Point]::new(12, 26)
    $script:serviceList.Size = [System.Drawing.Size]::new(688, 288)
    $script:serviceList.Columns.Add('服务', 120) | Out-Null
    $script:serviceList.Columns.Add('状态', 80) | Out-Null
    $script:serviceList.Columns.Add('进程名', 120) | Out-Null
    $script:serviceList.Columns.Add('PID', 100) | Out-Null
    $script:serviceList.Columns.Add('端口', 110) | Out-Null
    $script:serviceList.Columns.Add('就绪端口', 150) | Out-Null
    $listGroup.Controls.Add($script:serviceList)

    $actionGroup = New-ToolGroup $panel '操作' 24 428 712 76
    $script:buttons.refresh = New-ToolButton $actionGroup '刷新状态' 16 22 100 34
    $script:buttons.startOne = New-ToolButton $actionGroup '启动选中' 128 22 100 34 -Accent
    $script:buttons.stopOne = New-ToolButton $actionGroup '停止选中' 240 22 100 34
    $script:buttons.startAll = New-ToolButton $actionGroup '全部启动' 352 22 100 34 -Accent
    $script:buttons.stopAll = New-ToolButton $actionGroup '全部停止' 464 22 100 34
    $script:buttons.clearLog = New-ToolButton $actionGroup '清空日志' 576 22 100 34

    $logGroup = New-ToolGroup $panel '运行日志' 24 516 712 154
    $script:logBox = [System.Windows.Forms.ListBox]::new()
    $script:logBox.Location = [System.Drawing.Point]::new(12, 26)
    $script:logBox.Size = [System.Drawing.Size]::new(688, 116)
    $script:logBox.Font = [System.Drawing.Font]::new('Consolas', 9)
    $script:logBox.HorizontalScrollbar = $true
    $logGroup.Controls.Add($script:logBox)

    $script:statusLabel = New-ToolLabel $panel '就绪' 24 682 712 22 -Color $script:Theme.Muted
    $script:configLabel = New-ToolLabel $panel "配置来源：$($script:Config.source)" 24 708 712 22 -Color $script:Theme.Muted

    $script:busy = $false
    $script:buttons.refresh.Add_Click({ Refresh-ServiceList })
    $script:buttons.startOne.Add_Click({ Invoke-ServiceAction -Mode start -Services @(Get-SelectedService) })
    $script:buttons.stopOne.Add_Click({ Invoke-ServiceAction -Mode stop -Services @(Get-SelectedService) })
    $script:buttons.startAll.Add_Click({ Invoke-ServiceAction -Mode start -Services $script:Config.services })
    $script:buttons.stopAll.Add_Click({ Invoke-ServiceAction -Mode stop -Services $script:Config.services })
    $script:buttons.clearLog.Add_Click({
        $script:logBox.Items.Clear()
        Set-Status '日志已清空'
    })

    Refresh-ServiceList
    Add-Log "配置来源：$($script:Config.source)"
    return $panel
}

Export-ModuleMember -Function Get-ToolMeta, Initialize-ToolModule, Test-ToolModule, Stop-ToolModule, Get-ToolPanel
