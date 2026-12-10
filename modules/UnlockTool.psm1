# UnlockTool.psm1 - 文件解密工具模块
# 参考开源项目：https://github.com/zhangchye/YiSaiTongUnLock
# 业务函数保留原命名，状态由模块作用域隔离；解密动作仍由子进程调用 unlock-api.ps1。

Import-Module (Join-Path $PSScriptRoot '..\lib\UiHelpers.psm1') -Force

$script:Ctx = $null
$script:Theme = $null
$script:ApiScript = $null
$script:BinRoot = $null
$script:HelperExe = $null
$script:BatchExe = $null

function Get-ToolMeta {
    [pscustomobject]@{
        Id    = 'UnlockTool'
        Title = '文件解密'
        Order = 20
        Desc  = '文件/文件夹解密，结果输出到 unlock_file，原文件保持不变'
    }
}

function Initialize-ToolModule {
    param([hashtable]$Context)
    $script:Ctx = $Context
    $script:Theme = Get-ToolTheme
    $script:ApiScript = Join-Path $Context.Root 'unlock-api.ps1'
    $script:BinRoot = Join-Path $Context.Root 'bin'
    $script:HelperExe = Join-Path $script:BinRoot 'Unlock.exe'
    $script:BatchExe = Join-Path $script:BinRoot 'UnlockAll.exe'
}

function Test-ToolModule {
    if ((Test-ProcessName 'acrobat.exe') -ne 'acrobat.exe') { throw 'Process name self-test failed.' }
    $invalidRejected = $false
    try { $null = Test-ProcessName 'C:\Windows\acrobat.exe' } catch { $invalidRejected = $true }
    if (-not $invalidRejected) { throw 'Path-like process name should be rejected.' }
    Test-ApiFile
    $apiOutput = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $script:ApiScript -SelfTest 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "unlock-api.ps1 self-test failed (exit $LASTEXITCODE): $($apiOutput -join ' | ')"
    }
    Write-Output 'UnlockTool self-test passed.'
}

function Stop-ToolModule {
    if ($null -ne $script:taskTimer) { $script:taskTimer.Stop() }
}

# ---------------- 原 unlock-gui.ps1 业务代码 ----------------
function Test-ProcessName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { throw '伪装进程名不能为空。' }
    if ($Name -notmatch '^[^\\/:*?"<>|]+\.exe$') {
        throw '伪装进程名必须是简单的 .exe 文件名，不能包含路径或非法字符。'
    }
    return $Name
}

function Test-ApiFile {
    if (-not (Test-Path -LiteralPath $script:ApiScript -PathType Leaf)) { throw "缺少接口脚本：$($script:ApiScript)" }
    if (-not (Test-Path -LiteralPath $script:HelperExe -PathType Leaf)) { throw "缺少可执行文件：$($script:HelperExe)" }
    if (-not (Test-Path -LiteralPath $script:BatchExe -PathType Leaf)) { throw "缺少可执行文件：$($script:BatchExe)" }
}

function Set-Status {
    param([string]$Text, [switch]$IsError, [switch]$IsSuccess, [switch]$IsWarning)
    $script:statusLabel.Text = $Text
    if ($IsError) {
        $script:statusLabel.ForeColor = $script:Theme.Error
    } elseif ($IsWarning) {
        $script:statusLabel.ForeColor = $script:Theme.Warn
    } elseif ($IsSuccess) {
        $script:statusLabel.ForeColor = $script:Theme.Ok
    } else {
        $script:statusLabel.ForeColor = $script:Theme.Muted
    }
}

function Add-Log {
    param([string]$Text)
    $script:logBox.Items.Add(('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text))
    $script:logBox.TopIndex = $script:logBox.Items.Count - 1
}

function Add-RawLog {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return }
    $script:logBox.Items.Add($Text)
    $script:logBox.TopIndex = $script:logBox.Items.Count - 1
}

# ---------------- 面板构建 ----------------
function Get-ToolPanel {
    $panel = [System.Windows.Forms.Panel]::new()
    $panel.BackColor = $script:Theme.Bg
    $panel.Size = [System.Drawing.Size]::new(760, 676)

    $titleLabel = New-ToolLabel $panel '文件解密助手' 24 18 710 34 -Font $script:Theme.Title -Color $script:Theme.Text
    $null = New-ToolLabel $panel '选择文件或文件夹，解密结果输出到 unlock_file，原文件保持不变。' 24 52 710 22

    $settingsGroup = New-ToolGroup $panel '解密设置' 24 86 712 190

    $script:dirRadio = [System.Windows.Forms.RadioButton]::new()
    $script:dirRadio.Text = '解密整个文件夹'
    $script:dirRadio.Location = [System.Drawing.Point]::new(18, 26)
    $script:dirRadio.Size = [System.Drawing.Size]::new(150, 24)
    $script:dirRadio.Checked = $true
    $settingsGroup.Controls.Add($script:dirRadio)

    $script:fileRadio = [System.Windows.Forms.RadioButton]::new()
    $script:fileRadio.Text = '解密单个文件'
    $script:fileRadio.Location = [System.Drawing.Point]::new(180, 26)
    $script:fileRadio.Size = [System.Drawing.Size]::new(140, 24)
    $settingsGroup.Controls.Add($script:fileRadio)

    $null = New-ToolLabel $settingsGroup '目标路径' 18 58 110 22
    $script:targetField = [System.Windows.Forms.TextBox]::new()
    $script:targetField.Location = [System.Drawing.Point]::new(18, 80)
    $script:targetField.Size = [System.Drawing.Size]::new(556, 27)
    $settingsGroup.Controls.Add($script:targetField)

    $browseButton = New-ToolButton $settingsGroup '浏览…' 586 79 106 28
    $null = New-ToolLabel $settingsGroup '伪装进程名' 18 122 110 22
    $script:processBox = [System.Windows.Forms.ComboBox]::new()
    $script:processBox.Location = [System.Drawing.Point]::new(18, 144)
    $script:processBox.Size = [System.Drawing.Size]::new(300, 30)
    $script:processBox.Items.AddRange(@('acrobat.exe', 'wps.exe', 'et.exe', 'winword.exe', 'excel.exe', 'powerpnt.exe', 'wpp.exe'))
    $script:processBox.SelectedIndex = 0
    $settingsGroup.Controls.Add($script:processBox)
    $null = New-ToolLabel $settingsGroup '默认是 acrobat.exe；也可填本机能打开该文件的程序名，如 wps.exe、et.exe。' 330 126 370 30
    $script:backupCheck = [System.Windows.Forms.CheckBox]::new()
    $script:backupCheck.Text = '额外备份原文件（可选）'
    $script:backupCheck.Location = [System.Drawing.Point]::new(330, 152)
    $script:backupCheck.Size = [System.Drawing.Size]::new(360, 24)
    $script:backupCheck.Checked = $true
    $settingsGroup.Controls.Add($script:backupCheck)

    $actionGroup = New-ToolGroup $panel '执行' 24 288 712 74
    $script:startButton = New-ToolButton $actionGroup '开始解密' 18 20 210 38 -Accent
    $openTargetButton = New-ToolButton $actionGroup '打开目标' 240 20 170 38
    $clearLogButton = New-ToolButton $actionGroup '清空日志' 422 20 130 38

    $logGroup = New-ToolGroup $panel '运行日志' 24 374 712 206
    $script:logBox = [System.Windows.Forms.ListBox]::new()
    $script:logBox.Location = [System.Drawing.Point]::new(12, 26)
    $script:logBox.Size = [System.Drawing.Size]::new(688, 168)
    $script:logBox.Font = [System.Drawing.Font]::new('Consolas', 9)
    $script:logBox.HorizontalScrollbar = $true
    $logGroup.Controls.Add($script:logBox)

    $script:statusLabel = New-ToolLabel $panel '就绪' 24 592 712 24 -Color $script:Theme.Muted
    $null = New-ToolLabel $panel '提示：原文件保持不变，解密副本输出到同级 unlock_file 目录，结束后清理临时工作区。请勿对无权处理的文件使用本工具。' 24 620 712 40

    $script:apiProcess = $null
    $script:logFile = $null
    $script:resultFile = $null
    $script:logLineCount = 0

    $script:taskTimer = [System.Windows.Forms.Timer]::new()
    $script:taskTimer.Interval = 300
    $script:taskTimer.Add_Tick({
        if (-not [string]::IsNullOrWhiteSpace($script:logFile) -and (Test-Path -LiteralPath $script:logFile)) {
            $lines = @(Get-Content -LiteralPath $script:logFile -ErrorAction SilentlyContinue)
            if ($lines.Count -gt $script:logLineCount) {
                foreach ($line in ($lines | Select-Object -Skip $script:logLineCount)) { Add-RawLog $line }
                $script:logLineCount = $lines.Count
            }
        }

        if ($null -eq $script:apiProcess) { return }
        if (-not $script:apiProcess.HasExited) { return }

        $exitCode = $script:apiProcess.ExitCode
        $script:apiProcess = $null
        $script:taskTimer.Stop()
        $script:startButton.Enabled = $true

        $success = $false
        $message = "接口进程已退出，退出码：$exitCode"
        $warnings = @()
        $skippedFiles = @()
        if (Test-Path -LiteralPath $script:resultFile) {
            try {
                $result = Get-Content -LiteralPath $script:resultFile -Raw -Encoding UTF8 | ConvertFrom-Json
                $success = [bool]$result.Success
                $message = [string]$result.Message
                if ($null -ne $result.Warnings) {
                    $warnings = @($result.Warnings | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                }
                if ($null -ne $result.SkippedFiles) {
                    $skippedFiles = @($result.SkippedFiles | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                }
                if ($success -and $result.OutputPath) { $message = "$message 输出：$($result.OutputPath)" }
            } catch {
                $message = "读取解密结果失败：$($_.Exception.Message)"
            }
        }

        foreach ($warning in $warnings) { Add-Log "警告：$warning" }
        foreach ($file in $skippedFiles) { Add-Log "未还原：$file" }

        Add-Log $message
        if ($success -and $warnings.Count -eq 0) {
            Set-Status $message -IsSuccess
        } elseif ($success) {
            $warningText = "$message 警告 $($warnings.Count) 项，请查看日志。"
            Set-Status $warningText -IsWarning
            Add-Log $warningText
        } else {
            Set-Status $message -IsError
            [void][System.Windows.Forms.MessageBox]::Show($script:Ctx.MainForm, $message, '解密失败', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
        }

        Add-Log "日志与结果已保留：$($script:logFile)"
        $script:logFile = $null
        $script:resultFile = $null
    })

    $browseButton.Add_Click({
        if ($script:fileRadio.Checked) {
            $dialog = [System.Windows.Forms.OpenFileDialog]::new()
            $dialog.Title = '选择要解密的文件'
            $dialog.Filter = '所有文件 (*.*)|*.*'
            if ($dialog.ShowDialog($script:Ctx.MainForm) -eq [System.Windows.Forms.DialogResult]::OK) {
                $script:targetField.Text = $dialog.FileName
                Set-Status "已选择文件：$($dialog.FileName)"
            }
        } else {
            $dialog = [System.Windows.Forms.FolderBrowserDialog]::new()
            $dialog.Description = '选择包含加密文件的文件夹'
            if ($dialog.ShowDialog($script:Ctx.MainForm) -eq [System.Windows.Forms.DialogResult]::OK) {
                $script:targetField.Text = $dialog.SelectedPath
                Set-Status "已选择文件夹：$($dialog.SelectedPath)"
            }
        }
    })

    $script:dirRadio.Add_CheckedChanged({
        if ($script:dirRadio.Checked) { $script:targetField.Text = '' }
    })
    $script:fileRadio.Add_CheckedChanged({
        if ($script:fileRadio.Checked) { $script:targetField.Text = '' }
    })

    $openTargetButton.Add_Click({
        $target = $script:targetField.Text.Trim()
        if (-not (Test-Path -LiteralPath $target)) {
            Set-Status '目标路径不存在。' -IsError
            return
        }
        if (Test-Path -LiteralPath $target -PathType Leaf) {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"{0}"' -f $target)
        } else {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $target)
        }
    })

    $clearLogButton.Add_Click({ $script:logBox.Items.Clear() })

    $script:startButton.Add_Click({
        if ($null -ne $script:apiProcess -and -not $script:apiProcess.HasExited) {
            Set-Status '已有解密任务正在运行。' -IsError
            return
        }
        try {
            $target = $script:targetField.Text.Trim()
            if (-not (Test-Path -LiteralPath $target)) { throw '目标路径不存在。' }
            $isFile = Test-Path -LiteralPath $target -PathType Leaf
            if ($isFile -ne $script:fileRadio.Checked) {
                throw '目标类型与所选模式不一致，请重新选择文件或文件夹。'
            }
            $target = (Resolve-Path -LiteralPath $target).Path
            $processName = Test-ProcessName $script:processBox.Text.Trim()
            Test-ApiFile

            $modeText = if ($isFile) { '单个文件' } else { '整个文件夹' }
            $confirm = "确认按以下设置执行解密？`r`n`r`n模式：$modeText`r`n路径：$target`r`n伪装进程：$processName`r`n`r`n原文件保持不变，解密结果输出到同级 unlock_file 目录。请确认你有权操作。"
            $choice = [System.Windows.Forms.MessageBox]::Show($script:Ctx.MainForm, $confirm, '确认解密', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }

            $script:logBox.Items.Clear()
            $baseDir = if ($isFile) { Split-Path -Parent $target } else { $target }
            $outputDir = Join-Path $baseDir 'unlock_file'
            New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
            $script:logFile = Join-Path $outputDir '解密日志.log'
            $script:resultFile = Join-Path $outputDir '解密结果.json'
            Set-Content -LiteralPath $script:logFile -Value '' -Encoding UTF8 -Force
            $script:logLineCount = 0
            Add-Log "模式：$modeText"
            Add-Log "路径：$target"
            Add-Log "日志文件：$($script:logFile)"

            $arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Path "{1}" -ProcessName "{2}"' -f $script:ApiScript, $target, $processName
            if ($script:backupCheck.Checked) { $arguments = '{0} -Backup' -f $arguments }
            $arguments = '{0} -LogFile "{1}" -ResultFile "{2}"' -f $arguments, $script:logFile, $script:resultFile

            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = 'powershell.exe'
            $psi.Arguments = $arguments
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
            $script:apiProcess = [System.Diagnostics.Process]::Start($psi)
            $script:startButton.Enabled = $false
            $script:taskTimer.Start()
            Set-Status '正在调用解密接口，请查看运行日志…'
        } catch {
            Set-Status "启动失败：$($_.Exception.Message)" -IsError
            [void][System.Windows.Forms.MessageBox]::Show($script:Ctx.MainForm, $_.Exception.Message, '启动失败', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
        }
    })

    return $panel
}

Export-ModuleMember -Function Get-ToolMeta, Initialize-ToolModule, Test-ToolModule, Stop-ToolModule, Get-ToolPanel
