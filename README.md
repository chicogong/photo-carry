<p align="center"><a href="App/Artwork/Logo.png"><img src="App/Brand.png" alt="PhotoCarry 应用图标" width="112" height="112"></a></p>

# PhotoCarry · 随身硬盘相册

**简体中文** · [English](README.en.md)

[![Mac 和 iPhone 构建与测试](https://github.com/chicogong/photo-carry/actions/workflows/iphone.yml/badge.svg?branch=main)](https://github.com/chicogong/photo-carry/actions/workflows/iphone.yml)
[![正式版本](https://img.shields.io/github/v/release/chicogong/photo-carry?label=release&color=176451)](https://github.com/chicogong/photo-carry/releases/latest)
[![源码许可证 MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-36564c)](LICENSE)

把硬盘插到 Mac、iPhone 或 iPad，直接浏览文件夹里的照片和视频。收藏、整理标记和上次浏览的位置可以随硬盘携带。iPhone 和 iPad 也能从 iCloud 云盘打开图库。

**[产品主页与演示](https://realtime-ai.chat/photo-carry/zh/)** · [下载 Mac 版 0.6.1](https://github.com/chicogong/photo-carry/releases/download/v0.6.1/PhotoCarry-0.6.1-macOS-arm64.zip) · [iPhone / iPad 安装](#在-iphone-上安装) · [所有版本](https://github.com/chicogong/photo-carry/releases) · [开发与测试](#工程与验证)

![Mac 上的 PhotoCarry 示例图库](Docs/图库预览.jpg)

## 选择图库

| 在哪里使用 | 如何打开 | 整理记录 |
| --- | --- | --- |
| Mac，Apple 芯片，macOS 27.2 起 | 解压 Mac 安装包并打开 PhotoCarry，拖入文件夹或点「打开图库」。也可以把 App 放在已建立索引的硬盘根目录，换 Mac 后直接双击 | 保存在图库根目录的 `.photocarry/` |
| iPhone，iOS 27.2 起，外接硬盘 | 连接硬盘，点「打开硬盘或本机文件夹」，在系统「文件」选择器中选与 Mac 相同的目录 | 共用硬盘上的索引和标记。只读卷可以浏览 |
| iPhone，iCloud 云盘 | 点「打开 iCloud 云盘文件夹」，选择云盘内的照片目录 | 索引和标记保存在当前设备。浏览时登记文件和目录，打开单项时按需读取原件 |

第一次接入新硬盘时，PhotoCarry 边登记边显示媒体。再次打开读取已有索引和缩略图，继续上次的文件夹，并自动巡检离线期间新增或修改的目录。Mac 侧栏单击选中并展开目录，再次点击当前已选中的展开目录可收起；目录右侧显示项目数，「快捷合集与相簿」按专题分层折叠展示目录别名、软链接镜像与 Apple 相册，右键任意位置均可「在新窗口中对比打开」（只读并发窗口）或「在索引中忽略此文件夹」。工具栏支持切换「仅看本层 / 包含子文件夹」、按拍摄时间/名称/文件大小排序、搜索（覆盖路径、相簿名、镜像引用目录与伴随原名）、筛月份、批量清理「原件缺失」过期记录与刷新索引；网格支持 `⌘`/`Shift` 多选与右键批量标记；详细关系设计与删除边界见 [关系与快捷方式设计](Docs/关系与快捷方式设计.md)。把缩略图拖到 Finder 可以复制原件。

视频打开后用系统播放器自动播放，再次打开会继续本机上次的播放位置。「设置 → 播放」可独立关闭这两项。文件大小在打开时显示，时长和分辨率随轨道读取完成补齐。PNG、JPEG、HEIF 和 RAW 依赖系统图像解码器，视频能否播放取决于其中的音视频轨道及编码。[Mac 视频预览](Docs/视频预览.jpg)

<p align="center"><img src="Docs/iPhone图库.jpg" alt="iPhone 的双列图库" width="245">&nbsp;&nbsp;<img src="Docs/iPhone视频.jpg" alt="iPhone 上的系统视频播放器和文件信息" width="245"></p>

## 在 Mac 上安装

下载 Apple 芯片版 ZIP，解压后将 `PhotoCarry.app` 放入「应用程序」。需要 macOS 27.2 或更新版本。安装包使用临时签名，未经 Apple 公证。首次启动可能被 macOS 拦截。先将发布页的 `SHA256SUMS` 下载到同一目录，运行 `shasum -a 256 -c SHA256SUMS --ignore-missing` 核对下载文件，再按 Apple 的「隐私与安全性」指引确认是否打开。[安装包与校验文件](https://github.com/chicogong/photo-carry/releases/tag/v0.6.1) · [Apple 首次打开说明](https://support.apple.com/zh-cn/102445)

## 在 iPhone 上安装

需要 iOS 或 iPadOS 27.2 或更新版本，建议使用 Xcode 安装。

1. 在 Mac 上检出本仓库，或[下载 0.6.1 源码包](https://github.com/chicogong/photo-carry/releases/download/v0.6.1/PhotoCarry-0.6.1-source.zip)并解压。
2. 用 **Xcode 27.2 或更新版本**打开 `PhotoCarry.xcodeproj`，选择 **PhotoCarry** 方案，在 **Signing & Capabilities** 选择自己的 Team。如果标识已被占用，改为自己的 Bundle Identifier。
3. 选择已信任并配对的 iPhone 作为运行目标，按 **⌘R**。首次配对按系统提示开启开发者模式。已配对后可通过同一 Wi-Fi 安装。发布页另有[未签名 IPA](https://github.com/chicogong/photo-carry/releases/download/v0.6.1/PhotoCarry-0.6.1-iPhone-unsigned.ipa)，供已有签名流程的用户自行签名后安装。

也可在已配置签名的 Mac 上运行 `Scripts/install-iphone.sh 开发团队ID [手机UDID]`。硬盘需要出现在「文件 → 浏览 → 位置」中，连接线须支持数据传输。[Apple 真机运行说明](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) · [iPhone 外接存储](https://support.apple.com/zh-cn/guide/iphone/iph95baac91f/27/ios/27)

若 Mac 应用放在移动硬盘根目录，可用 `open -n "/Volumes/T7/PhotoCarry.app" --args --read-only` 以只读模式打开。

## 整理一张照片

| 操作 | Mac | iPhone / iPad |
| --- | --- | --- |
| 打开单项 | 点击缩略图，或方向键选中后按 Return / 空格 | 点按缩略图 |
| 上一项、下一项 | 方向键，或在预览区用双指左右滑动 | 左右滑动 |
| 返回缩略图 | 双指向下滑动后松手，或按 Esc | 点返回按钮 |
| 加入待删除、保留 | 在网格或预览按 D / Delete 标为待删除，按 K 标为保留；网格也支持右键快捷菜单 | 在单项浏览中开启「整理」，上滑加入待删除，下滑保留。看到松手提示后松开即确认 |
| 收藏、撤销 | F、⌘Z | 爱心、撤销按钮 |
| 查看原件与关系 | 在网格或预览按 I 打开检查器（可点击关联相簿/快捷合集跳转），或右键「在 Finder 中显示原件」 | 信息面板显示路径，可打开系统共享面板 |
| 视频播放与暂停 | 空格或系统播放器 | 系统播放器控件 |

iPhone 上，缓慢短拖后松手会回到原位，放大后可拖动查看细节。整理后屏幕会显示刚处理的文件名，点「撤销」可回到那一张。要移出待删除清单，打开「整理 → 待删除」，上滑或点「恢复标记」。处理完最后一张后，图库底部也能撤销。

在 Mac 的「收藏」或「待删除」页点击「打开快捷方式文件夹」，会在可写图库根目录生成 `PhotoCarry 整理/收藏/` 和 `PhotoCarry 整理/待删除/`。里面是可双击的相对链接，原件留在拍摄目录。已有标记会一起出现，此后标记、取消、撤销和批量恢复都会更新链接。如果同名目录已被使用，PhotoCarry 会另起目录，按钮直接打开实际位置。

**处理待删除原件。** 在专题或快捷镜像目录中按 `D` 会统一将对应的**原件**标为待删除，不会只删当前视图列表里的记录。进入「待删除 → 核对待删除原件」，弹窗会按原文件夹审阅文件名、大小、配对文件及**当前受影响的快捷/镜像引用数**，确认后点「在 Finder 中选中 … 个原件」，核对无误再按 **⌘Delete** 移到废纸篓。仅在 Finder 里删 `PhotoCarry 整理` 或其他快捷目录中的软链接不会删掉原件；反之从原目录移走原件后，其他快捷目录中指向它的软链接会变成失效链接。下次扫描时，已经移走的原件会出现在「原件缺失」。

![在 Finder 处理原件前的核对清单](Docs/待删除核对.jpg)

**撤销和进度。** ⌘Z 或预览里的撤销按钮可逐步恢复最近 20 次整理标记，退出后仍然有效。「恢复全部标记」计为一步。Finder 的文件操作由 Finder 撤销。每个文件夹和收藏等分类单独记住上次打开的项目，点击网格上方的「继续浏览」回到该项。最后一项整理完会显示「已到末尾」。

Mac 按 **⌘,** 打开设置。iPhone 在「整理 → 设置」打开。可开启「单击照片标为待删除」，也可在设置里备份索引和整理记录。快速标记只在照片载入后生效，双击仍可缩放。


## Apple 相册与硬盘之间的迁移

在图库选项中打开 **Apple 相册迁移**。导入前可以查看候选数、已有映射数、跳过的待删除数和示例路径。执行复制会请求系统照片权限。只读图库可用于浏览，迁移需要可写图库及完整照片访问权限。

- **硬盘 → Apple 相册**。可选择整个图库或当前文件夹，并指定目标路径。硬盘目录映射为 Apple 文件夹，每层直属媒体进入“本层照片”相簿。例如，来源为“旅行”、目标为“T7/旅行”时，“京都/清晨.jpg”会进入“T7/旅行/京都/本层照片”。导入采用原始资源，收藏、拍摄日期、可读 GPS 和已识别的配对资源随同写入。
- **Apple 相册 → 硬盘**。选择用户相簿或文件夹，导出到当前图库的“Apple 相册”目录。遇到“本层照片”会将文件写回上一层。一个媒体属于多个相簿时保留一份原件及多条关系。碰到同名文件时生成新文件名，并记录其原始名称。下载 iCloud 原件需要主动开启相应开关。
- **增量复用**。再次运行时复核原件、设备本地标识及可用的云标识。内容变化、集合名称冲突、缺失的映射或不可读资源会进入报告。可停止迁移并复核已完成的部分。
- **兼容范围**。Live Photo 按媒体内的配对标识识别。RAW 与同名 JPEG、XMP 等伴随资源可进入清单。Apple Photos 支持的资源组合由 PhotoKit 校验，磁盘上的 XMP 随原件保存。人物、智能相簿规则及完整编辑历史属于后续兼容范围。

导入和导出采用系统提供的原始资源 API。开启 iCloud 照片的系统图库可能由 Apple 同步新导入的内容。[Apple 媒体创建接口](https://developer.apple.com/documentation/photos/phassetcreationrequest) · [Apple 原始资源管理接口](https://developer.apple.com/documentation/photos/phassetresourcemanager)

## 索引、清单和备份

| 位置 | 内容 |
| --- | --- |
| `.photocarry/library.json` | 图库 UUID 和格式版本 |
| `.photocarry/catalog.sqlite` | 相对路径、稳定 ID、资源关系、整理记录、浏览位置、扫描进度和迁移映射 |
| `.photocarry/thumbnails/` | 按 ID 前缀分片、按需生成的缩略图 |
| `.photocarry/backups/` | 手动生成的一致性 SQLite 备份 |
| `.photocarry/exports/manifest.json` | 目录、相簿、媒体、伴随文件、原始名称、拍摄元数据和 Apple 标识 |
| `.photocarry/exports/pending.json` | 用户导出的待处理清单 |
| `.photocarry/exports/migration-report.json` | 最近一次迁移的计数、完成状态和逐项问题 |

“刷新索引”复查文件变化。“重新读取全部媒体元数据”会重新读取元数据，同时保留收藏、整理记录及迁移映射。外部移走的文件会显示为“原件缺失”。已有索引的只读盘可以直接浏览，新建只读目录使用临时内存索引。

从 0.6.1 起，同名新文件会单独收录，旧原件和标记保留在「原件缺失」。首次需要同时保存这两条记录时，索引会升级到格式 2。Mac 和 iPhone 共用这块硬盘时，请先在两端更新 PhotoCarry。打开云盘照片后会按原件的拍摄时间更新月份。

需要恢复损坏的索引时，先关闭所有打开该图库的 PhotoCarry 实例，将现有 `.photocarry` 完整复制到别处保留，再用**同一图库**的备份恢复 `catalog.sqlite`。保留对应的 `library.json`。随后重新打开图库、刷新，并用 CLI 的 `check` 核对。备份保存索引和整理记录，源照片的备份由使用者管理。

## macOS CLI

CLI 位于应用包内的 `Contents/Helpers/photocarry`。以下示例假设应用已放入“应用程序”。

```sh
tool="/Applications/PhotoCarry.app/Contents/Helpers/photocarry"
"$tool" albums list --library "/Volumes/T7"
"$tool" pending list --library "/Volumes/T7"
"$tool" photos import --library "/Volumes/T7" --source "2026/日本旅行" --target "T7/2026/日本旅行" --dry-run
"$tool" manifest export --library "/Volumes/T7"
"$tool" check --library "/Volumes/T7"
```

列表和迁移预演输出 JSON。预演输出完整计数及最多 24 个示例，完整资产关系可用 `manifest export` 导出。查询与预演使用只读连接。实际 Apple 相册迁移在应用内由用户确认。

## 工程与验证

Mac 与 iPhone 共用 PhotoCore 的 SQLite 索引、增量扫描、资源配对、缩略图、整理和迁移逻辑。Mac 使用 AppKit 目录树和复用网格。两端共用 SwiftUI 缩略图、原生工具栏和 AVKit 播放器。

在装有完整 Xcode 27.2 或更新版本的 Apple 芯片 Mac 上，从仓库根目录执行下列命令。Mac 应用输出到 `dist/PhotoCarry.app`。iPhone 模拟器验证需要已安装的 iOS 27.2 运行时。个人开发签名只在本机配置。

| 任务 | 命令 |
| --- | --- |
| 构建 Mac 应用 | `Scripts/build-mac.sh` |
| 在 Mac 上回归核心逻辑 | `Scripts/test-mac.sh` |
| 验证 Mac 原生点击、预览、扫描与撤销 | `Scripts/check-ui.sh` |
| 百万条索引基准 | `PHOTOCARRY_BENCHMARK=1 Scripts/test-mac.sh -c release --filter catalogScale` |
| 在同一份百万项索引上对比两个代码版本 | `Scripts/benchmark-browsing.sh v0.6.0` |
| 构建 iPhone 设备包、运行模拟器用例 | `Scripts/build-iphone.sh`、`Scripts/test-iphone.sh` |

提交问题时，请附系统版本、PhotoCarry 构建号、图库来源和可复现步骤。可用内置示例或临时目录重现。涉及原件读写的代码改动须核对操作前后的原件路径和文件哈希。[贡献与发布检查](CONTRIBUTING.md) · [落地页本地预览](CONTRIBUTING.md#项目主页)

## 许可证

源代码、脚本、测试和构建配置采用 Mozilla Public License 2.0。分发修改过的受许可文件时，应按该许可证提供对应源码。示例素材和文档采用 CC BY 4.0。PhotoCarry 名称及图标保留品牌权利，原样随项目分发的条件见素材说明。[源码许可证](LICENSE) · [素材授权与署名](Docs/视觉素材.md)

[版本与安装包](https://github.com/chicogong/photo-carry/releases) · [Mac 与 iPhone 自动测试](https://github.com/chicogong/photo-carry/actions/workflows/iphone.yml)
