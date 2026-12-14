# 实用工具箱

一个基于 Windows PowerShell + WinForms 的可视化工具箱，把「IP 网络设置」「亿赛通」和「服务管理」三个小工具集成到同一个窗口里，并支持以模块方式继续扩展。

## 功能

- **IP 网络设置**（`modules/IpTool.psm1`）
  - 选择网络适配器，查看当前 IPv4 地址、子网掩码、默认网关、获取方式和 DNS
  - 应用静态 IPv4 与 DNS 配置，或切换为 DHCP 自动获取
  - 配置变更后自动 ping 目标主机，连通后停止
  - 来源：自行编写

- **亿赛通**（`modules/UnlockTool.psm1`）
  - 选择单个文件或整个文件夹进行解密
  - 可指定伪装进程名，可选额外备份原文件
  - 实时查看运行日志，结果输出到同级 `unlock_file` 目录，原文件保持不变
  - 参考开源项目：https://github.com/zhangchye/YiSaiTongUnLock

- **服务管理**（`modules/ServiceTool.psm1`）
  - 检测 MySQL、Redis、mosquitto、SeaweedFS 等本地服务的进程与端口状态
  - 支持单个或全部启动、停止，并查看运行日志
  - 服务路径与参数来自配置文件，不在代码中保存本机路径或凭据

## 目录结构

```
useful-tool/
├─ 启动工具箱.bat          # 双击启动
├─ Toolbox.ps1             # 通用宿主：模块发现、装载、界面构建、清理
├─ lib/
│  └─ UiHelpers.psm1       # 公共控件构造与主题
├─ modules/
│  ├─ IpTool.psm1          # IP 网络设置模块
│  ├─ UnlockTool.psm1      # 亿赛通模块
│  └─ ServiceTool.psm1     # 服务管理模块
├─ config/
│  ├─ ip-config.example.json      # 配置示例，可提交
│  ├─ ip-config.json              # 本机配置，不提交（需自行复制创建）
│  ├─ services-config.example.json # 服务配置示例，可提交
│  └─ services-config.json        # 本机服务配置，不提交（需自行复制创建）
├─ unlock-api.ps1          # 解密接口，由 UnlockTool 模块以子进程调用
└─ bin/
   ├─ Unlock.exe           # 单文件解密程序
   └─ UnlockAll.exe        # 批量解密程序
```

## 运行

双击 `启动工具箱.bat` 即可。由于「IP 网络设置」需要使用 `netsh` 修改网络配置，工具箱启动时会申请管理员权限，请在 UAC 弹窗中确认。

也可以手动运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Toolbox.ps1"
```

若不希望提权（例如只使用解密功能），可加上 `-NoElevate` 参数。

## IP 配置

IP 相关参数从 `config/ip-config.json` 读取，不再硬编码在代码里。首次使用请复制示例文件后再修改：

```powershell
Copy-Item .\config\ip-config.example.json .\config\ip-config.json
```

| 字段 | 说明 |
| --- | --- |
| `ipAddress` | 静态 IP 地址 |
| `subnetMask` | 子网掩码 |
| `gateway` | 默认网关，留空表示不设置网关 |
| `dns1` | 首选 DNS，留空表示使用 DHCP 分配的 DNS |
| `dns2` | 备用 DNS，可留空 |
| `connectivityTargetInternal` | 内网连通性检测目标；应用静态配置且填入的 IP 属于 RFC 1918 内网段（10/8、172.16/12、192.168/16）时使用 |
| `connectivityTargetExternal` | 外网连通性检测目标；切换为 DHCP 时固定使用，静态配置为公网地址或未配置内网目标时也使用，示例为 `bing.com` |

工具按场景选择检测目标：应用静态配置时按填入的 IP 判断，内网段用内网目标、其余用外网目标；切换为 DHCP 后固定检测外网目标（`connectivityTargetExternal`，示例为 `bing.com`）。DHCP 获取到的地址通常属于内网段，若仍按地址判断会误套内网目标。内网目标在本机配置中填写为单位内网可解析的域名，该真实配置已加入 `.gitignore`，不会进入公开仓库；公开示例只使用占位域名。未创建配置文件时，界面使用内置默认值（外网目标为 `bing.com`），左下角状态栏会显示当前配置来源。

## 服务管理配置

服务参数从 `config/services-config.json` 读取。首次使用请复制示例文件后再修改：

```powershell
Copy-Item .\config\services-config.example.json .\config\services-config.json
```

`services` 数组中每一项代表一个服务，字段如下：

| 字段 | 说明 |
| --- | --- |
| `id` | 服务标识 |
| `name` | 界面显示名称 |
| `processName` | 用于检测和停止的进程名，不含 `.exe` |
| `ports` | 用于判断就绪状态的 TCP 端口数组 |
| `host` | 端口检测地址，默认 `127.0.0.1` |
| `executable` | 启动用的可执行文件路径 |
| `arguments` | 启动参数数组 |
| `workingDirectory` | 启动工作目录，可留空 |
| `startTimeoutMs` / `stopTimeoutMs` | 启动和停止的等待时间（毫秒） |
| `stdoutLog` / `stderrLog` | 可选的重定向日志文件路径 |

路径支持 `%USERPROFILE%` 等环境变量，示例文件使用占位目录，真实路径写入被 `.gitignore` 忽略的 `services-config.json`。状态判定规则：进程不存在显示「未运行」；进程存在且所有端口就绪显示「运行中」；进程存在但端口未全部就绪显示「启动中」。公开配置不包含任何口令或凭据。

## 模块契约

宿主只依赖下面这组约定，不关心模块内部实现。每个放在 `modules/` 下的 `.psm1` 需要导出：

| 函数 | 参数 / 返回值 | 说明 |
| --- | --- | --- |
| `Get-ToolMeta` | 返回 `@{ Id; Title; Order; Desc }` | 标签页标题与排序，`Order` 小的排前面 |
| `Initialize-ToolModule` | 接收 `@{ Root; MainForm }` | 初始化模块状态，`Root` 是工具箱根目录 |
| `Get-ToolPanel` | 返回一个 `Control` | 宿主把它放进对应标签页 |
| `Stop-ToolModule` | 无 | 关闭窗口时清理定时器等资源 |
| `Test-ToolModule`（可选） | 无 | 自测入口，宿主自测时调用 |

模块内部的状态放在各自的 `$script:` 作用域，宿主通过 `模块名\函数名` 调用，因此不同模块可以使用相同的函数名而不会冲突。公共控件构造函数 `New-ToolLabel`、`New-ToolField`、`New-ToolGroup`、`New-ToolButton` 和主题 `Get-ToolTheme` 来自 `lib/UiHelpers.psm1`，模块可直接导入使用。

一个最小模块示例：

```powershell
Import-Module (Join-Path $PSScriptRoot '..\lib\UiHelpers.psm1') -Force

function Get-ToolMeta {
    [pscustomobject]@{ Id = 'Demo'; Title = '示例工具'; Order = 30; Desc = '演示用' }
}
function Initialize-ToolModule { param([hashtable]$Context) }
function Get-ToolPanel {
    $panel = [System.Windows.Forms.Panel]::new()
    $null = New-ToolLabel $panel '这里是示例工具' 24 24 400
    return $panel
}
function Stop-ToolModule { }

Export-ModuleMember -Function Get-ToolMeta, Initialize-ToolModule, Get-ToolPanel, Stop-ToolModule
```

## 添加新工具

1. 在 `modules/` 下新建一个 `.psm1` 文件，按上面的契约导出四个函数。
2. 把工具的业务代码放进模块内部，需要界面就实现 `Get-ToolPanel`。
3. 需要额外文件（脚本、可执行文件）时，放在工具箱根目录下，通过 `Initialize-ToolModule` 收到的 `Root` 定位，不要依赖当前工作目录。
4. 重新打开工具箱即可，宿主会自动发现新模块并生成标签页，不需要修改 `Toolbox.ps1`。

加载失败的模块会显示一个错误标签页，写明模块名和错误信息，其余模块照常使用。

## 自测与检查

```powershell
# 模块接口与业务逻辑自测
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Toolbox.ps1" -SelfTest

# 只构建界面、不弹窗，输出各标签页的控件数
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Toolbox.ps1" -BuildOnly
```

当前预期输出：

```
[IpTool] IpTool self-test passed.
[UnlockTool] UnlockTool self-test passed.
[ServiceTool] ServiceTool self-test passed.
Toolbox self-test passed (3 modules).
```

```
BuildOnly OK: tabs=3; IpTool:10, UnlockTool:7, ServiceTool:7
```

## 来源与致谢

- IP 网络设置模块为自行编写。
- 亿赛通模块参考开源项目 [YiSaiTongUnLock](https://github.com/zhangchye/YiSaiTongUnLock)。
- 服务管理模块参考本地的 MySQL、Redis、mosquitto、SeaweedFS 启动与停止脚本，改为配置驱动实现。

## 注意事项

- 运行环境为 Windows PowerShell 5.1，依赖 .NET 的 `System.Windows.Forms` 和 `System.Drawing`。
- 中文 `.ps1` / `.psm1` 文件必须保存为带 BOM 的 UTF-8，否则 PowerShell 5.1 会按 ANSI 解码导致中文字符串解析失败。
- 解压或复制整个目录时请保持 `modules/`、`lib/`、`bin/` 的相对位置。
- 亿赛通工具只应用于你有权处理的文件；工具本身不修改原文件，结果写入同级 `unlock_file` 目录。
