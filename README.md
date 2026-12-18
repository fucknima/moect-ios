# Moect iOS

在 iPhone 上读取、预览并导出微信聊天记录的离线归档工具。基于 [WCLab](https://github.com/huami1314/WCLab) 的 **hotd0g** 逃逸通道（来自 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g)）取得微信数据容器访问权，把好友、群聊和公众号的消息导出为可离线阅读、可搜索、可按日期筛选的 HTML 归档，或 JSON / TXT / CSV。

功能方向取自 [Moect](https://github.com/mofan6/Moect)（Windows / macOS 微信 4.x 导出器）；iOS 端的文件结构、消息类型参考 [WechatExporter](https://github.com/BlueMatthew/WechatExporter)。SwiftUI，iPhone，中文界面，GPL-3.0。

**只读取微信容器里已有的文件，不修改微信数据，不需要重签微信、不需要越狱、不需要 App Group。** 只在自己的设备上导出自己的聊天记录。

## 适用范围

| 项目 | 值 |
| --- | --- |
| 容器访问 | hotd0g：`siriactionsd` 解析伪造的 File Provider 书签，拿到 `/private/var/mobile/{Containers,Media}` 的 sandbox extension |
| 系统 | App 最低 iOS 18.0；hotd0g 上游支持 iOS 15.0 – 27.3 RC（以设备实测为准） |
| 必需能力 | 设备能正常使用 iCloud Drive（hotd0g 靠它的 File Provider 书签做引导）；**不需要 App Group** |
| 签名 | 任意签名：免费 Apple ID / SideStore / AltStore / 开发者证书均可；TrollStore 伪签越沙盒装包直接可读（`direct`） |
| 微信数据 | iOS 微信 `Documents/<hash>/DB/MM.sqlite` 与 `message_N.sqlite` 分片（明文 SQLite） |

## 功能

- **连接微信（hotd0g）**：
  - 授权 `/private/var/mobile/Containers` 整棵容器树；
  - 直接列举 `Data/Application`，按容器 metadata 的 `com.tencent.xin` 或微信容器的特征目录（`Library/WechatPrivate`、`Documents/mmdatastorage`、`Library/Preferences/com.tencent.xin.plist`）识别微信，多开分身容器一并识别并合并账号；
  - 对每个微信容器单独授权并校验 `Documents` 可读；
  - 头像：列举 `Shared/AppGroup`，找 `group.com.tencent.xin` 的 `share/<账号hash>/session/headImg`。
- **账号发现**：扫描每个容器的 `Documents/<32位hash>/DB/MM.sqlite`，从 `mmsetting.archive` 或新版 `Documents/MMappedKV/mmsetting.archive.<wxid>`（MMKV：键 86/87/88 与头像 URL）解析昵称、微信号、头像地址，从 `Library/Preferences/com.tencent.xin.plist` 读取微信版本；多账号 / 多容器可切换。启动时默认自动连接并恢复上次选择的账号（可在设置关闭），无需点「连接微信」。
- **会话列表**：读取 `session/session.db` 的 `SessionAbstract`（UsrName、时间、未读）并与 `MM.sqlite` 的 `Chat_<md5>` 表合并；回退解析 `session/data` 的 protobuf 单元格数据；孤儿表也能按联系人 hash 找回。显示头像、名称、最后消息、时间、条数、未读数，支持会话搜索与多选。
- **联系人解析**：`WCDB_Contact.sqlite` / `MM.sqlite` 的 `Friend` 表，解析 `dbContactRemark`（备注 / 昵称 / 微信号）、`dbContactChatRoom`（群成员 XML）、`dbContactHeadImage`（头像 URL）。
- **消息查看**：气泡视图，按时间分隔；群聊显示发送者。进入会话后自动定位到底部。支持文本、图片（本地 `Img/<hash>/<id>.pic*`；新版微信的 `wxgf` HEVC 容器用 VideoToolbox 解码，解不出时依次回退 `.pic_thum` / OpenData 缩略图）、语音（`Audio/<hash>/<id>.aud`，SILK v3 解码成 WAV 后点击播放，显示时长）、视频（缩略图 + 路径）、动画表情（按消息 XML 里的 md5 在 `Library/WechatPrivate` 里找本机表情文件，支持 GIF / wxgf 首帧）、位置、名片、链接、文件（显示文件名/大小，本地有附件时点按预览分享）、音乐、小程序、视频号、引用消息、合并转发、红包、转账、音视频通话、系统消息。
- **WCDB 压缩消息**：新版 iOS 微信把长文本、文件/链接/表情等 XML、部分语音 XML 存成 zstd 帧（字典模式 id 5）。应用内置 id 5 的消息字典（`Resources/msgdict_5.bin`，从 `WeChat.app/MsgDict.zstd` 解包：AES-256-CBC + zstd，102400 字节，MD5 `c82eb149ab0af44c0ab98d85933ef866`），开箱即可解码；也仍会尝试通过 hotd0g 从 `WeChat.app` 自动找字典，hotd0g 的可达范围只有 `/private/var/mobile/{Containers,Media,Library}`，`WeChat.app` 在 `/private/var/containers/Bundle/Application`，通常读不到。微信升级若更换字典，可在「设置 → 消息压缩字典」导入从新微信 IPA 解压出的 `Payload/WeChat.app/MsgDict.zstd`（导入的字典优先于内置，支持多个字典 id，存在应用 Documents/Moect/dicts）。字典缺失时：长文本会尝试从微信搜索索引 `fts/fts_message.db`（`fts5_message_table_*_content`）回填原文；其余压缩消息显示占位提示而不是空白气泡。
- **消息搜索**：当前会话按关键词 LIKE 查询整段历史。
- **导出**：
  - HTML 离线归档：`index.html` 会话目录（可搜索）+ 每会话一页（气泡、头像、图片、语音/视频文件链接、消息搜索、起止日期筛选、点击图片放大）。
  - JSON：账号、会话、消息（含原始类型、发送者、是否我发送、标题/摘要/URL、语音秒数）。
  - TXT / CSV：全量文本表格，CSV 带 BOM。
  - 选项：起止日期、跳过图片 / 视频 / 语音 / 表情 / 头像，导出后打包 ZIP。
- **任务**：串行导出队列，进度实时更新，记录持久化到 `Documents/jobs.json`；完成后可分享、QuickLook 预览（HTML/文本/JSON）、删除；被强退中断的任务标记为「已中断」。
- **导出位置**：`Documents/Exports/`，「文件」App → 我的 iPhone → Moect → Exports；也可在任务里直接分享。
- **诊断**：定位步骤（hotd0g 容器树 / 容器列举 / 微信候选容器 / 容器授权 / 账号发现 / 头像共享目录）、hotd0g 诊断文本、签名检查（application-identifier / 签名标识符 / siriactionsd 识别为 / 是否一致）、授权句柄列表、日志查看/分享/清空。
- **缓存**：每次读取前把 `MM.sqlite`（含 `-wal` / `-shm`）、`WCDB_Contact.sqlite`、`session.db` 快照到缓存目录，避免微信正在写库；设置里可一键清理并自动重读。

## 安装

发布页给的是未签名 IPA，需要重签后安装：

1. 用任意工具重签（SideStore、AltStore、ESign、Feather、自己的 Xcode 都行）。**不需要 App Group**，`App/Moect.entitlements` 是空的，不需要额外能力。
2. 装到 iPhone 后打开 Moect → 使用说明 → 「连接微信」。
3. 首次授权时 hotd0g 会连接 `siri.VoiceShortcuts` 服务并解析 iCloud Drive 的 File Provider 书签，可能需要几秒；第一次失败后会有约 60 秒退避，稍等再点「重试」即可。
4. 更新时保持同一个 bundle id 覆盖安装，应用容器里的导出记录与任务才会保留。

## 构建

### GitHub Actions

推送 `main` 后，`.github/workflows/build.yml` 在 macOS runner 上安装 xcodegen、构建未签名 IPA，上传 `moect-unsigned-<sha>` artifact（含 `build.log` 与 sha256）。推 `v*` tag 会创建 release 并附上 IPA、sha256 与 entitlements。

### 本地

```sh
brew install xcodegen
./scripts/build.sh
```

产物是 `Moect-unsigned.ipa`（未签名）。

## 工作方式

```
hotd0g grant /private/var/mobile/Containers        → 容器树可列举
    → List Data/Application                        → 291 个容器
    → 按 metadata 标识或微信特征目录筛出候选        → 微信容器（含多开）
    → hotd0g grant <微信容器>                       → Documents 可读
    → Documents/<hash>/DB/MM.sqlite + message_N.sqlite → 快照到可写目录/Snapshots/<id>-<uuid>/
    → session.db SessionAbstract + Chat_<md5>      → 会话
    → Friend 表 protobuf blob                      → 联系人 / 群成员 / 备注
    → Chat_<md5> (MesLocalID, CreateTime, Type, Des, Message)
    → MessageDecoder + MediaResolver               → ChatMessage
    → HTMLExporter / PlainExporters / ZipWriter    → Exports/…（.zip / 文件夹）
```

hotd0g 的原理：构造一个 File Provider identifier（`fp:/<carrier blob>/<provider>//<item>`），把 iCloud Drive 的书签记录改写成它，交给 `siriactionsd` 的 `resolveBookmarkData`；daemon 返回的 scope 消费后，进程即获得目标路径的 sandbox extension。微信容器在 `/private/var/mobile/Containers/Data/Application/<UUID>`，走 `com.apple.mobileslideshow.PhotosFileProvider` 的相对穿越（`../../../../Data/Application/<UUID>`）。替换掉之前基于 App Group + worse_query 的方案：不依赖 App Group，不需要对每个容器做容器查询，也不会再有 inode 扫描和句柄抖动。

## 已知边界

- hotd0g 需要设备能正常使用 iCloud Drive（引导书签来自 `Mobile Documents/com~apple~CloudDocs`）；被禁用 iCloud Drive 的设备上会授权失败，诊断页会给出 hotd0g 的失败原因码。
- hotd0g 授权失败（日志里 `hotd0g: ... 4097` / `no provider carrier`）按顺序排查：
  1. **签名不一致**：`siriactionsd` 用签名 `application-identifier` 里 team ID 之后的部分（或签名标识符）作为调用方 Bundle ID，再要求 LaunchServices 里有这个 ID 的 App；对不上就切断连接（XPC interrupted → 4097）。重签工具把 `application-identifier` 写成通配（`TEAMID.*`）或别的 ID 时都会中招。换一个 App ID 与 Bundle ID 匹配的显式描述文件重签，或在重签工具里开启「使用证书的 Bundle ID」/「Match provisioning identifier」后重签。应用内「设置 → 诊断 → 签名」会直接列出 `application-identifier`、`siriactionsd 识别为` 与 Bundle ID 是否一致。
  2. **siriactionsd 卡住或没起来**：重启设备再试；确认「快捷指令」App 还在、Siri 没被「屏幕使用时间」限制。
  3. **新 Bundle ID 还没被 iOS 登记**：重启设备再试。
  失败后的 60 秒退避在点「重试」时会清除；应用重启也会清掉。
- 微信数据库若被 SQLCipher 加密（`MM.sqlite` 头不是 `SQLite format 3`），本应用不会尝试解密，直接提示「数据库已加密」。
- 语音文件（`.aud`，SILK v3）在应用内解码播放；HTML 导出时会转成 WAV 以便浏览器直接播放，转码失败则原样复制 `.aud`。视频显示缩略图并导出 mp4。
- 合并转发只保留标题与摘要，不展开内层聊天记录；引用消息显示被引用文字。
- 微信头像优先从 `group.com.tencent.xin` 的 `share/<hash>/session/headImg` 读取，同时尝试 `Documents/<账号>/session/headImg` 与 `Library/WechatPrivate/<账号>/{session/headImg,headImg,HeadImg,avatar}`；都找不到时用姓名首字占位，并在诊断日志写 `avatar miss …`。
- 动画表情文件在 `Library/WechatPrivate` 下按 md5 递归索引；找不到本地文件时退回 OpenData 缩略图或占位。表情文件若是 wxgf 只显示首帧（静态）。
- 导出在应用前台进行（任务页保持打开最稳妥）；被系统中断的任务会标记失败，可重新导出。
- 微信版本更新可能改变表结构；解析器对缺失列做了回退，但新结构可能需要适配。
- 新版 iOS 微信把部分图片存成 `wxgf` 容器（微信私有的 HEVC 图片封装）。应用会用系统 VideoToolbox 解出最大分区的首帧；若不是 `wxgf`、或解码失败，会回退显示缩略图，并在诊断日志写一行 `image not decodable: <file> magic=…`，方便确认新的图片格式。
- 带字典的 zstd 消息解码失败时，诊断日志写 `body decode failed: ct=… bytes=… dictID=… dictLoaded=…`；字典导入/自动读取过程写 `msgdict: …` 日志；搜索索引回填写 `fts snapshot: …` / `fts ready: …` / `fts fallback: type=… head=…`，便于确认是否拿到了字典或索引原文。
- 字典文件 `MsgDict.zstd` 在微信官方 IPA 的 `Payload/WeChat.app/` 根目录；在电脑或签名工具里导出微信 IPA、解压取出该文件，传到手机的「文件」App 后，在 Moect 设置里导入即可。
- 新版 iOS 微信把 `Chat_<md5>` 表分片到 `DB/message_1.sqlite`、`message_2.sqlite`…（`MM.sqlite` 里可能一张也没有）。应用会快照 `DB` 下的 `MM.sqlite` 与全部 `message_<数字>.sqlite`（含 `-wal`/`-shm`），同一会话跨分片按 (CreateTime, MesLocalID) 合并后查看、搜索、导出。

## 目录

```
App/        SwiftUI 界面：会话、聊天、导出、任务、设置、诊断、说明
Engine/     定位、hotd0g 句柄池、SQLite、protobuf/plist/XML 解析、消息解码、导出、ZIP、任务
Bridge/     WCHotd0g.h / WCHotd0g.m（hotd0g 通道，来自 WCLab）
Resources/  AppIcon 与 AccentColor
scripts/    build.sh
docs/       说明与发布记录（docs/WECHAT-IOS.md：iOS 微信数据结构与解析依据）
```

## 许可证

GPL-3.0-or-later。hotd0g（lostfnm，GPL-3.0）、WCLab（huami1314，GPL-3.0）、blobswap（rooootdev，GPL-3.0）的署名见 [NOTICE](NOTICE) 与 `Bridge/WCHotd0g.*` 文件头。Moect iOS 是独立社区项目，与微信、腾讯及相关开源项目不存在官方隶属关系。
