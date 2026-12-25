# iPad 原生客户端协议核对报告（`/api/h264` · 认证 · 输入）

> 范围：只读核对 `lib/remote-server.js`、`lib/h264-stream.js`、`web/app.js`（2026-12-25 当前快照；下文行号均为该快照行号）。
> 为确认 0..1 坐标落到像素的语义，另只读旁证了 `lib/input-helper.js` 与 `native/DeskCast.cs`（文中已注明）。
> 本报告只新建本文件，没有改动任何现有文件。路径均相对 `G:\DSH工作区\手机操控电脑\`。

---

## 0. 速查结论

| 问题 | 结论 |
|---|---|
| `/api/h264` 参数 | `GET /api/h264?q=<ultra\|max\|high\|lite>`；缺省/非法一律 `max`。`t` 只是客户端缓存破坏参数，服务端不读。无 w/h/cursor（那是 `/api/screen`）。 |
| 认证 | **`?k=` 对 `/api/*` 无效**。可用 `Cookie: dsh_pc_session=<HMAC>` 或 `x-phone-control-pair: <pairToken>`。原生推荐后者，每个请求都带。 |
| 响应 | `200 application/octet-stream` 无限流；每帧 `uint32BE len + uint8 flags + len 字节 Annex-B AU`。**没有** NAL 级 length prefix、没有 avcC、没有容器、没有时间戳。 |
| AU 内容 | 每 AU 以 AUD（`00 00 01 09`）开头；keyframe 内带 SPS/PPS（QSV 在 IDR 前重复输出），可能还有 SEI。`flags` bit0=1 表示含 type 5。 |
| 帧率/编码 | 四档均目标 60 fps；H.264 Baseline（profile_idc 66，constraints 0x00），无 B 帧；`max` 1920×1080 L4.2，`ultra` 2560×1440 L5.1，`high` 1600×900 L4.2，`lite` 1280×720 L4.2。 |
| GOP | 四档都是 **6**（`-g 6`），60 fps 下约 0.10 s 一个 IDR ⇒ 加入/恢复最多等约 100 ms。 |
| 时基 | 线上**无 PTS/DTS**。Web 端用合成时间戳 `seq * 16666 µs`。原生客户端也必须自造单调时间戳。`/api/h264` 是纯视频（`-an`），声音在独立的 `/api/audio`。 |
| 输入坐标 | JSON number，**0..1 归一化**（相对整个桌面屏幕，不是视频像素，也不是 UI 点）。服务端校验 `0 ≤ x,y ≤ 1`，helper 映射为 `round(u*(screenW-1))`。 |
| 单击 | 一个请求：`{"type":"tap","x":..,"y":..,"button":"left"}`（`click` 是别名；右键用 `button:"right"`；双击可发 `type:"double"`）。 |
| 拖动 | `down` → 若干 `move` → `up`（各带 `button:"left"`）；`down` 后在 3.5 s 内无 `move` 会被服务器自动松开。 |
| 滚轮 | `{"type":"scroll","x":..,"y":..,"delta":Int}`；正数=滚轮向上（内容向下滚），负数=向下；服务器 clamp 到 ±30，0 为 no-op。 |
| 输入限流 | 服务端全局令牌桶：容量 160、持续补充 80 次/秒；超了 429 `rate-limited`。`release`/`ptt-up`/`emergency-stop` 不消耗。 |
| 头/认证 | 输入请求：`Content-Type: application/json` + 上面两种认证任选其一。**不需要**额外 CSRF header；只有 `Origin` 存在且其 host 与 `Host` 不符才 403。 |
| 暂停 | `paused=true` 时除 `release`/`ptt-up`/`emergency-stop` 外所有输入 423（`code:"paused"`，带 `pausedBy`）。视频流不受暂停影响。 |
| SSE/MSE | iOS Safari 默认走 `/api/h264-mse`（fMP4 → `<video>`/MediaSource，AVFoundation 硬解），与 `/api/h264` 是完全不同的线格式与背压策略，见 §5。 |

---

## 1. 端点、参数、认证与响应

### 1.1 URL 与 q 档位

```
GET http://<host>:8791/api/h264?q=max&t=1735112345678
x-phone-control-pair: <pairToken>          ← 推荐（或 Cookie）
Accept-Encoding: identity
```

- 路由：`remote-server.js:1214-1217`（仅 GET；其它方法 405 JSON）。
- `q`：`_profileQuality()` 读 `url.searchParams.get('q') || 'max'`，只有本实例 `h264Profiles` 的自有键才算数，否则回退 `'max'`（`remote-server.js:1422-1425`、`360-363`）。取值为区分大小写的 `ultra` / `max` / `high` / `lite`。
- `t`：Web 端每次用 `Date.now()` 当缓存破坏参数（`app.js:1436`），**服务端不读取**；`cache:'no-store'` 是 fetch 选项。
- `/api/h264` **不读** `w`、`h`、`cursor`；这些只属于 JPEG 的 `/api/screen`（`remote-server.js:1494-1497`）。注意 `/api/screen?q=` 是 20..95 的 JPEG 质量数字，而 `/api/h264?q=` 是档位名字，别混。
- 每个档位是**独立的 `H264Streamer` 实例/独立 ffmpeg 进程**（`remote-server.js:358-365`）；切换 q = 换 URL 重新 GET。旧连接断开后若该档位无其它客户端，1.5 s 后停编码器（`h264-stream.js:166-187`）。同一档位多客户端共享一个编码器（fan-out）。

### 1.2 认证（三种入口，别弄错）

`COOKIE_NAME='dsh_pc_session'`，`SESSION_MESSAGE='dsh-phone-control-session-v1'`，`PAIR_HEADER='x-phone-control-pair'`（`remote-server.js:55-57`）。

**(a) 推荐：每个请求带 header**

```
x-phone-control-pair: <pairToken>
```

`_mobileAuthorized()` 先验 cookie，再验这个 header，各自用 `timingSafeEqual` 等值比较（`remote-server.js:1018-1024`、155-160）。对 `/api/h264`、`/api/status`、`/api/input`、`/api/audio` 等所有 `/api/*` 都有效。pairToken 是 48 位小写 hex（`randomBytes(24).toString('hex')`，`985-986`；读取时接受 `/^[a-f0-9]{32,128}$/i`，`423`）。

**(b) Cookie**

```
Cookie: dsh_pc_session=<base64url(HMAC-SHA256(key=pairToken, message="dsh-phone-control-session-v1"))>
```

- 算法见 `remote-server.js:444-446`：`createHmac('sha256', this.pairToken).update(SESSION_MESSAGE).digest('base64url')`。即 **HMAC 的 key 是 pairToken，message 是固定字符串**，结果 base64url（无 `=` 填充）。
- 服务器签发头（`1014-1016`）：`dsh_pc_session=<encodeURIComponent(value)>; Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000`，没有 `Secure`（所以 HTTP 也能带）。Max-Age 2592000 s = 30 天。
- 获取 cookie 的两种方式：
  - `POST /api/pair`，`Content-Type: application/json`，body `{"token":"<pairToken 或完整配对链接>"}`；服务器若发现 token 是一个可解析 URL 就取其中的 `k`（`1116-1134`）。成功 `200 {"ok":true}` + `Set-Cookie`；错误 `401 {"ok":false,"code":"bad-token",...}`。同一 IP 5 分钟内失败 12 次 → `429 rate-limited`（`1272-1288`）。`/api/pair` 本身不需要认证。
  - `GET /?k=<pairToken>` → `302 Location: /?paired=1` + `Set-Cookie`；不匹配 → `302 /?invalid=1`（`1066-1081`）。**只有路径为 `/` 时**才处理 `k`；`/index.html?k=` 不走这个分支。
- Swift 可直接用 CryptoKit 复算（可选）：`HMAC<SHA256>.authenticationCode(for: Data("dsh-phone-control-session-v1".utf8), using: SymmetricKey(data: Data(pairToken.utf8)))` → base64url。

**(c) `?k=` 对 API 无效**

`_mobileAuthorized` 不读 query。`GET /api/h264?k=<pairToken>` **没有** cookie/header 时返回 `401`。`k` 只被 `GET /` 消费（并换成 cookie）。因此原生端要么先 `POST /api/pair` 拿到 cookie，要么直接用 header（更简单）。

**认证失败与令牌轮换**

- 未认证（除 `/api/pair`、`/api/logout` 外所有 `/api/*`）：`401 {"ok":false,"code":"auth","message":"需要重新配对：扫码或输入配对令牌"}`；若请求带了 cookie，还附带清除 cookie 的 `Set-Cookie`（`1152-1155`）。`/api/status` 也会 401（Web 用它判断是否已配对，`app.js:3345-3361`）。
- 桌面端点「刷新配对」→ `rotatePairToken()`（`984-995`）：生成新 pairToken、重算 cookieValue、**主动 `closeClients` 掉所有 `/api/h264` 与 `/api/h264-mse` 连接**（HTTP body 直接结束，不发任何应用层标记）。之后旧 token/cookie 全部 401。客户端看到「流 EOF → 重连 → 401」应进入重新配对 UI。

### 1.3 `/api/h264` 响应

`_serveH264()`（`remote-server.js:1427-1457`）：

```http
HTTP/1.1 200 OK
content-type: application/octet-stream
cache-control: no-store, no-cache, must-revalidate
pragma: no-cache
connection: keep-alive
x-accel-buffering: no
x-video-codec: avc1.42002A
x-video-width: 1920
x-video-height: 1080
x-video-fps: 60
x-video-transport: h264-annexb
Transfer-Encoding: chunked          ← Node 自动；没有 Content-Length
```

- `x-video-codec/width/height/fps` 是**档位配置值**（`streamer.codec/width/height/fps`），不是探测值；width/height/fps 与 §2 表一致。`x-video-codec` 对 `ultra` 是 `avc1.420033`，其余是 `avc1.42002A`（`remote-server.js:39-42`）。**最终以 SPS 为准**；header 可用于快速校验。
- 写完头后 `res.flushHeaders()`，`req.socket.setNoDelay(true)`、`req.socket.setTimeout(0)`（`1449-1453`）。随后 `addClient(req,res)`。
- 认证先于这一切完成（`_handleApi` 1152 行统一拦截）。所以未认证得到的是普通 JSON `401`，不是流。
- 前置失败：ffmpeg 文件不存在 → `503 {"ok":false,"code":"h264-unavailable","message":"H.264 编码器（ffmpeg）未就绪，已回退普通画面"}`（`1430-1436`）。注意：`available()` 只检查 exe 存在；若 `addClient` 里 spawn 失败，**头已经 200 写出**，随后流直接结束（空 body）。原生端必须对「200 但长时间无帧 / 立刻 EOF」做超时重连。
- 其它 HTTP 错误都是 JSON：`401`、`405`、`404 {"code":"not-found"}`、`500 {"code":"internal"}` 等（`1114-1269`、`1099-1104`）。
- 暂停（`paused`）**不影响**视频流，只影响输入。
- 服务器不设置 CORS 头（原生客户端用不到）；无 gzip。

### 1.4 线格式（`h264-stream.js`）

每个客户端收到的 body 是连续拼接的「包」，**每个包 = 5 字节头 + 一个完整 Annex-B access unit**：

```
偏移  长度   值
+0    4      uint32 big-endian  N = AU 的字节数（不含这 5 字节头）
+4    1      flags：bit0 = 1 → 本 AU 是 keyframe（含 VCL NAL type 5）；其余 bit 恒为 0
+5    N      Annex-B access unit，以 AUD 开头（00 00 01 09）
```

来源：`h264-stream.js:240-253`（`header.writeUInt32BE(au.length,0); header[4]=key?1:0; res.write(header+au)`）、`9-13` 顶部注释。

**具体要点**

- **AU 内部是 Annex-B 起始码**（`00 00 01` 或 `00 00 00 01`），**不是** AVCC 的 NAL 长度前缀；没有 `avcC`/DESCRIPTION 之类的带外配置；SPS/PPS 只能从 AU 内拿到。
- **AUD**：拆分器固定以 `AUD = Buffer.from([0,0,1,9])` 作为切分标记（`21`、`220-238`）。每个发出去的 AU 都以该 4 字节 `00 00 01 09` 开头，AUD 也计入 N（`_emitAccessUnit(au)` 收到的 au 从 `start`（AUD 的位置）切到下一个 AUD 之前，`227-231`）。
  - 细节：ffmpeg 常输出 4 字节起始码 `00 00 00 01 09`，`indexOf(AUD)` 会命中其中第 2 个字节起的位置，于是**上一个 AU 末尾可能多带一个 `00`**，而本 AU 以 3 字节起始码开头。所以客户端扫描起始码要同时接受 3/4 字节，并在判断 NAL 前**去掉尾部零字节**（Web 的 `annexBNals` 就在末尾 `while bytes[end-1]===0 end-=1`，`app.js:1266-1289`）。不能假设 AU 是 4 字节对齐的。
  - 拆分器只在 AU 长度 `> 5` 时发出（`229`）。
- **AU 里通常是什么**：`AUD(9)` + 可选 `SPS(7)`、`PPS(8)` + 可选 `SEI(6)` + 一个或多个 VCL slice（`5`=IDR、`1`=non-IDR）。`h264_qsv` + `-aud 1` 会在每个 IDR 前重复输出 SPS/PPS（`h264-stream.js:11-12`、`93-95` 的注释说明）。Web 的 Safari 路径也确实是从收到的 keyframe 里 `find(type==7/8)` 来配置解码器（`app.js:1533-1562`）。
  - **服务端 JS 本身不解析/不校验/不缓存 SPS/PPS**：它们存在与否完全取决于编码器输出。因此原生客户端必须自证「这个 IDR 包里有没有 SPS/PPS」，不能仅凭 `flags&1` 就假定配置齐全。
- **keyframe 判定**：服务端用 `hasVclType5(au)` 扫 `\x00\x00\x01` 后一字节 `&0x1f == 5`（`287-292`、`241`）。`flags` 的 bit0 就是它。客户端应同时以「flags bit0」和「AU 内确实有 type 5」作为同步点；两者理论一致。
- **没有时间戳 / 帧号 / 序列号**：头只有 len 和 flags；没有 `pts`、`dts`、`duration`。AU 内可能有 SEI，但服务端不解析、也不保证其中带定时信息。帧率只是编码目标（§2）。
- **没有长度上限检查在服务端**，但 Web 端把 `len<=0 || len>4*1024*1024` 当协议错（`app.js:1528`）。原生也应对 `len` 设上限（例如 4 MiB，或更保守 2 MiB）并丢弃/重连。
- **HTTP chunk 边界无关**：Node 对每个包 `res.write(packet)`（`275`），TCP/HTTP 分块可能任意切割或合并——可能把 5 字节头切开、把 AU 切开。URLSession 交给你的是**去掉 HTTP chunked 编码后的 body 字节流**，仍必须自己按 `5+N` 重新累积。反过来，`res.write` 一次调用也不保证就是一个 URLSession 回调。
- **首包与断档**：新客户端 `needKey=true`（`169`），服务器会**丢弃非 key 帧直到下一个 IDR**（`268-273`）。因此客户端收到的第一帧应当是 keyframe；但客户端仍应先校验。若某客户端 `res.writableLength > 1500*1024`（Node 发送缓冲），服务器把该客户端 `needKey=true` 并丢帧，**直到下一个 keyframe**（`262-273`）；连接不断，也没有任何应用层提示。于是收到的序列可能在未知位置缺帧，**下一次你收到的帧会是 IDR**（这时候 SPS/PPS 又随包出现）。
- **编码器异常退出**：已有客户端时，HTTP 响应**保持打开**，500 ms 后重启 ffmpeg；新编码器输出从新的 IDR/SPS 开始（`145-161`）。同一连接内可能出现新的 SPS/PPS。没有“重置”标记，只能靠 SPS/PPS 变化 + IDR 识别。
- **生命周期**：最后客户端 `close` 后 1.5 s 停 ffmpeg（`171-182`）；期间新客户端会取消该定时器（`168`）。服务停止/刷新配对令牌/编码器不可用会直接结束响应。
- **每个 q 档位一个编码器**：共享给该档位所有客户端（`255-282` 对 `this.clients` 循环）。

---

## 2. 时基、编码、分辨率、SPS/PPS 变化

### 2.1 四档参数（`remote-server.js:38-43`，经 `...p` 传给 `H264Streamer` 构造器 `358-363`）

| q | 分辨率 | fps | H.264 level / codec 串 | GOP | bitrate / maxrate / bufsize |
|---|---|---|---|---|---|
| `ultra` | 2560×1440 | 60 | 5.1 / `avc1.420033` | 6 | 8M / 12M / 12M |
| `max`（默认） | 1920×1080 | 60 | 4.2 / `avc1.42002A` | 6 | 6M / 8M / 8M |
| `high` | 1600×900 | 60 | 4.2 / `avc1.42002A` | 6 | 4M / 6M / 6M |
| `lite` | 1280×720 | 60 | 4.2 / `avc1.42002A` | 6 | 2M / 3M / 3M |

- 编码：`h264_qsv`（Intel QuickSync），`-preset veryfast -async_depth 1 -aud 1 -profile:v baseline -level:v <level> -bf 0 -g 6 -b:v ... -maxrate ... -bufsize ... -f h264 pipe:1`（`h264-stream.js:99-109`）。输入是 `gfxcapture` WGC 抓屏 `max_framerate=60 capture_cursor=1`（`102`），`-an` **无音频**（`103`）。
- 桌面源是 1920×1080；`ultra/high/lite` 用 lanczos 缩放到目标尺寸（`96-98`），高于原生只是插值，没有新增细节。
- profile：**Baseline**（`-profile:v baseline`，SPS 里 profile_idc 66），constraint flags 输出为 0x00（注释特别说明 QSV 不写 0xC0；`93-95`、`30`），所以 codec 串是 `avc1.42002A` / `avc1.420033`。`-bf 0` ⇒ **无 B 帧**、无重排，解码顺序=显示顺序。level 4.2（1080p60）或 5.1（1440p60）。
- `H264Streamer` 构造器默认 `gop=30`（`24`）但四档显式传 `gop:6`，所以线上就是 GOP 6。60 fps 下每 6 帧一个 IDR ⇒ 约 10 个 keyframe/秒；**加入/重连/跳帧恢复的最坏等待约 0.10 s**。
- 实际帧率未必正好 60：`h264-stream.js` 的参数里**没有** `-r` / `-fps_mode cfr`（对比 MSE 编码器 `mse-stream.js:102-103` 有 `-fps_mode cfr -r 60`）。`getStatus().fps` 只是从到达时间估算（`58-76`），`/api/status` 普通视图也不返回它（admin 才会返回 `h264/h264Mse` 状态，`remote-server.js:921-922`）。因此把 60 fps 当「名义帧率」，不要把它当墙上时钟。

### 2.2 时间戳：线上没有，客户端必须自造

- `/api/h264` 的 5 字节头里没有任何时间字段；ffmpeg 输出的是裸 H.264 ES（`-f h264 pipe:1`），也没有容器。
- Web 端（WebCodecs 路径）给每包造：`timestamp: seq * 16666, duration: 16666`（微秒），`seq` 是**收到的包计数**，key/delta 都自增（`app.js:1570-1575`、`1582-1587`，`seq += 1` 在 1589）。这隐含 CFR 60 fps 的假设，仅用于给解码器单调 PTS/排序。
- 原生做法（二选一，均可行）：
  1. 用合成计数器：`CMTime(value: Int64(index) * 1000, timescale: 60000)`（步长 1/60 s），或 `index * 16666` µs。保证单调递增、duration 用 1/60 s。
  2. 用到达时的 host 时钟：在包到达时取 `CMClockGetTime(CMClockGetHostTimeClock())` 作为该样本的 PTS。抖动不影响「立即显示」模式，但更贴近真实墙钟。
- **不要把合成 PTS 当作音视频同步基准**；没有音频在这个流里（见 2.4）。
- keyframe 的 `flags&1` 可以用于 `kCMSampleAttachmentKey_NotSync` 的取反；因为没有 B 帧，`decodeTimeStamp` 可留 `.invalid`（或等于 PTS）。

### 2.3 SPS/PPS 与「变化」时该做什么

编码器输出每 IDR 前重复 SPS/PPS 是为了让晚加入/重连客户端无需带外配置即可开始（`h264-stream.js:9-13`）。客户端应：

1. **每个 keyframe AU** 解析出 SPS(7)/PPS(8)（保留**不含起始码、去尾部零**的 NAL 负载）。可能只有一个 SPS、一个 PPS；按出现的最后一个/按类型收集，做好重复与多参数集容错。
2. 与当前 `CMVideoFormatDescription` 的参数集逐字节比较（或直接比较缓存 `sps`,`pps` 的 Data）：
   - 相同 → 继续用现有 format；IDR 可以直接解码，**不需要 flush**。
   - 不同／首次 → 用新的 SPS+PPS 重建 format description（`CMVideoFormatDescriptionCreateFromH264ParameterSets(..., nalUnitHeaderLength: 4)`）。这是**格式切换点**：丢弃尚未提交的旧格式样本（`layer.flush()`），从这个 keyframe 开始用新 format 喂；必要时重置 PTS 序列但保持单调（更简单：全局计数器不重置）。
3. 若 keyframe 里**没有** SPS/PPS：
   - 已有 format → 仍可用旧 format 解码该 IDR（仅当确认编码参数未变）；若解码错误则进入「等下一个带 SPS/PPS 的 IDR」。
   - 首次连接没有任何 format → 不能配置解码器，只能继续等下一个 keyframe；长时间拿不到就重连。
4. **何时会变化**（按代码推导）：
   - 用户切换画质档 → Web 是终止旧请求 + 新开 `GET /api/h264?q=新档位`（`app.js:1611-1643`）；对新连接而言就是一个全新流（首帧是 IDR+SPS/PPS）。旧档位连接断开 1.5 s 后旧编码器停止。原生客户端若想无缝：先开新流、拿到新格式的第一帧再关旧流（注意短时并存两个编码器会吃 CPU）。
   - 编码器中途崩溃后自动重启（`h264-stream.js:145-161`）→ **同一条 HTTP 响应**内 SPS/PPS 可能变（通常分辨率和档位没变，SPS 字节可能相同）→ 用上面第 2 条处理。
   - 服务器背压跳帧 → 下一个收到的通常是 IDR（SPS/PPS 随包），format 未变则直接解。
   - 刷新配对令牌 → 连接被 `closeClients` 直接结束（`remote-server.js:990-991`），需要重连（而且旧 token 会 401）。
   - 服务器/插件停止 → EOF。
5. 还有 `x-video-codec/width/height` 与 SPS 可能出现的「不一致」：以 SPS + `CMVideoFormatDescriptionGetDimensions` 为准；header 仅作初始 UI 尺寸提示。若 SPS 的 profile/level 不被设备硬解支持（`ultra` 的 1440p60@L5.1 是首要嫌疑），应回退到 `max`/`high` 而非反复重连同一档位。

### 2.4 音频（`/api/h264` 不含）

- `/api/h264` 的 ffmpeg 参数有 `-an`（`h264-stream.js:103`），**没有音频轨、没有音频时间戳**，不要在这个流里找音频。
- 系统声音另有端点 `GET /api/audio`（同一认证）：`content-type: application/octet-stream`，header `x-audio-format: pcm_s16le`、`x-audio-rate`、`x-audio-channels`，body 是裸 PCM 字节流（`audio-stream.js:102-114`、`1-11`）；也没有容器时间戳。
- 因此 A/V 没有共享时基。原生端若要声音：另开 `/api/audio` 用 AVAudioEngine/AVAudioPlayerNode 播 PCM，视频走 `/api/h264` 的 `AVSampleBufferDisplayLayer` 立即显示模式；同步只能「各自尽快、以到达时间对齐」，不要企图靠 `/api/h264` 的合成 PTS 做精确 lip-sync。

---

## 3. 输入 API（`POST /api/input`）

### 3.1 通用约定

- 端点：`POST /api/input`，认证同 §1.2（cookie 或 `x-phone-control-pair`）。`Content-Type: application/json`，body JSON ≤ **24 KiB**（`readJson(req, 24*1024)`，`remote-server.js:1254`；超了 413 `body-too-large`）。
- 路由 `remote-server.js:1243-1268`；`_handleInput` 在 `1584-1720`。
- **不需要**额外的 CSRF header；请求**不要带** `Origin`（若带，则其 host 必须等于 `Host`，否则 `403 {"ok":false,"code":"origin",...}`，`1246-1253`）。URLSession 默认不带 Origin，正合适。
- 成功：`200 {"ok":true}`（`sendJson(res,200,{ok:true,...result})`，`_handleInput` 的 result 基本是 `{}`）。失败：`{"ok":false,"code":"...","message":"中文"}`，HTTP 4xx/5xx。
  - `401 code:"auth"`（见 §1.2）
  - `423 code:"paused"`，带 `pausedBy`（`remote-server.js:1258-1264`）→ 原生应弹暂停提示并停发
  - `429 code:"rate-limited"`，message「操作太快了，请稍后再试」（`1602`）
  - `400 code:"bad-type"|"bad-coordinate"|"bad-button"|"bad-modifiers"|"bad-key"|"bad-body"|"bad-text"|"empty-text"` 等
  - `413 text-too-long`（text > 2000）、`body-too-large`
- Web 端所有输入用**单一 promise 链**顺序发送（`inputChain = inputChain.then(run, run)`，`app.js:1647-1651`），`fetch` 带 `cache:'no-store'`。原生端同样应串行化（见 §4.5）。

### 3.2 payload 字段总表

| `type` | 必填字段 | 可选字段 | 服务器行为（对应 helper） |
|---|---|---|---|
| `tap`、`click`（等价） | `x`,`y` | `button`（`left` 默认/`right`/`middle`） | `helper.click(x,y,button,1)`：先把光标移到坐标，左键按 18 ms 松开（`remote-server.js:1608-1616`；`DeskCast.cs:554-566`） |
| `double` | `x`,`y` | `button` | `helper.click(...,2)`（`1617-1624`） |
| `down` | `x`,`y` | `button` | 若已有拖拽先结束它；`helper.down(x,y,button)`；记 `this.drag={button,x,y,lastAt}`（`1625-1634`） |
| `move` | `x`,`y` | `button`（被忽略，但 Web 还是带了 `left`） | `helper.move(x,y)`；若 `this.drag` 存在则把 `drag.x/y/lastAt` 更新为该点（`1635-1646`） |
| `up` | `x`,`y` | `button`（被忽略，用 `down` 时记下的 button） | **只有 `this.drag` 存在才动作**：`_endDrag(x,y)`→`helper.up(x,y,drag.button)`；否则无事发生但仍是 200 `{ok:true}`（`1647-1655`、`1553-1558`） |
| `scroll` | `x`,`y`,`delta` | — | `delta` 先 `clampInt(body.delta,0,-30,30)`（缺省/NaN→0）；`delta!=0` 时 `helper.wheel(x,y,delta)`，否则 no-op（`1656-1665`） |
| `key` | `key`（VK 名） | `modifiers:["ctrl","alt","shift","win"]` 子集 | 一次按下并抬起 `helper.key(vk,mods)`（`1666-1674`；VK 表 `86-123`） |
| `key-down` / `key-up` | `key` | — | 按住/抬起（`1675-1690`）；松键兜底靠 `release` |
| `text` | `text`（string，1..2000 字符） | — | `helper.text(text)`（`1701-1709`） |
| `ptt-down` / `ptt-up` | — | — | 按下/松开 Ctrl+Q（`1691-1700`）；`ptt-up` 在暂停/限流检查之前，永远生效（`1596-1601`） |
| `release` | — | — | `_releaseInput()`：若有拖拽先 `up`，再 `helper.release()` 释放全部鼠标键/修饰键；**暂停和限流也放行**（`1592-1595`、`1544-1551`） |
| `emergency-stop` | — | — | `pause('mobile')` 并返回 `{paused:true,emergency:true}`；在暂停和限流检查之前（`1587-1590`） |

字段校验细节：

- `x`,`y`：`_num` 用 `Number(value)`，要求有限且在 **[0,1] 闭区间**，否则 400 `bad-coordinate`（`1560-1564`）。发 JSON number（别发字符串）；不要乘成像素。
- `button`：缺省/null → `left`；只接受 `left|right|middle`（`1566-1570`）。
- `modifiers`：必须是数组（缺省/null 视为 `[]`）；每项 `String(...).toLowerCase()` 后要在 `{ctrl,alt,shift,win}` 中；去重；否则 400（`1572-1582`、`125`）。
- 未知的 type → 400 `bad-type`。未知的多余字段一律被忽略。
- `key` 名是 `VK` 表的键：`Escape Tab Enter Backspace Delete Insert Space ArrowLeft/Up/Right/Down Home End PageUp PageDown PrintScreen Pause CapsLock ContextMenu Backquote Minus Equal BracketLeft BracketRight Backslash Semicolon Quote Comma Period Slash`，以及 `A`–`Z`、`0`–`9`、`F1`–`F12`（`86-123`）。不在表里 → 400 `bad-key`。

### 3.3 网页端从触摸到 `/api/input` 的真实 payload 序列

Web 的坐标：`normalizePoint(clientX, clientY)` = `clamp((clientX - stageRect.left)/stageRect.width, 0, 1)`、`y` 同理（`app.js:1721-1728`）。`stage` 是显示**整幅远端桌面画面**的元素，所以 0..1 相对的是**整个远端屏幕**。手势阈值都是 Web UI 自己的策略，服务器不管。

**单击（左键）** — 默认「滚动」模式或「拖动」模式下轻点（`app.js:2325-2348`）：

```json
{"type":"tap","x":0.5234,"y":0.3141,"button":"left"}
```

- 没有先发 `move`；`tap` 自己会把光标移过去。若 340 ms 内再次点且归一化距离 `< 0.04`，Web 改发 `{"type":"double",...,"button":"left"}`（`2334-2339`）。
- 右键：长按 540 ms 后松手 → `{"type":"tap",...,"button":"right"}`（`2069-2078`、`2328-2331`）；或用鼠标右键 / 触控板双指轻点 → `{"type":"tap", x:state.cursor.x, y:state.cursor.y, button:"right"}`（`2009-2017`、`2254-2258`）。
- 鼠标滚轮：`{"type":"scroll","x":..,"y":..,"delta":steps}`，`steps = clamp(-round(deltaY/110), -5, 5)`，为 0 时按方向补 ±1（`2377-2391`）。

**拖动（左键 down→move→up）** — 两种入口：`touchMode==='drag'` 时单指一移动（≥8 px）就进入（`2200-2209`）；默认 `scroll` 模式下长按 540 ms 后再移动（`2069-2078` → `2203-2209`）。

```
1) 越过阈值时（起点，可用手指起点）：{"type":"down","x":startX,"y":startY,"button":"left"}      app.js:2208
2) 移动中（节流 ≥16 ms；同时最多 1 个 move 在飞；未发的新点只保留最新）：{"type":"move","x":nx,"y":ny,"button":"left"}   app.js:1838-1872、1867
3) 松手：先补一个末点 move，再 up：
   {"type":"move","x":nx,"y":ny,"button":"left"}
   {"type":"up","x":nx,"y":ny,"button":"left"}                                             app.js:2312-2318
```

取消/被打断（`pointercancel`、页面隐藏、blur、暂停）时发送 `{"type":"up","x":lastX,"y":lastY,"button":"left"}`（`1750-1756`、`2352-2375`、`3503-3516`、`3554-3566`），隐藏/卸载时 `fetch(..., {keepalive:true})` 发 `{"type":"release"}`（`1708-1717`、`3538`）。**最小可用拖动就是 down → (可选若干 move) → up**；只发 down/up 也能完成一次「按下并拖到终点」。

**滚动**（`delta` 符号已确认）：

- 单指上下滑（默认 scroll 模式）：按累计位移每 16 px 一步，`delta = clamp(-steps, -8, 8)`（`2216-2228`）。手指上滑 → 负 delta。
- 双指同向滑：`dy = avgY - lastAvgY`，`steps = trunc(dy/16)`，`delta = clamp(steps, -8, 8)`（`2129-2146`）。
- 服务器 `helper.wheel` 每步 `MOUSEEVENTF_WHEEL`，`mouseData = 120*sign`（`DeskCast.cs:568-590`）：**正 delta = 滚轮向上/内容向下滚，负 delta = 滚轮向下/内容向上滚**。范围 ±30（超了截断）；0 调用也返回 OK 但什么都不做。

**触控板模式运动**（可选，若要复刻）：手指移动是相对位移 → `state.cursor` 累加（`dx*1.15/max(120,rect.width)`）+ `{"type":"move","x":state.cursor.x,"y":state.cursor.y}`，22 ms 节流（`2152-2171`、`1906-1923`）；轻点 = `tap` 在 cursor 处；长按 540 ms 后 = `down` 在 cursor 处、移动发 `move`、松手前先 `move` 再 `up`（`2051-2062`、`2272-2282`）；双击 = `{"type":"double", x:cursor.x, y:cursor.y, button:"left"}`（`2286-2288`）。

**键盘/文字**：`{"type":"key","key":"Enter","modifiers":[]}`（`1699-1701`）；`{"type":"text","text":"..."}`（`1703-1705`）；发送文字后再发 Enter 是 Web 的 `handleQuickKey` 行为（`2409-2427`）。PTT：`{"type":"ptt-down"}` / `{"type":"ptt-up"}`（`2455-2458`、`2486-2501`）。

### 3.4 服务器侧的状态、时限、限流

- **拖拽状态**：只有 `down` 建立 `this.drag`（按钮 + 最近坐标 + `lastAt`）。`move` 在有拖拽时更新 `lastAt`；`up` 结束它。**`_tick` 每 1000 ms 跑一次**（`remote-server.js:488`），若 `now - drag.lastAt > 3500 ms` 自动 `_endDrag()` 在最后坐标松开（`1722-1729`）。⇒ 长时间按住不动会被松掉；需要保持按住时，每 <3.5 s 发一个 `move`（相同坐标也可以，`move` 会刷新 `lastAt`，`1638-1643`）。`scroll` 不会结束拖拽（`1603-1605` 的白名单里含 scroll）；`tap`/`double`/`key`/`text`/`ptt-*` 等任何其它类型到来时会先 `_endDrag()`。
- `down` 时若已有 drag → 先按旧位置松开旧的（`1626`）。`up` 不存在 drag 时是 no-op（`1650-1653`）。
- **限流**：`_consumeRate`（`1038-1046`）：令牌初始 140，上限 160，按 `elapsed_ms * 0.08` 补充 → 持续 **80 次/秒**。每次 `_handleInput` 在 paused 检查和三个豁免之后消耗 1 个令牌（`1602`）。`emergency-stop`/`release`/`ptt-up` 不耗令牌；`ptt-down` 会耗。**令牌桶是服务器实例全局的，所有客户端共享**。超了 → 429（`code:'rate-limited'`）。因此原生拖动别超过 ~60–70 次/秒，并做最新点合并（Web 用 16 ms，约 62.5 Hz，注释明确说要在 80/s 预算内，`app.js:1838-1845`）。
- **暂停**：`this.paused` 时除 `emergency-stop`（直接暂停）、`release`、`ptt-up` 外 → 423，`pausedBy` 会回给客户端（`1591`、`1258-1264`）。`/api/status` 的 `paused`、`pausedBy`、`canInput`（`remote-server.js:880-897`）可用于恢复 UI。
- 服务端**不**要求客户端在拖动过程中发 `button`（`move` 不看它）；但 Web 带了无害。

### 3.5 可用 `/api/status` 获取的会话信息（同认证）

`GET /api/status`（`remote-server.js:1157-1160`，普通视图 `871-897`）返回 `ok/version/running/paused/pausedBy/inputElevated/inputElevating/inputElevationError/screen{width,height}/cursor{x,y}/serverTime/addressCount/micSource/httpsPort/clients/canInput`。`screen` 是抓帧 helper 报告的实际屏幕尺寸（可能初始 0×0），`cursor` 是最近一次输入带过的归一化点（`1716-1718`）。Web 每 2500 ms 轮询一次（`app.js:608-611`）。

---

## 4. Swift 原生实现要点（从服务端格式直接推导）

### 4.1 URLSession：长连接读取

- 用 `URLSessionDataDelegate`（`didReceive response` / `didReceive data` / `didCompleteWithError`）或 iOS 15+ 的 `URLSession.bytes(for:)` 逐块读取。**不要**用 `dataTask` 等它整体结束（永不结束）。
- 请求：`GET http://<host>:<port>/api/h264?q=max`，带 `x-phone-control-pair`，`cachePolicy = .reloadIgnoringLocalAndRemoteCacheData`，`setValue("identity", forHTTPHeaderField:"Accept-Encoding")`。`URLRequest.timeoutInterval` 设大一点（例如 300 s；帧持续到达，默认 60 s 实际也够，但屏幕完全静止时以保守为好）；`URLSessionConfiguration.timeoutIntervalForResource` 默认 7 天，别设小。
- 在 `didReceive response` 里：`guard let http = response as? HTTPURLResponse`；`401` → 重新配对；`503` → 解析 JSON 的 `code`（`h264-unavailable`）后重试/提示；非 200 → 结束任务；200 再校验 `x-video-transport == "h264-annexb"`（可选），记录 `x-video-width/height/fps` 作为 UI 初值，然后才开始喂解析器。
- 网络/回调线程：delegate 队列设串行 `OperationQueue(maxConcurrentOperationCount: 1)`；解析与 CMSampleBuffer 构造都在这个队列（或专用串行队列）做，不要阻塞主线程。
- 重连前先 `cancel()` 旧 task；删掉旧 parser 状态（buffer、format、sps/pps、`waitingForKey=true`）。
- 认证用 header 无需关心 Cookie 存储；若复用 cookie，URLSession 默认会走 `HTTPCookieStorage`，但重定向/手动 header 混用容易踩坑——推荐 header。
- ATS / 本地网络：连 `http://<私网 IP>:8791` 是明文 HTTP。在 Info.plist 按需加 ATS 例外（`NSAppTransportSecurity` → `NSAllowsLocalNetworking` 或 `NSAllowsArbitraryLoads`），iOS 14+ 首次访问局域网还会弹本地网络权限，需要 `NSLocalNetworkUsageDescription`。Tailscale/私有地址同样受 ATS 约束。若用服务器的 HTTPS 入口（`httpsPort`，8793，自签 CA 可经 `/phone-control-ca.*` 获取）则是另一条路，不在本报告核对范围。
- 不要用 `WKWebView` 或 AVPlayer；直接把字节流喂 AVSampleBufferDisplayLayer 才是低延迟路径。

### 4.2 解析状态机

1. **累积缓冲**：`var buf = Data()`；每次 delegate 的 `data` 都 `buf.append`。用 `var off = 0` 读指针遍历，读完整包后 `off += 5 + n`，偶尔 `buf = Data(buf[off...]); off = 0` 压缩（别每包 `removeFirst`，也注意 `Data` 切片共享底层存储——跨回调持有前先拷贝）。
2. **取包**：
   ```
   while buf.count - off >= 5 {
       n = UInt32(buf[off])<<24 | UInt32(buf[off+1])<<16 | UInt32(buf[off+2])<<8 | UInt32(buf[off+3])
       guard n > 0, n <= 4*1024*1024 else { throw ProtocolError.badLength }   // 重连
       guard buf.count - off >= 5 + Int(n) else { break }                   // 等待后续 chunk
       flags = buf[off+4]
       au = Data(buf[(off+5) ..< (off+5+Int(n))])                           // 必须拷贝出独立 Data
       off += 5 + Int(n)
       handle(au, isKey: flags & 1 != 0)
   }
   ```
   分块是任意的（§1.4）；5 字节头也可能被拆开。`len` 用大端无符号解析（不要用有符号 `Int32`）。
3. **Annex-B 拆 NAL**：照 `app.js:1266-1289` 的算法——逐字节找 `00 00 01` 或 `00 00 00 01` 起始码（先判 3 字节，再判 4 字节），每段 NAL 负载**去掉末尾所有 0x00**，NAL 类型 `nal[0] & 0x1f`。不要假定起始码长度、不要假定 AU 以 4 字节起点对齐（§1.4 的 AUD 切法会留下尾部 `00`）。空负载忽略。
   - 要保留的类型：`7` SPS、`8` PPS、`5` IDR slice、`1` non-IDR slice；`6` SEI 可忽略（Web 的 AVCC 路径明确丢弃非 VCL，`app.js:1310-1318`）；`9` AUD 是分隔符。一个 AU 可能有不止一个 slice NAL（保持它们在 AU 内的顺序）。
4. **同步/恢复**：状态 `waitingForKey` 初始为 true。对每个包：先收 SPS/PPS；若 `waitingForKey`：只有 `isKey && 有 type 5` 才继续，否则丢弃；若尚未拿到可用的 format/SPS+PPS 就继续丢。收到有效 IDR 后清 `waitingForKey`，从这个 IDR 开始解。
5. 之后每个包都按顺序提交；一旦遇到 `flags` 非 key 却无法解码（layer 报错）→ 设 `waitingForKey = true`，`layer.flush()`，等下一个 keyframe（并重新检查 SPS/PPS）。
6. 服务端保证它跳帧后下一个发给你的就是 keyframe（§1.4），所以这里「丢弃到下一个 key」正好对齐服务器的行为。

### 4.3 用 SPS/PPS 建 `CMVideoFormatDescription` 与 AVCC `CMSampleBuffer`

- 拿到 SPS、PPS（不含起始码）后：
  ```
  CMVideoFormatDescriptionCreateFromH264ParameterSets(
      allocator: kCFAllocatorDefault,
      parameterSetCount: 2,
      parameterSetPointers: [spsPtr, ppsPtr],
      parameterSetSizes: [sps.count, pps.count],
      nalUnitHeaderLength: 4,              // ★ 与下面 AVCC 的 4 字节长度一致
      formatDescriptionOut: &formatDescription)
  ```
  把 `sps`/`pps` 的 `withUnsafeBytes` 指针在调用期间保持有效；`nalUnitHeaderLength: 4` 对应 AVCC 的 `lengthSizeMinusOne = 3`（Web 的 `buildAvcCDescription` 也写 `0xff`，`app.js:1291-1308`）。
- **AVCC 样本**：只把 VCL NAL（type 1、5）按顺序拼成 `[UInt32 big-endian nalLength][nal bytes] ...`（做法同 `app.js:1310-1331` 的 `avccSample`）。不要把这些 NAL 再带起始码；AUD/SPS/PPS 不进样本（它们通过 format description 提供）。可保留 SEI（加长度前缀）也可丢弃——最省事是只留 VCL。
- **CMBlockBuffer**：`CMBlockBufferCreateWithMemoryBlock(..., memoryBlock: nil, blockLength: avcc.count, ...)`，然后 `CMBlockBufferReplaceDataBytes(with: avccPtr, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)`；或者用 `NSMutableData`/`CFData` 承载（注意生命周期要活过 sample buffer——用 `CMBlockBufferCreateWithMemoryBlock` 的 `blockAllocator` 自带拷贝最安全）。
- **CMSampleBuffer**（每 AU 一个）：
  ```
  timing = CMSampleTimingInfo(
      duration:          CMTime(value: 1000, timescale: 60000),   // 1/60 s
      presentationTimeStamp: pts,                                // 合成，单调递增
      decodeTimeStamp:   .invalid)                               // 无 B 帧，解码顺序=显示顺序
  CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
      dataBuffer: block, formatDescription: formatDescription,
      sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
      sampleSizeEntryCount: 1, sampleSizeArray: [avcc.count], sampleBufferOut: &sampleBuffer)
  ```
  - `isSync = flags & 1 != 0`。非同步样本设附件 `kCMSampleAttachmentKey_NotSync = kCFBooleanTrue`；IDR 不设。也可以设 `kCMSampleAttachmentKey_DisplayImmediately`（立即模式一般不需要）。
  - 每个样本都带 formatDescription（IDR 时若 SPS/PPS 变了就用新 desc）；`CMVideoFormatDescriptionGetDimensions` 能拿到 SPS 里的真实宽高，可与 `x-video-width/height` 对照。
- 可选：若想显式 `VTDecompressionSession`（用 `kCMVideoCodecType_H264`、`kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder`）→ 解出 `CVPixelBuffer` 再 `CMSampleBufferCreateReadyWithImageBuffer` 交给显示层或用 Metal 画。**最省事的是把压缩 CMSampleBuffer 直接 `enqueue` 给 `AVSampleBufferDisplayLayer`，由它内部调 VideoToolbox 解码**；两条路都需要同一个 format description 和 AVCC 样本。
- 性能：每 chunk 用 `autoreleasepool`；避免每帧 `Data` 多次拷贝（可以在消费完后复用缓冲区）；60 fps × 约 10–30 KB/帧的量级（6M/8M 码率档）对 iPad 不算大。

### 4.4 `AVSampleBufferDisplayLayer`：模式、背压、flush、错误

- 设置 `layer.videoGravity = .resizeAspect`；`layer.preventsDisplaySleepDuringVideoPlayback = true`。**`controlTimebase` 留 `nil`（默认）= 立即显示模式**（样本入队就尽快显示，不按 PTS 定时排程）——这是低延迟路径；配合同步到 host clock 的 PTS 也行，但复杂度更高且网络 PTS 是合成的，不建议。
- **背压**：只看 `layer.isReadyForMoreMediaData`。为 false 时不要盲目 `enqueue` 越堆越多；推荐模式是 `layer.requestMediaDataWhenReady(on: serialQueue) { while layer.isReadyForMoreMediaData { 出队一个样本并 enqueue } }`，把「已到达但未入队」的样本放小队列。队列开始变长/层不 ready 时，直接**丢到下一个 keyframe**（与服务器 `needKey` 语义一致），再恢复；恢复前 `layer.flush()` 清掉残留。若采用 delegate 回调直接 enqueue 的简单实现：`if layer.isReadyForMoreMediaData { enqueue } else { drop；waitingForKey = true；layer.flush() }`（后进入的 IDR 自包含）。`flush()` 之后层可能暂时 `isReadyForMoreMediaData=false`，等其变 true/下一次 `requestMediaDataWhenReady` 回调再继续。
- **flush 的时机**：SPS/PPS（format）变化、解码错误、长时间停顿后恢复、切档重连。**不要每个 IDR 都 flush**（GOP=6，每 0.1 s 一个 IDR，flush 会不必要地抖动）。
- **解码错误**：监听 `AVSampleBufferDisplayLayerFailedToDecodeNotification`（userInfo 的 `AVSampleBufferDisplayLayerFailedToDecodeNotificationErrorKey`），并在每次入队后检查 `layer.status == .failed` / `layer.error`。处理：`layer.flush()` → `waitingForKey = true` → 丢弃直到下一个带 SPS/PPS 的 keyframe；若 flush 无效或反复失败 → 新建 layer（释放旧层）并重连流。iPadOS 的硬解 session 数量有限，旧层/decoder 要及时释放（Web 端也强调这点，`app.js:876-884`）。
- **帧大小/坐标**：layer 的 bounds 是 UI 布局；因为是 `resizeAspect`，视频内容区域可能不等于 layer.bounds。触摸归一化要把点先映射到**实际视频内容矩形**再除以该矩形宽高（等价于 Web 的 `stage` 是内容元素），否则黑边区域会错位。不要用视频像素乘触摸点。
- **方向/尺寸变化**：SPS 没变但界面旋转只改 layer frame，不动解码；若 SPS 变（例如档位切换）按 §2.3 重建。
- **延迟组成**（供评估）：GOP 6 → 加入/恢复等 IDR 最多约 100 ms；编码器 QSV veryfast/async_depth 1/low_delay 参数已经低延迟；`AVSampleBufferDisplayLayer` 立即模式本身还有硬件解码 + 一到两帧显示延迟。相对于 MSE 路径固定的 0.18–0.30 s 缓冲，原生层可以显著更低。若需要进一步压低，可考虑在入队前丢掉陈旧样本，只保留最新（但要注意参考链：只从 IDR 恢复）。

### 4.5 输入发送器（Swift 侧设计）

- 一个 `actor`/串行队列的 `InputSender`：**同一时刻只有一个 `/api/input` 请求在飞**，完成后再发下一个。不要每个事件 `Task { await post() }` 并发（HTTP/1.1 无 pipelining，并发会开新连接，且服务器处理顺序无法保证 down→move→up）。URLSession 会自动复用连接（keep-alive），所以串行 POST 就够。
- 拖动移动做**最新点合并**：保存 `pendingMove`（最新坐标）；若当前有请求在飞就只覆盖它，等当前完成立即发最新点。上限约每 16 ms 一次 / 不要超过 80 次/秒（§3.4）。也可把 move 频率设为 30–60 Hz。
- 响应处理：只有 HTTP 200 且 `ok==true` 算成功；`401` → 停流 + 重新配对 UI；`423` → 暂停 UI（停止发输入）；`429` → 退避（例如丢一两个 move，等 100–200 ms），不要立刻重试风暴。可后台用 `GET /api/status` 每 2–3 s 同步 `paused`、`screen`、`cursor`。
- 触摸手势建议（照搬 Web 即可工作）：轻点 = 单发 `tap`；双击 = 两个 `tap`（同点、间隔 <340 ms）或直接发 `double`；长按 540 ms 后松手 = `tap` + `button:"right"`；拖动 = `down`(起点) → 合并的 `move` → 松手先发最后一点 `move` 再 `up`；cancelled/中断 = 用最后坐标发 `up`。拖动过程中不要发 `tap`。
- **安全兜底**：App 进后台/失活/网络断之前，用短超时发一次 `{"type":"release"}`（服务端放行、不耗令牌、会同时松开鼠标与所有按住键；Web 的 `sendReleaseBeacon` 就是 `keepalive` POST `{"type":"release"}`，`app.js:1708-1717`）。服务端 3.5 s 自动松开只覆盖 `down` 产生的拖拽，**不覆盖 `key-down` 的按住键**，所以自己尽量别用 `key-down`，或者一定保证 `release`。
- 坐标：把每个触摸点换算成整屏 0..1（§3.2 / §4.4 的内容矩形换算），一次请求里保持同一基准；`x`,`y` 用 `Double` 原样放进 JSON（4–5 位小数足够）。
- 额外能力（可选）：`key`、`text`、`ptt-down`/`ptt-up`、`emergency-stop` 见 §3.2；`emergency-stop` 会暂停整台电脑的输入，只应在明确的「紧急暂停」按钮里用。

### 4.6 生命周期与重连状态机（建议）

```
未配对 → POST /api/pair(或直接用 header，调用 /api/status 验证) → 已配对
已配对 → GET /api/h264?q=max → 200 → 等首个 IDR+SPS/PPS → 播放中
播放中 → 无帧超时(5–10 s) / EOF / URLSession 错误 → 取消旧任务 → 500 ms–3 s 退避后重新 GET
播放中 → 401 → 取消流，清 token，提示重新扫码/粘贴配对链接
播放中 → 503 → 提示不可用（可回退低档或稍后重试）；不要死循环刷
切 q → 取消旧 task + 立即开新 q task → 新流从新格式配置
进后台 → 发 release（短超时）→ cancel 流任务；回前台 → 重新 GET（服务器需要 waitKey ≤~100 ms）
```

- 重连时 `waitingForKey=true`、清空 parser buffer 与旧 format；服务器会从下一个 IDR 开始发（`h264-stream.js:169`、`268-273`）。重连是廉价且可靠的自愈手段（编码器崩溃、token 轮换、背压都能靠它恢复）。
- 重试节奏可参考 Web：非 Safari 的 WebCodecs 路径 1.5/4/9/18 s、Safari 3/8 s（`app.js:1346-1353`）；这里不用照抄，但**要有上限**，长期失败要显示错误而不是默默重试。
- 空闲/后台上不要保持解码器：`AVSampleBufferDisplayLayer` 也会占资源；后台取消网络与层。iPad 锁屏会挂起进程。

### 4.7 原生实现易踩的坑（汇总）

| 坑 | 正确做法 |
|---|---|
| 把 `q` 当 JPEG 质量数字 / 用 `/api/screen` 的 `q` | `/api/h264?q=` 只能是档位名；非法值静默变 `max`。 |
| `GET /api/h264?k=<token>` | 401。必须 `x-phone-control-pair` header 或 cookie；`k` 只用于 `GET /` 的 302→cookie 或 `POST /api/pair`。 |
| 把 HTTP chunk 边界当帧边界 | 必须按 `5 + u32BE` 累积；header 也可能被切开。 |
| 用 AVCC/NAL 长度前缀去读 AU | AU 内是 Annex-B；要先按起始码拆 NAL，再在给 VideoToolbox 时**自己**拼 4 字节 AVCC 长度。 |
| 把 AUD/SPS/PPS 塞进 AVCC 样本 | 只保留 VCL 1/5；SPS/PPS 进 format description。 |
| 假定每个 keyframe 必有 SPS/PPS | 服务端不校验/不缓存；必须从 AU 内实际找。没有就拿不到新 format，应等待或沿用旧 format。 |
| 假定 60 fps 墙钟 | 流没有时间戳也没有 `-fps_mode cfr`；PTS 自造、单调即可。 |
| 每个 IDR 都 flush/重建 | format 没变就直接解 IDR；只有 SPS/PPS 字节变了才重建+flush。 |
| 忽略 `isReadyForMoreMediaData` | 会堆延迟/内存；不 ready 就丢到下一个 keyframe 再恢复，必要时 flush。 |
| 忽略 200 但无帧/立刻 EOF | 可能是 spawn 失败（头已发）→ 超时重连；503 才是明确的 `h264-unavailable`。 |
| 每次触摸事件开新 URLSession task 并发发 | 顺序无保证；用一个串行发送器 + 最新点合并。 |
| 拖动超过 3.5 s 不动 | 服务器自动 up；需要长按保持就每 <3.5 s 发 `move`（同坐标也行）。 |
| 输入不带 header 只带 `?k=` | 401；`x-phone-control-pair` 每个请求都要（或用 cookie）。 |
| 手动设置 `Origin` | 不要带；带的 Origin host 与 Host 不同 → 403。 |
| 以为暂停会停视频 | 暂停只拦输入（423）；视频继续推流。 |
| 试图把 `?k=` 放 `/index.html` | 只有 `/` 路径处理 `k`。 |
| 忽略安全区黑边 | 触摸归一化按**视频内容矩形**，不是 layer.bounds。 |

---

## 5. iOS Safari 当前路径（MSE）与 `/api/h264` 的差异

Web 端在 Safari 上不走 WebCodecs 的 `/api/h264`，而是默认走 `/api/h264-mse`（`shouldUseMse`，`app.js:649-659`；`startMseVideo`，`1104-1216`）。两者认证、`q` 档位、宽度/高度/fps 语义相同，但线格式与背压/时基策略完全不同：

| 维度 | `/api/h264`（本报告主对象） | `/api/h264-mse`（iOS Safari 用） |
|---|---|---|
| 服务端类 | `H264Streamer`（`h264-stream.js`） | `MseStreamer`（`mse-stream.js`），**另一套** ffmpeg 进程 |
| 响应头 | `x-video-transport: h264-annexb` | `x-video-transport: mse-fmp4`（`remote-server.js:1479`） |
| 线格式 | `u32BE len + u8 flags + Annex-B AU` | `u32BE len + payload`，**没有 flags 字节**；payload 依次是一个 init segment（`ftyp+moov`）和 keyframe 对齐的完整片段（`moof+mdat`）（`mse-stream.js:8-12`、`172-199`、`313-348`） |
| 首包/晚加入 | `needKey=true`，等下一个 IDR；SPS/PPS 随 IDR 到达（`h264-stream.js:169`、`268-273`） | 新客户端立即收到**缓存的 init + 最新完整片段**（`mse-stream.js:274-281`），启动更快、不需等 keyframe |
| 背压 | 单客户端 `writableLength > 1.5 MiB` → 该客户端**丢到下一个 keyframe，连接保持**（`h264-stream.js:260-273`） | `writableLength > 3 MiB` → **直接结束该客户端连接**（`mse-stream.js:181-187`），客户端整体重建 MSE 会话 |
| 编码器退出 | HTTP 响应保持，500 ms 后重启 ffmpeg，同一连接内继续（新 IDR/SPS）（`h264-stream.js:145-161`） | `_closeAll` 掉所有响应；客户端重新连 → 新 init segment/新时间线（`mse-stream.js:151-167`） |
| 时间戳 | **无**；时间线由客户端合成（`seq*16666 µs`，`app.js:1572/1585`） | 真正的 fMP4 时间戳；服务端 ffmpeg 强制 `-fps_mode cfr -r 60`（`mse-stream.js:102-103`） |
| Safari 侧解码/显示 | （Safari 默认不走）若强制走 WebCodecs：Safari 用 AVCC 模式（先由 IDR 里的 SPS/PPS 建 avcC，`app.js:1291-1308`、`1526-1577`），注释称其 H.264 VideoDecoder 在 iPadOS 不稳定会崩 WebContent（`app.js:635-637`、`1342-1353`） | `MediaSource` + `SourceBuffer('video/mp4; codecs="avc1.42002A"')`（ultra 为 `avc1.420033`）+ `<video>`，用 AVFoundation 硬解（`app.js:638-647`、`1126-1181`、`1056`） |
| 时延/播放控制 | 无容器、无内置缓冲；原生层可立即显示 | 客户端等约 0.18 s 缓冲才启动，seek 到直播边缘；播放窗口 `end-now > 0.30 s` 就跳回 `end-0.07`；每 20 s 清一次旧缓冲（`app.js:915-943`、`973-1007`） |
| 适合 | **原生客户端**（本报告 §4） | iOS Safari 浏览器；原生不需要 fMP4 |

要点：**如果原生客户端打算「直接复用 MSE 的 fMP4」**，那条路在 Safari 里是 `<video>`+MediaSource 的 AVFoundation 管线，并不等于给 `AVSampleBufferDisplayLayer` 的压缩样本；原生走 `/api/h264` 的裸 Annex-B 反而更直接、更可控。Safari 的这些差异只是说明「为什么浏览器默认选它」，不是原生需要遵守的协议。

Safari 选择逻辑补充：`shouldUseMse()`——`?mse=0`/`?video=0` 或 localStorage 禁用则 false；`window.isSecureContext && canUseH264() && !isSafariBrowser()` 时返回 false（非 Safari + 安全上下文优先走 WebCodecs `/api/h264`）；否则若 `canUseMse()` 为 true 就走 MSE（`app.js:649-659`）。`canUseMse` 调 `MediaSource.isTypeSupported('video/mp4; codecs="avc1.42002A|420033"')`（`638-647`）。`canUseH264` 查 `window.VideoDecoder`/`EncodedVideoChunk`（`631-633`）。MSE 的 `runMseFetch` 用 `fetch('/api/h264-mse?t=...&q=...')`（`1056`），解析循环里 `len<=0 || len>16 MiB` 视为格式错误，且没有 flags 位（`1083-1091`）。

---

## 6. 引用索引（主要行）

- 档位：`remote-server.js:38-43`；实例化：`358-366`；`_profileQuality`/`_serveH264`：`1422-1457`；MSE 对应：`1459-1489`。
- 认证：常量 `remote-server.js:55-57`；cookie 算法 `444-446`；cookie 属性 `1014-1016`；`_mobileAuthorized` `1018-1024`；pair 路由 `1116-1154`；`/?k=` `1066-1081`；轮换 `984-995`。
- 限流：`remote-server.js:1038-1046`、`1602`。
- 线格式：`h264-stream.js:9-13`、`21`、`220-253`、`287-292`；背压/needKey：`255-282`、`36`；编码参数：`88-110`；重启/grace：`145-187`。
- 输入：`remote-server.js:1243-1268`、`1544-1720`、`488`（1 s tick）、`1722-1729`（3.5 s 自动松开）；Web 发送：`app.js:1647-1717`、`1721-1728`、`1838-1872`、`2007-2350`、`2377-2391`。
- 坐标落地旁证：`lib/input-helper.js:150-164`；`native/DeskCast.cs:506-528`（`round(u*(sw-1))`）、`530-590`（click/wheel）。
- 时间戳/AVCC：`app.js:1266-1331`、`1433-1609`；MSE：`app.js:889-1216`、`lib/mse-stream.js:8-12`、`102-108`、`172-199`、`274-281`；音频：`lib/audio-stream.js:102-114`。
