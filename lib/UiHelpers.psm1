# UiHelpers.psm1 - 工具箱公共 UI 辅助与主题
# 所有工具模块共用，避免各模块重复实现控件构造代码。

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Get-ToolTheme {
    @{
        Bg     = [System.Drawing.Color]::FromArgb(247, 248, 250)
        Text   = [System.Drawing.Color]::FromArgb(34, 48, 57)
        Muted  = [System.Drawing.Color]::FromArgb(75, 83, 91)
        Ok     = [System.Drawing.Color]::FromArgb(30, 120, 74)
        Warn   = [System.Drawing.Color]::FromArgb(158, 91, 22)
        Error  = [System.Drawing.Color]::FromArgb(176, 55, 48)
        Accent = [System.Drawing.Color]::FromArgb(31, 112, 78)
        Font   = [System.Drawing.Font]::new('Microsoft YaHei UI', 9)
        Title  = [System.Drawing.Font]::new('Microsoft YaHei UI', 18, [System.Drawing.FontStyle]::Bold)
    }
}

function New-ToolLabel {
    param(
        [System.Windows.Forms.Control]$Parent,
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height = 24,
        [object]$Font = $null,
        [object]$Color = $null
    )
    $label = [System.Windows.Forms.Label]::new()
    $label.Text = $Text
    $label.Location = [System.Drawing.Point]::new($X, $Y)
    $label.Size = [System.Drawing.Size]::new($Width, $Height)
    $label.AutoEllipsis = $true
    if ($null -ne $Font) { $label.Font = [System.Drawing.Font]$Font }
    if ($null -ne $Color) { $label.ForeColor = [System.Drawing.Color]$Color }
    $Parent.Controls.Add($label)
    return $label
}

function New-ToolField {
    param(
        [System.Windows.Forms.Control]$Parent,
        [string]$Caption,
        [string]$Value,
        [int]$X,
        [int]$Y,
        [int]$Width
    )
    $null = New-ToolLabel -Parent $Parent -Text $Caption -X $X -Y $Y -Width $Width -Height 20
    $field = [System.Windows.Forms.TextBox]::new()
    $field.Text = $Value
    $field.Location = [System.Drawing.Point]::new($X, $Y + 22)
    $field.Size = [System.Drawing.Size]::new($Width, 27)
    $Parent.Controls.Add($field)
    return $field
}

function New-ToolGroup {
    param(
        [System.Windows.Forms.Control]$Parent,
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height
    )
    $group = [System.Windows.Forms.GroupBox]::new()
    $group.Text = $Text
    $group.Location = [System.Drawing.Point]::new($X, $Y)
    $group.Size = [System.Drawing.Size]::new($Width, $Height)
    $Parent.Controls.Add($group)
    return $group
}

function New-ToolButton {
    param(
        [System.Windows.Forms.Control]$Parent,
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height,
        [switch]$Accent
    )
    $button = [System.Windows.Forms.Button]::new()
    $button.Text = $Text
    $button.Location = [System.Drawing.Point]::new($X, $Y)
    $button.Size = [System.Drawing.Size]::new($Width, $Height)
    if ($Accent) {
        $button.BackColor = [System.Drawing.Color]::FromArgb(31, 112, 78)
        $button.ForeColor = [System.Drawing.Color]::White
        $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    }
    $Parent.Controls.Add($button)
    return $button
}

Export-ModuleMember -Function Get-ToolTheme, New-ToolLabel, New-ToolField, New-ToolGroup, New-ToolButton
