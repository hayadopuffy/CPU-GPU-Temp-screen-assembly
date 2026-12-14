# CPU / GPU 温度桌面组件（Windows）

> **仅支持 Windows 10 / 11（64 位）**，macOS、Linux 无法运行。
> 界面基于 WPF、传感器读的是 Windows 驱动接口，不提供跨平台版本。

一个常驻桌面的迷你监控面板：左边 CPU、右边 GPU。

- **详细模式**：温度 + 温度进度条 + 当前占用率
- **紧凑模式**：只显示温度

双击卡片即可在两种模式之间切换。

![外观示意](preview.png)

## 系统要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | Windows 10 / Windows 11，64 位 |
| 运行时 | Windows PowerShell 5.1 + .NET Framework 4.8（Win10 1809 起系统自带，无需另装） |
| CPU 温度 | 以管理员身份运行，并按需单独安装 [PawnIO 驱动](#cpu-温度与-pawnio)；仓库只附带 LibreHardwareMonitor 0.9.6 的库文件，不包含驱动安装程序 |
| 显卡 | NVIDIA / AMD 均可；NVIDIA 走 NVAPI，AMD 走 ADL |
| 不依赖 | 不需要 .NET SDK、Node.js、Python，也不需要安装 LibreHardwareMonitor 本体，`lib/` 已随包附带 |

## 使用方法

双击 **启动组件.cmd**。`start-hidden.vbs` 可以隐藏控制台窗口，但直接运行它不会主动提权。

- 未配置开机自启时，`启动组件.cmd` 会请求管理员权限（可能弹出 UAC）。提权不等于安装驱动；首次在新电脑上使用时，如果 CPU 温度是 `--`，见下文。
- 授权后组件出现在屏幕右上角，拖动卡片任意位置即可移动，位置会自动记住。
- **调整大小**：拖卡片右下角的斜线小柄可自由缩放；也可 Ctrl + 滚轮缩放，或在右键菜单点「界面大小」在 80% / 100% / 125% / 150% 之间切换。范围 60%–240%，会自动记住。
- 右键卡片打开菜单：**刷新间隔 / 界面大小**点一下切换下一档；**不透明度**按住那一行左右拖动就能连续调（右划变清晰，左划变透明，最低 40%）。
- 关闭时点右键菜单里的 **退出组件**（组件不占任务栏）。

在菜单里勾选 **开机自启** 后，会注册一个登录即静默启动的计划任务，之后启动不再弹 UAC —— 想彻底关闭就再点一次取消勾选。

## CPU 温度与 PawnIO

Intel 和 AMD 的温度传感器和读取方式不同：例如 Intel 常见 `CPU Package`，AMD Ryzen 常见 `Core (Tctl/Tdie)`。这些硬件差异由 LibreHardwareMonitor 处理，**不需要按 CPU 品牌安装两种不同的驱动**。对使用 PawnIO 读取温度的机型，两边都需要系统已安装 PawnIO，且组件有权限访问它。另一台电脑能读取温度，不代表这台也已具备相同的驱动环境。

**1. 检查是否安装。** 在 PowerShell 或命令提示符运行：

```powershell
sc.exe query PawnIO
```

- 返回 `1060`：系统没有注册 `PawnIO` 驱动服务，按下一步安装。
- 返回 `RUNNING`：驱动正在运行，直接检查组件读数即可。
- 返回 `STOPPED`：驱动已注册但当前未运行，可能是按需启动；先用管理员权限重开组件，再检查状态和温度。

**2. 从官网下载并安装。** 打开 [PawnIO 官网](https://pawnio.eu/)，下载官方 `PawnIO_setup.exe`，运行后选择安装（2.2.0 版为左下角图标），按提示完成。如安装程序提示重启 Windows，先按提示重启。不要为了读取温度关闭 Windows 安全功能。

**3. 重开组件并确认。** 右键卡片 → **退出组件**，再双击 `启动组件.cmd`。等几次刷新，确认 CPU 栏出现实际温度，而不只是 GPU 温度或 CPU 占用率。如果仍显示 `--`，检查同目录下的 `widget.log`：`admin=True` 表示已提权，`CPUTemp=CPU Package` 等名称只表示找到了传感器，不代表已取得读数。反馈问题时请附上 CPU 型号、`sc.exe query PawnIO` 的结果和 `widget.log`。

已在 Intel Core Ultra 9 285K 上验证：仅提权时 `CPU Package` 无读数，安装 PawnIO 2.2.0 并重开组件后恢复读数。

## 菜单项

![右键菜单](menu.png)

| 项目 | 说明 |
| --- | --- |
| 窗口置顶 | 是否始终显示在其他窗口之上，默认开启 |
| 紧凑模式 | 只显示温度，隐藏进度条和占用率 |
| 刷新间隔 | 0.5 / 1 / 2 / 5 秒循环切换 |
| 不透明度 | 按住该行左右拖动，范围 40%–100%（下方细条显示当前档位） |
| 界面大小 | 80% / 100% / 125% / 150% 循环切换（也可拖右下角小柄或 Ctrl+滚轮） |
| 开机自启 | 注册或删除计划任务 `CpuGpuTempWidget` |
| 以管理员身份重启 | 仅在非管理员运行时出现 |

## 配色含义

温度数字与进度条随温度变色：绿色（<65℃）→ 黄色（65–78℃）→ 橙色（78–90℃）→ 红色（≥90℃）。

进度条按 20–100℃ 映射长度。左下角的百分比是该设备的当前占用率。

## 文件说明

| 文件 | 用途 |
| --- | --- |
| `CpuGpuWidget.ps1` | 组件主程序（PowerShell + WPF 界面） |
| `lib\` | 硬件传感器库 LibreHardwareMonitorLib 及其依赖 |
| `启动组件.cmd` | 手动启动：已注册计划任务则静默启动，否则提权启动 |
| `start-hidden.vbs` | 无窗口闪屏的启动器，也是计划任务的执行入口 |
| `config.json` | 自动生成，记录位置、置顶、透明度、刷新间隔、紧凑模式、界面缩放比例 |
| `widget.log` | 自动生成的运行日志，排查问题时看这里 |

## 常见问题

**只有显卡温度，CPU 温度一直是 `--`**
显卡温度和 CPU 温度走不同的读取接口，GPU 有读数不代表 CPU 驱动正常。先按 [CPU 温度与 PawnIO](#cpu-温度与-pawnio) 检查驱动、管理员权限和日志。

**驱动会不会影响游戏反作弊**
LibreHardwareMonitor 使用 PawnIO 内核驱动访问部分硬件传感器。若游戏或反作弊软件提示冲突，请按其提示处理；退出组件只会停止组件读取，不等于卸载驱动。

**换了显示器或分辨率后卡片跑到屏幕外**
删除 `config.json` 后重新启动，组件会回到右上角默认位置。

## 参与贡献

欢迎提交 issue 和 PR。

- 遇到问题请走 [问题反馈](https://github.com/hayadopuffy/CPU-GPU-Temp-screen-assembly/issues/new?template=bug_report.yml) 模板，填上系统版本、CPU、显卡，并附 `widget.log`
- 想加功能请走 [功能建议](https://github.com/hayadopuffy/CPU-GPU-Temp-screen-assembly/issues/new?template=feature_request.yml) 模板
- 改代码之前请先读 [CONTRIBUTING.md](CONTRIBUTING.md)：里面写了三条硬约束（脚本必须 UTF-8 with BOM、只能用 PowerShell 5.1 语法、`lib/` 版本不能低于 0.9.6）

## 许可证

[MIT](LICENSE) © 2026 hayadopuffy
