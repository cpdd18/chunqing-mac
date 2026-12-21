# 纯情助手

**Mac 微信优化增强工具** · 复制一份微信载入本地动态库，原版 App 不被改写

[![macOS 12+](https://img.shields.io/badge/macOS-12%2B-000000?style=flat-square&logo=apple&logoColor=white)](#环境要求) [![arm64](https://img.shields.io/badge/arch-arm64-555555?style=flat-square)](#兼容版本) [![License MIT](https://img.shields.io/badge/license-MIT-07C160?style=flat-square)](LICENSE)

![纯情助手设置窗口](Resources/Chunqing-panel.png)

> **非官方项目**：纯情助手与腾讯、微信、Apple 均无隶属、授权或背书关系。「WeChat」「微信」「Mac」等名称仅用于说明兼容对象。本项目不包含、不分发微信安装包，也不提供绕过账号限制或解密聊天数据的能力。

[主要功能](#主要功能) · [兼容版本](#兼容版本) · [安装与使用](#安装与使用) · [如何构建](#如何构建) · [常见问题](#常见问题) · [隐私与本地数据](#隐私与本地数据)

## 实验分支 · 收藏语音转发

让微信「收藏」里的语音可以直接转发，接收方收到的是语音消息，不是文件。目前支持 4.2.1.97（270689）和 4.2.1.100（270692），其它构建置灰。

1. 在「语音与转发」页打开「收藏语音转发」（默认关闭）。
2. 打开微信的「收藏」，右键语音，选择「转发」，按微信原来的流程选会话并确认。

只接受 60 秒以内的 silk 语音。没播放过的会先下载，最多等 5 秒；取不到或格式不对时，仍显示微信自己的「语音无法转发」，网络慢时可以稍后再试一次。插件不会自动发送。

**验证情况**：在 macOS 27 的微信 4.2.1.97 里转发到「文件传输助手」成功，播放正常。还没有让别的账号接收确认，第一次使用请先发给自己的测试会话。

## 实验分支 · 临时收藏转发

仅用于仍能打开原消息的场景。此功能不读取微信已有的「收藏」，无法从已删除的原消息、笔记录音或独立音频文件生成语音气泡。

1. 在支持消息复读的构建中开启「消息复读」。
2. 在原聊天中右键消息，选择「收藏到转发夹」，可填写备注。支持文字、图片、语音、视频、表情和位置。
3. 点菜单栏「纯情助手 → 临时收藏转发…」，选择消息及最近识别的好友或群，核对会话 ID，点击「确认发送」。也可移除单条收藏。

使用微信原消息转发流程，语音不转文件。客户端提交不代表送达，尚未实机确认接收端呈现。原媒体失效时可能失败。测试前请先用自己的测试会话核对。离线测试运行 `make test-favorites`。

转发夹只在内存中保留最多 20 条快照和备注，关闭复读、检测到账号变化或退出进程后清空。账号识别依赖插件的会话记录，切换账号前请先关闭复读。

## 主要功能

所有功能都在一个设置窗口里：点微信菜单栏的「纯情助手 → 打开设置…」，按侧栏分类找，或在左上角搜索。

### 消息增强

- **防撤回**：对方撤回的私聊与群聊消息留在原会话，可显示提示与原文，支持文字通知或转发通知。4.2.1.100 可选择图片、语音、视频等类型撤回后原样转发给自己（实验）。
- **消息屏蔽**：按联系人或群屏蔽文本、图片、语音等指定类型的消息，可为每个人单独设置；开启提示时显示灰字，关闭则直接丢弃。默认不影响自己发送的消息，屏蔽期间的消息取消后不会补回。
- **自动回复**：按关键词、正则、@我或拍一拍自动回一条文字，或用 `{转发夹N}` 改发临时转发夹里的图片、语音等消息；可限定对象和时段，支持延迟与冷却（默认关闭）。
- **自动下载文件**：收到文件自动下载，放宽微信自带的 20 MB 上限；也可让收到的原图和视频直接下载，不用点开（4.2.1.97 和 4.2.1.100，默认关闭）。
- **消息复读**：长按消息选择「复读」，支持文字、语音、图片、视频、文件、链接和表情。
- **朋友圈评论复读**：右键「复读」，将评论发送到同一条朋友圈（默认关闭）。
- **退群监控**：有人退出或被移出时在会话中显示灰字，可选发送文字通知。

### 聊天效率

- **语音转发**：语音气泡可像文字一样自由转发。
- **收藏语音转发**：转发微信「收藏」里的语音（实验功能，默认关闭，仅 270689、270692）。
- **表情保存本地**：右键聊天中的表情包，一键导出原图或动图（默认开启）。
- **消息解密**：解密 WCRefine 手机版的加密文字、图片、视频与文件，支持聊天右键预览、本地文件和剪贴板。
- **原始 ID 搜索**：输入至少 4 位好友 `wxid` 或群 ID，直接搜索联系人与群聊（默认关闭）。
- **多选突破 100 条**：多选消息不再受 100 条限制（默认关闭）。
- **转发突破上限**：转发时可选超过 9 个聊天（默认关闭）。
- **自动勾选合并**：发送 2 张及以上图片或视频时，自动勾选「发送后合并展示照片」（默认关闭）。
- **禁用消息折叠**：长消息直接显示全文（默认关闭）。

### 界面与系统

- **圆角头像**：头像圆角从直角到纯圆可调。
- **群主管理员标识**：群消息发言人名字后面显示「· 群主」「· 管理员」；被撤回又留下的群消息可再加「· 已撤回」；撤回消息还可以整行加底色，私聊群聊都有，颜色可选（4.2.1.100，默认关闭）。
- **原始账号查询**：点击右下角桌宠复制当前会话 ID。
- **补全菜单图标**：为聊天右键菜单中缺失图标的原生条目补齐微信内置图标。
- **屏蔽界面与上报**：隐藏视频号、搜一搜、小程序、朋友圈、游戏、小店入口，屏蔽朋友圈广告和企业微信联系人的朋友圈、鼠标长按语音输入和输入框统计上报，以及服务器要求的崩溃记录和日志上传（默认关闭，仅 270689、270692，重启微信生效）。
- **聊天显示与链接**：显示每条消息的时间、视频默认静音、非好友资料卡也显示共同群聊和个性签名、置顶聊天折叠入口一直显示（仅 270689、270692）；按网站选择浏览器（默认关闭）。
- **不同账号分开保存设置**：换账号后自动换上该账号的设置（默认关闭）。
- **允许截图和录屏**：普通截图可截到微信主窗口，便于 AI 接管或截图工具使用（默认开启）。
- **微信多开**：生成独立沙盒的多开副本。

### 后台自动收款

自动领取红包与自动接收转账，私聊和群聊独立开关，默认关闭。也可以只打开「收到红包或转账时提醒」，收到时发系统通知，不领取。登录后在「自动化」页开启，无需打开对应聊天。

- 领取账号始终为当前登录账号；换号后旧绑定失效，旧版红包开关需重新勾选，已提交的请求无法撤销。
- 可设置领取延迟（0–10000 毫秒，默认 300）与领取成功后的自动回复文本，留空关闭。
- 普通红包先查询可领取状态，普通转账会核对付款人、收款人、金额、编号与有效期；群收款、AA、已屏蔽或无法确认身份的消息会跳过。
- 同一账号下，同一红包或转账跨会话只排队一次。等待超过 60 秒的消息跳过；请求 20 秒无确认时让下一条继续，已提交的请求不会自动重发。
- 队列有容量上限，消息过多、时间无法判定、需要验证或网络异常时，请在微信中手动核对结果。

> 标记「默认关闭」的功能需在设置窗口中手动开启。

## 兼容版本

| 微信版本          | 构建号        | 架构     |
| ------------- | ---------- | ------ |
| **4.2.1.100** | **270692** | arm64 |
| 4.2.1.99      | 270691     | arm64  |
| 4.2.1.98      | 270690     | arm64  |
| 4.2.1.97      | 270689     | arm64（部分功能已实机验证） |
| 4.2.1.35      | 270627     | arm64  |
| 4.2.1         | 270604     | arm64  |
| 4.2.0.54      | 270390     | arm64  |
| 4.2.0.51      | 270387     | arm64  |
| 4.2.0.17      | 270353     | arm64  |
| 4.2.0.15      | 270351     | arm64  |
| 4.1.15.55     | 270135     | arm64  |

各构建支持的功能略有差异，完整对照见 [兼容明细](COMPATIBILITY.md)。功能是否可用取决于当前构建，不可用的项会置灰。

后台自动收款适用构建更少：已登记 270390、270604、270689、270690、270692、270627；270691 的收款功能保持关闭。

**官方下载**

- [微信 Mac 4.2.1 官方通用安装包](https://dldir1v6.qq.com/weixin/Universal/Mac/WeChatMac_4.2.1.dmg)（4.2.1.100 / 270692）
- 精确版本：[微信 4.2.1.98（270690）](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.1.98_270690.dmg)

安装前可只读检查：

```bash
build/chunqing-check --app /Applications/WeChat.app
```

## 安装与使用

打开 `build/Chunqing.app`，点「继续」选择微信，再点「生成增强版」。完成后先退出原版微信，再点「启动」。

也可以用命令行：

```bash
Installer/install.sh --app /Applications/WeChat.app --replace
Installer/launch.sh
```

### 多开

```bash
Installer/install.sh --multi 2
Installer/launch.sh ~/Applications/Chunqing-WeChat-2.app
```

多开副本会改写 `CFBundleIdentifier` 以获得独立容器。创建后建议先确认登录、视频、朋友圈和辅助进程均正常，再依赖该副本保存数据。管理器中的「删除副本」会先确认，再将副本移到废纸篓；若副本仍在运行，会请它自行退出，不会强制结束。副本移走后会列出只属于它的容器和偏好，默认勾选，确认后才清理。

### 恢复原版

退出增强副本，把 `~/Applications/Chunqing-WeChat.app` 移到废纸篓，原版不受影响。然后打开管理器菜单里的「清理本地残留…」：它只列出已经不用的纯情助手文件，例如诊断日志、其他应用扩展，以及主副本留在微信容器里的纯情助手目录。原版微信的容器、缓存和整份偏好不会删除；与微信共用的偏好默认不勾选，勾上后也只去掉 `Chunqing` 开头的键。勾选的文件移到废纸篓，可以放回。正在使用的副本不会出现在列表里。「清理旧版本备份…」仍然只处理早期覆盖安装留下的完整副本。

## 环境要求

- Apple 芯片（M 系列）Mac
- macOS 12 或更高
- Xcode Command Line Tools（`xcrun clang++`、`codesign`、`ditto`）
- 从 `/Applications/WeChat.app` 或 `/Applications/微信.app` 读取原始微信副本

## 如何构建

```bash
make all
make dist
```

`make all` 生成：

- `build/Chunqing.app`
- `build/Chunqing.dylib`
- `build/chunqing-check`

`make dist` 生成源码归档和 arm64 安装包，并输出 SHA-256 校验文件。

### 从旧名字升级

本项目以前叫 WCRefine。第一次启动新版时，旧设置会自动搬过来，旧的配置文件也还能导入。重新安装时，同一编号的旧副本会移到废纸篓。多开副本内部仍沿用原来的标识（`com.tencent.xinWeChat.WCRefineMulti<N>`），这样登录状态和聊天记录不会丢。

## 安装器说明

安装器只修改用户指定的副本，不会改写 `/Applications/WeChat.app`：

1. 校验微信 bundle、arm64 架构和可用版本配置。
2. 用 `ditto` 复制副本并写入本地 dylib 加载命令。
3. 保留沙盒和所需运行权限，并重签主程序与辅助组件。
4. 对副本做 ad-hoc 签名和完整性校验。
5. 多开时改写 bundle id 和显示名。

视频和朋友圈依赖 `XPlayer`、`WeChatAppEx`、`WeChatHelper` 继承微信沙盒。安装器会核验已登记构建的 `wechat.dylib` 哈希与入口，校验失败时停止安装。

不要只替换 dylib 后手工重签主 App；请使用安装器重新生成副本。

## 常见问题

### 截图权限异常排查

先区分两种不同的「截图权限」：

1. **截图发黑 / AI 或截图工具抓不到微信窗口**：这是微信自身的防截图（`NSWindowSharingNone`），与 macOS 授权无关。保持「通用」页的「允许截图和录屏」开启即可（默认开启），无需改动系统设置。
2. **系统弹窗提示无屏幕录制权限**：这是 macOS 的 TCC 屏幕录制权限。增强版主副本使用本地 ad-hoc 签名且与原版共用 `com.tencent.xinWeChat`，**每次覆盖安装或升级都会重新签名**，TCC 仍绑定旧签名的授权，于是出现「系统设置里已勾选但仍提示无权限」「删掉 App 重新添加才行，升级后又失效」。单靠在系统设置里取消再勾选通常无效。

彻底解决要在**覆盖安装或升级之后**重置该 bundle id 的屏幕录制授权，再重新授权：

```bash
# 主副本
tccutil reset ScreenCapture com.tencent.xinWeChat
# 多开副本：换成对应 bundle id，例如
# tccutil reset ScreenCapture com.tencent.xinWeChat.WCRefineMulti2
```

然后**完全退出微信再重新打开**，首次启动会重新弹出授权请求，在系统设置里勾选即可。`tccutil reset` 会清掉该 App 已有的屏幕录制授权，所以重置后必须重新勾选一次。若重置后弹窗不再出现，到「系统设置 → 隐私与安全性 → 屏幕录制」手动删除对应条目，重启微信后再重新添加。

## 隐私与本地数据

- 本工具不上传聊天内容，不包含分析、遥测或远程配置 SDK。
- 开启原文显示时，撤回正文只在微信进程内存中短暂保留，并按服务器消息 ID 限量缓存。
- 联系人名称缓存、消息屏蔽列表、开关、模板、目标会话和桌宠外观保存在微信副本自己的容器中。主副本与原版共享同一微信数据目录；多开副本使用独立容器。
- 「导出配置」会把 `Chunqing*` 偏好和已学习联系人名称写入用户选择的 plist 文件。
- 退群/复读/朋友圈评论复读模块可能写入 `~/Library/Logs/Chunqing/` 的本地诊断日志；日志不记录消息正文。
- 退出增强副本后，用管理器菜单「清理本地残留…」清理已经不用的日志、扩展和副本容器。删除主副本不会删除原版微信数据。

更完整的边界见 [`PRIVACY.md`](PRIVACY.md)。

## 来源

基于开源项目 [WCRefine](https://github.com/plumblossom26/WCRefine-For-Mac)（MIT）。

## 贡献者

感谢每一位通过提交 PR、反馈 Issue、参与测试或提出建议帮助这个项目变得更好的朋友！

<table><tr><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/107661514?v=4&amp;s=100" alt="plumblossom26" data-type="Image"><p style="text-align:center"><strong>梅花十三</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/commits?author=plumblossom26">维护</a> · <a href="https://github.com/plumblossom26/WCRefine-For-Mac/commits?author=plumblossom26">代码</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/99681378?v=4&amp;s=100" alt="Q8918297" data-type="Image"><p style="text-align:center"><strong>平凡</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/pull/3">代码 / PR</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/16485609?v=4&amp;s=100" alt="MyLullaby" data-type="Image"><p style="text-align:center"><strong>Lullaby</strong></p><p style="text-align:center"><a href="https://github.com/MyLullaby/WCRefine-For-Mac/tree/fix/share-packaging">代码 / PR</a> · <a href="https://github.com/MyLullaby/WCRefine-For-Mac/tree/fix/share-packaging">问题反馈</a></p></td></tr><tr><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/38339412?v=4&amp;s=100" alt="gexiaosen" data-type="Image"><p style="text-align:center"><strong>Eason</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2">问题反馈</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/37982578?v=4&amp;s=100" alt="youngslim" data-type="Image"><p style="text-align:center"><strong>youngslim</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/1">问题反馈</a> · <a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2">测试与复现</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/207887963?v=4&amp;s=100" alt="Mio0o0o0o" data-type="Image"><p style="text-align:center"><strong>Soso</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2">测试与复现</a></p></td></tr></table>

## 许可与边界

项目自有源码以 [`LICENSE`](LICENSE)（MIT）发布。第三方组件和商标边界见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

本项目修改的是用户本机微信副本，可能违反微信服务条款或影响账号安全。请在遵守当地法律和软件许可的前提下使用；作者不对账号限制、数据损坏或服务中断承担责任。
