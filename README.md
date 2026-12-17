# Moect iOS

在 iPhone 上读取、预览并导出微信聊天记录的离线归档工具。基于 [worse_query](https://github.com/forcequitOS/worse_query) 取得微信数据容器的访问权，把好友、群聊和公众号的消息导出为可离线阅读、可搜索、可按日期筛选的 HTML 归档，或 JSON / TXT / CSV。

功能方向取自 [Moect](https://github.com/mofan6/Moect)（Windows / macOS 微信 4.x 导出器）；iOS 端的文件结构、消息类型参考 [WechatExporter](https://github.com/BlueMatthew/WechatExporter)。SwiftUI，iPhone，中文界面，GPL-3.0。

**只读取微信容器里已有的文件，不修改微信数据，不需要越狱。** 只在自己的设备上导出自己的聊天记录。

## 适用范围

| 项目 | 值 |
| --- | --- |
| 容器访问 | worse_query（iOS 26.0–26.7.2 / 27.2），另带 blobswap 根授权与 inode 扫描回退 |
| 构建目标 | iOS 18.0+，`TARGETED_DEVICE_FAMILY = 1` |
| 必需能力 | App Groups entitlement（`group.com.kestrel.moect`） |
| 签名 | 支持 App Groups 的开发者证书 / SideStore / AltStore；免费 Apple ID 通常不行 |
| 微信数据 | iOS 微信 `Documents/<hash>/DB/MM.sqlite`（明文 SQLite） |

低于 iOS 26 可以安装启动，但 worse_query 不可用，只能看到「系统不受支持」的提示。微信数据库若是 SQLCipher 加密库，会显示「数据库已加密」而不是给出乱码。

## 功能

- **连接微信**：MCM / LaunchServices 查容器 → blobswap 根授权 → 容器目录列举 → inode 扫描回退；找到 `com.tencent.xin` 后用 worse_query 消费沙盒扩展，读取 `Documents`。
- **账号发现**：扫描 `Documents/<32位hash>/DB/MM.sqlite`，从 `mmsetting.archive` 解析昵称、微信号、头像地址，从 `Library/Preferences/com.tencent.xin.plist` 读取微信版本；多账号可切换。
- **会话列表**：读取 `session/session.db` 的 `SessionAbstract`（UsrName、时间、未读）并与 `MM.sqlite` 的 `Chat_<md5>` 表合并；回退解析 `session/data` 的 protobuf 单元格数据；孤儿表也能按联系人 hash 找回。显示头像、名称、最后消息、时间、条数、未读数，支持会话搜索与多选。
- **联系人解析**：`WCDB_Contact.sqlite` / `MM.sqlite` 的 `Friend` 表，解析 `dbContactRemark`（备注 / 昵称 / 微信号）、`dbContactChatRoom`（群成员 XML）、`dbContactHeadImage`（头像 URL）。
- **消息查看**：气泡视图，按时间分隔；群聊显示发送者。支持文本、图片（本地 `Img/<hash>/<id>.pic*`）、语音（`Audio/<hash>/<id>.aud`，显示时长）、视频（缩略图 + 路径）、动画表情、位置、名片、链接、文件、音乐、小程序、视频号、引用消息、合并转发、红包、转账、音视频通话、系统消息。
- **消息搜索**：当前会话按关键词 LIKE 查询整段历史。
- **导出**：
  - HTML 离线归档：`index.html` 会话目录（可搜索）+ 每会话一页（气泡、头像、图片、语音/视频文件链接、消息搜索、起止日期筛选、点击图片放大）。
  - JSON：账号、会话、消息（含原始类型、发送者、是否我发送、标题/摘要/URL、语音秒数）。
  - TXT / CSV：全量文本表格，CSV 带 BOM。
  - 选项：起止日期、跳过图片 / 视频 / 语音 / 表情 / 头像，导出后打包 ZIP。
- **任务**：串行导出队列，进度实时更新，记录持久化到 `Documents/jobs.json`；完成后可分享、QuickLook 预览（HTML/文本/JSON）、删除；被强退中断的任务标记为「已中断」。
- **导出位置**：`Documents/Exports/`，「文件」App → 我的 iPhone → Moect → Exports；也可在任务里直接分享。
- **诊断**：定位步骤（MCM / 容器列举 / inode 扫描 / worse_query 扩展 / 账号发现 / App Group）、App Group 与 blobswap 状态、worse_query 句柄数、日志查看/分享/清空。
- **缓存**：每次读取前把 `MM.sqlite`（含 `-wal` / `-shm`）、`WCDB_Contact.sqlite`、`session.db` 快照到缓存目录，避免微信正在写库；设置里可一键清理并自动重读。

## 安装（必须先重签）

发布页给的是未签名 IPA，不能直接装。签名同时决定了能不能用：

1. 准备一个包含 App Groups 的证书或团队（免费 Apple ID 通常没有该能力）。
2. 给 Moect 单独建一个 App Group：`group.com.kestrel.moect`（或改 `App/Moect.entitlements`、`Engine/AppSettings.swift` 与 `Engine/AppGroupResolver.swift` 里的默认值）。不要和其他 App 共用：每次 `worse_query` 都会清空并重建该组的 `Library/Caches`。
3. 把 IPA 和 `App/Moect.entitlements` 一起交给重签工具（SideStore、AltStore、ESign、Feather 或自己的 Xcode），确认 App Group 真的写进了签名。
4. 装到 iPhone 后打开 Moect → 允许使用说明 → 「连接微信」。首页显示「已连接微信」后即可看到会话。
5. 更新时保持同一个 bundle id 和 App Group 重签覆盖安装，应用容器里的导出记录与任务才会保留。

## 构建

### GitHub Actions

推送 `main` 后，`.github/workflows/build.yml` 在 macOS runner 上安装 xcodegen、构建未签名 IPA，上传 `moect-unsigned-<sha>` artifact（含 `build.log` 与 sha256）。推 `v*` tag 会创建 release 并附上 IPA、sha256 与 entitlements。

### 本地

```sh
brew install xcodegen
./scripts/build.sh
```

产物是 `Moect-unsigned.ipa`（未签名）。未签名 IPA 不携带已生效的 entitlements；重签时必须把 `App/Moect.entitlements` 的 App Group 一并授予，否则连接微信时会提示 App Group 不可用。

## 工作方式

```
MCM / LS → blobswap → 目录列举 → inode 扫描   →   微信数据容器 /private/var/mobile/Containers/Data/Application/<UUID>
    → worse_query(容器路径) 消费沙盒扩展        →   Documents 可读
    → Documents/<hash>/DB/MM.sqlite            →   快照到 Cache/Snapshots/<hash>/
    → session.db SessionAbstract + Chat_<md5>  →   会话
    → Friend 表 protobuf blob                  →   联系人 / 群成员 / 备注
    → Chat_<md5> (MesLocalID, CreateTime, Type, Des, Message)
    → MessageDecoder + MediaResolver           →   ChatMessage
    → HTMLExporter / PlainExporters / ZipWriter →   Exports/…（.zip / 文件夹）
```

worse_query 的机制：在 App Group 的 `Library/Caches` 建一个指向目标路径的符号链接，再向 containermanagerd 查询 App Group 容器拿到 sandbox token，消费后即获得目标子树的访问权。blobswap 是 WorseFiles 带来的备选根授权，成功时可直接列举容器目录而不必逐个 inode 扫描。

## 已知边界

- 需要 iOS 26 / 27 与 App Group 签名；低于 iOS 26、或签名里没有 App Group 时无法连接微信。
- 微信数据库若被 SQLCipher 加密（`MM.sqlite` 头不是 `SQLite format 3`），本应用不会尝试解密，直接提示「数据库已加密」。
- 语音文件（`.aud`，SILK/AMR）原样复制，不在应用内转码播放；视频显示缩略图并导出 mp4。
- 合并转发只保留标题与摘要，不展开内层聊天记录；引用消息显示被引用文字。
- 微信头像来自 App Group `group.com.tencent.xin` 的 `share/<hash>/session/headImg`，定位失败时用姓名首字占位。
- 导出在应用前台进行（任务页保持打开最稳妥）；被系统中断的任务会标记失败，可重新导出。
- 微信版本更新可能改变表结构；解析器对缺失列做了回退，但新结构可能需要适配。

## 目录

```
App/        SwiftUI 界面：会话、聊天、导出、任务、设置、诊断、说明
Engine/     定位、沙盒、SQLite、protobuf/plist/XML 解析、消息解码、导出、ZIP、任务
Bridge/     worse_query / pathleak / blobswap / App Group / 安装应用查询（C / ObjC）
Resources/  AppIcon 与 AccentColor
scripts/    build.sh
docs/       说明与发布记录（docs/WECHAT-IOS.md：iOS 微信数据结构与解析依据）
```

## 许可证

GPL-3.0-or-later。worse_query、pathleak、blobswap（Copyright (C) 2026 Taj C / forcequit）、WorseFiles 的桥接辅助代码、以及作为参考的 Moect 与 WechatExporter 的署名见 [NOTICE](NOTICE)。Moect iOS 是独立社区项目，与微信、腾讯及相关开源项目不存在官方隶属关系。
