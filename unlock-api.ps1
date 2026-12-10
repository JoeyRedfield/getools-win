param(
    [string]$Path,
    [string]$ProcessName = 'acrobat.exe',
    [switch]$Backup,
    [string]$LogFile,
    [string]$ResultFile,
    [switch]$SelfTest
)

$script:BinRoot = Join-Path $PSScriptRoot 'bin'
$script:HelperExe = Join-Path $BinRoot 'Unlock.exe'
$script:BatchExe = Join-Path $BinRoot 'UnlockAll.exe'
$script:ApiLogFile = $LogFile

function Write-ApiLog {
    param([string]$Message)

    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    [Console]::Out.WriteLine($line)
    if (-not [string]::IsNullOrWhiteSpace($script:ApiLogFile)) {
        Add-Content -LiteralPath $script:ApiLogFile -Value $line -Encoding UTF8
    }
}

function Test-ProcessName {
    param([string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { throw '伪装进程名不能为空。' }
    if ($Name -notmatch '^[^\\/:*?"<>|]+\.exe$') {
        throw '伪装进程名必须是简单的 .exe 文件名，不能包含路径或非法字符。'
    }
    return $Name
}

function Test-BinaryFile {
    param([string]$FilePath)

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { throw "缺少可执行文件：$FilePath" }
}

function Test-FileLocked {
    param([string]$FilePath)

    try {
        $stream = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $stream.Close()
        return $false
    } catch {
        return $true
    }
}

function Resolve-TargetKind {
    param([string]$Target)

    if ([string]::IsNullOrWhiteSpace($Target)) { throw '目标路径不能为空。' }
    $item = Get-Item -LiteralPath $Target -ErrorAction Stop
    $kind = 'File'
    if ($item.PSIsContainer) { $kind = 'Directory' }
    $parent = $item.DirectoryName
    if ($item.PSIsContainer) { $parent = $item.Parent.FullName }
    return [pscustomobject]@{
        Kind     = $kind
        FullPath = $item.FullName
        Name     = $item.Name
        Parent   = $parent
    }
}

function Assert-DestinationFree {
    param([string]$Destination, [string]$Source)

    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf)) { return }
    $existingHash = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash
    $sourceHash = (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash
    if ($existingHash -ne $sourceHash) {
        throw "目标位置已存在同名文件 $(Split-Path -Path $Destination -Leaf)，且内容不同。请先移走，避免覆盖。"
    }
}

function Complete-ResidualTemp {
    param([string]$Folder)

    $fixed = @()
    $skipped = @()
    $temps = @(Get-ChildItem -LiteralPath $Folder -Filter '*.temp' -File -Recurse -ErrorAction SilentlyContinue)
    foreach ($temp in $temps) {
        $original = $temp.FullName.Substring(0, $temp.FullName.Length - 5)
        $name = Split-Path -Path $original -Leaf
        if ($name.StartsWith('~$')) {
            Remove-Item -LiteralPath $temp.FullName -Force -ErrorAction SilentlyContinue
            Write-ApiLog "已清理办公软件锁文件临时副本：$name"
            continue
        }
        if (Test-Path -LiteralPath $original -PathType Leaf) {
            if (Test-FileLocked $original) {
                $skipped += $original
                Write-ApiLog "临时副本仍被占用，跳过还原：$original"
                continue
            }
            Remove-Item -LiteralPath $original -Force -ErrorAction SilentlyContinue
        }
        try {
            Move-Item -LiteralPath $temp.FullName -Destination $original -Force -ErrorAction Stop
            $fixed += $original
            Write-ApiLog "已补偿还原临时副本：$original"
        } catch {
            $skipped += $original
            Write-ApiLog "补偿还原失败：$original - $($_.Exception.Message)"
        }
    }
    return [pscustomobject]@{ Fixed = $fixed; Skipped = $skipped }
}

function Start-Capture {
    param([System.Diagnostics.Process]$Process, [string[]]$Targets)

    $escapedTargets = ($Targets | ForEach-Object { "'$($_.Replace("'", "''"))'" }) -join ','
    $scriptText = "param(`$sender, `$e) if (`$e.Data) { foreach (`$p in @($escapedTargets)) { Add-Content -LiteralPath `$p -Value ('[proc] ' + `$e.Data) -Encoding UTF8 } }"
    $errEvent = Register-ObjectEvent -InputObject $Process -EventName ErrorDataReceived -Action ([scriptblock]::Create($scriptText))
    $outEvent = Register-ObjectEvent -InputObject $Process -EventName OutputDataReceived -Action ([scriptblock]::Create($scriptText))
    $Process.BeginErrorReadLine()
    $Process.BeginOutputReadLine()
    return @($errEvent, $outEvent)
}

function Stop-Capture {
    param([System.Diagnostics.Process]$Process, [object[]]$Subscriptions, [string]$CaptureFile)

    foreach ($subscription in $Subscriptions) {
        Unregister-Event -SourceIdentifier $subscription.Name -ErrorAction SilentlyContinue
    }
    $Process.CancelErrorRead()
    $Process.CancelOutputRead()
    Start-Sleep -Milliseconds 200
    return @(Get-Content -LiteralPath $CaptureFile -ErrorAction SilentlyContinue)
}

function Copy-TreeToStage {
    param([string]$BaseDir, [string]$StageDir, [string]$TrustedName)

    $stageName = Split-Path -Path $StageDir -Leaf
    $failed = @()
    $files = Get-ChildItem -LiteralPath $BaseDir -File -Recurse -ErrorAction SilentlyContinue
    foreach ($file in $files) {
        if ($file.Name -like '~$*') { continue }
        if ($file.Name -eq 'Unlock.exe' -or $file.Name -eq 'UnlockAll.exe' -or $file.Name -eq $TrustedName) { continue }
        $relative = $file.FullName.Substring($BaseDir.Length).TrimStart('\')
        if ($relative -eq 'unlock_file' -or $relative.StartsWith('unlock_file\')) { continue }
        if ($relative -eq $stageName -or $relative.StartsWith($stageName + '\')) { continue }
        $destination = Join-Path $StageDir $relative
        $parent = Split-Path -Path $destination -Parent
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        try {
            Copy-Item -LiteralPath $file.FullName -Destination $destination -Force -ErrorAction Stop
        } catch {
            $failed += $file.FullName
            Write-ApiLog "复制失败（可能被独占锁定）：$($file.FullName) - $($_.Exception.Message)"
        }
    }
    return $failed
}

function Copy-StageToOutput {
    param([string]$StageDir, [string]$OutputDir, [string]$TrustedName)

    $count = 0
    $files = Get-ChildItem -LiteralPath $StageDir -File -Recurse -ErrorAction SilentlyContinue
    foreach ($file in $files) {
        if ($file.Name -like '~$*' -or $file.Name -like '*.temp') { continue }
        if ($file.Name -eq 'Unlock.exe' -or $file.Name -eq $TrustedName) { continue }
        $relative = $file.FullName.Substring($StageDir.Length).TrimStart('\')
        $destination = Join-Path $OutputDir $relative
        $parent = Split-Path -Path $destination -Parent
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        Copy-Item -LiteralPath $file.FullName -Destination $destination -Force
        $count++
    }
    return $count
}

function Invoke-UnlockDecrypt {
    param(
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [string]$TrustedProcessName = 'acrobat.exe',
        [switch]$CreateBackup
    )

    $trustedName = Test-ProcessName $TrustedProcessName
    Test-BinaryFile $script:HelperExe
    Test-BinaryFile $script:BatchExe

    $target = Resolve-TargetKind $TargetPath
    $baseDir = $target.Parent
    if ($target.Kind -eq 'Directory') {
        $baseDir = $target.FullPath
        if ($baseDir -eq $PSScriptRoot -or $baseDir -eq $script:BinRoot) {
            throw '不能对工具自身所在目录执行解密。'
        }
    } else {
        if ($target.Name -eq 'Unlock.exe' -or $target.Name -eq 'UnlockAll.exe' -or $target.Name -eq $trustedName) {
            throw '不能对工具自身的可执行文件执行解密。'
        }
    }

    $outputDir = Join-Path $baseDir 'unlock_file'
    $stageDir = Join-Path $baseDir ('_unlock_stage_{0}' -f [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
    Write-ApiLog "模式：$($target.Kind)"
    Write-ApiLog "原文件保留：$($target.FullPath)"
    Write-ApiLog "临时工作区：$stageDir"
    Write-ApiLog "输出目录：$outputDir"

    $copyFailures = @()
    if ($target.Kind -eq 'File') {
        $stagedFile = Join-Path $stageDir $target.Name
        try {
            Copy-Item -LiteralPath $target.FullPath -Destination $stagedFile -Force -ErrorAction Stop
        } catch {
            throw "无法复制源文件（可能被独占锁定）：$($target.FullPath) - $($_.Exception.Message)"
        }
        Write-ApiLog "已复制源文件到临时工作区：$($target.Name)"
    } else {
        $copyFailures = @(Copy-TreeToStage -BaseDir $baseDir -StageDir $stageDir -TrustedName $trustedName)
        Write-ApiLog "文件已复制到临时工作区，复制失败 $($copyFailures.Count) 个。"
    }

    $backupPath = $null
    if ($CreateBackup) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        if ($target.Kind -eq 'File') {
            $backupPath = Join-Path $baseDir ('{0}.bak_{1}' -f $target.Name, $stamp)
            Copy-Item -LiteralPath $target.FullPath -Destination $backupPath -Force
        } else {
            $backupPath = Join-Path $baseDir ('{0}_backup_{1}' -f $target.Name, $stamp)
            New-Item -ItemType Directory -Path $backupPath -Force | Out-Null
            $null = Copy-TreeToStage -BaseDir $baseDir -StageDir $backupPath -TrustedName $trustedName
        }
        Write-ApiLog "备份完成：$backupPath"
    }

    $renamedApp = Join-Path $stageDir $trustedName
    $helperDest = Join-Path $stageDir 'Unlock.exe'
    Assert-DestinationFree -Destination $renamedApp -Source $script:BatchExe
    Assert-DestinationFree -Destination $helperDest -Source $script:HelperExe
    Copy-Item -LiteralPath $script:HelperExe -Destination $helperDest -Force
    Copy-Item -LiteralPath $script:BatchExe -Destination $renamedApp -Force
    Write-ApiLog "已放置 Unlock.exe 与 $trustedName"

    $captureFile = Join-Path $env:TEMP ("unlock-capture-{0}.log" -f [guid]::NewGuid().ToString('N'))
    New-Item -ItemType File -Path $captureFile -Force | Out-Null
    $captureTargets = @($captureFile)
    if (-not [string]::IsNullOrWhiteSpace($script:ApiLogFile)) { $captureTargets += $script:ApiLogFile }

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $renamedApp
    $psi.WorkingDirectory = $stageDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $process = [System.Diagnostics.Process]::Start($psi)
    $subscriptions = @(Start-Capture -Process $process -Targets $captureTargets)
    $process.StandardInput.WriteLine('')
    $process.StandardInput.Flush()
    $process.StandardInput.Close()
    Write-ApiLog "已启动 $trustedName，进程 ID：$($process.Id)"

    $lastTempCount = -1
    while (-not $process.HasExited) {
        $tempCount = @(Get-ChildItem -LiteralPath $stageDir -Filter '*.temp' -File -Recurse -ErrorAction SilentlyContinue).Count
        if ($tempCount -ne $lastTempCount) {
            Write-ApiLog "处理进度：临时文件 $tempCount 个"
            $lastTempCount = $tempCount
        }
        Start-Sleep -Milliseconds 300
    }
    $process.WaitForExit()
    Write-ApiLog "解密进程已退出，退出码：$($process.ExitCode)"
    $processOutput = @(Stop-Capture -Process $process -Subscriptions $subscriptions -CaptureFile $captureFile)
    Remove-Item -LiteralPath $captureFile -Force -ErrorAction SilentlyContinue

    $compensation = Complete-ResidualTemp -Folder $stageDir
    $outputCount = 0
    if ($target.Kind -eq 'File') {
        $decrypted = Join-Path $stageDir $target.Name
        if (-not (Test-Path -LiteralPath $decrypted -PathType Leaf)) {
            throw "单文件解密失败：临时工作区中没有找到 $($target.Name)"
        }
        Copy-Item -LiteralPath $decrypted -Destination (Join-Path $outputDir $target.Name) -Force
        $outputCount = 1
        Write-ApiLog "解密文件已输出到：$(Join-Path $outputDir $target.Name)"
    } else {
        $outputCount = Copy-StageToOutput -StageDir $stageDir -OutputDir $outputDir -TrustedName $trustedName
        Write-ApiLog "已输出 $outputCount 个解密文件到：$outputDir"
    }

    Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-ApiLog '临时工作区已清理，原文件未做改动。'

    $skippedFiles = @($copyFailures)
    foreach ($stagePath in @($compensation.Skipped)) {
        if ([string]::IsNullOrWhiteSpace($stagePath)) { continue }
        $relative = $stagePath.Substring($stageDir.Length).TrimStart('\')
        $skippedFiles += (Join-Path $baseDir $relative)
    }
    $skippedFiles = @($skippedFiles | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)

    $warnings = @()
    if ($processOutput.Count -gt 0) { $warnings += "子进程输出 $($processOutput.Count) 行，请查看日志。" }
    if ($skippedFiles.Count -gt 0) { $warnings += "有 $($skippedFiles.Count) 个文件未能复制或还原。" }
    if ($compensation.Fixed.Count -gt 0) { $warnings += "已对 $($compensation.Fixed.Count) 个临时副本执行补偿还原。" }

    $message = "解密完成，共输出 $outputCount 个文件到 $outputDir。"
    if ($warnings.Count -gt 0) { $message = "解密完成但有需要注意的项目，请查看日志。" }

    return [pscustomobject]@{
        Success       = $true
        Mode          = $target.Kind
        TargetPath    = $target.FullPath
        OutputPath    = $outputDir
        OutputCount   = $outputCount
        BackupPath    = $backupPath
        ExitCode      = $process.ExitCode
        Warnings      = $warnings
        SkippedFiles  = $skippedFiles
        ProcessOutput = @($processOutput | Select-Object -First 50)
        Message       = $message
    }
}

if ($SelfTest) {
    if ((Test-ProcessName 'acrobat.exe') -ne 'acrobat.exe') { throw 'Process name self-test failed.' }
    $invalidRejected = $false
    try { $null = Test-ProcessName 'C:\Windows\acrobat.exe' } catch { $invalidRejected = $true }
    if (-not $invalidRejected) { throw 'Path-like process name should be rejected.' }
    Test-BinaryFile $script:HelperExe
    Test-BinaryFile $script:BatchExe
    if ((Resolve-TargetKind $PSScriptRoot).Kind -ne 'Directory') { throw 'Directory detection self-test failed.' }
    if ((Resolve-TargetKind $script:HelperExe).Kind -ne 'File') { throw 'File detection self-test failed.' }
    if ((Test-FileLocked $script:HelperExe) -ne $false) { throw 'Lock detection self-test failed.' }
    $testDir = Join-Path $env:TEMP ('unlock-comp-test-{0}' -f [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $testDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $testDir 'sample.txt.temp') -Value 'test' -Encoding UTF8
    $compensationTest = Complete-ResidualTemp -Folder $testDir
    if (-not (Test-Path -LiteralPath (Join-Path $testDir 'sample.txt'))) { throw 'Temp compensation self-test failed.' }
    Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Output 'Self-test passed.'
    exit 0
}

if (-not [string]::IsNullOrWhiteSpace($Path)) {
    try {
        $result = Invoke-UnlockDecrypt -TargetPath $Path -TrustedProcessName $ProcessName -CreateBackup:$Backup
        if (-not [string]::IsNullOrWhiteSpace($ResultFile)) {
            $result | ConvertTo-Json -Compress -Depth 4 | Set-Content -LiteralPath $ResultFile -Encoding UTF8
        }
        Write-ApiLog $result.Message
        exit 0
    } catch {
        $message = $_.Exception.Message
        Write-ApiLog "失败：$message"
        if (-not [string]::IsNullOrWhiteSpace($ResultFile)) {
            [pscustomobject]@{ Success = $false; Message = $message; Warnings = @(); SkippedFiles = @() } | ConvertTo-Json -Compress -Depth 4 | Set-Content -LiteralPath $ResultFile -Encoding UTF8
        }
        exit 1
    }
}
