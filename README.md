# 漫糯 Manul (`ManulReader`) — iOS / iPadOS 原生流式 AI 漫画阅读器

**ManulReader** 是一款专为 **iPhone 与 iPad（iOS 17.0+ Universal）** 打造的纯原生 **SwiftUI + UIKit** 漫画阅读器，复现并升级了「漫糯 Manul」的核心体验：**百度网盘官方直连、HTTP Range 免解压秒开几十 GB 压缩包、拟真 3D 书脊书房、以及三大端侧 AI 引擎（画质修复 + 逐格分镜导读 + 生肉气泡原位翻译）**。

---

## 核心特性

### 1. 百度网盘直连 & 多协议书库
- **百度网盘官方直连（xpan API）**：支持直接填入 `Access Token`（及可选 `Refresh Token` 自动续期）或 App 内 `ASWebAuthenticationSession` OAuth 2.0 网页授权（回调 `manul://baidu-oauth`）。内置 `dlink` 20 分钟缓存与过期自动刷新；自定义 `RangeHTTPClient` 在 **302 CDN 重定向时强制保留 `User-Agent: pan.baidu.com` 与 `Range` 请求头**。
- **免解压 HTTP Range 流式秒开（零本地整包空间占用）**：纯 Swift 实现 **ZIP32 + ZIP64** Central Directory 解析器，对齐安全位运算（规避 ARM64 非对齐崩溃），搭配 Apple `Compression` 原生 raw-DEFLATE 解压（并自动兼容 UTF-8 / GB18030 / Shift-JIS 文件名防止中日文压缩包乱码）。支持 **`.cbz` / `.zip` / `.epub`** 与**在线图片文件夹图集**秒开。
- **NAS 与第三方漫画服**：完整支持 **WebDAV（RFC 4918）**（适配 OpenList / AList / 群晖 / 飞牛 NAS，可将夸克/阿里等网盘挂载后免解压直读）以及 **OPDS 1.2 / Komga / Kavita / Calibre**（原生支持 Calibre HTTP **Digest 摘要认证**与 Basic 认证）。
- **本地格式**：支持「文件」App 导入 `.cbz` / `.zip` / `.epub` / `.pdf`（`PDFKit` 高清渲染）/ `.cbr` / `.rar`（`full` 版集成 `Unrar.swift 0.6.0`），以及整话离线缓存。

### 2. 漫糯原生美学 & 专业阅读引擎
- **物理拟真书脊书房**：按漫画真实页数动态计算 3D 书脊厚度（6–22pt），日漫右翻自动将书脊置于右侧并呈现纸页层叠切口与层板投影；支持「拟真书脊」与「极简封面」双视图切换，以及夜间书房 / 纸感浅色 / 暖纸护眼 / 跟随系统主题。
- **专业漫画画布**：支持 **日漫右翻（RTL）**、**国漫左翻（LTR）**、**条漫垂直无缝长图（Webtoon）**、**iPad 横屏智能双页拼合（自动识别跨页宽幅大图 + 一键「首页单页偏移」纠错跨页对齐）**、UIKit `UIScrollView` 1x~4x 双指/双击缩放，以及内存 + 磁盘双层 LRU 预读缓存。
- **开箱即用 AI 演示样刊**：首次启动自动通过 CoreGraphics 生成 2 部离线演示漫画（《夜行书屋》含日漫清晰分格线/竖排日语气泡/跨页大图，《星海旧刊 1987》模拟泛黄噪点老漫扫描页/英文气泡），无需配网即可实测全部功能。

### 3. 三大高级端侧 AI 功能
1. **本地 AI 画质修复（`MangaEnhancerEngine`）**：
   - 内置 Metal/CoreImage GPU 四档管线：`原画直出` / `老漫去噪锐化` / `泛黄纸底漂白` / `强力墨线超清`。
   - 支持从「文件」App 导入任意 `.mlmodel` / `.mlpackage` / `.mlmodelc`（如 waifu2x / Real-ESRGAN 量化版），设备端 `MLModel.compileModel(at:)` 编译并优先调度 Apple Neural Engine。
   - 阅读器内置 **「原图 / 修复后」滑动分屏实时对比滑杆**。
2. **智能逐格分镜导读（`MangaPanelDetector`）**：
   - 结合**二维递归 X-Y 投影切分**与 Apple `Vision` **`VNDetectContoursRequest` 轮廓兜底融合 + NMS 合并**，自动按日漫（右上→左下）或国漫（左上→右下）排序分镜。
   - 开启后轻触屏幕边缘即以弹簧动画平滑缩放聚焦下一格，页末自动无缝切入下一页。
3. **生肉对话气泡原位翻译（`MangaBubbleTranslator`）**：
   - `Vision` 高精度 OCR（日/英/韩）→ **像素亮度射线校验的 Union-Find 气泡聚类** → 日语竖排（右列→左列）语序重组。
   - **双引擎翻译**：默认采用 **iOS 18+ 原生 `Translation` 框架纯离线设备端批量翻译**（严格隔离在 `@available(iOS 18.0, *)` 视图中以兼容 iOS 17.0）；同时支持可选配置 **DeepSeek / Gemini / OpenAI 兼容大模型 API** 漫画语境润色（并在离线包未下载时自动回退）。
   - **原位竖排/横排嵌字渲染**：采样气泡背景色柔和遮罩原文，支持日漫经典竖排标点替换（`…`→`︙`、`「」`→`﹁﹂`、`（）`→`︵︶`），轻点任意气泡可随时切换查看原文。

---

## 如何云端打包未签名 `.ipa`（GitHub Actions，无需 Mac）

1. 在 GitHub 新建仓库（建议 **Private 私有仓库**），将本目录 `ManulReader/` 下全部文件推送到仓库根目录（确保 `.github/workflows/build-ipa.yml` 位于根目录 `.github/workflows/` 下）。
2. 进入仓库 **Actions** → **Build iOS & iPadOS Unsigned IPA (ManulReader)** → **Run workflow**：
   - `archive_core`：
     - `full`（默认）：集成 `Unrar.swift 0.6.0`，完整支持本地 RAR/CBR。
     - `lite`：100% 苹果原生 SDK，零第三方 Swift Package，极速出包。
   - `bundle_id`：默认 `com.manul.reader`，可改为自定义 Bundle ID。
   - `runner`：默认 `macos-26-intel`（如需要可切换为 `macos-15-intel` 或 `macos-latest`）。
3. 下载 Artifact `ManulReader-full-unsigned-ipa.zip`，解压得到 `.ipa`，使用 TrollStore、SideStore、AltStore、轻松签或 Sideloadly 签名安装至 iPhone / iPad。

### 可选 GitHub Secrets 预置（免重填凭据）
若使用私有仓库，可在 **Settings → Secrets and variables → Actions** 按需添加：
- 百度网盘：`BAIDU_APP_KEY`、`BAIDU_SECRET_KEY`、`BAIDU_ACCESS_TOKEN`、`BAIDU_REFRESH_TOKEN`、`BAIDU_ROOT_PATH`
- 大模型翻译润色（可选）：`AI_TRANSLATE_API_KEY`、`AI_TRANSLATE_BASE_URL`、`AI_TRANSLATE_MODEL`

---

## 本地 Mac Xcode 编译

```bash
brew install xcodegen
cd ManulReader
xcodegen generate --spec project.yml   # 或 project-lite.yml
open ManulReader.xcodeproj
```

选择你的开发 Team 与设备，直接 `Cmd + R` 运行。

---

## 已知技术边界说明
- **固实压缩（Solid RAR）与远程 RAR/PDF**：受压缩格式物理特性限制，网盘/WebDAV 上的 `.rar`/`.cbr`/`.pdf` 暂不支持 HTTP Range 远程随机跳页，需先在详情页点击「离线缓存整话」后流畅阅读（本地 `.rar`/`.cbr`/`.pdf` 直接支持）。
- **夸克网盘等无公开个人 API 的网盘**：建议通过 OpenList / AList 挂载为 WebDAV 后接入本 App，同样支持 HTTP Range 免解压秒开。
- **iOS 17 设备**：iOS 17 可完整使用阅读器、AI 画质修复与分镜导读；生肉气泡翻译的 Apple 本地离线框架需 iOS 18+（iOS 17 可在设置中填入 OpenAI 兼容大模型 API Key 使用云端润色翻译）。
