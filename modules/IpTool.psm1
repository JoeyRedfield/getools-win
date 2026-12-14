# IpTool.psm1 - IP 网络设置工具模块
# IP 网络设置工具，自行编写
# 业务函数保留原命名，状态由模块作用域隔离，宿主无需了解本模块细节。

Import-Module (Join-Path $PSScriptRoot '..\lib\UiHelpers.psm1') -Force

$script:Ctx = $null
$script:Theme = $null
$script:IpConfig = $null
$script:Ipv4Pattern = '^(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}$'

function Get-ToolMeta {
    [pscustomobject]@{
        Id    = 'IpTool'
        Title = 'IP 网络设置'
        Order = 10
        Desc  = '网卡切换、静态 IPv4 / DHCP 配置、连通性检测'
    }
}

function Initialize-ToolModule {
    param([hashtable]$Context)
    $script:Ctx = $Context
    $script:Theme = Get-ToolTheme
    $script:IpConfig = Import-IpConfig -Root $Context.Root
}

function Import-IpConfig {
    param([string]$Root)

    $configPath = Join-Path $Root 'config\ip-config.json'
    $config = @{
        ipAddress                 = '192.0.2.10'
        subnetMask                = '255.255.255.0'
        gateway                   = '192.0.2.1'
        dns1                      = '192.0.2.53'
        dns2                      = ''
        connectivityTarget        = 'bing.com'
        connectivityTargetInternal = ''
        connectivityTargetExternal = 'bing.com'
        source                    = '内置默认值（未找到配置文件）'
    }

    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $raw = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $config.ipAddress                 = [string]$raw.ipAddress
            $config.subnetMask                = [string]$raw.subnetMask
            $config.gateway                   = [string]$raw.gateway
            $config.dns1                      = [string]$raw.dns1
            $config.dns2                      = [string]$raw.dns2
            $config.connectivityTarget        = [string]$raw.connectivityTarget
            $config.connectivityTargetInternal = [string]$raw.connectivityTargetInternal
            $config.connectivityTargetExternal = [string]$raw.connectivityTargetExternal
            $config.source                    = $configPath
            if ([string]::IsNullOrWhiteSpace($config.connectivityTargetExternal)) {
                $config.connectivityTargetExternal = if ($config.connectivityTarget) { $config.connectivityTarget } else { 'bing.com' }
            }
        } catch {
            $config.source = "配置读取失败，已使用默认值：$($_.Exception.Message)"
        }
    }
    return $config
}

function Test-IsPrivateIPv4 {
    param([string]$Address)

    if ($Address -notmatch $script:Ipv4Pattern) { return $false }
    $octets = @($Address.Split('.') | ForEach-Object { [int]$_ })
    if ($octets[0] -eq 10) { return $true }
    if ($octets[0] -eq 172 -and $octets[1] -ge 16 -and $octets[1] -le 31) { return $true }
    if ($octets[0] -eq 192 -and $octets[1] -eq 168) { return $true }
    return $false
}

function Resolve-ExternalConnectivityTarget {
    param([hashtable]$Config)

    $external = if ($Config.ContainsKey('connectivityTargetExternal')) { [string]$Config.connectivityTargetExternal } else { '' }
    if ([string]::IsNullOrWhiteSpace($external)) {
        $external = if ($Config.ContainsKey('connectivityTarget')) { [string]$Config.connectivityTarget } else { '' }
    }
    if ([string]::IsNullOrWhiteSpace($external)) { $external = 'bing.com' }
    return $external
}

function Resolve-ConnectivityTarget {
    param([string]$Address, [hashtable]$Config)

    if (Test-IsPrivateIPv4 -Address $Address) {
        $internal = if ($Config.ContainsKey('connectivityTargetInternal')) { [string]$Config.connectivityTargetInternal } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($internal)) { return $internal }
    }
    return (Resolve-ExternalConnectivityTarget -Config $Config)
}

function Test-ToolModule {
    if ((ConvertTo-PrefixLength '255.255.254.0') -ne 23) { throw 'Mask-to-prefix self-test failed.' }
    if ((ConvertTo-SubnetMask 23) -ne '255.255.254.0') { throw 'Prefix-to-mask self-test failed.' }
    $invalidMaskRejected = $false
    try { $null = ConvertTo-PrefixLength '255.0.255.0' } catch { $invalidMaskRejected = $true }
    if (-not $invalidMaskRejected) { throw 'Non-contiguous mask self-test failed.' }
    $invalidIpRejected = $false
    try { Assert-IPv4 '999.1.1.1' 'IP' } catch { $invalidIpRejected = $true }
    if (-not $invalidIpRejected) { throw 'Invalid IPv4 self-test failed.' }
    if (-not (Test-IsPrivateIPv4 -Address '10.1.2.3')) { throw 'Private IPv4 detection self-test failed.' }
    if (-not (Test-IsPrivateIPv4 -Address '192.168.1.1')) { throw 'Private IPv4 detection self-test failed.' }
    if (Test-IsPrivateIPv4 -Address '8.8.8.8') { throw 'Public IPv4 detection self-test failed.' }
    $cfg = Import-IpConfig -Root $script:Ctx.Root
    if (-not $cfg.ContainsKey('ipAddress') -or [string]::IsNullOrWhiteSpace($cfg.ipAddress)) { throw 'IP config self-test failed.' }
    if ([string]::IsNullOrWhiteSpace($cfg.connectivityTargetExternal)) { throw 'External connectivity target config self-test failed.' }
    if (-not [string]::IsNullOrWhiteSpace($cfg.connectivityTargetInternal) -and
        (Resolve-ConnectivityTarget -Address '10.1.2.3' -Config $cfg) -ne $cfg.connectivityTargetInternal) { throw 'Internal connectivity target self-test failed.' }
    if ((Resolve-ConnectivityTarget -Address '8.8.8.8' -Config $cfg) -ne $cfg.connectivityTargetExternal) { throw 'External connectivity target self-test failed.' }
    # 切换 DHCP 固定走外网目标，即使 DHCP 拿到的是内网地址也不套内网目标。
    $dhcpTarget = Resolve-ExternalConnectivityTarget -Config @{ connectivityTargetExternal = 'bing.com'; connectivityTargetInternal = 'go.gree.com' }
    if ($dhcpTarget -ne 'bing.com') { throw 'DHCP connectivity target self-test failed.' }
    if ((Resolve-ExternalConnectivityTarget -Config $cfg) -ne $cfg.connectivityTargetExternal) { throw 'External target resolution self-test failed.' }
    if (-not (Test-NetshAlreadyAppliedOutput -Text 'netsh 执行失败 (退出码 1)。已在此接口上启用DHCP。')) { throw 'Already-applied netsh output self-test failed.' }
    if (-not (Test-NetshAlreadyAppliedOutput -Text 'DHCP is already enabled on this interface.')) { throw 'English already-applied netsh output self-test failed.' }
    if (-not (Test-NetshAlreadyAppliedOutput -Text 'The object already exists.')) { throw 'Static already-applied netsh output self-test failed.' }
    if (Test-NetshAlreadyAppliedOutput -Text 'netsh 执行失败 (退出码 1)。拒绝访问。') { throw 'Unrelated netsh output self-test failed.' }
    $joined = Get-ProcessOutputText -Output @('第一行', '第二行')
    if ($joined -ne "第一行`n第二行") { throw 'Process output text self-test failed.' }
    $joinedWithNull = Get-ProcessOutputText -Output @($null, ' 有内容 ', '')
    if ($joinedWithNull -ne '有内容') { throw 'Process output text null-handling self-test failed.' }
    if (-not (Test-HostConsoleNoiseException -Exception ([System.Exception]::new('使用"0"个参数调用"EndProcessing"时发生异常:"获取控制台输出缓冲区信息时，出现 Win32 内部错误"句柄无效。"0x6。')))) { throw 'Host console noise detection self-test failed.' }
    if (Test-HostConsoleNoiseException -Exception ([System.Exception]::new('netsh 执行失败 (退出码 1)。拒绝访问。'))) { throw 'Real netsh error must not be treated as console noise.' }
    # 只读 netsh 调用：验证 .NET Process 重定向路径可用且不会向 PowerShell 管道泄漏输出。
    $netshResult = @(Invoke-Netsh -Arguments @('interface', 'ipv4', 'show', 'config'))
    if ($netshResult.Count -ne 0) { throw 'Invoke-Netsh leaked output to the pipeline.' }
    Write-Output ("IpTool self-test passed. Config: {0}" -f $cfg.source)
}

function Stop-ToolModule {
    Stop-ConnectivityCheck
}

# ---------------- 原 ip-manager.ps1 业务代码 ----------------
function New-UiLabel {
    param(
        [System.Windows.Forms.Control]$Parent,
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height = 24
    )
    New-ToolLabel -Parent $Parent -Text $Text -X $X -Y $Y -Width $Width -Height $Height
}

function New-UiField {
    param(
        [System.Windows.Forms.Control]$Parent,
        [string]$Caption,
        [string]$Value,
        [int]$X,
        [int]$Y,
        [int]$Width
    )
    New-ToolField -Parent $Parent -Caption $Caption -Value $Value -X $X -Y $Y -Width $Width
}

function Assert-IPv4 {
    param([string]$Value, [string]$Field, [switch]$Optional)
    if ([string]::IsNullOrWhiteSpace($Value)) {
        if ($Optional) { return }
        throw "$Field 不能为空。"
    }
    if ($Value -notmatch $script:Ipv4Pattern) { throw "$Field 不是有效的 IPv4 地址。" }
}

function ConvertTo-PrefixLength {
    param([string]$Mask)
    Assert-IPv4 -Value $Mask -Field '子网掩码'
    $bytes = [System.Net.IPAddress]::Parse($Mask).GetAddressBytes()
    $bits = ($bytes | ForEach-Object { [Convert]::ToString([int]$_, 2).PadLeft(8, '0') }) -join ''
    if ($bits -notmatch '^1*0*$') { throw '子网掩码必须由连续的 1 和 0 组成。' }
    return ($bits -replace '0+$', '').Length
}

function ConvertTo-SubnetMask {
    param([ValidateRange(0, 32)][int]$PrefixLength)
    $bytes = @()
    for ($index = 0; $index -lt 4; $index++) {
        $remaining = $PrefixLength - ($index * 8)
        if ($remaining -ge 8) { $bytes += 255 }
        elseif ($remaining -le 0) { $bytes += 0 }
        else { $bytes += [int](256 - [Math]::Pow(2, 8 - $remaining)) }
    }
    return $bytes -join '.'
}

function Set-DisplayValue {
    param([System.Windows.Forms.Label]$Label, [string]$Caption, [string]$Value)
    $Label.Text = "$Caption：$Value"
}

function Set-Status {
    param([string]$Text, [switch]$IsError)
    $script:statusLabel.Text = $Text
    $script:statusLabel.ForeColor = if ($IsError) { $script:Theme.Error } else { $script:Theme.Muted }
}

function Update-CurrentNetwork {
    $selected = $script:adapterSelector.SelectedItem
    if ($null -eq $selected) {
        Set-DisplayValue $script:ipValueLabel 'IPv4 地址' '未获取'
        Set-DisplayValue $script:maskValueLabel '子网掩码' '--'
        Set-DisplayValue $script:gatewayValueLabel '默认网关' '未配置'
        Set-DisplayValue $script:modeValueLabel '获取方式' '--'
        Set-DisplayValue $script:dnsValueLabel 'DNS 服务器' '未配置'
        $script:applyStaticButton.Enabled = $false
        $script:applyDhcpButton.Enabled = $false
        return
    }

    try {
        $configuration = Get-NetIPConfiguration -InterfaceIndex $selected.InterfaceIndex -ErrorAction Stop
        $ipInterface = Get-NetIPInterface -InterfaceIndex $selected.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop
        $addresses = @($configuration.IPv4Address | Where-Object { $_.IPAddress })
        $ipText = (@($addresses | ForEach-Object { $_.IPAddress }) -join ', ')
        $maskText = (@($addresses | ForEach-Object { ConvertTo-SubnetMask -PrefixLength $_.PrefixLength }) -join ', ')
        $gateways = @($configuration.IPv4DefaultGateway | ForEach-Object { $_.NextHop } | Where-Object { $_ })
        $dnsServers = @($configuration.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ })
        $mode = if ($ipInterface.Dhcp -eq 'Enabled') { '自动 (DHCP)' } else { '手动 (静态)' }

        Set-DisplayValue $script:ipValueLabel 'IPv4 地址' $(if ($ipText) { $ipText } else { '未获取' })
        Set-DisplayValue $script:maskValueLabel '子网掩码' $(if ($maskText) { $maskText } else { '--' })
        Set-DisplayValue $script:gatewayValueLabel '默认网关' $(if ($gateways.Count) { $gateways -join ', ' } else { '未配置' })
        Set-DisplayValue $script:modeValueLabel '获取方式' $mode
        Set-DisplayValue $script:dnsValueLabel 'DNS 服务器' $(if ($dnsServers.Count) { $dnsServers -join ', ' } else { '未配置' })
        $script:modeValueLabel.ForeColor = if ($ipInterface.Dhcp -eq 'Enabled') { $script:Theme.Ok } else { $script:Theme.Warn }
        $script:applyStaticButton.Enabled = $true
        $script:applyDhcpButton.Enabled = $true
        Set-Status "已读取，连接状态：$($ipInterface.ConnectionState)"
    } catch {
        Set-DisplayValue $script:ipValueLabel 'IPv4 地址' '读取失败'
        Set-DisplayValue $script:maskValueLabel '子网掩码' '--'
        Set-DisplayValue $script:gatewayValueLabel '默认网关' '--'
        Set-DisplayValue $script:modeValueLabel '获取方式' '--'
        Set-DisplayValue $script:dnsValueLabel 'DNS 服务器' '--'
        Set-Status "读取网络设定失败：$($_.Exception.Message)" -IsError
    }
}

function Update-AdapterList {
    $previous = $script:adapterSelector.SelectedItem
    $previousAlias = if ($previous) { $previous.InterfaceAlias } else { $null }
    $updating = $false
    try {
        $interfaces = @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object { $_.InterfaceAlias -notlike 'Loopback*' } |
            Sort-Object InterfaceIndex)
        $script:adapterSelector.BeginUpdate()
        $updating = $true
        $script:adapterSelector.Items.Clear()
        foreach ($networkInterface in $interfaces) {
            [void]$script:adapterSelector.Items.Add([pscustomobject]@{
                Display        = ('{0}  (索引 {1})' -f $networkInterface.InterfaceAlias, $networkInterface.InterfaceIndex)
                InterfaceAlias = $networkInterface.InterfaceAlias
                InterfaceIndex = [int]$networkInterface.InterfaceIndex
            })
        }

        if ($script:adapterSelector.Items.Count -eq 0) {
            Update-CurrentNetwork
            Set-Status '没有可用的 IPv4 网络适配器。' -IsError
            return
        }

        $preferredAlias = if ($previousAlias) { $previousAlias } else { '以太网' }
        $preferredIndex = 0
        for ($index = 0; $index -lt $script:adapterSelector.Items.Count; $index++) {
            if ($script:adapterSelector.Items[$index].InterfaceAlias -eq $preferredAlias) {
                $preferredIndex = $index
                break
            }
        }
        $script:adapterSelector.SelectedIndex = $preferredIndex
    } catch {
        Set-Status "读取网络适配器失败：$($_.Exception.Message)" -IsError
    } finally {
        if ($updating) { $script:adapterSelector.EndUpdate() }
    }
}

function Test-NetshAlreadyAppliedOutput {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    # netsh 对“重复应用”会返回退出码 1 并输出下面这些提示，语义上是无需变更，不应弹错。
    $patterns = @(
        '已在此接口上启用\s*DHCP',
        'DHCP\s+is\s+already\s+enabled\s+on\s+this\s+interface',
        'The\s+object\s+already\s+exists',
        '对象已存在'
    )
    foreach ($pattern in $patterns) {
        if ($Text -match $pattern) { return $true }
    }
    return $false
}

function Get-ProcessOutputText {
    param($Output)

    # 只用 .NET 集合与 foreach 关键字拼接，不经过管道、Out-String 或格式化子系统。
    # 宿主若没有有效控制台句柄，任何 Out-* / Format-* cmdlet 都会抛 Win32 0x6。
    $items = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in @($Output)) {
        if ($null -eq $entry) { continue }
        $text = $entry.ToString().Trim()
        if (-not [string]::IsNullOrWhiteSpace($text)) { $items.Add($text) }
    }
    return [string]::Join("`n", $items)
}

function Test-HostConsoleNoiseException {
    param($Exception)

    # 兼容旧启动方式（宿主 FreeConsole）时 PowerShell 输出子系统的无害异常：
    # 「使用 0 个参数调用 EndProcessing 时发生异常：获取控制台输出缓冲区信息时…
    # Win32 内部错误 句柄无效 0x6」。网络操作本身没有失败，不应弹「设置失败」。
    $message = [string]$Exception.Message
    if ($null -ne $Exception.InnerException) { $message += ' ' + $Exception.InnerException.Message }
    return ($message -match 'EndProcessing' -and
            $message -match '0x6|句柄无效|控制台输出缓冲区|console output buffer|handle is invalid')
}

function Invoke-Netsh {
    param([string[]]$Arguments)

    # 不用 `& netsh ... 2>&1`：PowerShell 捕获 native 输出时会走宿主输出/错误流，
    # 在无有效控制台句柄的 GUI 宿主里会抛 Win32 0x6 并包成 EndProcessing 异常。
    # 改用 .NET Process 直接重定向 stdout/stderr，全程不触碰 PowerShell 管道。
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = Join-Path $env:SystemRoot 'System32\netsh.exe'
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($argument in $Arguments) {
        $key = $null
        $value = $null
        if ($argument -match '^([^=]+)=(.*)$') {
            $key = $Matches[1]
            $value = $Matches[2]
        }
        if ($null -ne $value -and $value -match '\s') {
            $parts.Add($key + '="' + $value + '"')
        } elseif ($argument -match '\s') {
            $parts.Add('"' + $argument + '"')
        } else {
            $parts.Add($argument)
        }
    }
    $startInfo.Arguments = [string]::Join(' ', $parts)
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::Default
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::Default

    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $exitCode = $process.ExitCode
    } finally {
        $process.Dispose()
    }

    if ($exitCode -eq 0) { return }
    $details = Get-ProcessOutputText -Output @($stdout, $stderr)
    # 重复应用 = 目标状态已生效，静默跳过，由调用方继续做连通性检查。
    if (Test-NetshAlreadyAppliedOutput -Text $details) { return }
    throw "netsh 执行失败 (退出码 $exitCode)。$details"
}

function Get-InterfaceDnsSource {
    param([int]$InterfaceIndex)

    $result = @{ IsDhcp = $false; Servers = @() }
    try {
        $adapter = Get-NetAdapter -InterfaceIndex $InterfaceIndex -ErrorAction Stop
        $guid = [string]$adapter.InterfaceGuid
        if (-not [string]::IsNullOrWhiteSpace($guid)) {
            $registryPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$guid"
            $properties = Get-ItemProperty -LiteralPath $registryPath -ErrorAction Stop
            $nameServer = [string]$properties.NameServer
            if ([string]::IsNullOrWhiteSpace($nameServer)) {
                $result.IsDhcp = $true
                $dhcpNameServer = [string]$properties.DhcpNameServer
                if (-not [string]::IsNullOrWhiteSpace($dhcpNameServer)) {
                    $result.Servers = @($dhcpNameServer -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                }
            } else {
                $result.Servers = @($nameServer -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            }
        }
    } catch {
        # 读取 DNS 来源失败时按当前生效的服务器地址兜底判断
    }
    if ($result.Servers.Count -eq 0) {
        $result.Servers = @(Get-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            ForEach-Object { $_.ServerAddresses } | Where-Object { $_ })
    }
    return $result
}

function Test-StaticAddressApplied {
    param(
        [int]$InterfaceIndex,
        [string]$Address,
        [string]$Mask,
        [string]$Gateway
    )

    try {
        $ipInterface = Get-NetIPInterface -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop
        if ($ipInterface.Dhcp -ne 'Disabled') { return $false }

        $configuration = Get-NetIPConfiguration -InterfaceIndex $InterfaceIndex -ErrorAction Stop
        $prefixLength = ConvertTo-PrefixLength $Mask
        $matched = @($configuration.IPv4Address | Where-Object {
            $_.IPAddress -eq $Address -and $_.PrefixLength -eq $prefixLength
        })
        if ($matched.Count -eq 0) { return $false }

        $gateways = @($configuration.IPv4DefaultGateway | ForEach-Object { $_.NextHop } | Where-Object { $_ })
        if ([string]::IsNullOrWhiteSpace($Gateway)) { return ($gateways.Count -eq 0) }
        return ($gateways -contains $Gateway)
    } catch {
        return $false
    }
}

function Test-DhcpAddressApplied {
    param([int]$InterfaceIndex)

    try {
        $ipInterface = Get-NetIPInterface -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop
        return ($ipInterface.Dhcp -eq 'Enabled')
    } catch {
        return $false
    }
}

function Test-DnsStateApplied {
    param(
        [int]$InterfaceIndex,
        [string[]]$DesiredServers
    )

    $desired = @($DesiredServers | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $current = Get-InterfaceDnsSource -InterfaceIndex $InterfaceIndex
    if ($desired.Count -eq 0) { return $current.IsDhcp }
    if ($current.IsDhcp) { return $false }
    return (($current.Servers -join ',') -eq ($desired -join ','))
}

function Get-PingFailureText {
    param($Reply, $Exception)
    if ($null -ne $Exception) {
        $baseException = $Exception.GetBaseException()
        return "请求失败：$($baseException.Message)"
    }
    if ($null -eq $Reply) { return '无返回结果' }
    switch ([string]$Reply.Status) {
        'TimedOut'                   { return '请求超时' }
        'DestinationHostUnreachable' { return '目标主机不可达' }
        'DestinationNetworkUnreachable' { return '目标网络不可达' }
        'DestinationPortUnreachable' { return '目标端口不可达' }
        'TtlExpired'                 { return 'TTL 过期' }
        default                      { return "状态：$($Reply.Status)" }
    }
}

function Update-ConnectivityLabels {
    param([string]$StateText, [System.Drawing.Color]$StateColor, [string]$DetailText)
    $script:connectivityStateLabel.Text = $StateText
    $script:connectivityStateLabel.ForeColor = $StateColor
    $script:connectivityDetailLabel.Text = $DetailText
}

function Stop-ConnectivityCheck {
    $script:connectivityRunning = $false
    if ($null -ne $script:connectivityTask -and $script:connectivityTask.IsCompleted -and $null -ne $script:connectivityPing) {
        $script:connectivityPing.Dispose()
    }
    $script:connectivityTask = $null
    $script:connectivityPing = $null
    if ($null -ne $script:connectivityTimer) { $script:connectivityTimer.Stop() }
}

function Start-ConnectivityCheck {
    param([string]$TargetHost)
    Stop-ConnectivityCheck
    $script:connectivityTarget = $TargetHost
    $script:connectivityAttempt = 0
    $script:connectivityNextAt = [DateTime]::UtcNow
    $script:connectivityRunning = $true
    $script:connectivityTargetLabel.Text = "目标主机：$TargetHost"
    $script:connectivityTargetLabel.ForeColor = $script:Theme.Text
    Update-ConnectivityLabels -StateText '状态：正在检测…' -StateColor $script:Theme.Warn -DetailText '上次结果：等待第 1 次 ping'
    $script:connectivityTimer.Start()
}

function Update-ConnectivityCheck {
    if (-not $script:connectivityRunning) { return }

    if ($null -ne $script:connectivityTask) {
        if (-not $script:connectivityTask.IsCompleted) { return }

        $finishedTask = $script:connectivityTask
        $finishedPing = $script:connectivityPing
        $script:connectivityTask = $null
        $script:connectivityPing = $null
        if ($null -ne $finishedPing) { $finishedPing.Dispose() }

        if ($finishedTask.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) {
            $reply = $finishedTask.Result
            if ($null -ne $reply -and $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                $script:connectivityRunning = $false
                $script:connectivityTimer.Stop()
                Update-ConnectivityLabels -StateText "状态：已连通（第 $($script:connectivityAttempt) 次 ping 成功）" -StateColor $script:Theme.Ok -DetailText ("上次结果：延迟 {0} ms，目标 IP：{1}" -f $reply.RoundtripTime, $reply.Address)
                Set-Status "已连通：$($script:connectivityTarget)"
                return
            }
            $failureText = Get-PingFailureText -Reply $reply
        } else {
            $failureText = Get-PingFailureText -Exception $finishedTask.Exception
        }

        $retrySeconds = Get-Random -Minimum 1 -Maximum 3
        $script:connectivityNextAt = [DateTime]::UtcNow.AddSeconds($retrySeconds)
        Update-ConnectivityLabels -StateText "状态：第 $($script:connectivityAttempt) 次未连通，$retrySeconds 秒后重试…" -StateColor $script:Theme.Error -DetailText "上次结果：$failureText"
        return
    }

    if ([DateTime]::UtcNow -lt $script:connectivityNextAt) { return }

    $script:connectivityAttempt++
    $ping = [System.Net.NetworkInformation.Ping]::new()
    $script:connectivityPing = $ping
    Update-ConnectivityLabels -StateText "状态：正在检测…（第 $($script:connectivityAttempt) 次）" -StateColor $script:Theme.Warn -DetailText "第 $($script:connectivityAttempt) 次 ping 进行中，超时 1.5 秒"
    try {
        $script:connectivityTask = $ping.SendPingAsync($script:connectivityTarget, 1500)
    } catch {
        $script:connectivityTask = $null
        $script:connectivityPing = $null
        $ping.Dispose()
        $retrySeconds = Get-Random -Minimum 1 -Maximum 3
        $script:connectivityNextAt = [DateTime]::UtcNow.AddSeconds($retrySeconds)
        Update-ConnectivityLabels -StateText "状态：第 $($script:connectivityAttempt) 次未连通，$retrySeconds 秒后重试…" -StateColor $script:Theme.Error -DetailText "上次结果：请求失败：$($_.Exception.GetBaseException().Message)"
    }
}

# ---------------- 面板构建 ----------------
function Get-ToolPanel {
    $cfg = $script:IpConfig
    $panel = [System.Windows.Forms.Panel]::new()
    $panel.BackColor = $script:Theme.Bg
    $panel.Size = [System.Drawing.Size]::new(760, 738)

    $titleLabel = New-UiLabel $panel 'IP 网络设置' 24 18 710 34
    $titleLabel.Font = $script:Theme.Title
    $titleLabel.ForeColor = $script:Theme.Text
    $null = New-UiLabel $panel '网络适配器' 24 62 150 22

    $script:adapterSelector = [System.Windows.Forms.ComboBox]::new()
    $script:adapterSelector.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $script:adapterSelector.DisplayMember = 'Display'
    $script:adapterSelector.Location = [System.Drawing.Point]::new(24, 84)
    $script:adapterSelector.Size = [System.Drawing.Size]::new(598, 30)
    $panel.Controls.Add($script:adapterSelector)

    $refreshButton = New-ToolButton $panel '刷新' 634 83 102 32
    $currentGroup = New-ToolGroup $panel '当前 IPv4 网络设定' 24 128 712 182
    $script:ipValueLabel      = New-UiLabel $currentGroup 'IPv4 地址：--' 18 32 320
    $script:maskValueLabel    = New-UiLabel $currentGroup '子网掩码：--' 360 32 330
    $script:gatewayValueLabel = New-UiLabel $currentGroup '默认网关：--' 18 68 320
    $script:modeValueLabel    = New-UiLabel $currentGroup '获取方式：--' 360 68 330
    $script:dnsValueLabel     = New-UiLabel $currentGroup 'DNS 服务器：--' 18 104 672

    $connectivityGroup = New-ToolGroup $panel '网络连通性检查' 24 322 712 86
    $initialTarget = Resolve-ConnectivityTarget -Address $cfg.ipAddress -Config $cfg
    $script:connectivityTargetLabel = New-UiLabel $connectivityGroup "目标主机：$initialTarget" 18 26 340
    $script:connectivityStateLabel  = New-UiLabel $connectivityGroup '状态：未开始（切换网络后自动检测）' 360 26 334
    $script:connectivityDetailLabel = New-UiLabel $connectivityGroup '上次结果：切换网络后自动 ping 目标主机，连通即停止。' 18 54 672

    $staticGroup = New-ToolGroup $panel '静态 IPv4 配置' 24 420 712 220
    $script:addressField = New-UiField $staticGroup 'IP 地址' $cfg.ipAddress 18 30 320
    $script:maskField    = New-UiField $staticGroup '子网掩码' $cfg.subnetMask 360 30 320
    $script:gatewayField = New-UiField $staticGroup '默认网关' $cfg.gateway 18 92 320
    $script:dns1Field    = New-UiField $staticGroup '首选 DNS' $cfg.dns1 360 92 320
    $script:dns2Field    = New-UiField $staticGroup '备用 DNS' $cfg.dns2 18 146 320

    $script:applyStaticButton = New-ToolButton $panel '应用静态配置' 24 654 230 38 -Accent
    $script:applyDhcpButton   = New-ToolButton $panel '切换为 DHCP 自动获取' 268 654 230 38
    $script:statusLabel = New-ToolLabel $panel "配置来源：$($cfg.source)" 24 700 712 24 -Color $script:Theme.Muted

    $script:connectivityTimer = [System.Windows.Forms.Timer]::new()
    $script:connectivityTimer.Interval = 100
    $script:connectivityTimer.Add_Tick({
        try {
            Update-ConnectivityCheck
        } catch {
            $script:connectivityRunning = $false
            $script:connectivityTimer.Stop()
            Update-ConnectivityLabels -StateText '状态：检测出错，已停止' -StateColor $script:Theme.Error -DetailText "上次结果：$($_.Exception.Message)"
            Set-Status "网络连通性检测出错：$($_.Exception.Message)" -IsError
        }
    })

    $script:connectivityRunning = $false
    $script:connectivityTarget = $null
    $script:connectivityAttempt = 0
    $script:connectivityTask = $null
    $script:connectivityPing = $null
    $script:connectivityNextAt = [DateTime]::UtcNow

    $refreshButton.Add_Click({ Update-AdapterList })
    $script:adapterSelector.Add_SelectedIndexChanged({ Update-CurrentNetwork })

    $script:applyStaticButton.Add_Click({
        try {
            if ($null -eq $script:adapterSelector.SelectedItem) { throw '请先选择网络适配器。' }
            $address = $script:addressField.Text.Trim()
            $mask = $script:maskField.Text.Trim()
            $gateway = $script:gatewayField.Text.Trim()
            $dns1 = $script:dns1Field.Text.Trim()
            $dns2 = $script:dns2Field.Text.Trim()
            Assert-IPv4 $address 'IP 地址'
            Assert-IPv4 $mask '子网掩码'
            $null = ConvertTo-PrefixLength $mask
            Assert-IPv4 $gateway '默认网关' -Optional
            Assert-IPv4 $dns1 '首选 DNS' -Optional
            Assert-IPv4 $dns2 '备用 DNS' -Optional

            $alias = $script:adapterSelector.SelectedItem.InterfaceAlias
            $message = "确认将网卡 $alias 设置为静态 IPv4？网络连接可能会短暂中断。`r`n`r`nIP 地址：$address`r`n子网掩码：$mask`r`n默认网关：$(if ($gateway) { $gateway } else { '无' })`r`n首选 DNS：$(if ($dns1) { $dns1 } else { '未设置' })`r`n备用 DNS：$(if ($dns2) { $dns2 } else { '未设置' })"
            $choice = [System.Windows.Forms.MessageBox]::Show($script:Ctx.MainForm, $message, '确认网络变更', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }

            $interfaceIndex = [int]$script:adapterSelector.SelectedItem.InterfaceIndex
            $dnsServers = @($dns1, $dns2)
            $dnsServers = @($dnsServers | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $addressApplied = Test-StaticAddressApplied -InterfaceIndex $interfaceIndex -Address $address -Mask $mask -Gateway $gateway
            $dnsApplied = Test-DnsStateApplied -InterfaceIndex $interfaceIndex -DesiredServers $dnsServers

            if (-not ($addressApplied -and $dnsApplied)) {
                $script:Ctx.MainForm.UseWaitCursor = $true
                [void](Set-Status '正在应用静态网络设定...')
                $script:Ctx.MainForm.Refresh()
            }

            if (-not $addressApplied) {
                $addressArguments = @('interface', 'ipv4', 'set', 'address', "name=$alias", 'source=static', "address=$address", "mask=$mask")
                if ($gateway) {
                    $addressArguments += "gateway=$gateway"
                    $addressArguments += 'gwmetric=1'
                } else {
                    $addressArguments += 'gateway=none'
                }
                [void](Invoke-Netsh -Arguments $addressArguments)
            }

            if (-not $dnsApplied) {
                if ($dnsServers.Count -eq 0) {
                    [void](Invoke-Netsh -Arguments @('interface', 'ipv4', 'set', 'dnsservers', "name=$alias", 'source=dhcp'))
                } else {
                    [void](Invoke-Netsh -Arguments @('interface', 'ipv4', 'set', 'dnsservers', "name=$alias", 'source=static', "address=$($dnsServers[0])", 'register=primary', 'validate=no'))
                    for ($index = 1; $index -lt $dnsServers.Count; $index++) {
                        [void](Invoke-Netsh -Arguments @('interface', 'ipv4', 'add', 'dnsservers', "name=$alias", "address=$($dnsServers[$index])", "index=$($index + 1)", 'validate=no'))
                    }
                }
            }

            $target = Resolve-ConnectivityTarget -Address $address -Config $script:IpConfig
            [void](Start-ConnectivityCheck -TargetHost $target)
            [void](Update-CurrentNetwork)
            $appliedHint = if ($addressApplied -and $dnsApplied) { '当前已是目标静态配置，跳过重复应用，' } else { '' }
            [void](Set-Status "${appliedHint}正在检测网络连通性（$target）…")
        } catch {
            if (Test-HostConsoleNoiseException -Exception $_.Exception) {
                # 宿主输出子系统的无害异常，网络设定已下发，交给连通性检测给出结论。
                [void](Set-Status '网络设定已下发，正在等待连通性检测结果…')
            } else {
                [void](Set-Status "应用失败：$($_.Exception.Message)" -IsError)
                [void][System.Windows.Forms.MessageBox]::Show($script:Ctx.MainForm, $_.Exception.Message, '设置失败', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
            }
        } finally {
            $script:Ctx.MainForm.UseWaitCursor = $false
        }
    })

    $script:applyDhcpButton.Add_Click({
        try {
            if ($null -eq $script:adapterSelector.SelectedItem) { throw '请先选择网络适配器。' }
            $alias = $script:adapterSelector.SelectedItem.InterfaceAlias
            $choice = [System.Windows.Forms.MessageBox]::Show($script:Ctx.MainForm, "确认将网卡 $alias 的 IPv4 地址和 DNS 改为 DHCP 自动获取？网络连接可能会短暂中断。", '确认网络变更', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }

            $interfaceIndex = [int]$script:adapterSelector.SelectedItem.InterfaceIndex
            $addressApplied = Test-DhcpAddressApplied -InterfaceIndex $interfaceIndex
            $dnsApplied = Test-DnsStateApplied -InterfaceIndex $interfaceIndex -DesiredServers @()

            if (-not ($addressApplied -and $dnsApplied)) {
                $script:Ctx.MainForm.UseWaitCursor = $true
                [void](Set-Status '正在切换到 DHCP...')
                $script:Ctx.MainForm.Refresh()
            }

            if (-not $addressApplied) {
                [void](Invoke-Netsh -Arguments @('interface', 'ipv4', 'set', 'address', "name=$alias", 'source=dhcp'))
            }
            if (-not $dnsApplied) {
                [void](Invoke-Netsh -Arguments @('interface', 'ipv4', 'set', 'dnsservers', "name=$alias", 'source=dhcp'))
            }

            # 切换为 DHCP 后固定检测外网目标（配置中的 connectivityTargetExternal，默认 bing.com）。
            # DHCP 拿到的地址通常是内网段，不能按地址去套内网目标。
            $target = Resolve-ExternalConnectivityTarget -Config $script:IpConfig
            [void](Start-ConnectivityCheck -TargetHost $target)
            [void](Update-CurrentNetwork)
            $appliedHint = if ($addressApplied -and $dnsApplied) { 'DHCP 已是目标配置，跳过重复应用，' } else { '' }
            [void](Set-Status "${appliedHint}正在检测网络连通性（$target）…")
        } catch {
            if (Test-HostConsoleNoiseException -Exception $_.Exception) {
                # 宿主输出子系统的无害异常，网络设定已下发，交给连通性检测给出结论。
                [void](Set-Status '网络设定已下发，正在等待连通性检测结果…')
            } else {
                [void](Set-Status "应用失败：$($_.Exception.Message)" -IsError)
                [void][System.Windows.Forms.MessageBox]::Show($script:Ctx.MainForm, $_.Exception.Message, '设置失败', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
            }
        } finally {
            $script:Ctx.MainForm.UseWaitCursor = $false
        }
    })

    Update-AdapterList
    return $panel
}

Export-ModuleMember -Function Get-ToolMeta, Initialize-ToolModule, Test-ToolModule, Stop-ToolModule, Get-ToolPanel
