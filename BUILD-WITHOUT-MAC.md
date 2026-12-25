# 没有 Mac，也能出 IPA：GitHub Actions → unsigned IPA → Windows Sideloadly 安装

适用于本目录的 iPadOS 17.7 原生 SwiftUI 客户端 **NativeRemote（原生遥控）**。

> **一句话流程**：把 `ipad-native/` 里的内容传到一个 GitHub 仓库 → GitHub 的 `macos-latest` runner 用 XcodeGen + `xcodebuild` 编译、**不签名**、打成 `unsigned.ipa` 并上传为 Artifact → 在 Windows 浏览器下载 → 用 **Sideloadly** 填入**你自己的免费 Apple ID** 在本地签名并安装到 iPad。
>
> **关键认识**
> - 不需要 Mac、不需要付费 Apple Developer 账号（$99/年）、不需要证书/描述文件/UDID 登记，也**不需要**把 Apple ID 或任何 token 交给 CI。
> - CI 产出的 IPA 是 **unsigned（完全没签名）**，不能直接点开安装；最后一步的「签名」由 Windows 上的 Sideloadly 用你的免费 Apple ID 完成。
> - 免费 Apple ID 签出来的 App **7 天过期**，到期前要用同一个 Apple ID 重新签一次。
> - 这份文档和 workflow 不会替你注册账号、登录或上传；GitHub / Apple ID 登录、上传和点击都在你本机浏览器 / Sideloadly 里完成。
>
> **验证状态（如实说明）**：workflow 已按本目录 `project.yml` 的 scheme/target（`NativeRemote`）核对，并通过了 YAML/脚本静态检查；但本机是 Windows，**尚未在 GitHub Actions 的真实 macOS runner 上跑过**。第一次运行请以 Actions 日志为准。

---

## 0. 先看：最低需要你提供什么

| 东西 | 必须？ | 说明 |
|---|---|---|
| **GitHub 账号**（免费） | 必须 | 只用浏览器登录：建仓库、上传源码、看 Actions、下载 Artifact。账号密码不用告诉任何人。 |
| 仓库名 + 公开/私有 | 必须 | 建议 **私有**；如果在意免费额度或不想绑卡，可以 **公开**（只能公开源码，绝不能放密钥）。 |
| **免费 Apple ID**（能登录 App Store 即可） | 必须（最后一步） | Apple ID 邮箱、密码、**双重认证 6 位验证码**只在 **Sideloadly 的窗口里自己填**。不要写进 repo、Issue、聊天或 workflow。不用付费开发者账号。 |
| Windows 电脑管理员权限 | 必须（最后一步） | 安装 Sideloadly / iTunes 的 Apple 驱动。 |
| iPad + 数据线 | 必须 | 你的 iPad（iPadOS 17.7）；USB 直连，解锁并「信任此电脑」。 |
| Wi-Fi（同一局域网） | 可选 | 只有用 AltStore 自动续签 / Sideloadly Wi-Fi 安装才需要；USB 安装不需要。 |
| GitHub PAT（personal access token） | 可选 | **只有用 git 命令行 push 才可能用到**。用浏览器上传、或用 Git Credential Manager 浏览器登录，就不需要。 |
| PortableGit | 可选 | 本机目前没有 git；想用命令行 push 时才下载。纯浏览器上传不需要。 |

**不需要 / 不要提供**：付费 Apple Developer 会员、Mac、证书 `.p12`、描述文件 `.mobileprovision`、Apple ID 密码、GitHub 密码、GitHub token 给 CI 或给任何「代签」网站。workflow 里没有任何 `secrets`。

> 免费 Apple ID 的代价：**7 天**有效期、**同时最多 3 个**侧载 App、每 7 天最多 **10 个新 App ID**，且不能使用推送通知/iCloud/App Groups 等需要付费账号的能力。详见 [§7](#7-免费-apple-id-的限制与续签)。

---

## 1. 文件与目录长什么样

GitHub 只认**仓库根目录**的 `.github/workflows/`。所以仓库根 = `ipad-native` 这一层的内容：

```
<你的仓库根>/                       ← 等价于本机 G:\DSH工作区\手机操控电脑\ipad-native\
├── .github/
│   └── workflows/
│       └── build-ipa.yml           ← 本目录的 CI 配置（必须在仓库根，不是嵌套的 ipad-native/.github）
├── project.yml                     ← XcodeGen 工程描述（唯一真源：target/scheme=NativeRemote）
├── NativeRemote/                   ← SwiftUI 源码（NativeRemoteApp.swift、Models/ Networking/ Video/ Session/ Views/、Resources/Info.plist）
├── BUILD-WITHOUT-MAC.md            ← 本文档
├── README.md                       ← Swift 客户端说明（native-swift 编写）
├── PROTOCOL.md                     ← 电脑端线协议核对（native-protocol 编写）
└── .gitignore                      ← 忽略 build/ dist/ *.ipa 等构建产物
```

- `.github/workflows/build-ipa.yml`（本次新写的 CI 配置）与 `project.yml`（XcodeGen 工程真源）是两份关键文件。
- **不要**把 `G:\DSH工作区\手机操控电脑` 整个推成 repo：里面有 `手机文件` 截图、`_probe`、日志、`bin`、`lib` 等，体积大，也可能含本地 token / IP / 截图。只上传 `ipad-native` 这一层。
- 也不要把 CI 变成「把整个工作区公开」——Actions 本身只 checkout 这个仓库。

---

## 2. 建 GitHub 仓库

1. 浏览器登录 <https://github.com>（没有就免费注册一个）。
2. 右上角 **+ → New repository**。
3. 填写：
   - **Repository name**：例如 `ipad-native-remote`（任意，不要用中文/空格更省心）。
   - **Visibility**：`Private`（推荐，源码不公开）或 `Public`。
   - **不要**勾「Add a README file」「Add .gitignore」「Choose a license」（保持空仓库，第一次 push 更简单；已经勾了也没关系，见 §3 备注）。
4. 点 **Create repository**。页面会出现 Quick setup 的 HTTPS 地址：`https://github.com/<账号>/<仓库名>.git`。

**需要你提供**：GitHub 登录状态、仓库名、可见性。**不需要**告诉我密码。

---

## 3. 把 `ipad-native` 传到 GitHub（三种方式，任选其一）

> 先确认 `ipad-native/` 目录里有 `.github/workflows/build-ipa.yml`、`project.yml`、`NativeRemote/`，并且没有别的大文件。

### 方式 A（最省事，无需 git、无需 token）：浏览器上传

1. 打开刚建的仓库页面 → **Add file → Upload files**。
2. 把 `ipad-native` 文件夹里的这些东西拖进去：`NativeRemote` 文件夹、`project.yml`、`BUILD-WITHOUT-MAC.md`、`README.md`、`PROTOCOL.md`、`.gitignore`。**注意是 `ipad-native` 里面的内容，不是把 `ipad-native` 文件夹本身拖进去**（否则多一层 `ipad-native/`，`project.yml` 和 `.github` 就不在仓库根了）。`.gitignore` 也以点开头，若网页上传漏了它不影响构建，可以在 GitHub 页面新建文件粘贴其内容。
3. Windows 资源管理器/浏览器上传有时会漏掉点开头的 `.github` 文件夹。请用下面任一办法确保它进仓库：
   - 在仓库页 **Add file → Create new file**，文件名填 `.github/workflows/build-ipa.yml`（GitHub 会自动建目录），把本机 `.github/workflows/build-ipa.yml` 全文粘贴进去 → Commit；**或**
   - 先安装 PortableGit，用方式 B 推送（更稳）；**或** 用 GitHub Desktop 添加本地目录并 Publish。
4. 上传/提交完成后，仓库首页应能看到 `.github/workflows/build-ipa.yml`。点进去核对文件名和内容没被改坏。
5. 页面底部 Commit changes，提交到 `main` 分支（上传即产生一次 commit，会自动触发 Actions）。

> 限制：GitHub 网页上传单次约 ≤100 个文件、单个文件 ≤25 MB。本项目源码远小于这个量。

### 方式 B（命令行，推荐给愿意装工具的人）：PortableGit + push

本机目前没有 git，可先下载 **PortableGit**：

1. 打开 <https://git-scm.com/download/win> → 下载 **64-bit Git for Windows Portable**（`PortableGit-*-64-bit.7z.exe`，自解压包）。
2. 双击解压到一个纯英文目录，例如 `G:\tools\PortableGit\`。
3. 用它自带的命令行：`G:\tools\PortableGit\git-bash.exe`（或 `git-cmd.exe`）。在 Git Bash 里：
   ```bash
   cd "/g/DSH工作区/手机操控电脑/ipad-native"
   git --version
   ```
4. 初始化并推送（把 `<账号>`、`<仓库名>` 换成你的）：
   ```bash
   git init
   git add -A
   git commit -m "Initial commit: NativeRemote iPad client"
   git branch -M main
   git remote add origin https://github.com/<账号>/<仓库名>.git
   git push -u origin main
   ```
   首次 commit 若提示身份未知，按提示先执行：
   ```bash
   git config user.name "你的名字"
   git config user.email "你的邮箱"
   ```
5. **认证**：GitHub 早就不允许用账号密码 push。
   - 若弹出浏览器登录（Git Credential Manager），登录你自己的 GitHub 账号授权即可；或
   - 在 GitHub → Settings → Developer settings → **Personal access tokens** 建一个 **fine-grained token**，只授权这个仓库，权限给 **Contents: Read and write**（classic token 则勾 `repo`）。在 `git push` 提示 `Password` 时**粘贴 token**（不是账号密码）。token 保存在本机凭据管理器里，**不要**写进任何文件、命令历史截图或 issue。
6. 如果建仓库时勾了 README 导致 `push` 被拒绝（non-fast-forward）：
   ```bash
   git pull --rebase origin main
   git push -u origin main
   ```

> GitHub 国内访问/大文件可能慢。本项目只有几百 KB 文本，通常没问题；实在推不上，用网页上传（方式 A）或 GitHub Desktop。

### 方式 C：GitHub Desktop（图形界面）

安装 GitHub Desktop → File → Add local repository → 选 `G:\DSH工作区\手机操控电脑\ipad-native` → 若提示不是 git 仓库则 Create a repository → Commit → Publish repository，取消勾「Keep this code private」即公开，或保持私有。之后 push 也会触发 Actions。

**需要你提供**：浏览器 GitHub 登录；方式 B/C 还需要你电脑上装工具、首次授权登录。token 自己创建自己用，不用发给别人。

---

## 4. 触发 GitHub Actions、下载 unsigned IPA

### 4.1 触发

上传/推送后，`.github/workflows/build-ipa.yml` 会在以下情况自动运行：

- **push 到 `main`**：每次推源码都会重新构建；
- **push tag `v*`**（例如 `v1.0.0`）：构建并在成功后**额外**发一个 GitHub Release，把 `unsigned.ipa` 挂成可直接下载的 Release asset；
- **手动运行**：仓库页 → **Actions** → 左侧 **Build unsigned IPA (NativeRemote)** → 右侧 **Run workflow** → 选 `main` 分支 → 绿色 **Run workflow**。
  - 表单里可改 `scheme` / `configuration`，`xcode_version` 不填即用 runner 默认的 Xcode；一般**全部留空/默认即可**。

> 若 Actions 页面没看到这个 workflow：先确认 `.github/workflows/build-ipa.yml` 确实在**仓库根**（不是 `ipad-native/.github/...`）；再看仓库 Settings → Actions → General 是否允许 Actions（个人仓库默认允许）。空仓库只有 README 时不会构建，需要真的把 `ipad-native` 源码推上去。

一次运行会依次做：

1. `actions/checkout@v4` 检出仓库源码。
2. 打印 `sw_vers`、`xcodebuild -version`、`swift --version` 等（方便排错）。
3. 若 `project.yml` 存在且 runner 没有 XcodeGen，就 `brew install xcodegen`，然后 `xcodegen generate --spec project.yml`，生成 `NativeRemote.xcodeproj`。工程以 `project.yml` 为准：**不要手改生成的 `.xcodeproj`**；即使把它提交进仓库，CI 也会按 `project.yml` 重新生成覆盖。
4. 用 `xcodebuild` 编译 **Release / generic iOS device**：
   ```bash
   xcodebuild -project NativeRemote.xcodeproj -scheme NativeRemote \
     -configuration Release -destination 'generic/platform=iOS' \
     -derivedDataPath "$RUNNER_TEMP/NativeRemote-derived" \
     CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
     CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= build
   ```
5. 找到 `NativeRemote.app`，清理 `_CodeSignature` / `embedded.mobileprovision`，放到 `Payload/NativeRemote.app`，从这一层 `zip -qry` 成 `dist/unsigned.ipa`；同时生成 `dist/unsigned.ipa.sha256`。
6. 校验 IPA 结构、`Info.plist`（bundle id `com.dsh.phonecontrol.native`、deployment target 17.0）、二进制是 **arm64** Mach-O。
7. `actions/upload-artifact@v4` 上传 **`NativeRemote-unsigned-ipa-<运行编号>`**（保留了 14 天），失败时额外上传 `build-log-<运行编号>-<attempt>`。

若构建成功，运行页面会是绿色 ✅；耗时通常 2–6 分钟（含 brew 安装 XcodeGen）。

### 4.2 下载 Artifact

1. 进仓库 → **Actions** → 点最新一次成功的 **Build unsigned IPA (NativeRemote)** 运行。
2. 拉到页面底部 **Artifacts** 区 → 点 **`NativeRemote-unsigned-ipa-<运行编号>`** → 浏览器下载一个 `.zip`。
3. 解压这个 zip → 里面是 **`unsigned.ipa`** 和 **`unsigned.ipa.sha256`**（用 7-Zip 或 Windows 11 自带的「全部解压缩」都行）。
   - 注意：**下载下来的是 zip，解出来才是 IPA**；Artifact 本身不是 IPA。
   - 不要再次解压 `.ipa`——Sideloadly 要的就是这个 `.ipa` 文件。
4. **必须登录 GitHub 才能下载 Artifact，即使仓库是公开的也一样**（Artifact 下载接口要登录）。Artifacts 会在 14 天后过期（workflow 里 `retention-days: 14`），过期后重新跑一次 workflow 即可。
5. （可选，匿名下载）打 tag 构建成功后，GitHub 仓库右侧 **Releases** 里会有 `NativeRemote v1.0.0 (unsigned IPA)`，直接下载 `unsigned.ipa` 不需要登录（公开仓库的情况）。
   ```bash
   git tag v1.0.0
   git push origin v1.0.0
   ```

### 4.3 构建失败时看哪里

打开运行 → 点失败的 job → 展开 **Generate Xcode project and build unsigned .app** 步骤看末尾报错；常见：

| 日志 | 原因 / 处理 |
|---|---|
| `scheme "..." not found` / xcodebuild 列出别的 scheme | 工程实际 scheme 不是 `NativeRemote`。看 `xcodebuild -list` 输出，把 workflow 顶部 `env.SCHEME_NAME` 的默认值改成真实 scheme（`project.yml` 里的 `schemes` 也同步改）。 |
| `No project.yml, .xcodeproj or .xcworkspace found` | 仓库根没有 `project.yml`：多半是把整个 `ipad-native` 文件夹嵌套上传了。把内容移到仓库根，或保留 `ipad-native/` 目录（workflow 会自动进入该子目录）。 |
| 找不到 `xcodegen` / `brew install xcodegen` 失败 | runner 网络偶发问题，重新 run 一次；或把 `project.yml` 生成的 `.xcodeproj` 一起提交。 |
| Swift 6 并发 / SDK 错误 | 工程用 Swift 5 模式（`SWIFT_VERSION: "5.0"`、`SWIFT_STRICT_CONCURRENCY: minimal`）。若 runner 默认 Xcode 太新导致别的错：手动运行 workflow 时在 `xcode_version` 填 runner 上有的版本（看日志里 `Installed Xcode apps`），或把 `runs-on: macos-latest` 临时改成 `macos-15`（Xcode 16.x）。 |
| Artifacts 里没有 `unsigned.ipa` / 上传步骤失败 | 构建失败或未成功上传；看失败日志和 `build-log-*` artifact。 |
| 免费额度/账单提示 | 见 [§9](#9-关于-github-actions-的额度) 与 [§7](#7-免费-apple-id-的限制与续签)。 |

**需要你提供**：点 Run workflow、下载、看日志都用你自己的 GitHub 登录。构建过程不需要 Apple 账号。

---

## 5. 在 Windows 上用 Sideloadly 签名 + 安装

> 这是**真正需要 Apple ID** 的一步，全程在本机 Sideloadly 里完成；Apple ID 密码/验证码**不要**写进任何文件或发到聊天里（包括不要发给我）。
> 参考：Sideloadly 官方安装说明与 FAQ（<https://github.com/SideloadlyiOS/Sideloadly-Download>、<https://sideloadly.io>）。
> 注意：Sideloadly 官方 README 写的支持范围是「iOS 7 up to iOS 17.1+」；你的 iPadOS 17.7 通常也能工作。如果 Sideloadly 在 iPadOS 17.7 上装不上/报不兼容，先更新 Sideloadly 到最新版，再改用 §5.4 的 AltStore/AltServer 或去 Sideloadly 的 GitHub Issues 查 17.7 的已知问题。

### 5.1 装好 Windows 前置

1. **Apple 官网版 iTunes 和 iCloud**（不是 Microsoft Store 版）。Sideloadly 依赖它们安装的 Apple Mobile Device 驱动。
   - 若装过 Microsoft Store 版：Settings → Apps → Installed apps 里卸载 Microsoft Store 的 iTunes / iCloud → 重启电脑。
   - 从 Apple 官网下载安装：
     - iTunes 64-bit：<https://www.apple.com/itunes/download/win64>
     - iCloud（Apple 官网独立安装包）：<https://updates.cdn-apple.com/2020/windows/001-39935-20200911-1A70AA56-F448-11EA-8CC0-99D41950005E/iCloudSetup.exe>
   - 装完重启一次电脑。
2. 下载并安装 **Sideloadly（Windows 64-bit）**：<https://sideloadly.io/SideloadlySetup64.exe>（官网 <https://sideloadly.io>）。
3. Windows 10/11，最好有管理员权限；杀毒软件若误报可暂时允许（Sideloadly 是社区常用工具，但它会接触你的 Apple ID，请只从官网下载）。

### 5.2 连接 iPad

1. 解锁 iPad，用**数据线直连**电脑（不用 hub/扩展坞；Lightning 线要支持数据传输）。
2. iPad 弹「要信任此电脑吗？」→ 点 **信任** → 输入 iPad 密码。
3. 打开 Sideloadly，确认顶部设备下拉里能看到你的 iPad（显示名字/iOS 版本）。看不到：换线/换口、解锁并重新插、重启电脑、确认 iTunes 能识别。

### 5.3 签名安装

1. 把 4.2 解压得到的 **`unsigned.ipa`** 拖进 Sideloadly 的 **IPA** 框。
2. 设备选你的 iPad。
3. **Apple account** 填你的免费 Apple ID 邮箱。
4. 点 **Start**（开始）。按弹窗提示输入：
   - Apple ID 密码（免费账号按官方 FAQ 是填**普通密码**；「App 专用密码」对免费账号不一定可用）；
   - 若开了双重认证，输入发送到受信任设备的 **6 位验证码**（Sideloadly 支持 2FA 弹窗）。
5. 等待日志跑完（通常 1–3 分钟），看到成功 / `Done` / App 出现在主屏幕。期间 **保持 iPad 解锁、线不要拔**。
6. 若提示 **「Untrusted Developer」/ App 打不开 / 无法验证**：
   - iPad：**设置 → 通用 → VPN 与设备管理**（不同小版本可能叫「设备管理」）→ 在「开发者 App」里点你的 Apple ID → **信任** → 再信任一次。
   - 这是免费个人开发签名，属正常步骤。
7. 首次安装/首次用个人开发签名时，**必须开开发者模式**，见 §6。如果安装过程中 iPad 提示开发者模式未开，先按 §6 开启并重启，再重新在 Sideloadly 里点 Start。

**需要你提供**：Apple ID 邮箱 + 密码 + 2FA 验证码（只填在 Sideloadly），iPad 密码（信任/开发者模式确认）。**不要**把这些发给我、写进文件或提交。

### 5.4 备选：AltStore / AltServer

只在你愿意折腾、或想让 iPad 自己续签时用。**免费账号下 AltStore 自己占一个 App 名额**（3 个里去了 1 个），并且首次安装需要 Windows 上的 AltServer。

1. 同样准备好 Apple 官网版 iTunes + iCloud；Windows 与 iPad 连**同一个 Wi-Fi**。
2. 从 <https://altstore.io> 下载 **AltServer for Windows** 并安装；在任务栏托盘图标里选 **Install AltStore → 你的 iPad**，输入 Apple ID 登录/2FA。首次安装也会用到 USB（让 iPad 信任电脑）。
3. iPad 上会出现 AltStore；首次启动前同样需要 **信任开发者** 和 **开启开发者模式**（§6）。
4. 把 `unsigned.ipa` 传到 iPad 的「文件」App（如 iCloud Drive / 文件 App 共享），在 AltStore 里 **My Apps → +** 选这个 IPA 安装；AltStore 会用登录的 Apple ID 在本地重签。
5. 续签：保持电脑上的 AltServer 运行、和 iPad 同一 Wi-Fi，在 iPad 的 AltStore 里点 **Refresh**（免费账号 7 天过期前；AltStore 的后台自动刷新不保证每次都能跑，手动刷新最稳）。AltServer 不在线/不在同一网络时无法刷新。
6. 官方指引：<https://faq.altstore.io>（AltStore FAQ / How to install AltStore (Windows)）。

> 只是想尽快装上试一次：**优先 Sideloadly**（USB、一个窗口完成），AltStore 作为续签/备选。

---

## 6. 开启 iPadOS 17 的开发者模式（Developer Mode）

iPadOS 16 及以上，免费个人签名安装的 App 要运行必须打开开发者模式。**只需要开一次**。

官方步骤（Apple Developer — *Enabling Developer Mode on a device*）：

1. iPad：**设置 → 隐私与安全性**（Privacy & Security）。
2. 滑到下方「安全性」区，找到 **开发者模式**（Developer Mode），把开关**打开**。
3. 弹出警告「开发者模式会降低设备安全性」→ 点 **重启**（Restart）。
4. 重启后**解锁 iPad**，会再弹一次确认 → 点 **打开**（Turn On）→ 输入 iPad 密码确认。
5. 回到主屏幕，打开侧载的 App。若安装时开发者模式还没开，重新用 Sideloadly 点一次 Start 即可。

**如果「设置 → 隐私与安全性」里根本看不到「开发者模式」开关**：

- 它默认是隐藏的，通常是 iPad 还没有「开发者签名的 App / 开发者描述文件」或没被开发工具连接过。Windows 上没有 Xcode，所以：
  1. **先真正尝试一次 sideload**：用 Sideloadly 对 iPad 点 Start，即使它中途报「需要开发者模式」也先跑一遍；保持 iPad 解锁、连着电脑；过 10–30 秒再回设置里看。许多人是装/尝试安装后开关才出现。
  2. 或者用 **AltServer** 尝试安装 AltStore（同样会触发开发签名/描述文件），之后再看设置。
  3. 确认 iPad 已完成初始设置（设了锁屏密码、已登录 iCloud 等；Apple 论坛有案例：跳过某些首次设置步骤时开关不显示）。重启 iPad 再试。
  4. 换一根线/换 USB 口，重新「信任此电脑」，重开 Sideloadly。
  5. 最后手段：借用一台 Mac，**只**用它的 Xcode 打开一次 `Window → Devices and Simulators` 让 iPad 被识别（不需要在 Mac 上编译）；回到 iPad 设置，开发者模式开关就会出现，后续仍可在 Windows 用 Sideloadly。
- 开启后 iPad 会重启一次，这是正常的；重启后确认开关是开的状态。
- 部分引导会要求关闭「查找我的 iPad」之类，官方流程并不强制；如遇到签名报错再按错误信息排查。

---

## 7. 免费 Apple ID 的限制与续签

| 项目 | 免费 Apple ID（Sideloadly 个人签名） | 付费开发者账号（$99/年） |
|---|---|---|
| 有效期 | **7 天**（从签名/描述文件生成算起） | 1 年（需正确处理证书/描述文件） |
| 同时能装的侧载 App | **最多 3 个**（AltStore 自己也算一个） | 100 台设备等，见 Apple |
| 7 天内可新建 App ID | **最多 10 个** | 更多 |
| 推送/iCloud/App Groups 等能力 | 不可用 | 可用 |
| 分发 | 只给自己签名的设备用，不能分享给别的 iPad | TestFlight / Ad Hoc 等 |

来源：Sideloadly FAQ（7 天、3 个 App、10 个 App ID/7 天）；AltStore FAQ 同。

**怎么续签（到期前）**

- 到期后 App 通常会打不开（闪退 / 提示无法验证），这不是构建坏了，而是签名过期。
- 重新跑 GitHub Actions 拿到最新 `unsigned.ipa`（或继续用旧的也行），Sideloadly 里用**同一个 Apple ID**、**同一个 bundle id（`com.dsh.phonecontrol.native`，不要改）** 再点一次 Start → 覆盖安装，7 天计时重新开始。Sideloadly 支持这种覆盖更新（同一 Apple ID + 同 bundle id 才能覆盖）。
- 也可以在 Sideloadly 里勾选/启用它的 **自动续签**（需要电脑开机、iPad 通过 USB 或同一 Wi-Fi 在线；Wi-Fi 方式要先在 iTunes 里开启「通过 Wi-Fi 与此 iPad 同步」）。不保证 100% 成功，重要时手动重签。
- **尽量别改 bundle id**：改一次就会用掉一次「7 天内 10 个 App ID」的额度；而且会变成另一个 App（原 App 数据不共享）。想保留原 App 和数据就用原 bundle id。
- 覆盖安装一般保留 App 内数据；但免费签名不提供任何数据保障，重要配置别只存在 App 里。

**常见报错**

| 报错 | 处理 |
|---|---|
| `maximum App ID limit ... up to 10 App IDs every 7 days` | 免费账号每 7 天只能新建 10 个 App ID。**别每次改 bundle id**；等几天，或换 Apple ID。 |
| `reached the maximum number of installed apps using a free developer profile` | 侧载 App 超过 3 个：删掉不用的侧载 App（含 AltStore 名额）再装。 |
| `Untrusted Developer` / 无法验证 | 设置 → 通用 → VPN 与设备管理 → 信任该 Apple ID；并确认开发者模式已开。 |
| 登录报 session expired / environment mismatch | 关掉 VPN/代理直连；重开 Sideloadly 再试；不要短时间内反复输错密码，以免 Apple 锁定账号，稍后再试。 |
| 免费账号 2FA 一直不过 | 确认输的是受信任设备收到的 6 位码；用**普通 Apple ID 密码**而不是 App 专用密码；更新 Sideloadly 到最新版；换网络（不要 VPN）再试。 |
| Sideloadly 看不到 iPad | 确认装的是 Apple 官网版 iTunes+iCloud（非商店版）；重装 Apple Mobile Device 驱动；解锁 iPad 并信任；换数据线/USB 口；重启电脑。 |
| 装完不出现图标 | 重启 iPad（Sideloadly FAQ 的已知处理）；检查「已安装」列表。 |
| App 打开即闪退 | 先确认开发者模式已开、已信任开发者；确认未超过 7 天；可在 Sideloadly 里查看设备系统日志（Device System Logs）或重新安装一次；仍不行就回 Actions 日志确认构建产物。 |

---

## 8. 安全与隐私注意事项

- **Apple ID 密码 / 2FA 只输入在 Sideloadly（或 AltStore）自己的窗口**。不要发到聊天、截图、repo、Issue，也不要加进 GitHub Actions secrets——本 workflow 从头到尾不需要任何 secret，也没有任何签名步骤。
- Sideloadly 是闭源第三方工具，会处理你的 Apple ID 凭据并连接 Apple 签名服务器（Anisette）；请只从官网下载。若介意，可用一个专门的免费 Apple ID 承担侧载（不要用与手机/银行卡绑定的主 Apple ID）。
- 不要用来路不明、别人给的 `unsigned.ipa` 或「代签/共享证书」：本流程只编译**你自己的源码**。公开仓库时，先确认源码里没有任何 token、密码、服务器密钥（目前源码只应有 UI/协议，配对 token 应装在 App 里手填，而不是写死）。
- Private 仓库保护源码但 macOS runner 会消耗免费分钟额度；想免费构建可用 Public 仓库，但源码会对所有人可见。公开前确认源码里没有任何 token、密码、服务器密钥。公开仓库的 GitHub-hosted 标准 runner 不计分钟数，且 tag 构建的 Release asset 可匿名下载。
- 本仓库的 `GITHUB_TOKEN` 只被 GitHub 自动创建、只在 tag 发布 Release 的步骤里使用，权限仅 `contents: write`，不涉及 Apple。

---

## 9. 关于 GitHub Actions 的额度

- **公开仓库**：GitHub-hosted 标准 runners 的 Actions 用量对公开仓库免费（不计分钟数）。
- **私有仓库**：GitHub Free 每月含 **2,000 分钟**；**macOS runner 按 10 倍计费**（1 分钟实际耗时 = 10 分钟额度）。本 workflow 一次约 2–6 分钟，也就是约 20–60 分钟额度，跑十几次就会用完当月额度。额度用完需要等月初或设置付款方式/升级；部分账号在私有仓库跑 macOS runner 可能被要求先验证付款方式。想省钱/不绑卡 → 用 **Public** 仓库。
- 每次构建都会在 runner 上 `brew install xcodegen`（若 runner 未预装），通常只多花几十秒；如需提速可自行给 workflow 加缓存，但不是必须。
- Artifact 保存 14 天（workflow 里设置）；失败日志 7 天。可在仓库 Settings → Actions → General 里调整默认保留策略，但本 workflow 显式指定了天数。

---

## 10. 更新 App 的日常循环

1. 改本机 `ipad-native` 里的源码 → 提交/push 到 `main`（或重新上传 `.github` 已存在时只传改动文件；或 Actions 页面手动 Run）。
2. 等 Actions ✅ → 运行页面底部下载新的 `NativeRemote-unsigned-ipa-<n>` zip → 解压取 `unsigned.ipa`。
3. Windows 上 Sideloadly 用同一 Apple ID、同一设备、同一 bundle id 重新签名安装（会自动覆盖旧 App，续 7 天）。
4. 有问题先看 Actions 日志；签名/安装问题看 Sideloadly 的日志窗口和 §7。

---

## 11. 改 workflow 时要同步改什么

workflow 文件：`.github/workflows/build-ipa.yml`。顶部 `env` 是唯一需要按工程名调整的地方：

| 变量 | 当前值 | 含义 / 何时改 |
|---|---|---|
| `PROJECT_NAME` | `NativeRemote` | target / product / `NativeRemote.app` 的名字。改 target 名时一起改。 |
| `PROJECT_FILE` | `NativeRemote.xcodeproj` | XcodeGen 生成的工程文件路径。 |
| `WORKSPACE_FILE` | 空 | 如果以后用 SwiftPM/CocoaPods 产生 `.xcworkspace`，填它的路径（如 `NativeRemote.xcworkspace`），workspace 会优先于 project。 |
| `SCHEME_NAME` | `${{ inputs.scheme || 'NativeRemote' }}` | 传给 `xcodebuild -scheme` 的名字。改 scheme 名时改这里的默认值（同时改 `project.yml` 的 `schemes:` 和 target 名）。 |
| `CONFIGURATION` | `${{ inputs.configuration || 'Release' }}` | 构建配置。 |

- **`project.yml`**：target/scheme/Product/bundle id/版本/deployment target/Info.plist 路径都在这里；改 bundle id 时注意免费账号 10 个 App ID/7 天的限制（建议固定 `com.dsh.phonecontrol.native`）。
- 若项目从 XcodeGen 改成手写 `.xcodeproj`：把 `project.yml` 移走/删除并提交 `.xcodeproj`，workflow 会跳过 xcodegen，直接用 `PROJECT_FILE` 指定的工程；scheme 名仍需一致。
- 若工程里出现 **App Extension / 多 target**：目前只打包最先找到的 `.app`（优先 `NativeRemote.app`）。有扩展时需要额外处理 PlugIns 的签名（免费个人签名下 Sideloadly 会处理，但每个扩展都要有效的 bundle id）；本项目当前是单一 App，无扩展。
- workflow 的 `runs-on: macos-latest` 按需求固定；如要固定 macOS/Xcode 版本可改 `runs-on`（如 `macos-15`）或用 `workflow_dispatch` 的 `xcode_version` 输入选 runner 上已装的 Xcode。
- 当前的 XcodeGen 方式是 native-swift 的工程结构（`project.yml`、纯 SwiftUI `@main`、无 Storyboard/xib、Info.plist 手写）。

---

## 12. 参考链接（官方/一手）

- GitHub Docs — Uploading a project to GitHub / Adding files to a repository：<https://docs.github.com/en/get-started/start-your-journey/uploading-a-project-to-github>
- GitHub Docs — Downloading workflow artifacts：<https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts>
- GitHub Docs — Actions billing / included minutes（公开仓库免费、私有仓库 2,000 分钟、macOS 10 倍）：<https://docs.github.com/en/billing/concepts/product-billing/github-actions>
- `actions/upload-artifact@v4`：<https://github.com/actions/upload-artifact>
- Apple Developer — Enabling Developer Mode on a device：<https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device>
- Sideloadly 官方下载与 FAQ（7 天、3 个 App、10 个 App ID、Windows 需 Apple 官网版 iTunes/iCloud、2FA）：<https://github.com/SideloadlyiOS/Sideloadly-Download>、<https://sideloadly.io>
- AltStore 官网 / FAQ：<https://altstore.io>、<https://faq.altstore.io>
- XcodeGen：<https://github.com/yonaskolb/XcodeGen>
- Git for Windows（含 PortableGit）：<https://git-scm.com/download/win>

---

## 13. 一页检查清单

- [ ] 注册/登录 GitHub，新建空仓库（建议 Private）。
- [ ] 把 `ipad-native` 的内容上传/推到仓库根（确认 `.github/workflows/build-ipa.yml` 与 `project.yml` 在根）。
- [ ] 仓库 Actions 页面看到 **Build unsigned IPA (NativeRemote)**，运行 ✅（或手动 Run workflow）。
- [ ] 运行页面底部 Artifacts 下载 `NativeRemote-unsigned-ipa-<n>` zip → 解压出 `unsigned.ipa`。
- [ ] Windows 装 Apple 官网版 iTunes+iCloud、Sideloadly（管理员）；iPad 解锁、USB 连接并信任。
- [ ] Sideloadly：拖入 IPA → 选 iPad → 填**自己的**免费 Apple ID → Start → 需要时填 2FA。
- [ ] iPad：设置 → 通用 → VPN 与设备管理 → 信任开发者。
- [ ] iPad：设置 → 隐私与安全性 → 开发者模式 → 打开 → 重启 → 确认（看不到就先重新 sideload 一次再找）。
- [ ] 打开 App；记下 7 天到期日，到期前用同一 Apple ID、同一 bundle id 重新签。
