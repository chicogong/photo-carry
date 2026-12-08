# 参与 PhotoCarry

从 `main` 建立工作分支。修复问题时，请用临时图库增加可以重现问题的测试，并写清 Mac 与 iPhone 中受影响的操作。索引、整理、恢复和迁移的原件保护要求见项目约定。[原件安全约束](AGENTS.md)

## 在本机验证

1. 执行 `Scripts/test-mac.sh` 验证共享索引，执行 `Scripts/check-ui.sh` 验证 Mac 窗口交互。完整核心回归可用 `PHOTOCARRY_BENCHMARK=1 PHOTOCARRY_SPARSE_VIDEO=1 Scripts/test-mac.sh -c release`。
2. 执行 `Scripts/test-iphone.sh`。脚本创建独立模拟器，用示例素材验证浏览、收藏、文件选择器、视频、云盘和便携索引。结果写入 `dist/iphone/`。
3. 调整查询或索引时，运行 `Scripts/benchmark-browsing.sh v0.6.0`。保留中位数、P95 和基线版本，并列明测的是索引操作、原件解码还是界面交互。

推送到 `main`、提交拉取请求、推送版本标签或在 Actions 页面手动运行「Mac and iPhone」均会触发持续集成。工作流使用 GitHub 的标准 Apple 芯片运行器 `xcode-27` 和 Xcode 27.2，完成后可在该次运行下载 Mac 安装包和未签名的 iPhone 包。

## 发布前核对

- 分别构建 Mac 应用与 iPhone 设备包，核对版本、构建号、签名方式和安装说明。用一个测试图库检查示例、只读浏览、同名文件、备份恢复，以及既有格式在两个平台上的兼容性。
- 若改动涉及真实硬盘或 Apple 相册迁移，用专用测试目录或测试相册验证，记录原件路径和 SHA-256。报告中说明设备、介质、已验证的操作与剩余范围。
- 检查拟公开的 Git 历史、发布包、截图和示例文件。设备描述文件、开发账号信息和本机签名件应保留在开发环境。提供对应源码、源码许可证和素材署名。[授权范围](Docs/视觉素材.md)
