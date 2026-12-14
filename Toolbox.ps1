param(
    [switch]$SelfTest,
    [switch]$NoElevate,
    [switch]$BuildOnly
)

$ErrorActionPreference = 'Stop'

# ============================================================
# 工具箱宿主：只负责发现 / 装载 / 卸载模块，不含工具业务逻辑
# 模块契约（modules/*.psm1 必须导出）：
#   Get-ToolMeta          返回 @{ Id; Title; Order; Desc }
#   Initialize-ToolModule 接收 @{ Root; MainForm } 上下文
#   Get-ToolPanel         返回要放进标签页的 Control
#   Stop-ToolModule       关闭窗口时清理资源
#   Test-ToolModule       可选，自测入口
# ============================================================
$script:ToolRoot = $PSScriptRoot
$script:ModuleDir = Join-Path $script:ToolRoot 'modules'
$script:RequiredExports = @('Get-ToolMeta', 'Initialize-ToolModule', 'Get-ToolPanel', 'Stop-ToolModule')
$script:LoadedModules = @()

if (-not $SelfTest -and -not $NoElevate -and -not $BuildOnly) {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $elevateArgs = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
        Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -WindowStyle Hidden -ArgumentList $elevateArgs
        exit
    }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

function Import-ToolboxModules {
    param([hashtable]$Context)

    $found = @()
    $files = @(Get-ChildItem -LiteralPath $script:ModuleDir -Filter '*.psm1' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($file in $files) {
        $name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
        try {
            Import-Module $file.FullName -Force -ErrorAction Stop
            $exported = @(Get-Command -Module $name -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
            $missing = @($script:RequiredExports | Where-Object { $_ -notin $exported })
            if ($missing.Count -gt 0) {
                throw "模块缺少必需接口：$($missing -join ', ')"
            }

            $meta = & ("{0}\Get-ToolMeta" -f $name)
            & ("{0}\Initialize-ToolModule" -f $name) -Context $Context
            $found += [pscustomobject]@{
                Name      = $name
                File      = $file.FullName
                Title     = [string]$meta.Title
                Order     = [int]$meta.Order
                Desc      = [string]$meta.Desc
                Exports   = $exported
                LoadError = $null
            }
        } catch {
            $found += [pscustomobject]@{
                Name      = $name
                File      = $file.FullName
                Title     = $name
                Order     = 999
                Desc      = ''
                Exports   = @()
                LoadError = $_.Exception.Message
            }
        }
    }
    return @($found | Sort-Object Order, Name)
}

function New-ErrorPanel {
    param([string]$ModuleName, [string]$Message, [object]$Theme)
    $panel = [System.Windows.Forms.Panel]::new()
    $panel.BackColor = $Theme.Bg
    $label = [System.Windows.Forms.Label]::new()
    $label.Text = "模块 $ModuleName 加载失败：`r`n`r`n$Message"
    $label.Location = [System.Drawing.Point]::new(30, 30)
    $label.Size = [System.Drawing.Size]::new(700, 200)
    $label.ForeColor = $Theme.Error
    $label.Font = [System.Drawing.Font]::new('Microsoft YaHei UI', 10)
    $panel.Controls.Add($label)
    return $panel
}

try {
    $context = @{ Root = $script:ToolRoot; MainForm = $null }

    if ($SelfTest) {
        $modules = @(Import-ToolboxModules -Context $context)
        if ($modules.Count -eq 0) { throw 'modules 目录下没有找到任何 .psm1 模块。' }
        foreach ($module in $modules) {
            if ($null -ne $module.LoadError) {
                throw "模块 $($module.Name) 加载失败：$($module.LoadError)"
            }
            if ('Test-ToolModule' -in $module.Exports) {
                Write-Output ("[{0}] {1}" -f $module.Name, (& ("{0}\Test-ToolModule" -f $module.Name)))
            } else {
                Write-Output ("[{0}] 无自测入口，接口校验通过" -f $module.Name)
            }
        }
        Write-Output ("Toolbox self-test passed ({0} modules)." -f $modules.Count)
        exit 0
    }

    $script:toolForm = [System.Windows.Forms.Form]::new()
    $script:toolForm.Text = '实用工具箱'
    $script:toolForm.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $script:toolForm.ClientSize = [System.Drawing.Size]::new(800, 840)
    $script:toolForm.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $script:toolForm.MaximizeBox = $false
    $context.MainForm = $script:toolForm

    $modules = @(Import-ToolboxModules -Context $context)
    $script:LoadedModules = $modules
    if ($modules.Count -eq 0) {
        throw 'modules 目录下没有找到任何 .psm1 模块。'
    }

    $theme = @{ Bg = [System.Drawing.Color]::FromArgb(247, 248, 250); Error = [System.Drawing.Color]::FromArgb(176, 55, 48) }
    $tabControl = [System.Windows.Forms.TabControl]::new()
    $tabControl.Location = [System.Drawing.Point]::new(12, 12)
    $tabControl.Size = [System.Drawing.Size]::new(776, 816)
    $tabControl.Font = [System.Drawing.Font]::new('Microsoft YaHei UI', 10)
    $script:toolForm.Controls.Add($tabControl)

    $panelCounts = @()
    foreach ($module in $modules) {
        $tabPage = [System.Windows.Forms.TabPage]::new()
        $tabPage.Text = $module.Title
        $tabPage.BackColor = $theme.Bg
        $tabControl.TabPages.Add($tabPage)

        if ($null -ne $module.LoadError) {
            $tabPage.Controls.Add((New-ErrorPanel -ModuleName $module.Name -Message $module.LoadError -Theme $theme))
            $panelCounts += ("{0}:error" -f $module.Name)
            continue
        }

        try {
            $panel = & ("{0}\Get-ToolPanel" -f $module.Name)
            $tabPage.Controls.Add($panel)
            $panelCounts += ("{0}:{1}" -f $module.Name, $panel.Controls.Count)
        } catch {
            $tabPage.Controls.Add((New-ErrorPanel -ModuleName $module.Name -Message $_.Exception.Message -Theme $theme))
            $panelCounts += ("{0}:error" -f $module.Name)
        }
    }

    $script:toolForm.Add_FormClosing({
        foreach ($module in $script:LoadedModules) {
            if ($null -ne $module.LoadError) { continue }
            try {
                & ("{0}\Stop-ToolModule" -f $module.Name)
            } catch {
                # 单个模块清理失败不影响其他模块退出
            }
        }
    })

    if ($BuildOnly) {
        Write-Output ("BuildOnly OK: tabs={0}; {1}" -f $tabControl.TabPages.Count, ($panelCounts -join ', '))
        $script:toolForm.Dispose()
        exit 0
    }

    # 不要调用 FreeConsole()：启动脚本与提权重启都用 -WindowStyle Hidden 隐藏了控制台窗口，
    # 但进程仍需要有效的控制台句柄供 PowerShell 的输出/格式化子系统使用。
    # 一旦 FreeConsole，GUI 事件处理器写宿主输出时会抛「Win32 内部错误 句柄无效 0x6」，
    # 并被包装成「使用 0 个参数调用 EndProcessing 时发生异常」弹到用户面前。
    [void][System.Windows.Forms.Application]::Run($script:toolForm)
} catch {
    $startupError = $_.Exception.ToString()
    if ($SelfTest -or $BuildOnly) {
        [Console]::Error.WriteLine($startupError)
        exit 1
    }
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        [void][System.Windows.Forms.MessageBox]::Show($startupError, '工具箱启动失败', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    } catch {
        [Console]::Error.WriteLine($startupError)
    }
}
