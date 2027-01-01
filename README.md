# PadRDP — 开源可定制 iPad Pro 蓝牙键盘直通 RDP 客户端

专为 **iPad Pro（外接蓝牙键盘 / 妙控键盘）+ 远端 Windows 11（小狼毫 Rime + 雾凇拼音）** 打造的纯 Swift 6.2 开源 RDP 客户端。

- **底层协议栈**：[`steelbrain/RDPKit`](https://github.com/steelbrain/RDPKit) `0.11.0`（纯 Swift 6.2、`SwiftNIO`、`VideoToolbox` 硬解、`AVSampleBufferDisplayLayer` 零拷贝渲染）
- **输入核心（`PadRDPCore`）**：
  - 主视图**不实现** `UIKeyInput` / `UITextInput`，彻底绕开 iPadOS 本地输入法候选条、自动纠错与官方客户端的 `VK_PACKET` Unicode 绕过问题；
  - 吸收 `mRemote` 验证过的单一事件源仲裁器（`KeyboardEventArbiter`：`UIResponder` `UIKeyboardHIDUsage` 为主 + `GCKeyboard` 物理快照对账 + 客户端长按连发 + 失焦/弹窗全量释放与隔离防卡键）；
  - **左右 `Shift` 独立扫描码（`0x2A` / `0x36`）零缓冲直通**，100% 原生驱动远端 Windows 小狼毫 / 雾凇拼音；
  - 内置可视化改键与悬浮快捷宏（`Option+Tab → Alt+Tab`、`Option+\` → Win+Tab`、`⌘ → Win/Ctrl`、`CapsLock → Esc/Ctrl`、不污染远端剪贴板的直接光标文字注入）。
- **无物理 Mac 友好**：使用 `XcodeGen` (`project.yml`) 管理工程，推上 GitHub 即由 **GitHub Actions (`macos-26`)** 自动跑完单元测试并产出干净无特殊权限的 `PadRDP-unsigned.ipa`。

---

## 1. Windows 11 宿主机一次性前置准备（必做）

如果远端 Windows 11 使用的是**微软在线账户（`MicrosoftAccount`）**且平时只用 PIN / Windows Hello 登录，系统本地默认没有缓存传统 NTLM 密码哈希（所有开源 RDP 协议栈均走标准 NTLM/CredSSP，不走微软私有的 `PKU2U`）。

首次连接前，请在被控 Windows 电脑的本地终端执行一次：

```cmd
runas /u:MicrosoftAccount\你的微软账户邮箱 cmd.exe
```

按提示输入一次**微软账户完整密码**，弹出 `cmd` 窗口即代表本地密码哈希已缓存成功（之后可直接关掉该窗口）。

同时请确认 iPad 系统设置：
- `设置 → 通用 → 键盘 → 实体键盘` → 关闭 **「使用大写锁定键切换语言」**。

---

## 2. GitHub Actions 云端自动打包 `.ipa`

在 Windows 上无需打开 Mac 虚拟机，直接在本目录初始化并推送到你的 GitHub 仓库（**公开仓库的 GitHub Actions 标准 macOS Runner 分钟数免费**）：

```powershell
cd F:\code\iPadPro\ipad-rdp
git init -b main
git add .
git commit -m "feat: 初始化 PadRDP 纯 Swift iPadOS 远程桌面客户端与云端打包流水线"
git remote add origin <你的 GitHub 仓库地址>
git push -u origin main
```

推送后打开 GitHub 仓库的 **Actions → Build Unsigned iPadOS IPA**：
1. 流水线会先自动运行 `PadRDPCore` 单元测试（校验 HID→PS/2 扫描码、小狼毫左右 Shift、失焦隔离防卡键、TOFU 证书拦截）；
2. 编译并打包生成 **`PadRDP-unsigned-ipa`** Artifact，点击即可下载里面的 `PadRDP-unsigned.ipa`（若推送 `v0.1.0` 等标签还会自动发布到 GitHub Releases）。

---

## 3. 用 Windows Sideloadly 签名安装到 iPad Pro

> **提示**：由于 iPad 上常驻 **Tailscale VPN**，不建议用依赖本地 VPN 的 SideStore 自动续签（iOS 同时只能激活一个 VPN 隧道）；推荐直接用 Windows 端 **Sideloadly (USB 连接)**。

1. iPad Pro 用数据线连接 Windows 电脑，打开 **Sideloadly**；
2. 拖入下载好的 `PadRDP-unsigned.ipa`，输入你的 Apple ID 邮箱点击 **Start**；
3. 首次安装后在 iPad 上确认：
   - `设置 → 通用 → VPN 与设备管理` → 信任开发者证书；
   - `设置 → 隐私与安全性 → 开发者模式` → 开启。
4. 打开 **PadRDP**，选择内置的局域网或 Tailscale 配置，填写地址和登录信息后连接：
   - 首次连接会弹出**服务器 TLS 证书 SHA-256 指纹确认**（在发送密码前安全拦截），点「信任此证书并连接」即可进入桌面。

---

### 在 Windows 使用 iPad 麦克风

1. 在主机配置中打开「将 iPad 麦克风重定向到 Windows」，重新连接。这个选项默认关闭，和「远程音频回传」互相独立。
2. 在 iPad 上允许录音。在 Windows 的「设置 → 系统 → 声音 → 输入」选择远程音频，打开录音机或 FlowVoice。远端请求录音后，悬浮栏会显示橙色麦克风。
3. 展开悬浮栏，点麦克风即可静音或恢复。切出前台会停止采集，返回后仅在未静音且远端仍请求录音时恢复。断开会话后不保留临时静音状态。

若曾拒绝授权，可点悬浮栏的「打开设置」允许麦克风，再重新打开 Windows 录音应用。远端须允许音频采集重定向，并提供 8–48 kHz、单声道或双声道的 16 位 PCM。客户端不将音频保存到文件。重签工具须保留 `Info.plist` 的 `NSMicrophoneUsageDescription`，无需特殊 entitlement 或后台录音权限。

### 在 Windows 使用 iPad 摄像头

1. 在主机配置中打开「将 iPad 摄像头重定向到 Windows」，重新连接并允许相机访问。默认关闭，和麦克风、音频回传互相独立。
2. 在 Windows 视频应用中选择名称含 `PadRDP Camera` 的设备。如浏览器列表尚未更新，先在 Windows 相机中单独预览，关闭相机后再重新打开网页。连接默认使用前置镜头。点顶部悬浮栏的摄像头图标展开，可切换镜头或临时关闭摄像头。空闲或关闭时切换只预选镜头。绿色图标表示正在启动或采集。「视频帧已发送」表示已有画面交给 RDP 传输层，Windows 解码结果仍需在预览中确认。
3. 失焦或切到后台时立即停采，保留 Windows 设备，避免反复热插拔。回到前台后，Windows 再次请求视频时才恢复采集；若预览已停止，请在 Windows 重新打开相机。点悬浮栏关闭摄像头会移除设备，切回前台不会自动开启。相机被占用时，先退出占用应用，再点悬浮栏重试。拒绝授权后可点「打开设置」更改权限。

远端需允许视频捕获重定向和应用访问相机。若悬浮栏一直显示「等待 Windows 摄像头通道」，说明客户端尚未收到服务器的通道打开或版本协商响应。重签时须保留 `NSCameraUsageDescription`，无需后台相机权限或特殊 entitlement。客户端不把视频写入文件。

主机配置中的「摄像头编码」默认使用 MJPEG，每帧可独立解码。带宽有限时可选 H.264。部分 Windows 解码器会缓存多帧，导致预览一直加载，如遇此情况请切回 MJPEG 并重新连接。编码选择只影响摄像头，桌面画面编码保持不变。

实现采用 [MS-RDPECAM](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpecam/92af6790-b79c-4813-9c07-7c545bed0242) v2（可协商 v1），复用 RDPKit 的自定义动态通道和分片。Windows 只看到一个彩色视频流，不能远程切换镜头。支持 1280×720 和 640×480，标称 30 fps，实际帧率受远端请求和网络影响。画面按设备方向等比缩放，竖屏两侧留黑。

## 剪贴板、后台和连接提示

每台主机都可以单独配置。旧版保存的剪贴板开关继续有效，已开启的连接使用手动模式。新增配置默认关闭共享。

- **关闭**时不加入 `cliprdr`。悬浮栏的「文字与剪贴板」仍可使用系统粘贴按钮或手动输入，再点「发送到远端光标处」。该动作直接发送 Unicode 按键。
- **手动收发**时，在工具内粘贴或编辑文字后可复制到 Windows。在 Windows 新复制一段文字，点「将 Windows 文字复制到 iPad」只读取这次公布的纯文本。没有可用格式时请在 Windows 重新复制。关闭面板、失焦或等待超过 8 秒都会取消本次接收。
- **前台双向自动同步**时，连接后在 Windows 复制文字会更新 iPad 剪贴板。PadRDP 在前台每秒检查一次本地变化，返回前台也会检查。iPadOS 可能询问粘贴权限。不会主动发送连接前已有的 iPad 文字。若双方同时更新，优先保留新复制的本地内容。请只对可信主机启用，其他应用复制的密码也可能传给远端。

仅同步 Unicode 纯文本。图片、文件、空内容和超限内容不会通过同步清空另一端。启用通道时，[MS-RDPECLIP 初始化流程](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpeclip/3cd7e4d0-bd8e-4069-9974-d2961a20129e)要求发送格式列表。RDPKit 初次发送空列表，Windows 可能在连接或重连时清空原剪贴板。要保护已有内容请保持关闭。

后台默认尽量保留原连接，掉线后手动连接。也可选择进入后台立即断开，或在回前台时尝试重连。应用失焦即释放按键、暂停采集与剪贴板同步。只有进入后台才清除显示表面，回前台恢复缓存画面并请求关键帧。iPadOS 可挂起或终止进程，没有无限保活保证，也不需要特殊后台权限。

选择自动重连时，原连接仍可用就继续使用。已建立的会话在后台或返回前台后 40 秒内报告网络中断或超时，PadRDP 会在前台用原连接配置尝试一次，保留临时静音和关闭摄像头的选择。用户主动断开、收到会话结束原因、认证失败或证书待确认时不会自动重试。应用被系统终止后需手动连接。

连接页显示中文原因和建议。展开「技术详情」可查看阶段、错误码及原始信息。阶段仅表示连接进度。按 [MS-RDPBCGR 的 ErrorInfo 定义](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpbcgr/a21a1bd9-2303-49c1-90ec-3932435c248c)，`0x00000011`（十进制 17）表示远程会话的显示驱动未能完成启动。若重连仍复现，可尝试固定分辨率并检查 Windows 显示驱动和远程桌面事件日志。对外分享技术详情前请遮盖主机和账户信息。

## 4. 目录结构与自定义二次开发指南

**本地构建**（macOS、Xcode 26、Swift 6.2+）：先在仓库根目录执行 `bash Scripts/prepare-rdpkit.sh`，再执行 `swift test --package-path Packages/PadRDPCore` 或 `xcodegen generate`。Actions 的测试和打包任务都会自动执行准备步骤。

脚本还会应用 `Scripts/rdpkit-clipboard.patch`，让手动拉取只请求当前格式列表里的 Unicode 文本，按复制序号丢弃过期响应。重复运行会检查已应用的补丁，遇到冲突时停止。

RDPKit 0.11.0 已支持自定义动态通道，但未声明 `INFO_AUDIOCAPTURE`。准备脚本校验固定提交，在忽略的 `Packages/PadRDPCore/Vendor/RDPKit` 中应用 `Scripts/rdpkit-audio-input.patch`，不改动全局 SwiftPM 缓存。音频补丁仅在注册 `AUDIO_INPUT` 时声明采集能力，并提供通道可写状态。协议实现见 `AudioInputChannel.swift`（[MS-RDPEAI](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpeai/d04ffa42-5a0f-4f80-abb1-cc26f71c9452)）。

想自己加任何新快捷键、宏按钮或手势，直接在 Windows 编辑器改对应 Swift 文件并 `git push` 即可：

```text
ipad-rdp/
├── project.yml                                # XcodeGen 声明式工程配置（无需手改 .xcodeproj）
├── .github/workflows/build-ipa.yml            # GitHub Actions 云端测试 + unsigned.ipa 打包流水线
├── Packages/PadRDPCore/                       # 纯 Swift 核心包（支持跨平台 swift test 单元测试）
│   ├── Sources/PadRDPCore/
│   │   ├── HIDKeyboardScancodeTable.swift     # USB HID (0x07) -> PC Set 1 PS/2 扫描码全量映射表
│   │   ├── KeyRemapConfiguration.swift        # 自定义改键规则与悬浮栏快捷宏（想加新宏直接改这里！）
│   │   ├── KeyboardEventArbiter.swift         # 单一事件源键盘仲裁、失焦隔离与客户端长按连发状态机
│   │   └── ConnectionProfile.swift            # 主机配置、分辨率预设、Keychain 凭证与 TOFU 证书存储
│   └── Tests/PadRDPCoreTests/
│       └── KeyboardArbiterTests.swift         # 键盘与证书核心单元测试
└── App/Sources/                               # iPadOS 应用视图与会话控制层
    ├── PadRDPApp.swift                        # App 入口与前后台 ScenePhase 失焦保护
    ├── RemoteSessionController.swift          # RDPKit LiveSession 生命周期、动态分辨率、安全文字注入
    ├── RemoteDesktopVideoUIView.swift         # AVSampleBufferDisplayLayer 零拷贝桌面画面渲染
    ├── RemoteSessionInputUIView.swift         # 纯 UIResponder 蓝牙键盘捕获 + 鼠标/触控板/双指手势
    └── ContentView.swift                      # 主机启动器、全屏桌面舞台、顶部可折叠悬浮工具胶囊
```
