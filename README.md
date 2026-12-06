# PhotoCarry · 随身硬盘相册

PhotoCarry 0.4.0 可以在 Mac 和 iPhone 上浏览普通目录中的照片与视频。硬盘图库的索引、缩略图、收藏、待删除标记和迁移映射都保存在所选图库根目录的 `.photocarry/`。同一块硬盘接到另一台设备后，重新授权该目录即可读取同一份图库。

![PhotoCarry 中的示例图库](Docs/图库预览.jpg)

Mac 版使用系统侧栏、工具栏和搜索框。单击目录行会选中并展开，点三角可收起。在 Finder 中打开当前目录，也可以从预览直接定位原件。拖入一个目录即可切换图库。从网格向 Finder 拖出缩略图使用复制操作。

## 随硬盘携带

把 `PhotoCarry.app` 放在已经建立索引的图库根目录，与隐藏的 `.photocarry/` 同级。接到另一台搭载 macOS 14 或更新版本的 Mac 后，双击硬盘里的 App，它会按当前挂载位置识别旁边的图库。第一次使用时，按系统提示允许访问移动硬盘。如果系统要求重新选择位置，点「打开图库」并选这个根目录。这个应用包同时包含 Apple Silicon 和 Intel 可执行文件。

本地构建使用临时签名。其他 Mac 的首次启动受该机的安全设置影响。[Apple 的 Mac 应用打开说明](https://support.apple.com/zh-cn/102445)

只想查看已有图库时，也可以从终端以只读模式打开。下例适用于名为 T7 的卷。

```sh
open -n "/Volumes/T7/PhotoCarry.app" --args --read-only
```

## 在 iPhone 上使用

手机端要求 iOS 17 或更新版本。在已登录 Apple 开发账户的 Xcode 中打开 `PhotoCarry.xcodeproj`，选择 PhotoCarry 和自己的 iPhone，在 Signing & Capabilities 中选择团队，然后运行。首次配对按 Xcode 提示在手机上确认信任和开发者模式。完成配对后可用同一 Wi-Fi 安装更新。登录签名账户后也可运行 `Scripts/install-iphone.sh 开发团队ID`。脚本会识别已配对的 iPhone，签名、安装并启动应用。连接多部时可在命令末尾加手机 UDID。随版本提供的 `PhotoCarry-unsigned.ipa` 是供签名的设备构建。[Apple 真机运行说明](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

| 图库位置 | 打开方式 | 索引和整理记录 |
| --- | --- | --- |
| T7 等移动硬盘 | 接到 iPhone，在「文件 → 浏览」确认磁盘出现，再从 PhotoCarry 的「打开硬盘或本机文件夹」选择与 Mac 相同的图库根目录 | 共用盘上的 `.photocarry`。可写时收藏、待删除和撤销都会随盘携带。已有只读图库也能浏览 |
| iCloud 云盘 | 点「打开 iCloud 云盘文件夹」，在系统选择器中进入「浏览 → iCloud 云盘」并选择照片所在文件夹 | 按目录在本机保存索引、缩略图和收藏。首次扫描登记文件名和目录。在线原件在点开时按项获取，退出后可从最近图库继续 |

云端网格优先使用已缓存的缩略图和系统确认已下载的文件。在线项目显示文件名和云朵，点开可查看或重试。首次查看较大的在线视频需要等系统准备好该文件。云端视图的时间线起初使用文件修改时间。相册迁移适用于可写的本机或硬盘图库。

手机端每页读取 120 项，按需解码可见缩略图，预览图最长边为 2,048 像素。收藏与待删除共用 Mac 的整理记录格式。导出清单或备份索引后，点底栏的分享按钮可存入「文件」。

在 Mac 上只读打开 T7 的 106,191 项索引，连续 12 次打开并取首页的中位耗时为 7.5 毫秒。在本地测试目录，登记 4,000 个模拟 iCloud 占位文件耗时 0.48 秒，再次打开并取首页耗时 1.94 毫秒。这些数字测量索引操作。手机的下载速度取决于网络、文件大小和文件提供方。[iPhone 自动构建和模拟器记录](https://github.com/chicogong/photo-carry/actions/workflows/iphone.yml)

外接硬盘需使用 iPhone 支持的数据线或转接器。供电不足时可使用带供电的集线器。T7 的 exFAT 是 iPhone 可识别的格式。[Apple 外接存储说明](https://support.apple.com/en-ca/guide/iphone/iph95baac91f/27/ios/27)

## 在 Mac 上试用

1. 打开交付包中的 **PhotoCarry.app**。Mac 版面向 macOS 14 或更新版本，包含 Apple Silicon 与 Intel 两种架构。本次用 Apple Silicon 实测，构建使用本地临时签名。
2. 点击 **浏览示例**，可以用六张示例图片和一段短片体验浏览、整理和撤销。示例仅在首次选择时复制到本机的 Application Support。
3. 点击 **打开图库**，选择外置盘根目录或普通照片目录。再次使用时，从 **最近图库** 打开同一目录。应用会恢复上次的文件夹和分页位置。选择整个盘和选择盘中的子目录，会得到不同的图库。
4. 左侧打开目录、收藏或待删除，右上角的图库选项可以调整排序、缩略图大小、刷新索引、备份、导出清单和发起迁移。网格每页最多 120 项，时间线可以直接跳到月份。
5. 第一次打开时，文件先分批进入网格，拍摄时间、地点和 Live Photo 配对随后补齐。点击文件夹会优先登记该目录。底部可以暂停或继续，已有照片可以照常浏览。
6. 从旧版升级，请退出旧版后打开新版，选择同一个图库根目录。新版会读取旧索引并续上中断的队列。已完成的图库直接打开。离线期间改过深层目录时，可进入该目录核对，或选择 **刷新索引**。用完后通过 **切换图库 → 关闭图库** 关闭，再从系统推出硬盘。

打开快捷聚合目录时，PhotoCarry 在后台读取当前目录树的文件链接，显示指向本图库已收录原件的项目，并沿用原件的收藏状态。目录链接、越过图库根目录的链接和失效链接会跳过。可写图库按目录修改时间缓存结果。PNG 按实际文件内容解码。打开视频时，文件名下方直接显示索引中的大小，播放器准备好后补充时长和按拍摄方向计算的分辨率。预览失败时可以使用系统快速查看或在 Finder 中定位原件。

## 整理一张照片

| 操作 | Mac | iPhone / iPad |
| --- | --- | --- |
| 打开单项 | 点击缩略图，或方向键选中后按 Return | 点按缩略图 |
| 上一项、下一项 | 方向键 | 左右滑动 |
| 加入待删除、保留 | D、K，随后前进 | 在单项浏览中开启“整理”，上滑待删除、下滑保留 |
| 收藏、撤销 | F、⌘Z | 爱心、撤销按钮 |
| 查看原件信息 | I，在信息面板中定位 Finder 原件 | 信息面板显示路径，可打开系统共享面板 |
| 视频播放与暂停 | 空格或系统播放器 | 系统播放器控件 |

在 Mac 的「收藏」或「待删除」页点击「在 Finder 中打开」，会在可写图库根目录生成 `PhotoCarry 整理/收藏/` 和 `PhotoCarry 整理/待删除/`。里面是可双击的相对链接，原件留在拍摄目录。已有标记会一起出现，此后标记、取消、撤销和批量恢复都会更新链接。如果同名目录已被使用，PhotoCarry 会另起目录，按钮直接打开实际位置。

**待删除是可撤销的数据库标记，没有自动清空期限。** 原始照片、视频和伴随文件始终留在原目录。待删除视图提供单项恢复、恢复全部和导出清单。最终处理原件由使用者在 Finder 或「文件」中操作。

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

## 源码与构建

- Xcode 用户可打开 **PhotoCarry.xcodeproj**，选择 **PhotoCarry** 方案及 Mac、iPhone 或 iPad 目的地。手机工程最低 iOS / iPadOS 17，安装到个人设备时，在 Signing & Capabilities 选择自己的开发团队。运行 `Scripts/build-iphone.sh` 可生成设备版 IPA。运行 `Scripts/test-iphone.sh` 可在独立 iPhone 模拟器上验证文件夹选择、预览、收藏和最近图库。
- Mac 使用 Swift、SwiftUI、AppKit、SQLite、ImageIO、AVFoundation、AVKit、PhotoKit 和 FSEvents。项目直接调用系统 SQLite，无第三方包下载。Swift Package 支持构建共享核心、Mac 可执行文件和 CLI。
- 在本目录运行 `Scripts/build-mac.sh` 生成当前机器架构的 `dist/PhotoCarry.app`。运行 `PHOTOCARRY_UNIVERSAL=1 Scripts/build-mac.sh /新的输出目录` 可以生成双架构应用。构建和测试请使用带 Swift 6 的开发工具。
- 运行 `Scripts/check-ui.sh` 在原生窗口验证视频播放、文件夹点击和整理操作。运行 `Scripts/test-mac.sh` 做核心功能回归。设置 `PHOTOCARRY_BENCHMARK=1` 后运行 `Scripts/test-mac.sh -c release --filter catalogScale`，可以复现百万条索引测试。50 GiB 稀疏视频夹具需在支持稀疏文件的 APFS 测试目录中显式启用。

本版的硬盘启动、视频信息和撤销耗时见 [0.3.1 实测记录](Docs/0.3.1-便携与预览实测.md)。[T7 快捷目录与 PNG 抽查](Docs/0.3.0-实测记录.md) · [续扫基准](Docs/0.2.0-实测记录.md) · [原始实施计划](Docs/实施计划与验收.md) · [示例素材与图标](Docs/视觉素材.md)

