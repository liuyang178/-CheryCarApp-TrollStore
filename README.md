# 奇瑞车控 · iOS App

基于 [chery-cloud-sdk](https://github.com/q10283245/chery-cloud-sdk) 的 Swift Package 封装的 iOS 客户端。
**非官方**，仅供车主本人用自己账号使用自己的车。


## 蓝牙钥匙（实验功能）

「我的 → 蓝牙钥匙」：本地配置 → 领取钥匙 → 连接车辆（会话即解锁）→ 后台常驻（走近自动解锁）。

- 协议实现源自开源项目[智联车控 zhilian-car-control](https://github.com/q10283245/zhilian-car-control)（MIT 许可证），蓝牙协议组件在 `Packages/CheryBLEKeySDK/`，App 层子系统在 `CheryCarApp/BLEKey/`，各文件头保留来源与许可证说明。
- 只走自研 CoreBluetooth 路径，不含原厂厂商库（IngeekDK 等）。
- 首次授权须先在官方 App 开通数字钥匙；本地配置（VIN、广播名后缀、领料服务地址与互操作参数）需使用者按自己的合法互操作上下文填写，只保存在本机钥匙串，不上传。配置不生成钥匙、不增加车辆权限。
- 领取钥匙材料可能与官方设备绑定有关，原手机钥匙是否受影响未经验证；领取必须由车主手动确认触发。
- 实验性质，不承诺所有年款、平台、车端软件兼容；车门是否解锁以实车反馈为准。

## 目录

```
CheryCarApp/
├── project.yml                       XcodeGen 工程描述（可选，自动生成 .xcodeproj）
├── entitlements.plist                TrollStore 伪签名用 entitlements
├── .github/workflows/build-trollstore.yml   GitHub Actions 免费自动出包
├── build_ipa.sh                      一键归档并导出 IPA（Mac + Apple ID 路线）
├── ExportOptions-development.plist   开发签名导出配置（免费账号可用）
├── ExportOptions-adhoc.plist         Ad Hoc 导出配置（需付费账号）
└── CheryCarApp/
    ├── CheryCarApp.swift        App 入口
    ├── RootView.swift           登录状态切换 + 统一提示
    ├── LoginView.swift          密码 / 短信登录（滑块验证用 SDK 自带组件）
    ├── VehicleView.swift        车况、云端车控、待确认回执
    ├── AppState.swift           业务逻辑
    └── SessionStore.swift       钥匙串持久化（失败自动降级到文件）
```

## 路线选择

| | TrollStore（有巨魔） | Mac + Xcode |
|---|---|---|
| 需要 Mac | **不需要** | 需要 |
| 需要 Apple ID | **不需要** | 需要 |
| 签名过期 | **永不过期** | 7 天（免费）/ 1 年（付费） |
| 设备数量限制 | **无** | 3 台（免费） |
| 出包方式 | GitHub Actions 免费云端构建 | 本机 Xcode |

**有 TrollStore 就走路线 A**，下面其余章节都是 Mac 路线的说明。

---

## 路线 A：TrollStore（推荐，无需 Mac、无需 Apple ID）

TrollStore 会用伪根证书重签 App，所以**完全绕开 Apple 的签名体系**。
构建阶段不需要证书，可以直接用 GitHub Actions 的免费 macOS runner 出包。

### 步骤

**0. 手机上开启开发者模式（iOS 16+ 必做，不做会闪退）**

iOS 16.0 起，非 App Store 安装的 App 都必须开启开发者模式才能运行。
**这是 iOS 16.5 上最常见的"装上了却点不开"原因。**

设置 → 隐私与安全性 → **开发者模式** → 开启 → 按提示重启 → 重启后再打开一次确认。

> 如果设置里**找不到**"开发者模式"这一项：先用爱思助手等工具连接手机，
> 工具箱 → 虚拟定位 → 随便改一个位置并应用 → 开发者模式选项就会出现。
>
> **开发者模式不要关闭**，关掉会导致 TrollStore 及其安装的 App 全部闪退。

**1. 把工程推到你的 GitHub 仓库**

```bash
cd CheryCarApp
git init && git add -A && git commit -m "init"
git remote add origin https://github.com/你的用户名/你的仓库名.git
git push -u origin main
```

> 公开仓库的 GitHub Actions **完全免费且不限时长**；私有仓库免费额度约 193 分钟 macOS/月，
> 一次构建约 3–5 分钟，够用十几次。

**2. 触发构建**

仓库页面 → **Actions** → 左侧选 **Build IPA (TrollStore)** → **Run workflow**。

（推送 `main` 分支也会自动触发。）

**3. 下载 IPA**

构建完成后，在该次运行页面底部 **Artifacts** 里下载 `CheryCarApp-TrollStore`，解压得到 `CheryCarApp-TrollStore.ipa`。

**4. 装进手机**

把 `.ipa` 传到手机（AirDrop / 网盘 / 任意方式）→ 用**文件** App 打开 → 选择用 **TrollStore** 打开 → 点 Install。

也可以在 Mac 上用 `apple-magnifier://install?url=<ipa直链>` 远程安装。

**5. 装完建议做一次持久化**

TrollStore → Settings → **Install Persistence Helper** → 选一个你不用的系统 App（推荐"提示"）。
iOS 重建图标缓存时 TrollStore 装的所有 App 都会失效，持久化助手能把它们刷回来。

### 流程里发生了什么

| 步骤 | 说明 |
|---|---|
| `xcodegen generate` | 由 `project.yml` 生成 `.xcodeproj` |
| `xcodebuild build` | Release 编译，`CODE_SIGNING_ALLOWED=NO` **不签名** |
| `ldid -S entitlements.plist` | 伪签名并写入 entitlements |
| 删 `_CodeSignature` | 去掉 Apple 签名残留，否则 TrollStore 拒绝加载 |
| `zip Payload/` | 打成 `.ipa` |

### 如果 TrollStore 安装失败

| 现象 | 原因与处理 |
|---|---|
| **装上了但点开立刻闪退** | **iOS 16+ 未开启开发者模式**。见上方步骤 0。这是最常见原因 |
| 提示缺少 `application-identifier` | `entitlements.plist` 里字段格式必须为 `TEAMID.bundleid`，已配好；若自行改过请保持该格式 |
| 提示签名无效 / 拒绝加载 | IPA 里混入了 Apple 签名残留。workflow 已删除 `_CodeSignature` 和 `embedded.mobileprovision`，手动构建时别漏 |
| 装上后点开闪退（开发者模式已开） | 可能是系统版本低于部署目标。本工程为 **iOS 15.0**，兼容 TrollStore 支持的全部系统 |
| 登录后每次都要重新登录 | 钥匙串在伪签名环境下不可用（`-34018`），已自动降级为 App 私有容器内的 0600 文件，属正常现象 |
| App 图标突然消失 / 点不开 | iOS 重建了图标缓存。用步骤 5 的持久化助手 → Refresh App Registrations |

### iOS 16.5 专项说明

- **兼容性已确认**：SDK 只要求 iOS 15.0，本工程部署目标也是 iOS 15.0，
  代码里所有 SwiftUI API 最高只到 iOS 15。**iOS 16.5 完全可用，工程无需改动。**
- TrollStore 2 官方支持 iOS 15.0–16.6.1，16.5 在范围内。
- iOS 16.2–16.6.1 走 **KFD 漏洞**（16.0–16.1.2 才是 MDC）。用 Misaka 安装时：
  设置里漏洞方式选 **KFD**；`puaf method` 在 iOS 16.0–16.5 选 `physuppet` / `smith` / `landa` 均可
  （注意：16.5.1–16.6.1 必须选 `landa`）。
- **设备要求**：iOS 15.5–16.6.1 需要 **A12 及以上**（iPhone XS 及更新）。
  iPhone X 及更早机型在这个系统区间装不了 TrollStore 2。

> 若你的设备是 iPhone XS 及更新，方案照常执行。
> TrollStore 本身的安装（用 Misaka 注入"提示"App）不在本工程范围内，
> 请参考 [ios.cfw.guide](https://ios.cfw.guide/installing-trollstore/)。


### 想本地构建（没有 Mac 也能试）

理论上 Linux 无法编译 iOS 二进制（缺 Apple SDK 与 SwiftUI/UIKit），
所以 **IPA 只能由 GitHub Actions 的 macOS runner 或一台真 Mac 产出**。

---

## 路线 B：Mac + Xcode + Apple ID

### 环境要求

| 项 | 要求 |
|---|---|
| Mac | macOS 13+，Apple Silicon 或 Intel |
| Xcode | 15.0 或更新 |
| iPhone | iOS 15.0 或更新 |
| Apple ID | 免费账号即可（签名有效期 7 天）；付费开发者账号 1 年 |

## 方式一：用 XcodeGen 自动生成工程（推荐）

只需一条命令，不用手动拖文件。

```bash
# 1. 安装 XcodeGen（只需一次）
brew install xcodegen

# 2. 进入本目录生成工程
cd CheryCarApp
xcodegen generate

# 3. 打开工程
open CheryCarApp.xcodeproj
```

## 方式二：手动在 Xcode 里建工程

1. Xcode → **File → New → Project** → iOS → **App**
2. 填写：
   - Product Name：`CheryCarApp`
   - Interface：**SwiftUI**
   - Language：**Swift**
   - Minimum Deployments：**iOS 15.0**
3. 创建后，**删除** Xcode 自动生成的 `ContentView.swift` 和 `CheryCarAppApp.swift`（本目录已提供同名入口文件）
4. 把本目录 `CheryCarApp/` 下的 **5 个 `.swift` 文件**拖进 Xcode 左侧项目导航器
   - 勾选 **Copy items if needed**
   - 勾选 Target：**CheryCarApp**
5. 添加 SDK：**File → Add Package Dependencies…**
   - 搜索框粘贴：`https://github.com/q10283245/chery-cloud-sdk`
   - Dependency Rule 选 **Exact Version**，填 `0.15.2`（不要用 main 分支）
   - 点 Add Package → 勾选 **CheryVehicleSDK** → Add Package
6. 确认 Target 的 **Build Settings → Swift Language Version** 为 Swift 5 或更新

## 签名与安装到手机

1. 用数据线连接 iPhone，手机上点"信任此电脑"
2. Xcode 菜单 **Xcode → Settings → Accounts** → 左下角 `+` → **Apple ID** → 登录你自己的 Apple ID
3. 左侧选中项目 → Target **CheryCarApp** → **Signing & Capabilities**
   - 勾选 **Automatically manage signing**
   - Team：选你的 Apple ID（形如"你的名字 (Personal Team)"）
   - Bundle Identifier：如果提示被占用，改成独一无二的，例如 `local.chery.carapp.你的名字缩写`
4. 顶部设备选择器选你的 iPhone
5. 按 **⌘R** 运行
6. 首次运行手机会提示"不受信任的开发者"：
   **设置 → 通用 → VPN与设备管理 → 开发者App → 信任**

> **免费账号的限制**：App 7 天后签名过期，图标点开会闪退。重新连 Mac 按一次 ⌘R 即可续期。
> 想省事可以买 Apple Developer Program（¥688/年），签名一年有效，最多 3 台设备。

## 导出 IPA

其实**只装到自己手机不需要 IPA**——按 ⌘R 直接装更省事。
需要独立 IPA 文件时（比如用 Apple Configurator 装、或者备份存档）才走这条路。

### 方式 A：一键脚本

```bash
cd CheryCarApp
xcodegen generate          # 若已生成可跳过

# 1. 先在 Xcode 里打开工程，Signing & Capabilities → Team 记下 Team ID（形如 A1B2C3D4E5）
# 2. 把它填进 ExportOptions-development.plist 的 teamID 字段
# 3. 执行
./build_ipa.sh             # development 签名，免费 Apple ID 可用
# 或
./build_ipa.sh adhoc       # Ad Hoc 签名，需要付费开发者账号
```

产物在 `build/ipa-<模式>/CheryCarApp.ipa`。

### 方式 B：Xcode 图形界面

1. 顶部设备选择器改成 **Any iOS Device (arm64)**
   > 如果停在模拟器上，**Product → Archive 会是灰色**。这是最常见的卡点。
2. **Product → Archive**，等编译完自动弹出 Organizer
3. 选中归档 → **Distribute App** → 选 **Debugging**（Xcode 15+ 的叫法，旧版叫 Development）
   > 不要选 App Store Connect / TestFlight / Enterprise，免费账号没有这些权限
4. 一路 Next → **Export** → 选保存位置

### 各签名方式的能力对比

| 方式 | 证书 | 能否装到手机 | 账号要求 | 有效期 |
|---|---|---|---|---|
| 直接 ⌘R | 开发证书 | 可以，仅限已注册 UDID 的设备 | 免费即可 | 7 天 |
| Development IPA | 开发证书 | 可以，仅限已注册 UDID 的设备 | 免费即可 | 7 天 |
| Ad Hoc IPA | 发布证书 | 可以，仅限已注册 UDID 的设备 | 付费 ¥688/年 | 1 年 |
| App Store | 发布证书 | 需经 TestFlight 或商店 | 付费，且需审核 | — |

**关键限制**：免费 Apple ID 最多注册 **3 台设备**（每台最多 3 个 App），App ID 最多 10 个，7 天后全部过期需重新签名。
付费账号每年每类设备可注册 100 台。

### 装 IPA 到手机

- **Xcode**：Window → Devices and Simulators → 选中你的 iPhone → 把 `.ipa` 拖进 "Installed Apps"
- **Apple Configurator 2**：连接手机 → 选中设备 → 添加 → 应用 → 选择 ipa

手机需开启**开发者模式**：设置 → 隐私与安全性 → 开发者模式 → 开启 → 重启。

## 使用

1. 启动后进入登录页，可选**密码登录**或**短信登录**
   - 短信登录流程：填手机号 → 点"获取验证码" → 完成滑块验证 → 收到短信 → 输入验证码 → 登录
   - 滑块验证是 SDK 自带的 WKWebView 组件，在 App 内完成，不会把手机号送到第三方
2. 登录后自动读取车辆列表
   - 只有一辆车时自动选中；多车需要手动选择（SDK 强制要求明确指定 VIN）
3. 车况区显示门锁、发动机、空调、油量、续航、里程、动力电池
4. 车控区每个按钮都需**二次确认**才会发送
   - 标注"未实车验证"的功能，SDK 本身也没有做过实车测试，请谨慎使用
5. 结果不确定的命令会进入"待确认命令"列表，可随时用原 seq 查询回执

## 实现上的几个关键点

**不自动重发车控。** 提交失败或网络异常时，SDK 返回 `.uncertain(ticket)`。
App 会把票据存入 Keychain 并提示先确认车辆实际状态，**不会**自动重发——重复发锁车/启动指令可能造成意外后果。

**票据在发出前落盘。** `CheryClient` 初始化时传入的 `beforeSubmit` 回调会在控制请求发出**之前**把票据写入 Keychain。
如果写入失败会直接抛错并阻止发送：宁可不发车控，也不发一个无法追溯的命令。

**会话只存本机，不参与同步。** 首选 iOS 钥匙串，使用 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，
不写入 iCloud 钥匙串、不随备份迁移到其他设备。密码和验证码从不落盘。
在 TrollStore 伪签名环境下钥匙串可能返回 `-34018`（缺 entitlement），
此时自动降级为 App 私有容器内 `0600` 权限的文件——**这一点很重要**：
`upsertTicket` 若抛错会直接阻止所有车控发送，不降级等于车控功能全废。

**AirState 枚举方向。** 奇瑞协议的 `airState` 是 **0=开、1=关**，与其他协议相反，
代码里已按此处理并加了注释，别"顺手纠正"。

## 已验证与未验证

**已在 Linux 上验证（Swift 5.10 工具链）：**
- 全部 6 个源文件语法解析通过
- `AppState.swift` + `SessionStore.swift` 用 SDK 真实类型定义做了完整类型检查，**零错误**
  （验证了 login / sendSMSCode / loginSMS / vehicles / state / lock / unlock / startEngine /
  stopEngine / controlWindows / controls.air / waitForCommand / commandResult /
  exportSession / importSession 等全部调用签名）
- 兼容性排查：已清除全部 iOS 16/17 专属 API（`NavigationStack`、`LabeledContent`、
  双参数 `onChange`、`topBar*` 工具栏位置），部署目标降到 **iOS 15.0**，
  兼容 TrollStore 支持的 iOS 15.0–16.6.1
- `project.yml` / workflow YAML / `entitlements.plist` 均已解析校验通过

**未能验证（Linux 上没有 UIKit/SwiftUI 与 iOS SDK）：**
- 三个 View 文件只做了语法检查，SwiftUI 的类型检查需要在 Mac 的 Xcode 里完成
- 如有编译错误，通常是 SwiftUI API 的小差异，按 Xcode 报错提示微调即可
- **IPA 本身无法在 Linux 生成**——缺 Apple SDK 与签名工具链，必须靠 GitHub Actions 的
  macOS runner 或真 Mac

**完全未验证：**
- 真车互通。SDK 官方文档明确写了 iOS 原生库"真车互通尚未验证"，本 App 更是没有任何实车测试
- 车况字段名来自 SDK 文档，实际车型返回的字段可能不同；未知字段会显示"—"
- TrollStore 安装流程未在真机上跑过。entitlements 与伪签名参数按社区通行做法配置，
  若安装失败请对照上方排查表

## 合规提醒

- 本 App 使用逆向得到的奇瑞云端协议和客户端固定参数，与奇瑞官方无任何隶属关系
- 仅可用于本人拥有或已获合法授权的账号与车辆
- 不能上架 App Store：非官方协议 + 硬编码客户端密钥，审核无法通过
- 请勿用于商业服务或对外分发

## 自愿赞赏

如果这个项目对你有帮助，你也愿意的话，可以自愿赞赏，支持后续的协议适配和测试维护。

**赞赏完全自愿，不解锁任何功能，不代表购买服务，也不代表任何车型兼容承诺。** 不赞赏也完全不影响使用，全部功能照常开放。

<p>
  <img src="docs/donate-alipay.jpg" alt="支付宝赞赏码" width="260">
  <img src="docs/donate-wechat.jpg" alt="微信赞赏码" width="260">
</p>

## 许可证

本示例代码可自由使用。SDK 部分遵循其自身的 [MIT 许可](https://github.com/q10283245/chery-cloud-sdk/blob/main/LICENSE)，
该许可不授予奇瑞接口、数据或商标的任何权利。
