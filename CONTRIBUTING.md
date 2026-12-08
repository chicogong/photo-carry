# 参与 PhotoCarry

[English](#contributing-in-english)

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


## 项目主页

`site/` 包含英语和简体中文文案、静态模板和样式。页面从正式 Release 的元数据读取下载链接，构建时复用仓库中的截图、图标和示例照片。推送主页改动到 `main` 或发布正式版本时会更新 GitHub Pages。更新 README 中带版本号的直链时，核对两个语种和对应 Release 的文件名。

## Contributing in English

Start a feature branch from `main`. Reproduce the problem with the sample library or a temporary folder. Describe the affected device, media source, and review or transfer action. Originals must keep the same paths and bytes through review, undo, indexing, and recovery. Include a regression case when changing one of these flows.

Run `Scripts/test-mac.sh`, `Scripts/check-ui.sh`, and `Scripts/test-iphone.sh`. For the scale cases, run `PHOTOCARRY_BENCHMARK=1 PHOTOCARRY_SPARSE_VIDEO=1 Scripts/test-mac.sh -c release`. Before publishing, verify the Mac and iPhone package versions, signing method, notices, and SHA-256 checksums. Use temporary libraries for media tests and keep personal media, signing profiles, and developer account details out of the release.

## Project website

Edit the two locale files in `site/` alongside the shared template. The Pages workflow builds on pull requests and publishes changes from `main` and published stable releases. Download links come from GitHub's latest stable release. Keep the versioned links in both READMEs in sync when publishing a new release.

Preview the same build locally from the repository root with the following commands.

```sh
mkdir -p dist
gh api repos/chicogong/photo-carry/releases/latest > dist/website-release.json
python3 Scripts/build-site.py --release dist/website-release.json --base-url https://realtime-ai.chat/photo-carry/
python3 Scripts/check-site.py dist/site
python3 -m http.server 8000 --bind 127.0.0.1 --directory dist/site
```

Open `http://127.0.0.1:8000/` for English or `/zh/` for Simplified Chinese. The static site includes its fonts and photos. GitHub Pages publishes the contents of `dist/site/`.
