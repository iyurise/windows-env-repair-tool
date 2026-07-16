# Contributing

感谢你帮助改进 Windows 环境变量修复工具。

## 开发原则

- 默认策略必须保守，无法高置信度判断的内容只报告、不自动删除。
- 不得把开发者电脑上的完整环境变量作为模板。
- 第三方工具路径必须通过真实文件或目录确认。
- 新增写入逻辑必须同时提供备份、错误处理和可验证的回滚路径。
- 自动测试不得修改运行机器的持久环境变量。
- 保持 Windows PowerShell 5.1 兼容，不能使用仅 PowerShell 7 支持的语法。

## 提交流程

1. Fork 仓库并从 `main` 创建功能分支。
2. 修改代码并补充相关测试或文档。
3. 运行：

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-EnvironmentRepair.ps1
   ```

4. 确认 `EnvironmentRepair.ps1` 保留 UTF-8 BOM，BAT 文件保留 CRLF 换行。
5. 提交 Pull Request，说明问题、解决方案、风险和测试结果。

## Pull Request 要求

- 一个 PR 尽量只解决一个主题。
- 对环境变量写入规则的修改必须解释误判和误删风险。
- 不要提交真实备份、日志、用户名、机器名或安装路径。
- 不要在 PR 中包含下载的二进制文件。

参与本项目即表示你同意贡献内容按 MIT License 发布。

