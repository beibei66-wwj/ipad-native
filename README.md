# NativeRemote · iPad 原生低延迟遥控客户端

面向 **iPad 7（iPad7,11，A10 Fusion，60 Hz，iPadOS 17.7）** 的原生 Swift 客户端，用来替代
Safari + MSE 的「掌上遥控」网页。它把电脑 `/api/h264?q=<max|ultra|lite>` 返回的裸 H.264
字节流直接交给 VideoToolbox 硬解，再用 `AVSampleBufferDisplayLayer` 立即显示；
触屏手势则用 `POST /api/input` 发回电脑。

> **验证状态（如实说明）**
>
> **v1.0.0、v1.1.0** 已由主会话在 Codemagic 编译并在 iPad 上使用（据主会话反馈）；
> v1.1.1–v1.1.3 也已交付构建。当前 **v1.1.4（H.264 解码输入背压修复）新增代码
> 尚未在 Mac/Xcode 上实际编译**：本机仍是 Windows，没有 Swift/Xcode。已做静态检查：
> `project.yml` YAML、`Info.plist` XML/plist、全部 `.swift` 的 tree-sitter 语法解析
> （0 个 syntax error），以及协议核对。**v1.1.4 第一次编译请按下面风险清单看日志**，
> 并回到本文档更新验证状态。

没有 Mac 的 GitHub Actions 构建、下载 unsigned IPA、Windows Sideloadly 签名安装
流程写在同目录的 [BUILD-WITHOUT-MAC.md](BUILD-WITHOUT-MAC.md)。电脑端线格式与认证
的详细核对证据在 [PROTOCOL.md](PROTOCOL.md)。

---

## 0. 第二版 v1.1.0 新增功能（A–K）

v1.0 的视频链路（`H264StreamClient`/`H264VideoPipeline`）、默认 `max` 1080p60、
配对方式和 `NSAllowsArbitraryLoads` 均保持不变；v1.1.0 在其上增加以下功能，
v1.1.2 再将画质档位改为可选（默认仍是 max）。

- **A 三种手势模式（默认「滚动」，持久化）**：
  - `滚动`：单指上下滑 = `scroll`（16 pt 累计一步、`delta` 正=滚轮向上、clamp ±30、
    x/y 为当前手指归一化坐标）；轻点左键；约 0.52 秒长按后移动=拖拽；长按不动后
    松开=右键（`tap`+`button:"right"`）；快速双击=`double`。
  - `拖动`：单指滑直接 `down → move… → up`；轻点/双击同上。
  - `触控板`：单指在画面任意位置滑动=相对移动鼠标指针（按内容矩形宽高换算为归一化
    增量，约 1.15 灵敏度；**不是点到哪就跳哪的绝对点击**）；轻点左键、双击 `double`、
    长按后移动拖拽；起始游标优先用 `/api/status.cursor`（首次轮询值），之后本地
    持续累加；轻点不改变游标位置。
  - 底部紧凑胶囊「滚动 | 拖动 | 触控板」切换，当前模式白底高亮。
  - 用 UIKit `touches` 实现：长按计时器加到 `RunLoop.common`（触摸跟踪模式也会响），
    坐标按 aspect-fit + 本地 zoom/pan 反算。
- **B 键盘与文本**：顶部 `键盘` 按钮打开 sheet（工具面板内也可进入）。包含
  Esc/Tab/Enter/Backspace/Delete/Space/↑↓←→/Home/End/PageUp/PageDown、12 个常用
  组合（复制/粘贴/剪切/撤销/全选/查找/Alt+Tab/Win+D/Win+E/Ctrl+Shift+Esc/Win+L/
  Win+R）以及 `TextEditor` 文本输入（支持中文/换行，限制 1000 字符，服务端上限 2000
  UTF-16 单元）；发送后清空内容。`InputQueue` 新增 `sendKey(_:modifiers:)`、
  `sendText(_:)`、`keyDown(_:)`、`keyUp(_:)`，仍走同一个串行队列。
- **C 紧急暂停**：工具 sheet →「紧急暂停操作」→二次确认 → `POST /api/input`
  `{"type":"emergency-stop"}`。成功或收到 423 都进入暂停态：禁用触屏/手柄、清空
  待发送输入、显示橙色顶部横幅「输入已暂停 · 请回电脑端『掌上遥控』恢复」。
  定时 `/api/status` 发现 `paused:false` 后自动恢复输入并提示。
- **D 管理员输入**：工具 sheet →「请求管理员输入」→ `POST /api/input/elevate`
  （无 body，带配对 header），显示“等待电脑上点 UAC『是』…”/已启用/错误原因；
  每 2.5 s 的 `/api/status` 更新 `inputElevated/inputElevating/inputElevationError`，
  UAC 必须在电脑上点「是」，手机无法操作 UAC 安全桌面。
- **E 工具栏**：右上保留齿轮「连接设置」，新增 `键盘`、`工具` 两个紧凑圆形按钮；
  工具 sheet 收纳键盘/文件/音频/手柄/管理员输入/紧急暂停。打开手柄层时顶部按钮和
  底部手势/缩放条全部隐藏，仅手柄自身有「收起」。
- **F 版本**：`project.yml` 的 `MARKETING_VERSION` 改为 `1.1.0`，构建号 2。
- **G USB→Wi‑Fi 自动回退**：设置页新增「Wi‑Fi 备用地址」，默认
  `http://192.168.1.108:8791`，可编辑并持久化（清空=禁用备用）。主地址超时/断网/
  EOF 等非 401 失败后立即切到备用并重连，提示“已自动切换到 Wi‑Fi 备用地址”。
  顶部左侧小胶囊显示当前线路 `USB` / `Wi‑Fi 备用`（绿/橙点）。在备用线路上每 2.5 s
  用 1.2 s 短超时 `/api/status` 探测主地址，成功即自动切回并提示；401 永不回退。
- **H 本地缩放/平移**：双指捏合 1–3×（`UIPinchGestureRecognizer`），底部有
  「适应 / 150% / 200%」按钮；居中短暂 overlay 显示“150%”/“适应 · 100%”。
  双指拖动平移（`UIPanGestureRecognizer`，仅 zoom>1 生效），平移范围按缩放后内容
  相对视口的溢出量钳制。视频层只做本地 `scaleEffect + offset`，不改 PC 屏幕；
  触屏/点击映射使用「aspect-fit + zoom + pan 后的内容矩形」，因此点击仍落在原 PC
  坐标；缩放后原三种手势模式仍可用。
- **I 系统音频**：工具 sheet →「播放电脑系统声音」开关/静音。`GET /api/audio`
  带配对 header 读 `application/octet-stream` 的裸 `pcm_s16le`，从
  `x-audio-rate/x-audio-channels` 取 48000/2（有安全区间），用
  `AVAudioEngine + AVAudioPlayerNode` + AVAudioSession `.playback` 播放。处理任意
  网络分块及**残留半帧**（按 `channels*2` 字节对齐），断线/EOF/503 自动退避重连，
  401 停止并走配对失败；关闭音频或进后台会断开 `/api/audio`，PC 端约 1.5 秒后恢复
  其默认输出。**不做手机麦克风/音频录制。**
- **J 文件面板**：工具 sheet →「文件浏览与传输」。按任务给定接口（PC 端
  `file_server.py` 端口 8796，用当前线路同主机名）：
  `GET /api/files?path=` 列表、`GET /api/download?path=` 下载（存到临时目录后弹
  `UIActivityViewController` 系统分享/存到“文件”）、`POST /api/upload?path=&name=`
  raw body（`fileImporter` 选文件，`uploadTask(fromFile:)` 上传，成功后提示并刷新）。
  已按落盘的 `pc-file-server/README.md` 对齐：路径是 `/` 分隔的相对路径、根为空串；
  entries 的 `name` 是单文件名；下载保存用列表里的文件名；上传显式设置
  `Content-Length`（file server 拒绝 chunked，≤500 MiB）、显示响应里实际保存名
  （同名时服务器自动加 ` (1)`）；401 等错误读取 `message` 字段（错误码字段是
  `error`，客户端不依赖它）；使用 `ok/entries` 和 `ok/name/size`。全部带
  `x-phone-control-pair`。
- **K 虚拟手柄**：设置页 Toggle「显示手柄按钮」（`UserDefaults` 持久化，默认关）；
  开启后工具 sheet 出现「🎮 手柄」按钮，点击打开并自动收起工具 sheet。打开手柄层
  时其它 toolbar 全部隐藏，有「收起」按钮。
  - 左侧**按住连续滑动的拇指摇杆**：旋钮随手指并限制在半径内，按归一化偏移的死区
    0.28 持续判定 W/A/S/D（上/下/左/右，可对角同时两键）；方向改变时只对移除的
    方向发 `key-up`、新增方向发 `key-down`；松开摇杆才全部 `key-up`。不是四个方向
    按钮点击，也不是“滑一下发一次动作”。
  - 右侧按住键：A=Space、B=E、X=F、Y=R；按下发 `key-down`，抬起发 `key-up`，
    多指/重复按住用局部计数，计数从 0→1 才发 down，1→0 才发 up。
  - 顶部小键：Tab、Escape、Enter、`1`、`2`、`3` → `type:"key", modifiers:[]`。
  - 关闭手柄、关闭「显示手柄按钮」、打开的控制/设置 sheet 使输入失效、视频断线/
    重连、暂停、进后台都会调用 `releaseAllGamepadKeys()`，对每个仍按住的键发一次
    `key-up` 并清计数；`InputQueue.releaseNow()` 的 `release` 作为额外兜底。

### v1.1.1 / build 3（键盘重做 + 手柄透传）

- **PC 式全键盘**：右上 `键盘` 按钮或 工具 →「键盘与快捷键」会弹出**贴底、全宽、
  半透明深色、可收起**的 `ComputerKeyboardView`（不再是 sheet，不再有旧
  TextEditor「发送」按钮）。布局按屏幕实际宽度用 `GeometryReader` 计算每行键宽：
  数字行 `Esc 1 2 3 4 5 6 7 8 9 0 - = ⌫`；QWERTY 行 `Tab Q…P [ ] \`；主行
  `Caps A…L ; ' Enter`；Shift 行 `Shift Z…M , . / Shift`；底行 `Ctrl Win Alt 空格
  Alt Ctrl ← ↑ ↓ →`，header 另有 `Del`。每行/键宽在横屏/竖屏都自动铺满。
- **每键瞬发**：`KeyboardKeyUIView`（UIView）在 `touchesBegan` 立即发送
  `{type:"key",key:...,modifiers:[...]}`，不等抬手。Shift/Ctrl/Alt/Win 是
  本地 sticky：高亮表示选中，下一次非修饰键发送时带上的 ordered modifiers 为
  `["ctrl","alt","shift","win"]` 中的选中项，发送后自动清空；再点一次可取消。
  修饰键自身不发 `key`，不连发。
- **真正的长按连发（v1.1.1 硬要求）**：任意非修饰键（字符/数字/符号、Esc、Tab、
  Caps、Enter、Backspace、Del、Space、方向键）按下即发一次；持续按住 **0.40 s**
  后每 **35 ms**（约 28.6 次/秒，低于服务端 80/s）重复发同一个
  `{type:"key",key,modifiers}`，直到抬手。**sticky 组合在按住期间保持不变**
  （例如先选 Shift 再长按 A，会持续发 Shift+A）；抬手立即 invalidate 该键的
  Timer。手柄打开控件、切到文字输入/工具/设置 sheet、收起键盘、App 后台、
  `model.canSendInput == false`（断线/暂停）时键盘 overlay 被移除，UIView
  `willMove(toWindow:nil)` 再次兜底取消所有重复定时器。快捷键胶囊是普通 Button，
  一次点击一次发送，**不连发**、不读取 sticky 状态。
- **快捷键**：旧 12 个组合键仍保留一横行可横滑的胶囊（复制/粘贴/剪切/撤销/全选/
  查找/Alt+Tab/Win+D/Win+E/Ctrl+Shift+Esc/Win+L/Win+R），点击立即发送。
- **文字输入直接流式**：键盘 header 的「文字输入」打开 `TextInputSheet`，里面是
  自动聚焦的 `UITextField`（`StreamingTextFieldView`）。`editingChanged` 里先判断
  `field.markedTextRange == nil` 才处理；拼音/候选组合期间完全忽略，不发送。
  提交后只把新增的已提交文本（与上次已发送文本的公共前缀之后的 suffix）作为
  `{type:"text",text:"..."}` 直接发送；若用 iOS 键盘删掉已提交文字，会按删除的
  Character 数量向 PC 发 `Backspace` key。TextField 的 Return 发送 `Enter` 键
  （不弹自定义「发送」按钮），并保持焦点可继续输入。禁用了 autocorrection/
  smart quotes/dashes/insert-delete，减少 iOS 自动改写导致的错位。
- **手柄透传**：`RemoteRootView.gestureInputEnabled` 不再因 `isGamepadVisible`
  关闭；手柄打开时顶部/底部工具条仍隐藏，但 `GestureCaptureView` 一直可接收
  触摸。`GamepadOverlayView` 不再用全屏背景/内容形状接收触摸：只有实际摇杆、A/B/X/Y
  圆键、顶部小键和「收起」拦截。摇杆从 SwiftUI DragGesture 改为 UIKit
  `GamepadJoystickUIView`（`touchesBegan/Moved/Ended`）；圆形 `point(inside:)`
  只接受圆内点，方形四角透明穿透；圆键同样在 `GamepadTouchUIView.point(inside:)`
  限定圆形并把装饰 Circle/Text 标 `.allowsHitTesting(false)`。一根手指按住摇杆时，
  另一根手指仍由下层 `GestureCaptureView` 按当前模式处理点击/拖动/滚动/长按；
  GestureCaptureView 自己的双指 pinch/pan 仍独立可用。

版本号：`MARKETING_VERSION = 1.1.1`、`CURRENT_PROJECT_VERSION = 3`。

### v1.1.2 / build 4（视频画质切换）

- **三档画质**：设置页新增「视频画质」分段选择：
  - `1080p 标准` → `GET /api/h264?q=max`（默认，持久化缺省值）；
  - `1440p 超清` → `q=ultra`（2560×1440@60，服务端 SPS H.264 level 5.1）；
  - `720p 流畅` → `q=lite`（1280×720@60）。
  `high`（1600×900）没有放进原生 UI。选择保存在 `UserDefaults` key
  `com.dsh.phonecontrol.native.videoQuality`（raw value 为 `max`/`ultra`/`lite`）。
- **重开视频流**：`H264StreamClient.start(endpoint:quality:)` 新增 quality 参数，
  只把 `/api/h264` 的 `q` 改为 `quality.rawValue`，其余 URL/认证/线格式不变。
  Model 的 `setVideoQuality` 持久化后，若处于 active，会重置 `retryAttempt` 并调用
  `connectNow()`：同步停止旧 `URLSession`/task，`pipeline.reset()` 清旧解码会话，
  再以新 quality 开流；不会并存两条原生视频流。自动重连、手动 `retryNow`、
  USB→Wi‑Fi 回退后的重连都走 `connectNow()`，始终读取当前 `videoQuality`。
- **设置页提示**（footer 原文）：
  “当前桌面源是 1920×1080；1440p 是插值放大，不会增加真实细节。1440p@60 的编码
  CPU 负载约从 1 核涨到约 2 核。默认仍为 1080p 标准。切换画质会立即重开视频流；
  自动重连与 Wi‑Fi 回退会保持当前选择。”
- **版本**：`MARKETING_VERSION = 1.1.2`、`CURRENT_PROJECT_VERSION = 4`。
- **注意**：实测 1440p60 的 ffmpeg 约 1.8–1.9 核；如果电脑上同时有手机网页的
  `/api/h264` 与原生 App 的 `/api/h264`（甚至分别 max/ultra），服务端会同时开两个
  H.264 编码器。玩游戏前先关掉手机网页那一路；原生 App 切换档位本身只保留一条流。

### v1.1.4 / build 6（1440p 解码输入背压，延迟有界）

**问题**：`H264StreamClient.onAccessUnit` 每次调用 `pipeline.submit`，v1.1.3 及以前
`submit` 对每个 AU 直接 `queue.async { decodeLocked(...) }`。`decodeLocked` 里的
`VTDecompressionSessionDecodeFrame` 是同步的；A10 解 1440p60 跟不上时，serial
queue 上排满闭包，延迟越积越大（USB 也 3–4 秒）。显示端的“只留最新
`pendingDisplaySample`”救不了解码输入队列。

**v1.1.4 修复**（只改 `NativeRemote/Video/H264VideoPipeline.swift`）：
- 新增 `inputStateLock = NSLock()` + 仅受它保护的小状态：
  `pendingAccessUnit: PendingAccessUnit?`（最多 1 个等待）、`workerBusy`、
  `dropUntilKeyframe`、`accessUnitGeneration: UInt64`。锁内不做任何解码/解析。
- `submit(accessUnit:isKeyframe:)`：
  - `workerBusy == false`、没有 drop 状态：把 AU 放入唯一 pending 槽，置 busy，
    只 `queue.async` 一个 drain worker（正常不忙时仍逐帧按序解码，不新增延迟）。
  - busy 且 pending 为空、不在 drop：只保留当前这一个新的等待 AU（1 个在解 + 1 个
    在等，内存有界）。
  - **busy 且 pending 已有帧（真正落后）**：新到的是非关键帧 → 丢弃等待帧和新帧，
    `dropUntilKeyframe = true`；新到的是关键帧 → 直接用新关键帧替换 pending，
    清 drop。
  - `dropUntilKeyframe == true`：非关键帧全部丢弃；下一个关键帧（GOP=6，约 100 ms）
    才放进 pending 并继续解码。绝不只丢 P 帧硬解而破坏参考链。
  - 后续若再次在 pending 已有帧时 overload，重复上述规则。
- `drainAccessUnits(for: generation)`：pipeline serial queue 上的**单个** worker，
  循环 { 锁内取 pending（没有则 `workerBusy=false` 并退出）→ 锁外
  `autoreleasepool { decodeLocked(...) }` → 再取 }。同一时刻最多一个 worker；
  不再给每个 AU 在 queue 上排闭包。
- `reset()`：**立即在锁内** `accessUnitGeneration += 1`、清 pending、清
  `dropUntilKeyframe`、`workerBusy=false`，并在持锁时 `queue.async` 新的
  `resetOnQueue()`（保证它先于新一代 submit 所排的 worker 入队）。旧 worker 在
  下一轮锁内检查 generation 不匹配即退出，不会取走新流的帧，也不会把新一代的
  `workerBusy` 改错。`resetOnQueue()` 在 queue 上做原来的 decoder invalidate /
  format/SPS/PPS 清理、main queue flush display。
- `deinit` 仍只做 `decoderSession` invalidate；worker 闭包均 `[weak self]`，
  正在执行的 worker 只在自己方法栈期间持有 self；pending 槽由 reset/worker 清空，
  不持有旧流闭包。
- 预期行为：1080p 正常时路径与旧版相同；1440p 跟不上时输入队列最多 1 个待解码 AU，
  通过丢弃到下一个关键帧把端到端延迟封顶（可能掉帧，但不再积压 3–4 秒）。

**版本**：`MARKETING_VERSION = 1.1.4`、`CURRENT_PROJECT_VERSION = 6`。

---

## 1. 已实现功能

- **原生全屏视频**：`AVSampleBufferDisplayLayer` + `videoGravity = .resizeAspect`，
  黑色背景铺满，旋转时只改 layer frame；不经过 WKWebView、AVPlayer 或 MSE。
- **VideoToolbox 硬解**：`H264VideoPipeline` 从 SPS/PPS 构造
  `CMVideoFormatDescription`，创建 **要求硬件加速** 的 `VTDecompressionSession`，
  把解码出的 `CVPixelBuffer` 包成立即显示的 `CMSampleBuffer` 入队显示层。
- **Annex-B → AVCC**：每个 AU 的 AUD/起始码/尾部零处理、SPS(7)/PPS(8) 保存、
  IDR(5)/非 IDR(1) 取 VCL NAL、四字节大端长度前缀、`NotSync` 附件，全部在
  原生代码完成。
- **配对与设置**：App 内可编辑服务器地址（默认 `http://192.168.137.1:8791`）与
  `pairToken`；签发到 `UserDefaults`，重启仍保留。粘贴带 `?k=` 的配对链接可自动
  提取令牌与服务器源地址。
- **认证方式**：`GET /api/h264` 和 `POST /api/input` 的每个请求都带
  `x-phone-control-pair: <pairToken>`。**不使用** `/api/h264?k=`——服务端只对 `/`
  消费 `k`，对 `/api/*` 不认 query token（见 `PROTOCOL.md` §1.2）。
- **触屏手势**：
  - 轻点（移动 < 8 pt）→ `{"type":"tap","x":…,"y":…,"button":"left"}`；
  - 拖动（越过 8 pt 阈值）→ `down`（起点）→ 最新的 `move` → 松手前补一个末点
    `move` → `up`；
  - 坐标是相对**视频可见内容矩形**（aspect-fit 去掉黑边后）的 0…1 归一化值，
    不是屏幕像素。
- **输入不积压**：请求严格串行；拖动只保留最新未发点；约 55 次/秒上限，低于服务端
  80 次/秒令牌桶；遇到 429 短暂退避；401 进入“配对失败”；423 进入暂停提示并尝试
  `release`。
- **安全兜底**：进后台、失去流、解码/显示错误时都发 `{"type":"release"}`（不耗
  令牌、暂停/限流也放行），`down` 之后超过 3.5 秒没动的旧拖动还会被 PC 自动松开。
- **重连**：HTTP 200 后 6 秒无画面、连接后 8 秒无响应、EOF、长度非法、解码错误、
  显示层失败、网络错误、应用回前台——都会走重连状态机；退避 0.5 → 1 → 2 → 3 → 5 秒；
  401 不重试，直接显示设置入口。
- **生命周期**：进后台释放输入、停 URLSession、flush 解码器/显示层；回前台重新
  开流。显示层设置了 `preventsDisplaySleepDuringVideoPlayback = true`。

**没有实现（不在本次范围）**：二维码扫描、App 图标资源、双指滑动滚动（可选未做）、
手机麦克风/音频录制、本地文件预览。

---

## 2. 文件清单

工程只新增 `ipad-native/` 下的文件；未改任何 PC 端现有代码。

| 文件 | 作用 |
|---|---|
| `project.yml` | XcodeGen 唯一工程描述；target/scheme/Product 都是 `NativeRemote`，bundle id `com.dsh.phonecontrol.native`，iOS 17.0，iPad only，无 Storyboard/xib/Asset Catalog |
| `NativeRemote/Resources/Info.plist` | 手写 Info.plist：ATS 明文、本地网络说明、仅全屏、方向、SwiftUI 空 LaunchScreen |
| `NativeRemote/NativeRemoteApp.swift` | `@main struct NativeRemoteApp: App`，`WindowGroup` + `scenePhase` 生命周期转发 |
| `NativeRemote/Models/RemoteEndpoint.swift` | `RemoteSettings` 归一化（含 `?k=` 提取）、`RemoteEndpoint`（只保留 scheme/host/port + token）、统一请求构造（每个请求带配对 header） |
| `NativeRemote/Session/RemoteSessionModel.swift` | App 状态机：设置持久化、首帧/无帧超时、重连退避、生命周期、显示状态、toast、连接 `pipeline`/`streamClient`/`inputQueue` |
| `NativeRemote/Networking/H264StreamClient.swift` | `URLSessionDataDelegate` 长连接；5 字节头拆包、8 MiB 长度上限、响应 header 解析、HTTP 错误体、无帧 watchdog |
| `NativeRemote/Networking/InputQueue.swift` | 单飞串行 `POST /api/input`、最新点合并、55 Hz 节流、429 退避、release、401/423 分类 |
| `NativeRemote/Video/AnnexBParser.swift` | Annex-B 起始码扫描 + NAL 切分（去起始码、去尾部零、取 `nal_unit_type`） |
| `NativeRemote/Video/H264VideoPipeline.swift` | SPS/PPS → format description；硬件 VT 解码；PTS/CMBlockBuffer/CMSampleBuffer；显示层背压与最新画面合并 |
| `NativeRemote/Views/VideoSurfaceView.swift` | `UIViewControllerRepresentable`，把 pipeline 持有的那一个 `AVSampleBufferDisplayLayer` 铺到全屏，布局时只改 frame |
| `NativeRemote/Models/GestureMode.swift` | v1.1 三手势模式枚举与持久化 key |
| `NativeRemote/Models/VideoQuality.swift` | v1.1.2 H.264 画质档位（max/ultra/lite）枚举、标题与持久化 key |
| `NativeRemote/Networking/RemoteControlClient.swift` | v1.1 `/api/status` 轮询、cursor、暂停/管理员输入状态与 `POST /api/input/elevate` |
| `NativeRemote/Audio/SystemAudioStreamer.swift` | v1.1 `/api/audio` 下载、s16le→Float32、AVAudioEngine/PlayerNode 播放与重连 |
| `NativeRemote/Networking/FileTransferService.swift` | v1.1 端口 8796 文件列表/下载/上传 |
| `NativeRemote/Views/GestureCaptureView.swift` | v1.1 UIKit 三模式触摸状态机（滚动/拖动/触控板、长按、双击、右键） |
| `NativeRemote/Views/KeyboardPanelView.swift` | v1.1 键盘 sheet：按键/组合/TextEditor 文本 |
| `NativeRemote/Views/ToolsPanelView.swift` | v1.1 工具 sheet：键盘/文件/音频/手柄/管理员/暂停入口 |
| `NativeRemote/Views/FileBrowserView.swift` | v1.1 文件浏览、下载分享、fileImporter 上传 |
| `NativeRemote/Views/GamepadOverlayView.swift` | v1.1 虚拟手柄：连续拇指摇杆、多指按住键、顶部小键 |
| `NativeRemote/Views/RemoteHUDViews.swift` | v1.1 底部模式/缩放胶囊、线路 badge、暂停横幅、缩放 HUD |
| `NativeRemote/Views/SettingsView.swift` | 地址/token、Wi‑Fi 备用地址、手柄开关、显示 token、保存并连接 |
| `NativeRemote/Views/RemoteRootView.swift` | 全屏 ZStack：视频（本地缩放/平移）、手势层、状态卡片、工具栏、手柄层、HUD、sheets |
| `README.md` | 本文件 |
| `.github/workflows/build-ipa.yml` | （队友编写）Actions 上 `xcodegen` + `xcodebuild` unsigned IPA |
| `BUILD-WITHOUT-MAC.md` / `PROTOCOL.md` | （队友编写）无 Mac 安装文档 / 协议核对报告 |
| `codemagic.yaml` | （队友/主会话编写）Codemagic macOS unsigned IPA 构建 |

**Info.plist 关键项**

- `NSAppTransportSecurity.NSAllowsArbitraryLoads = true`：`http://192.168.137.1:8791`
  是纯 HTTP 且是数字 IP，`NSExceptionDomains` 无法按 IP 放行，因此对整个 App 放开
  明文 HTTP；同时保留 `NSAllowsLocalNetworking = true`。这是本 App 的明确取舍，
  若要上架可收紧为仅 HTTPS 或配合自签 CA。
- `NSLocalNetworkUsageDescription`：iOS 14+ 首次访问局域网会弹权限，需有说明文字。
- `UIRequiresFullScreen = true`、`UIStatusBarHidden = true`、iPad 四方向、`UILaunchScreen`
  空字典（SwiftUI 原生分辨率启动，无 LaunchScreen.storyboard）。
- 没有 `NSBonjourServices`，因为本 App 不做 mDNS 发现，直接连用户填的地址。

---

## 3. 编译方法

### 3.1 GitHub Actions（没有 Mac，推荐）

把 **`ipad-native/` 目录里的内容放到 GitHub 仓库根**（`.github/workflows/build-ipa.yml`、
`project.yml`、`NativeRemote/` 同级），push `main` / `v*` tag 或在 Actions 页面手动
`Run workflow`。workflow 会：

1. `brew install xcodegen`（若 runner 没有）
2. `xcodegen generate --spec project.yml` → `NativeRemote.xcodeproj`
3. `xcodebuild -project NativeRemote.xcodeproj -scheme NativeRemote -configuration Release
   -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`
4. 打包 `dist/unsigned.ipa` 为 Artifact / Release

**注意**：如果仓库里保留了 `ipad-native/` 这一层（例如把整个工作区上传），GitHub 只读
仓库根 `.github/workflows`，此时需要把 workflow 放到根 `.github/workflows/`；该
workflow 已带“若根没有 project.yml 就 `cd ipad-native`”的兜底。直接把 `ipad-native`
内容放根最简单。

CI 产物 **未签名**，不能直接点安装。Windows 上用 Sideloadly / AltStore 以你自己的
Apple ID 重签后安装，步骤、7 天有效期、开发者模式等见
[BUILD-WITHOUT-MAC.md](BUILD-WITHOUT-MAC.md)。

### 3.2 在 Mac 上本地编译

要求：macOS + Xcode 15 或更新（iOS 17 SDK）、可选 XcodeGen。

```bash
cd ipad-native
brew install xcodegen          # 或已有 xcodegen
xcodegen generate --spec project.yml
open NativeRemote.xcodeproj
```

在 Xcode 里：

1. 选中 `NativeRemote` target → Signing & Capabilities → 选你的 **Team**；
2. 如果 `com.dsh.phonecontrol.native` 已被占用，改成你自己的唯一 bundle id；
3. iPad 连线、信任电脑，选择 iPad 运行（或 Product → Archive）。

不打开 Xcode 的 unsigned 命令行验证（与 CI 等价）：

```bash
xcodegen generate --spec project.yml
xcodebuild -project NativeRemote.xcodeproj -scheme NativeRemote \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

要装到真机必须签名：在 Xcode 选 Team 后直接 Run 最简单；命令行签名需要自行配
`DEVELOPMENT_TEAM`、描述文件与 `-allowProvisioningUpdates`，本工程没有附带描述文件。

**完全不用 XcodeGen 的备用路径**：在 Xcode 新建 “iOS App / SwiftUI / Interface: None”
工程，target 名设为 `NativeRemote`、iOS 17.0、仅 iPad；把 `NativeRemote/` 下的
`.swift` 文件按分组加入 target（`Resources/Info.plist` 不要作为 resource 加入），再把
本工程的 `Info.plist` 内容合并进 target 的 Info 设置即可。`project.yml` 只是自动
生成 `.xcodeproj`，没有任何外部 Swift 包依赖。

> **模拟器**：可以 `xcodebuild`，但 iOS 模拟器没有 A10/VideoToolbox 硬件解码，运行
> 时很可能看到“无法创建 VideoToolbox 硬件 H.264 解码会话”。本 App 的目标是真机，
> 不要用模拟器结果判断视频功能。

---

## 4. 使用

1. 电脑端先启动「掌上遥控」，确认 iPad 能访问电脑 USB NCM 网桥地址
   `192.168.137.1:8791`（或你的同一局域网地址）。
2. 第一次打开 App 会自动弹「连接设置」：
   - **服务器地址**：默认 `http://192.168.137.1:8791`；可写 IP:端口，省略 `http://`
     会自动补；带路径的地址会只保留 scheme/host/port。
   - **配对令牌**：电脑端显示的 `pairToken`（48 位 hex）。也可以直接粘贴
     `http://<host>:8791/?k=<pairToken>`，保存时会提取 `k` 并填入。
3. 点「保存」或「保存并连接」。首次访问局域网时 iOS 会弹本地网络权限，允许后才会
   收到画面。
4. 全屏后：**轻点** = 左键单击；**按住拖动** = 左键拖拽（按下-移动-抬起）。黑边区域
   的手势会被忽略；拖到边缘会 clamp 到 0/1。右上角齿轮随时打开设置。
5. 连接中断时，屏幕中间的卡片显示原因，「立即重试」立刻重连；「设置」可改地址/token。
   若电脑刷新了配对码，旧 token 会持续 401，必须进设置换新 token。

已保存的 `UserDefaults` key：

- `com.dsh.phonecontrol.native.serverURL`
- `com.dsh.phonecontrol.native.pairToken`

（若要让 App 忘记配对，可在 iPad 设置里删除 App 后重装，或改掉 token 保存即可。）

---

## 5. 关键实现选择

> 以下 5.1（视频线）、5.3（输入串行基础）仍是 v1.0 的核心说明，当前代码继续适用；
> **5.2 的“单指直接 tap/拖动”已被 v1.1 的三模式 UIKit 手势状态机取代**，以 §0 A/H
> 和 `GestureCaptureView.swift` 为准。v1.1 的输入队列是在 5.3 基础上扩展，不改变
> down→move→up 的串行语义。

### 5.1 视频线

```
URLSessionDataDelegate (串行 queue)
  └─ 累积字节 → uint32BE len + flags(bit0=key) + Annex-B AU
       └─ AnnexBParser → [NAL(type, Data)]
            ├─ type 7/8 → SPS/PPS（与缓存逐字节比较）
            ├─ type 5/1 → 4 字节大端长度前缀拼成 AVCC
            └─ H264VideoPipeline（串行 decode queue）
                 ├─ CMVideoFormatDescriptionCreateFromH264ParameterSets(..., nalUnitHeaderLength: 4)
                 ├─ VTDecompressionSessionCreate(要求硬件解码)
                 ├─ VTDecompressionSessionDecodeFrame(同步，无异步标志)
                 │    └─ 输出回调：CVPixelBuffer → CMSampleBufferCreateReadyWithImageBuffer
                 │         + kCMSampleAttachmentKey_DisplayImmediately
                 └─ DispatchQueue.main（只保留最新待显示画面）→ AVSampleBufferDisplayLayer.enqueue
```

为什么用显式 `VTDecompressionSession` 而不是直接把压缩样本交给显示层：

- 可以明确要求 A10 硬件解码，失败立刻反馈，不会静默退化；
- 解码输出的 `CVPixelBuffer` 是独立图像，显示层不 ready 时丢的是**已解码画面**，
  不会破坏 H.264 解码参考链，也不会让队列越积越旧；
- 显示层只负责渲染 IOSurface-backed 图像，不参与 H.264 解码状态机。

细节：

- **PTS**：线上无 PTS/DTS，所以用全局 `frameIndex / 60` 合成单调 PTS；`decodeTimeStamp = .invalid`；
  `duration = 1/60`。不用于音画同步（此流无音频），只给工具链一个合法时基。
- **参数集**：只在 IDR（包含 type 5 的 AU）上建立/重建格式。参数集变了先 invalidate
  旧解码会话、重建 format+session，再从这个 IDR 开始；参数集相同不会每个 IDR 都 flush。
  若在非 IDR 上看到新参数集，会丢弃到下一个 IDR。
- **AVCC**：只保留 type 5/1 VCL NAL，按出现顺序拼 `[UInt32 BE len][NAL]`；SPS/PPS 进
  format description，AUD/SEI/filler 丢弃。非 IDR 设置
  `kCMSampleAttachmentKey_NotSync = kCFBooleanTrue`。
- **立即显示**：对解码后的图像样本设置
  `kCMSampleAttachmentKey_DisplayImmediately = kCFBooleanTrue`，并把显示层的
  `controlTimebase` 留空（默认立即模式）；不依赖 PTS 排程。
- **背压**：main queue 上只保留一个 `pendingDisplaySample`（最新者胜出）；若
  `layer.isReadyForMoreMediaData == false` 就丢该已解码帧，下一帧（不必是 IDR）继续；
  只在每次 reset/格式切换后尚未送入任何画面时允许“未 ready 也送 1 帧”来启动渲染，
  不会无限堆积，也不会出现显示层越排越长的延迟。
- **首帧超时**：状态机在 `.connecting/.receiving` 等首个可显示帧，6 秒超时重连；
  `H264StreamClient` 另有 6 秒无完整包 watchdog，覆盖“HTTP 200 但 ffmpeg 未启动/无帧”。
- **认证/重连**：401 → `.unauthorized(message)` + 设置入口，不自动重试；其余错误
  0.5/1/2/3/5 秒退避；收到首个可显示帧才把重试计数清零。

### 5.2 坐标与手势

- 视频按 `.resizeAspect` 适配全屏，`GestureCaptureView` 用
  `min(viewW/videoW, viewH/videoH)` 算出实际内容矩形，再换算 `(x - rect.minX)/rect.width`，
  结果 clamp 到 0…1。
- 手指起点在内容矩形外（黑边）时手势不启动；一旦跨过阈值开始拖动，之后越界位置会
  clamp 到 `[0,1]`，保证能拖到 PC 屏幕最边缘。
- 轻点只在抬起时发一次 `tap`；拖动在越过阈值时才开始发 `down`（起点），所以轻点
  不会先留下一次无意义的按下。拖动结束先发末点 `move`，再发 `up`，与 `web/app.js` 一致。

### 5.3 输入发送器

- 所有 `/api/input` 请求在一个串行 `queue` 上：同一时刻最多一个 in-flight；下一请求
  等上一请求回调后再发，保证 `down → move → up` 不乱序。
- 移动点合并：如果 `pending.last` 也是 `.move` 就替换；已经 in-flight 的旧 move
  无法撤回，最新点会在它完成后立刻发。
- 50–60 Hz 上限：`minimumMoveInterval = 1/55 s`；非 move（tap/down/up）不受这个节流
  影响，`release` 清空队列并优先发送。
- JSON 由 `JSONSerialization` 生成，`x/y` 是 Double 0…1；每个输入请求都带配对 header，
  **不带 Origin**（服务端会拒绝跨站 Origin）。
- 响应分类：401 清队列 → `onUnauthorized`；423/`code:"paused"` 清队列并补一个
  `release`；429 退避 0.2 s；其他非 2xx 或 `ok != true` 发 toast，但不吞掉后续 up。
- 网络错误只 toast、不重试输入本身（避免动作在恢复后迟到重放）；后续队列继续走，
  必要时 `release` 负责松开鼠标。

### 5.4 屏幕方向与全屏

- App 是 iPad-only + `UIRequiresFullScreen`，不能进入 Split View；四方向都支持。
- Root ZStack 中书层/视频/手势层 `ignoresSafeArea()`，状态卡片/齿轮按安全区停留；
  `.statusBarHidden(true)` 和 `.persistentSystemOverlays(.hidden)` 进入沉浸式。
- `VideoSurfaceController` 在 `viewDidLayoutSubviews` 里用 `CATransaction` 关闭隐式动画
  地更新 layer frame；不重建 layer、不重建解码器。

---

## 6. 最可能编译不过的点（按可能性排序）

以下是本机无法验证、最值得先看 Xcode/Actions 日志的地方。**不要把这些当成已修复。**

1. **`VTDecompressionSessionDecodeFrame` 的重载/SDK 版本**
   `H264VideoPipeline.swift` 用的是旧签名
   `VTDecompressionSessionDecodeFrame(_:sampleBuffer:flags:frameRefcon:infoFlagsOut:)`。
   iOS 18 SDK 新增了带 `frameOptions:` 的重载（iOS 18+），旧 API 仍在但可能产生
   deprecation/重载解析问题。若 Xcode 报 “extra argument / no exact matches”，先确认
   选中了哪个 Xcode 版本；保底是改写为 iOS 18 重载并 `frameOptions: nil`（部署目标
   仍 17 时要加可用性判断），或换用 `VTDecompressionSessionDecodeFrame(...outputHandler:)`。
2. **CoreMedia / VideoToolbox 的 C 指针与回调桥接**
   `CMVideoFormatDescriptionCreateFromH264ParameterSets` 的 `&pointers`/`&sizes`、
   `VTDecompressionOutputCallbackRecord` 的 `@convention(c)` 回调参数个数/类型、
   `CFBoolean`/`CFDictionarySetValue` 附件辅助函数、`CMBlockBufferCreateWithMemoryBlock`
   的 `memoryBlock: nil` 与 `flags: 0` 都是类型最挑剔的地方。若报 “cannot convert
   value of type …”，优先按编译器提示调整显式类型（例如把 `true` 改 `kCFBooleanTrue`、
   用 `[UnsafePointer<UInt8>]` 的 `withUnsafeBufferPointer` 版本、或给 `formatDescription`
   标 `CMVideoFormatDescription?`）。逻辑不变。
3. **`CMBlockBuffer` / `CMSampleBuffer` / 附件构造**
   `CMBlockBufferCreateWithMemoryBlock(..., memoryBlock: nil, flags: 0)`、
   `CMBlockBufferReplaceDataBytes(with:blockBuffer:offsetIntoDestination:dataLength:)`、
   `CMSampleBufferCreateReady` 的 `sampleSizeEntryCount/sampleSizeArray`，以及
   `CMSampleBufferGetSampleAttachmentsArray` → `unsafeBitCast(... CFMutableDictionary)`
   → `CFDictionarySetValue` 的附件辅助函数，是最容易出现 “cannot convert / extra
   argument” 的一段。附件函数已经按社区常见写法把 `kCFBooleanTrue` 内联，若仍报
   错，按编译器提示显式写出 `UnsafePointer<Int>` / `CFMutableDictionary` 类型或
   改用 `CMSetAttachment` 即可，协议逻辑不变。
4. **XcodeGen 的 `project.yml` 解释**
   顶层 `schemes: NativeRemote` 的 `build.targets.NativeRemote: all` 语法、
   `options.deploymentTarget.iOS` 的版本字符串被旧版 XcodeGen 误读，都会报 spec
   validation error 或生成不了 scheme。workflow 用 Homebrew 最新版 XcodeGen 的预期下
   这些写法合法；若失败，先升级 XcodeGen，并核对 `xcodebuild -list` 是否列出
   `NativeRemote`。不要删掉顶层 `schemes` 后只靠 Xcode 自动建 scheme，CI 直接按名字取 scheme。
5. **SwiftUI API 的可用性/重载**
   代码用了 iOS 17 的两参数 `onChange(of:)`、`NavigationStack`、`.persistentSystemOverlays`、
   `.background(.ultraThinMaterial, in:)`、`foregroundStyle` 等。在 Xcode 15+/iOS 17 SDK
   下应全部可用；若用旧 Xcode 会在这些 modifier 上报 “only available in iOS …”。
   请确认 runner 的 Xcode ≥ 15 且 deployment target 为 17.0。另一个次要风险是
   `OperationQueue.underlyingQueue` 与串行 `queue.sync` 的运行时死锁（不是编译错误）：
   若 App 启动后卡在 URLSession 队列，先把 `H264StreamClient` 改回独立 `OperationQueue`
   并用锁保护状态。

如果编译只报一处，优先怀疑 1–3；如果 `xcodegen` 没生成 scheme，优先查 4；如果错误是
“only available in iOS”，查 5。

---

## 7. 运行时尚未验证的风险与排查

- **硬件解码被拒**：`kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder`
  让不支持的 SPS 直接失败。默认 `max`（1080p60 Baseline 4.2）是已在 A10 上使用过
  的档位；v1.1.2 的 `ultra` 使用 2560×1440@60、H.264 level 5.1，**未在 iPad 7 A10
  上验证硬解**。若选择 1440p 后出现“无法创建 VideoToolbox 硬件 H.264 解码会话”，
  先切回 1080p；当前没有自动降级。`high`（Baseline 4.2）未提供。可把 Require 键
  暂时改成只 `EnableHardwareAcceleratedVideoDecoder: true` 做实验，但要接受可能
  软解、帧率下降。1440p 的源仍是 1920×1080 插值放大，不会增加真实细节。
- **首次弹本地网络权限前就连接**：若用户拒绝权限，流会连接失败并进入重试；到
  iPad 设置 → 隐私与安全性 → 本地网络 里为本 App 打开即可。
- **ATS**：已放开 `NSAllowsArbitraryLoads`；若系统仍提示明文被阻止，检查是否被
  签名工具改写了 Info.plist，或服务器地址用了 HTTPS（当前客户端不会处理自签证书，
  `URLSession` 默认拒绝自签 CA，需要额外信任流程，不在本次范围）。
- **黑屏但有 200**：可能编码器未产出、SPS/PPS 没随 IDR 到达、硬件会话建立失败、
  显示层未 ready。6 秒首帧超时会显示重连卡片，不会静默假死；抓 Xcode 设备日志看
  `OSStatus` 与文本。未内置诊断日志页面。
- **配对刷新**：电脑端轮换 pairToken 会关闭所有 `/api/h264` 连接并让旧 token 变 401；
  客户端应显示“配对失败”，进设置换 token 后保存并连接，不要只点“立即重试”。
- **60 fps 不保证**：服务端参数没有 `-r`，`PROTOCOL.md` 说明 60 只是名义值；本 App
  不按真实时钟重采样 PTS，仅用合成序号，显示依赖 DisplayImmediately。若实际 WGC
  抓帧或 QSV 编码掉帧，感受到的帧率会低于 60。
- **触控延迟**：输入专用串行 HTTP 队列 + 55 Hz move 上限；每条请求都要等上一请求
  返回。局域网/USB 网桥 RTT 高时拖动会按最新点合并（不落后但会呈阶梯）。未在真机
  量化对比 MSE 延迟；建议实测后调 `InputQueue.minimumMoveInterval`。
- **`release` 的网络窗口**：进后台时的 release 是 best-effort；若请求已断网发不出去，
  PC 会在 3.5 秒后自动松开拖拽，但**不会**自动松开 `key-down` 按住的键。v1.1 的
  虚拟手柄会持有 `key-down`，所以关闭手柄/断线/暂停/后台时除了 `releaseNow()` 还会
  逐键补发一次 `key-up`；若网络此时完全不可用，仍只能等电脑端 helper 重连/释放或
  手动恢复。
- **旋转瞬间**：手势层与视频层都跟随布局刷新；极短时间可能有一个触摸事件的坐标
  仍按旧 videoSize（下一次布局/手势后恢复），未做跨旋转手势迁移。

---

## 8. 复现本次静态检查

在 Windows 上（本机实际执行过的）：

- 用 PyYAML 读取 `project.yml`：顶层键为 `name/options/schemes/settings/targets`，
  targets 仅 `NativeRemote`，schemes 仅 `NativeRemote`，deploymentTarget.iOS = 17.0。
- 用 Python `plistlib` 读取 `Info.plist`：19 个 key，XML 合法；关键 ATS/本地网络/全屏
  值存在。
- 用 `tree_sitter_swift` 解析 `NativeRemote/**/*.swift` 共 21 个文件（v1.1.2 后）：全部 0 个
  `ERROR`/`missing` 节点（**仅证明语法树可解析，不等于类型检查通过**）。
- 用 Python 逐行镜像 `AnnexBParser` 与 5 字节头拆包状态机，测试 3/4 字节起始码、
  AUD 尾部零与 60 种任意切包位置（**只是算法镜像测试，不是 Swift 运行结果**）。

**v1.0.0 与 v1.1.0 已通过 Codemagic macOS xcodebuild 并上 iPad 使用（据主会话反馈）**；
v1.1.1–v1.1.3 已交付构建。**v1.1.4 尚未**执行 `xcodegen generate`、`xcodebuild build`、
链接、代码签名或真机实测（解码输入背压的 1440p 实际延迟/丢帧观感尚未验证）。

如有 Mac 或第一次跑 GitHub Actions，请先完成真实编译，把错误/警告和真机结果补充到
本节；如果编译器提示与上面的“最可能编译不过”一致，改完请保留一条变更记录。

### v1.1.4 编译风险（只改 `H264VideoPipeline.swift`）

1. **NSLock / struct 初始化**：`PendingAccessUnit` 三个成员按 `accessUnit/isKeyframe/generation`
   顺序传入；`inputStateLock.lock()/unlock()` 成对，锁内没有 decode。若 Swift 6 并发
   （虽然本工程 `SWIFT_STRICT_CONCURRENCY=minimal`、Swift 5 模式）报捕获/隔离错误，
   可把共享状态封装进一个 `@unchecked Sendable` 的小盒子类，但不要改变“锁内不 decode”。
2. **`reset()` 持锁时 `queue.async`**：这是刻意的入队顺序保证（reset 的 teardown 必须
   先于新一代 worker）；`resetOnQueue()` 不获取 `inputStateLock`，所以不会死锁。
   若 Xcode 静态检查提示在锁内捕获 `self`，可改为在锁内计算并捕获 `[weak self]` 的
   独立 block 变量后再入队；不要先解锁再入队（会丢失代际屏障）。
3. **worker 释放/gen 比较**：`drainAccessUnits(for:)` 里 `generation != accessUnitGeneration`
   是正常 path；旧 worker 必须直接 return，不能把新一代的 `workerBusy` 置 false。
   若逻辑 review 发现问题，先看这一分支。
4. **`reset()` 与 model 顺序**：model 仍先 `streamClient.stop()`（同步），再
   `pipeline.reset()`；旧网络回调已停，reset 的即时代际 bump 让旧 worker 退出。
   新流 submit 由 `connectNow` 后面的 `streamClient.start` 发起，两者不会乱序。
5. 只改了 `H264VideoPipeline.swift`、`project.yml`、`README.md`；未动
   `H264StreamClient` 拆包/视频格式。若 Xcode 报其它文件错误，应不是本次引入。

### v1.1.2 编译风险（本次改动很小）

1. `H264StreamClient.start(endpoint:quality:)` 签名已改；model 的唯一调用处已改为
   `streamClient.start(endpoint: endpoint, quality: videoQuality)`。若 Xcode 报
   missing argument，搜索是否还有旧 `start(endpoint:)` 调用。
2. `VideoQuality` 枚举（`standard="max"`, `ultra`, `smooth="lite"`）与
   `ForEach(VideoQuality.allCases)` + `.tag(quality)` 的分段 Picker；`VideoQuality`
   未显式声明 `Hashable`，但无关联值的 String raw-value enum 自动满足 Hashable/Equatable。
   若 Picker 选择不更新，检查 Binding `get/set` 是否被 SwiftUI 优化；可改 `@State` 草稿。
3. `SettingsView` 新分段 Picker 标签较长，iPad Form 宽度下可能自动缩字/换行；纯视觉，
   不影响编译。
4. **运行时**：ultra=2560×1440@60 H.264 level 5.1 在 A10 上未实测；若
   `VTDecompressionSessionCreate` 失败会反复重连，需手动切回 1080p。当前无自动降级。
5. 切换画质会调用 `connectNow()`，因此会同时重启状态轮询和（若已开启）音频流；
   原视频 task 在 `connectNow` 开头被 `streamClient.stop()` 同步停止并由
   `pipeline.reset()` 清解码器，不会并存两条原生视频流。

### v1.1.1 仍保留的编译风险（未变代码）

1. **`KeyboardPanelView.swift` 新增 UIKit 类与闭包/状态**：`KeyboardKeyUIView` 的
   `Timer` 闭包、`makeRepeat` 返回可选 closure、`makeRepeat: { self.makeRepeatAction(for:) }`
   对 View struct + @State 的捕获；`KeyboardKeyCap` 内 `isPressed` 状态写入。
   若 Swift 6 并发或 capture 报错，改成 `@StateObject` 控制器/给闭包加 `@MainActor`，
   不要改变“touchesBegan 即发、0.40s/35ms 连发”的时序。
2. **`UITextField` / `UITextFieldDelegate` 的 selector 与 IME 字段**：
   `#selector(Coordinator.editingChanged(_:))`、`markedTextRange`、`smartQuotesType`/
   `smartDashesType`/`smartInsertDeleteType`/`returnKeyType`、`attributedPlaceholder`。
   若 selector 报找不到，把 Coordinator 方法标 `@objc`（已是）并检查 nested type 名。
3. **`KeyboardPanelView` 的 GeometryReader/Lazy 布局与 SwiftUI 类型推断**：
   `ForEach(keyboardRows)` + `GeometryReader` + 动态权重 `frame(width:)`；行内闭包
   较多。若 “unable to type-check”，把 `keyboardRow`/`keyCap` 拆成独立 View。
4. **手柄透传的 `point(inside:with:)` 与 UIKit/SwiftUI 混合**：
   `GamepadJoystickUIView`/`GamepadTouchUIView` 重写 `point(inside:with:)`，
   装饰层 `.allowsHitTesting(false)`；`RemoteRootView` 移除 `!isGamepadVisible` 条件。
   若触摸仍被遮挡，先确认 `GamepadOverlayView` 的 `VStack` 没有全屏 background、
   `.contentShape` 或 `Color.clear` 拦截，并把 `.allowsHitTesting(false)` 明确加在
   Spacer/容器之外的装饰元素上（不要加在有可交互子视图的父容器上）。
5. **`TextInputSheet` 的 sheet 与键盘 overlay 状态联动**：根视图新增
   `isTextInputPresented` 第 4 个 `.sheet`、多个 `.onChange(of:)` 关闭 overlay。
   若 sheet 弹出冲突/不弹出，改为单一 enum `.sheet(item:)` 管理；
   `StreamingTextFieldView` 的 `Coordinator` 合成类型若报错，提到文件作用域。

### 仍保留的 v1.1.0 风险

AVAudioEngine/AVAudioSession 参数类型、`.fileImporter` 的 `[URL]` 结果重载、
`UIActivityViewController` 分享、`@Published` 初始化/访问级别等 v1.1.0 风险仍在；
本次没有改动相关声学/文件逻辑，只补了上传 Content-Length/实际保存名。
