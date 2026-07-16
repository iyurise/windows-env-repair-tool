# Windows 环境变量修复工具

[English](README.en.md) · [使用说明](docs/USAGE.zh-CN.md) · [实现原理](docs/ARCHITECTURE.md) · [发布流程](docs/RELEASING.md)

[![CI](https://github.com/iyurise/windows-env-repair-tool/actions/workflows/test.yml/badge.svg)](https://github.com/iyurise/windows-env-repair-tool/actions/workflows/test.yml)
[![Release](https://img.shields.io/github/v/release/iyurise/windows-env-repair-tool)](https://github.com/iyurise/windows-env-repair-tool/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

一个面向 Windows 10/11 的安全、离线环境变量扫描与修复工具。用户完整解压后双击 BAT，即可扫描系统级和用户级环境变量、查看修复计划、自动备份并执行经过确认的修改。

## 为什么做这个工具

环境变量损坏通常表现为 `cmd`、PowerShell、Python、Java、Git 或其他命令突然无法运行。手工编辑 `Path` 容易继续误删内容，而且不同电脑的软件安装位置并不相同。

本项目不会用某台开发者电脑的配置覆盖用户电脑。它先读取运行电脑的实际状态，再按风险等级生成修复建议。

## 主要功能

- 支持 Windows 10、Windows 11 和系统自带 Windows PowerShell 5.1。
- 同时扫描系统级与用户级环境变量。
- 修复 `Path` 空项、重复项、多余引号和缺失的 Windows 核心路径。
- 检查 `ComSpec`、`PATHEXT`、`TEMP` 与 `TMP`。
- 识别已安装的 Python、Java/JDK、Node.js/npm、Git、ADB/Android SDK、Go、Rust/Cargo、PHP、Composer、Ruby、Maven、Gradle、CMake、PowerShell 7 和 VS Code。
- 第三方软件只有在真实目录存在时才会进入修复计划。
- 不存在的目录默认只报告、不删除。
- 每次修改前完整备份注册表值及其数据类型，并支持恢复。
- 完全离线，不下载、不上传任何数据。
- 提供命令行进度条、日志、只读扫描和隔离自测模式。

## 快速开始

1. 从 [Releases](https://github.com/iyurise/windows-env-repair-tool/releases) 下载最新 ZIP 和 SHA-256 文件。
2. 校验下载文件后，完整解压 ZIP。
3. 双击 `环境变量修复工具.bat`。
4. 核对 UAC 窗口中的启动程序是 Windows PowerShell，然后允许管理员权限。
5. 选择“扫描并修复”，查看工具准备执行的每一项修改。
6. 选择修复方案；最后输入大写 `YES` 才会开始写入。

> 不要直接在压缩包预览窗口里运行。修复完成后，请重新打开终端和相关软件；部分程序可能需要重启电脑。

## 安全模型

| 等级 | 默认行为 | 示例 |
|---|---|---|
| 安全修复 | 默认选中 | 去重、清除空项、恢复 Windows 核心路径 |
| 已验证建议 | 推荐方案选中 | 找到真实安装目录后补充第三方工具路径 |
| 谨慎操作 | 默认关闭 | 删除当前不存在的本地目录 |

所有写入操作之前都会生成 JSON 备份。网络路径、相对路径和包含未展开变量的路径不会因为当前不可访问而自动删除。详细设计见 [实现原理](docs/ARCHITECTURE.md)。

## 命令行模式

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode Scan
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode Repair
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode Restore
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EnvironmentRepair.ps1 -Mode SelfTest
```

- `Scan`：只读扫描，不申请管理员权限。
- `Repair`：扫描并进入修复流程。
- `Restore`：恢复历史备份。
- `SelfTest`：只测试纯逻辑，不读写持久环境变量。

BAT 启动器也接受模式参数，例如：

```bat
环境变量修复工具.bat SelfTest
```

## 从源码验证

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-EnvironmentRepair.ps1
```

测试会验证 PowerShell 5.1 语法、UTF-8 BOM、BAT 的 CRLF 换行、自测模式、只读扫描模式，以及测试前后的持久环境变量快照是否完全一致。

## 项目结构

```text
EnvironmentRepair.ps1       核心扫描、备份、修复与恢复逻辑
环境变量修复工具.bat         双击启动器
scripts/                    本地与 CI 测试脚本
docs/                       使用、架构和发布文档
.github/workflows/          自动测试与 Release 工作流
```

## 参与贡献

提交代码前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请遵循 [SECURITY.md](SECURITY.md)，不要在公开 Issue 中披露可被利用的细节。

## 许可证与免责声明

本项目采用 [MIT License](LICENSE)。软件按“原样”提供，不附带任何担保。环境变量属于系统关键配置；即使工具提供备份和保守策略，也建议重要设备先在 Windows Sandbox 或虚拟机中验证。

