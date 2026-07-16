# 发布流程

项目使用语义化版本号，例如 `v1.0.1`。

## 自动发布

1. 更新 `EnvironmentRepair.ps1` 中的版本号。
2. 更新 `CHANGELOG.md`。
3. 合并通过 CI 的更改到 `main`。
4. 在 GitHub Actions 中运行 **Release** 工作流，输入 `v主版本.次版本.修订号`。
5. 工作流重新运行安全测试，检查脚本版本与 Release 版本一致。
6. 工作流创建干净的三文件分发目录、压缩 ZIP、生成 SHA-256。
7. GitHub CLI 使用仓库内置 `GITHUB_TOKEN` 创建标签、Release 并上传两个文件。

也可以推送符合 `v*.*.*` 的标签触发同一工作流。

## 为什么不把 ZIP 提交到源码仓库

源码仓库应保持可审查和可比较。分发 ZIP 属于构建产物，放在 Release 中可以让源码历史保持干净，并让每个版本与固定标签对应。

## 发布后检查

- CI 和 Release 工作流均为绿色；
- Release 标题与标签一致；
- ZIP 内只有 `EnvironmentRepair.ps1`、`环境变量修复工具.bat`、`使用说明.md`；
- SHA-256 与下载后的 ZIP 一致；
- 在 Windows Sandbox 或干净虚拟机中运行 `SelfTest` 和只读扫描；
- README 的 Latest Release 链接可以正常打开。

