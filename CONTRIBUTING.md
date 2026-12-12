# 参与贡献

本项目**只面向 Windows 10 / 11（64 位）**：界面是 WPF，传感器读 Windows 驱动接口，不接受为了跨平台而引入 .NET SDK / PowerShell 7 依赖的重写。

欢迎 issue 和 PR。这个项目很小，只有一份 PowerShell 脚本加一个硬件传感器库，改动门槛不高，但有几条约束必须先知道，否则改完在自己机器上跑不起来。

## 项目结构

```
CpuGpuWidget.ps1      主程序：界面（WPF XAML 字符串）+ 传感器读取 + 菜单/交互
lib/                  LibreHardwareMonitorLib 0.9.6 及其依赖，必须随包分发
启动组件.cmd           手动启动：有自启任务时静默走任务，否则提权启动
start-hidden.vbs      无窗口闪屏的启动器，也是计划任务的执行入口
preview.png / menu.png 文档用截图
```

运行时生成、**不要提交**的文件：`config.json`（位置/透明度等）、`widget.log`。

## 三条硬约束

1. **脚本必须是 UTF-8 with BOM**。Windows PowerShell 5.1 读取无 BOM 的 UTF-8 文件时会按本地代码页解码，中文全部变乱码，`XAML` 解析会直接失败。多数编辑器里保存为「UTF-8 with BOM」即可。2. **只用 Windows PowerShell 5.1 + .NET Framework 4.8 的能力**。不要引入 PowerShell 7 语法（`??`、三元运算符等）或需要在目标机安装 SDK 的依赖——组件的卖点就是解压即用。
3. **`lib/` 的版本不能随意降级**。LibreHardwareMonitorLib 必须 ≥ 0.9.6：0.9.4 在 Zen 5 / RTX 50 系上读到的温度是 0；0.9.5 起依赖变多（DiskInfoToolkit、RAMSPDToolkit 等），替换时要连同依赖一起换。

## 本地跑起来

```powershell
cd <仓库目录>
powershell -NoProfile -ExecutionPolicy Bypass -File .\CpuGpuWidget.ps1
```

读取 CPU 温度需要管理员权限；如果不想一直提权调试，可以先运行一次 `启动组件.cmd`，在右键菜单里勾选「开机自启」，之后由计划任务以最高权限静默启动。

调试输出看 `widget.log`，启动时会打印探测到的硬件与传感器名，例如：

```
传感器就绪 CPU=AMD Ryzen 9 9950X3D GPU=NVIDIA GeForce RTX 5080 CPUTemp=Core (Tctl/Tdie) GPUTemp=GPU Core
```

## 常见改动位置

| 想改什么 | 改哪里 |
| --- | --- |
| 卡片外观、字号、间距 | `$script:Xaml` here-string 里的 XAML |
| 温度颜色阈值 | `Get-TempColor` |
| 传感器选取规则 | `Initialize-Sensors` 里的 `Get-SensorByName` 调用 |
| 右键菜单项 | `Show-Menu` / `New-MenuRow` |
| 缩放、透明度、拖拽 | `Set-UiScale` / `Apply-Opacity` / `Add_MouseLeftButtonDown` |

`$script:Config` 是持久化配置，新增字段记得同时加进 `Import-Config` 的键列表，否则不会保存。

## 提交 PR 前

`main` 已开启分支保护：**包括维护者在内，所有人都必须通过 PR 合并**，直接 push 会被拒。所以动手改之前先开一个分支：

```powershell
git switch -c fix/your-change
git add -A; git commit -m "说明"
git push -u origin fix/your-change
```

然后到 GitHub 上开 PR。

- 至少在一台真机上跑过：改界面就要看到界面，改传感器就要看到数字
- 附带你的系统版本、CPU、显卡
- 单个 PR 只做一件事，便于 review 和回滚
