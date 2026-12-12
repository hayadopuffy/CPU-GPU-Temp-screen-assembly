## 这个 PR 做了什么

<!-- 一句话说明改动目的 -->

## 类型

- [ ] 修复问题
- [ ] 新增功能
- [ ] 界面 / 样式调整
- [ ] 文档、注释
- [ ] 依赖库升级

## 自测情况

- 测试的 Windows 版本：
- CPU / GPU：
- 是否以管理员身份运行：

<!-- 涉及传感器读取的改动，请贴一下改动后 widget.log 里的「传感器就绪」那一行 -->

## 检查清单

- [ ] `CpuGpuWidget.ps1` 保存为 **UTF-8 with BOM**（PowerShell 5.1 否则会把中文读成乱码）
- [ ] 已在 Windows PowerShell 5.1 下实际启动过，不是只改了代码
- [ ] 没有提交 `config.json`、`widget.log` 等运行时文件
- [ ] 没有把 `lib/` 里的 DLL 换成不兼容的版本（见 CONTRIBUTING 的依赖说明）
