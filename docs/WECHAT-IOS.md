# iOS 微信本地数据结构（Moect 解析依据）

本文记录 Moect iOS 依赖的 iOS 微信文件布局与字段含义，便于微信版本变化时定位差异。
结构参考 [WechatExporter](https://github.com/BlueMatthew/WechatExporter)（GPL-2.0）与公开资料，并在模拟数据上验证过。

## 容器

微信数据容器：`/private/var/mobile/Containers/Data/Application/<UUID>/`（bundle id `com.tencent.xin`）。

```
Documents/
  LoginInfo2.dat                       登录账号 protobuf（未使用）
  MMappedKV/mmsetting.archive.<wxid>   MMKV 设置（未使用）
  <账号 md5>/                          每个登录过的微信号一个目录
    mmsetting.archive                  NSKeyedArchiver 二进制 plist：UsrName / NickName / AliasName / headimgurl
    DB/MM.sqlite                       聊天主库（明文 SQLite；旧版本全部 Chat_ 表都在这里）
    DB/message_1.sqlite ...            聊天分片（新版微信把 Chat_ 表拆到这些文件里）
    DB/WCDB_Contact.sqlite             联系人库（Friend / OpenIMContact）
    session/session.db                 SessionAbstract：ConStrRes1, CreateTime, unreadcount, UsrName
    session/data/<xx>/<rest>           会话摘要 protobuf（见下）
    session/headImg/<hash>.pic         头像（部分版本）
    Img/<chatHash>/<id>.pic            图片
                  <id>.pic_hd          原图
                  <id>.pic_thum        缩略图
    Audio/<chatHash>/<id>.aud          语音（SILK v3 或 AMR）
    Video/<chatHash>/<id>.mp4          视频
                   /<id>_raw.mp4
                   /<id>.video_thum
    OpenData/<chatHash>/<id>.pic_thum  应用消息 / 表情缩略图
    appicon/<appId>.png                应用图标
Library/Preferences/com.tencent.xin.plist   prevStartupVersions 最后一项为微信版本
```

微信 App Group：`group.com.tencent.xin`（`/private/var/mobile/Containers/Shared/AppGroup/<UUID>/`）

```
share/<账号 md5>/session/headImg/<联系人 md5>.pic   头像
```

## 账号与联系人

`mmsetting.archive` 是 `NSKeyedArchiver` 的二进制 plist：`$objects[1]`（root）含
`UsrName`、`NickName`、`AliasName`（UID 指向字符串），`new_dicsetting` 里是
`headimgurl` / `headhdimgurl`。`Engine/BinaryPlist.swift` 直接解析 UID。

`Friend` 表（`WCDB_Contact.sqlite` 或 `MM.sqlite`）：

| 列 | 内容 |
| --- | --- |
| `userName` |  wxid / `xxx@chatroom` / `gh_...` |
| `dbContactRemark` | protobuf：1 昵称、2 微信号、3 备注名 |
| `dbContactChatRoom` | protobuf：6 → `<RoomData><Member UserName="wxid"><DisplayName>..` XML |
| `dbContactHeadImage` | protobuf：2 头像 URL、3 高清头像 URL |
| `type` | 联系人类型 |

`md5(userName)` 即 `Chat_<hash>` 表、媒体目录与头像文件的 hash。

## 会话

`session.db`：

```sql
SELECT ConStrRes1, CreateTime, unreadcount, UsrName FROM SessionAbstract;
```

回退：当 `SessionAbstract` 缺失或为空时，枚举 `MM.sqlite` 的 `Chat_<32hex>` 表，
用联系人 hash 反查 wxid。

`session/data/<xx>/<rest>`（`ConStrRes1` 去掉前导 `/` 后拼接）是 protobuf：

| 路径 | 含义 |
| --- | --- |
| `1.1.1` | UsrName |
| `1.1.6` / `1.1.4` | 会话显示名 |
| `1.1.14` | 头像 URL |
| `1.3` | 群成员 wxid，`;` 分隔 |
| `1.5` | 群成员 XML（同 dbContactChatRoom field 6） |
| `2.11` | 最后一条消息文本 |
| `2.10` / `2.8` | 最后一条消息发送者 |
| `2.2` | 消息条数 |

## 消息

每个会话一张表 `Chat_<md5(usrName)>`，可能出现在 `DB/MM.sqlite`，也可能在 `DB/message_N.sqlite`（新版微信按文件分片，同一会话的旧消息与新消息可能分属不同分片）。应用快照整个 `DB` 下的这两类 `.sqlite`，并把同名表的行按 `(CreateTime, MesLocalID)` 合并：

```sql
SELECT MesLocalID, MesSvrID, CreateTime, Type, Des, Message FROM Chat_<hash>
ORDER BY CreateTime, MesLocalID;
```

- `CreateTime`：Unix 秒。
- `Des`：`0` 为自己发出，非 `0` 为收到。
- 群聊收到的消息 `Message` 以 `发送者wxid:\n` 开头。
- `Type`：iOS 消息类型（见下表）。

| Type | 含义 | 解析要点 |
| --- | --- | --- |
| 1 | 文本 | 正文（`[表情]` 保留原样） |
| 3 | 图片 | 文件在 `Img/<hash>/<id>.pic*` |
| 34 | 语音 | XML `<voicemsg voicelength=毫秒 voiceformat=>`；`Audio/<hash>/<id>.aud` |
| 35 | 邮件 | XML pushmail subject/digest |
| 37 / 40 | 验证 / 可能认识的人 | 文本 |
| 42 / 66 | 名片 | XML msg 属性 nickname/username |
| 43 / 62 | 视频 | XML `<videomsg>`；`Video/<hash>/<id>.mp4` |
| 47 | 动画表情 | XML `<emoji>`；缩略图 `OpenData/<hash>/<id>.pic_thum` |
| 48 | 位置 | XML `<location poiname label x y>` |
| 49 | 应用消息 | XML `<appmsg>`，见下 |
| 50 | 音视频通话 | `[语音/视频通话]` |
| 51 / 52 / 53 / 64 / 9999 | 通知 | 文本或 JSON `msgContent` |
| 10000 / 10002 | 系统消息 / 撤回 | 文本、`<sysmsg>` XML、JSON |

`<appmsg>` 的 `<type>`：

| appmsg type | Moect 归类 |
| --- | --- |
| 1 | 文本 |
| 2 | 图片 |
| 3 | 音乐 |
| 4 | 视频 |
| 5 / 7 | 链接（title / des / url） |
| 6 | 文件（`appattach.totallen` / `fileext`） |
| 8 | 动画表情 |
| 17 | 位置 |
| 19 | 合并转发（`recorditem` 不展开，保留标题与摘要） |
| 24 | 笔记（链接样式） |
| 33 / 36 | 小程序 |
| 50 / 51 | 视频号 |
| 57 | 引用消息（`refermsg.displayname/content` 作为引用块） |
| 2000 | 转账（`wcpayinfo.feedesc` / `paysubtype`） |
| 2001 | 红包 |

## 头像与头像

- 头像：优先 App Group 的 `share/<账号hash>/session/headImg/<联系人hash>.pic`，其次账号目录 `session/headImg/`。
- 表情、应用消息缩略图：`OpenData/<chatHash>/<id>.pic_thum`。
- 导出 HTML 时按需复制到 `assets/avatars/` 与 `assets/<序号>/`。

## 限制

- `MM.sqlite` 若不是明文 SQLite（头 16 字节不是 `SQLite format 3\0`），视为 SQLCipher 加密库，应用只提示「数据库已加密」。
- 合并转发不展开内层记录；语音 `.aud` 原样复制不转码。
- 微信版本变化可能新增列或调整类型编号，`messageColumns(for:)` 对六列做了别名回退（小写 / local_id / create_time 等），其余按经典结构。
