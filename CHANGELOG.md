# Changelog

## [2026.12.29.146] - 2026-12-29

相对 145 → **146**：修复阅读菜单「翻译当前章节」符号；含默认 Readium 与 UI 精简。

## [2026.12.29.145] - 2026-12-29

相对构建号 144 → **145**（分支 `ai/epub-o1`）。

### Changed
- **默认阅读引擎改为 Readium**（设置可切回经典）
- 阅读页 UI：导航菜单整合、常驻工具条精简、打开直达正文
- TTS 跟读短句检索；双语弹窗展示段落列表

## [2026.12.29.144] - 2026-12-29

相对构建号 143 → **144**（分支 `ai/epub-o1`）。

### Added
- **Readium Edge TTS 跟读**：朗读时高亮并滚动到当前段

## [2026.12.29.143] - 2026-12-29

相对构建号 142 → **143**（分支 `ai/epub-o1`）。

### Changed
- **Edge TTS**：改用 [SwiftEdgeTTS](https://github.com/herrkaefer/SwiftEdgeTTS) 1.4+（当前 GEC v2 协议），替换自维护 WebSocket 实现

## [2026.12.29.142] - 2026-12-29

相对构建号 141 → **142**（分支 `ai/epub-o1`）。

### Fixed
- **Readium 常驻工具条**：书签/高亮/搜索/展开放在 WebView 上方，避免触摸被吞
- **本章双语弹窗**：空内容提示与段落回退
- **书架**：封面 ⋯ 菜单，不依赖 List 内长按
- **Edge TTS**：文本清洗与错误提示

## [2026.12.29.141] - 2026-12-29

相对 `v1.3-140` / 构建号 140 → **141**（分支 `ai/epub-o1`）。

### Fixed
- **Readium 工具栏**：导航栏常显；浮动书签/高亮/搜索/⋯ 加大热区
- **书签**：空心图标添加、实心打开列表；无 Locator 时回退初始位置
- **高亮列表**：可点删除；入口更易发现
- **Edge TTS**：章节抽纯文本后再合成；失败块自动重试；原文/译文/双语切换会重开队列
- **书架长按**：网格单元格独立 contextMenu，避免只命中第一本

## [2026.12.28.140] - 2026-12-28

相对 `v1.3-139` / 构建号 139 → **140**（分支 `ai/epub-o1`）。

### Added
- **Readium Edge TTS**：`BookTTSController` 朗读当前章节（原文/译文/双语）；与经典引擎共享段落缓存与断点
- 系统 TTS 保留为备用；离开阅读页停止播放

### Fixed / Improved（相对 138–139）
- 搜索磁盘回退、工具栏浮动恢复、书架去重、高亮选区、编译类型检查拆分

### Known gaps
- 默认引擎仍 legacy；Readium 正文内跟读高亮弱于经典；iCloud 标注同步未接

## [2026.12.28.139] - 2026-12-28

相对 `v1.3-138` / 构建号 138 → **139**（分支 `ai/epub-o1`）。

### Fixed
- **Readium 搜索**：内置 search 为空时回退扫描解压 HTML
- **工具栏**：隐藏后右上浮动书签 / 搜索 / ⋯ 可恢复
- **高亮**：选区菜单与工具栏请求；宿主 first responder
- **朗读预览**：无提取文本时读当前章节
- **OPDS / 导入去重**：同标题+大小不重复入库；书架可「清理重复书籍」

### Improved
- 正式章节翻译入口（共享 BookTranslationService 缓存）
- ReadiumStateSync.merge LWW

### Known gaps
- 默认引擎仍 legacy；Edge TTS / iCloud 标注需 K1/K2

## [2026.12.28.137] - 2026-12-28

相对 `v2026.12.28.136-build265` / 构建号 136 → **137**（分支 `ai/epub-o1`）。

### Fixed
- **EPUB 导入**：中央目录 compression method / flag 偏移错误，导致「不支持的压缩方式 45169（mimetype）」
- **设置备份导入**：文件选择器关闭后再读路径失效（「未能读取数据，因为数据丢失」）；改为选中时同步读入 + 安全作用域/协调器/沙盒拷贝
- **OPDS 封面错乱**：磁盘缓存键仅用 URL 前 32 字节，Calibre 公共前缀互相覆盖；改为完整 URL 的 SHA-256（`OPDSCovers_v2`）

## [2026.12.28.136] - 2026-12-28

相对 `v2026.12.26.135-build264` / 构建号 135 → **136**（分支 `ai/epub-o1`）。

### Added
- **Readium 3.11.1 原型阅读器**（设置可选；默认仍为经典引擎）：分页/连续滚动、字号、目录跳转、Locator 持久化、全文搜索、书签、选区高亮与笔记、Markdown 导出
- 书内资源 **CSP + 远程请求拦截**；HTML 去 script / 事件属性
- **OPDS**：同源 Basic 认证、全 feed 解析 next/search、ReadiumOPDS 桥接、详情页、串行下载队列、多选下载、封面内存+磁盘缓存
- EPUB 本地图片路径解析（E0）；阅读引擎设置 `ReaderEngine`

### Improved
- 进度可拖动（基于 Locator totalProgression）；提取文本翻译/系统 TTS 预览（非正式迁移）

### Known gaps
- 默认引擎仍为 legacy；正式翻译/朗读迁 Readium 与 iCloud 标注同步需真机 K1/K2 后继续
- 脚注弹窗能力有限；高亮 Decoration 依赖选区与当前位置记录

## [2026.12.26.135] - 2026-12-26

相对：`v1.3-134` / 构建 `v2026.12.26.135-build264`（分支 `feature/harbor-refactor`）

### Fixed
- **iCloud 删除与改名**：无记录时间戳按 `distantPast`；墓碑优先；合并结果写回 SyncMeta，避免删除订阅被旧设备复活
- **设置与折叠不被覆盖**：`settingsUpdatedAt` / `collapsedUpdatedAt` LWW；仅用户操作推进本机时间；全新安装仍可接收云端设置
- **阅读位置**：停止用 `progress×100` 冒充段落索引；识别并忽略旧估算值
- **MinimalZip**：损坏 deflate 流有迭代/无进展上限，避免死循环；测试用 ZIP 构造修正

### Improved
- **已读 / 收藏同步**：字典合并（万级标记可用）；SyncMeta 内存缓存 + 防抖落盘；push 时 meta ∪ 历史集合；标记短哈希压缩与按时间淘汰，尽量不整包拒绝
- **网络防护**：公网请求统一走 `LimitedURLSession`（大小上限、Content-Length 预检、跨源剥离 Authorization/Cookie/API Key、公网禁止跳私网）；Feed 上限 10 MiB，OPDS 下载 200 MiB；恢复 shared Cookie/缓存行为
- **IPv6**：`inet_pton` 字节分类（展开回环、ULA、链路本地、mapped/NAT64）；域名（如 fdroid.org）不误杀
- **feeds 加载失败**：禁止覆盖本地订阅文件；`PersistenceQueue` / `PersistenceError` 保留

### Known gaps（本版本未完成）
- 阅读页段落锚点滚动恢复 UI（R08）
- 对话 / 设置 / 书库失败三态与备份（R09 部分）

## [1.3-134] - 2026-12-23

相对：`v1.3-133`

### Added
- **全文 URL 前缀（多条）**：可配置多个代理前缀，失败或正文过短时按顺序自动切换
- **使用方式**：直接拼接 / URL 编码拼接 / **解锁 API**（POST {"url":原文}，用响应 post_url 抓正文；默认含 freedium.net unlock）
- **默认前缀**：freedium unlock、freedium-mirror、wallhop、smry.ai
- **正文提取**：原子分块 + 窗口打分 + 连续正文区间（ContentBlockExtractor，借鉴 webxtract 思路，仍输出 HTML）

### Improved
- 大容器启发式：系统化 chrome 词典、中英标点、配图与位置特征

## [1.3-133] - 2026-12-09

相对：`v1.3-132`

### Improved
- **多源刷新卡顿**：进度 UI 约 120ms 节流；兴趣打分延后到全部完成后仅对有更新的源执行；合并结果时定期 yield 主线程
- **AI 对话**：回复完成不再自动滚动，由用户手动浏览（发送时仍轻贴「正在回复」）
- **Visual Capitalist 配图**：支持 `_shareable_Sep24` 等日期后缀与 webp/jpg 扩展名回退；优先完整图
- **Voronoi 推广**：去掉「See more visualizations…」等 CTA 及其紧前配图

## [1.3-132] - 2026-12-06

相对：`v1.3-131`

### Fixed
- **全文配图去重**：正文已有图时不再注入 oEmbed/特色图；Shareable 与完整图归一为同一 key，避免重复显示

## [1.3-131] - 2026-12-06

相对：`v1.3-130`

### Fixed
- **Visual Capitalist 完整图**：有完整图时优先使用，探测失败才回退 Shareable / `-share` 裁切图（HEAD + Range GET）；避免改写成 404
- 阅读页加载图片时同样优先尝试完整图候选（含 Photon）


## [1.3-130] - 2026-12-01

相对：`v1.3-129`

### Added
- **Googlebot 全文回退**（设置 → 订阅 → 全文，默认关）：浏览器 UA 正文过短或失败时再以 Googlebot 身份重试一次

### Improved
- **Visual Capitalist 等图表站**：优先完整长图，识别并改写 `_Shareable` 社交裁切图
- **文章黑名单提示**：列表明确标出命中关键词（如「黑名单命中「$」· 已自动标已读」）

## [1.3-129] - 2026-11-06

### Fixed
- 设置备份 v8：订阅源缺失时自动恢复；源级开关/分组折叠/iCloud 开关一并导入导出
- 书架元数据与 TTS 断点纳入备份

## [1.3-128] - 2026-11-01

相对：`v1.3-127`

### Added
- **书籍分页模式**：连续滚动 / 按视口高度分页吸附；阅读内排版与设置均可切换
- **细排版**：可调行高、段间距、首行缩进（em）；文章与书籍正文共用
- **沉浸阅读（EPUB）**：双击切换工具栏；滚动短暂显示进度；全书/章内进度条；目录搜索

### Changed
- 设置 → 外观 →「字体与排版」：字号 + 行高/段距/缩进
- 书籍设置可配置默认翻页方式


## [1.3-127] - 2026-10-28

### Build
- 重打 CI：含 OPDS 瀑布流海报 UI（1.3-126）

## [1.3-126] - 2026-10-28

### UI
- OPDS 双列瀑布流海报封面；封面支持 Basic 认证加载
- 本地书架更大 2:3 海报格子

## [1.3-125] - 2026-10-26

### CI
- Artifact 配额满时不中断构建；IPA 仍通过 GitHub Release 上传

### Included from 1.3-124
- 列表/阅读翻译 UI 节流与更顺切换

## [1.3-124] - 2026-10-26

### Fixed / Performance
- 列表批量翻译：进度与写回节流，减轻翻译时滚动卡顿
- 阅读页译文切换：禁用过渡动画并分帧写回，减少卡顿
- 长文翻译 chunk 循环适度 yield，避免长时间占满主线程

## [1.3-123] — feature/epub-opds

相对：`v1.3-122`

### Fixed
- `makePersistedSettings` 参数顺序；预缓存改为串行避免并发隔离错误

## [1.3-122] — feature/epub-opds

相对：`v1.3-121`

### Fixed
- 预缓存 / 刷新 TaskGroup 与 MainActor 隔离冲突导致编译失败

## [1.3-121] — feature/epub-opds

相对：`v1.3-120`

### Added
- **Wi‑Fi 预缓存全文与图片**：刷新后静默预抓未读全文及正文图；设置 → 存储可开关/限额/手动触发
- NetworkReachability：`isWiFi` / 昂贵与受限网络判定

### Changed
- 订阅刷新：总并发 8、**按域名限流**、**滑动窗口**调度；304 跳过解析
- 书架：网格对齐、无披露箭头、`NavigationPath` 进出阅读
- 全文获取徽章图标与订阅一致（`newspaper`）
- 提示词仅保留设置 → AI → 提示词一处入口
- 首次进书：章节 HTML 进程缓存、进页预热、延后写 lastRead、正文解析阈值门槛下调

## [1.3-120] — feature/epub-opds

相对：`v1.3-119`

### Fixed
- 书架网格改动后误删 `EPUBDocumentPicker` 导致编译失败；拆分网格子视图减轻类型检查超时

## [1.3-119] — feature/epub-opds

相对：`v1.3-118`

### Added
- **校验译文语种**：译文不像目标语言时换引擎重试；设置 → 翻译可关闭
- **提示词三级菜单**：设置 → AI → 提示词 → 摘要 / AI 翻译 / 高质量重译 / 解释

### Changed
- 底部搜索 Tab 取消；订阅页右上角进入搜索
- 搜索仅标题+摘要，**同时匹配原文与译文**
- 书架改为**网格封面**布局；去掉行底阅读进度条（进度用百分比文字；批任务叠在封面上）

### Fixed
-（本批无单独 hotfix；含 118 导出白屏修复后的功能合入）

## [1.3-118] — feature/epub-opds

相对：`v1.3-117`

### Fixed
- 设置「导入与导出」：导出改用 `sheet(item:)` + 带时间戳临时文件，避免白屏；DocumentPicker `asCopy: true`

## [1.3-117] — feature/epub-opds

相对：`v1.3-116`

### Added
- **自动订阅源分类**：AI 仅从已有分组 Taxonomy 选主分类；单源长按 / 批量「未分组」
- **按分组摘要模板**：组内源共用；未分组与「跟随全局」用 App 默认
- 设置备份：**OPDS 书库列表**纳入导入导出（密码需勾选含密钥）

### Changed
- 全量刷新离开订阅页**不再取消**；后台尽量跑完本轮（beginBackgroundTask）
- 源级摘要模板菜单移除（改由分组管理设置）

### Notes
- OPML 导入仍只按文件内文件夹结构分组，**不会**自动跑 AI 分类

## [1.3-90] — 构建中（ui-redesign-experiment）

相对：`v1.3-88`

### Added
- DeepL API Key 支持批量粘贴（换行/逗号/分号分隔）与整表编辑

### Fixed / Improved（累积至本构建）
- 条件请求 ETag、全局限流、离开列表取消刷新
- 搜索标题优先 + 全文批量补全；元数据列表与正文 cache 统一
- 图片降采样清晰度、相对时间缓存、iCloud 推送按动机防抖

## [1.3-101] — feature/epub-opds

### Added (EPUB Phases 2–8)
- 本地 EPUB 导入、书架、BookReader、目录与位置记忆
- OPDS 书库浏览与 EPUB 下载入架
- 书籍 TTS（Edge 预缓存、语速、双语 Voice）与章节翻译（原文/译文/双语）
- 设置：书籍阅读默认项与语音/译文缓存管理

### RSS 回归（Phase 9）
- 订阅 / 搜索 / 对话 / 设置路径未改动核心数据模型
- 收藏仍并入订阅页星标切换
- 文章朗读仍走 `EdgeTTSPlayer` + 用户配置 Voice
- `Article` / feeds.json 格式未破坏性变更

## [Unreleased]

## [1.3-116] — feature/epub-opds

相对：`v1.3-115`

### Added
- **更高质量重新翻译**：机器初译后由 AI 对照原文审校润色；设置中可编辑「审校 Prompt」
- Google / Azure·Bing **批量翻译**路径（列表与长文分段）

### Changed
- 设置页移除 OPML 导入/导出（订阅页保留）
- DeepL 多 Key：低并发粘性顺序（额度 456 再换钥）；高并发 Round Robin + 429 冷却 + 456 剔除
- Keychain 写入先清同步/本机变体，避免改 Key 后仍读到旧条目
- 订阅列表源级能力改为图标徽章（全文 / 前缀 / 自动译）

### Fixed
- Foreign Affairs 配图请求补 Referer


## [1.3-115] — feature/epub-opds

相对：`v1.3-114`

### Changed
- **设置页信息架构重组**：阅读（外观 / 朗读 / 书籍）、订阅（列表 / 全文 / 内容过滤）、AI、翻译（独立一级）、同步与数据、危险操作、关于
- 朗读语速与音色统一到「阅读 → 朗读」（文章与书籍共用）；双语 Voice 自书籍设置并入
- 智能兴趣过滤移至「订阅 · 内容过滤」；无 Provider 时置灰提示
- AI 输出语言移至「AI → 功能默认」；「AI 黑名单」更名为「敏感词回退」
- 破坏性操作（清除缓存、清空兴趣画像）沉底「危险操作」并二次确认
- 条件项（云同步状态、URL 前缀输入）平滑展开，footer 随开关说明
- Provider / 翻译引擎测试统一为「测试连接」，结果展示成功/失败原因

### Docs
- README 设置分区表与当前 UI 对齐


## [1.3-114] — feature/epub-opds

相对：`v1.3-113`

### Added
- **显示未读数**设置：可隐藏订阅列表源与分组上的未读数字角标
- **简繁本地转换**：目标为简体/繁体且正文为另一侧中文时，字符级映射（不经翻译 API）

### Fixed / Improved
- **Substack 配图**：`srcset` 路径内逗号不再拆坏 URL；支持 `data-attrs` / CDN 嵌套原图备用
- 列表翻译进度按**文章条数**计（非标题+摘要 job 数）
- 阅读页「正在翻译…」并入时间/全文元数据行
- 翻译媒体占位按文档顺序提取，避免多图顺序颠倒
- Substack 源标识改为仅图标（无文字）



本文件由**维护者手动更新**，GitHub Actions **不会**自动改写。

**约定：每个正式条目对应一次成功构建**（上一成功构建标签 → 本成功构建标签之间的全部变更），不按中间未构建版本号逐条拆分。

格式参考 [Keep a Changelog](https://keepachangelog.com/)。

---

## [1.3-76] — 构建成功 (build158 / Actions 35446479020)

### 翻译
- 新增 **Yandex（免 Key）**、**Azure/Bing（免 Key）** 引擎（参考 Readest 网页 API）
- DeepL / Microsoft 列表翻译走原生多句批量；缺口单条补齐
- 翻译结果缓存 + 译文润色（中/日等标点）
- DeepL 简繁码改为 `ZH-Hans` / `ZH-Hant`（避免全大写失败）
- Google 全局并发闸（最多 4 路），降低 429

### 全文 / 阅读
- **SCMP** 全文：从 `__NEXT_DATA__` 提取正文与封面，自动抓取可用
- 全文请求忽略本地空壳缓存；有正文时减少 CF 误判

### 体验
- AI 对话页滑动消息列表收起键盘
- 列表/阅读滚动与换篇相关优化延续

## [1.3-77] — 构建成功 (build159 / Actions 35455863195) · 分支 ui-redesign-experiment

相对：`v1.3-76` / 1.3-76 成功构建

### 品牌
- 项目更名为 **Harbor**（中文 **观澜**）
- 主屏显示名：中文系统 **观澜**，英文系统 **Harbor**
- Bundle ID `com.example.Harbor`；钥匙串 / 离线缓存 / iCloud 键 / 工程目录与 Target 均改为 Harbor
- 导出文件名、CI IPA / Release 标题：Harbor-*

### UI / 体验（Editorial 重设计实验）
- **Design Tokens**：`AppSpacing` / `AppRadius` / `AppLayout` / `AppMotion`；`readingColumn()` 大屏居中阅读列
- **阅读页**：源名→大标题→元信息层级；正文行距/段距；h1–h3 与 blockquote 独立样式；图片 continuous 圆角；工具栏主操作（收藏/翻译）+ ⋯ 溢出（全文/摘要/朗读/评论/浏览器/分享）；细阅读进度条
- **列表**：首条 Featured 行；标题→摘要→元数据；订阅页 plain 扁平 + 安静空/加载态
- **搜索 / 评论 / 对话 / 添加订阅 / 设置**：对齐 tokens 与主题背景（`appFormChrome`）
- **无障碍**：Dynamic Type（UIFontMetrics）；Reduce Motion；列表合并 VoiceOver 标签；约 44pt 点击区

## [1.3-78] — 构建成功 (build160 / Actions 35483862757) · 分支 ui-redesign-experiment

相对：`v1.3-77` / build159

### 品牌（完整重命名）
- 工程 / Target / 源码目录：`Harbor`
- Bundle ID `com.example.Harbor`；钥匙串、离线缓存、URLCache、iCloud 键全部改为 Harbor
- 主屏显示名：中文 **观澜**，英文 **Harbor**
- CI scheme 与路径同步更新

## [1.3-79] — 构建成功 (build162 / Actions 35486533768) · 分支 ui-redesign-experiment

相对：`v1.3-78` / build160

### 设置
- 分区重组：账号 → 阅读 → 订阅 → AI → 数据 → 关于（对齐产品信息架构）
- 设置内支持 OPML 导入/导出

### 阅读
- 去掉正文与页头重复的标题；表格不再双表头
- 滚动叠字：正文改 VStack、关闭 UITextView 非连续布局、chrome 动画与滚动内容隔离

### 全文抓取
- Visual Capitalist：模糊占位/同图去重，避免清晰+模糊双图
- Phys.org：article-main 正文提取，去掉相关推荐与 Explore further 等噪音

### 评论
- Editorial 层级、主题背景、楼中楼竖线、空/错状态精修

## [1.3-80] — 构建成功 (build163 / Actions 35487359347) · 分支 ui-redesign-experiment

相对：`v1.3-79` / build162

### 性能
- 已读/收藏：feeds 全量落盘 1.2s 防抖；read links 仍即时写入
- 刷新：Fetch + XML 解析在 Task.detached，主线程只合并状态
- 搜索：320ms 防抖、取消上一次任务、默认不扫正文 HTML

## [1.3-81] — 构建成功 (build164 / Actions 35493004976) · 分支 ui-redesign-experiment

相对：`v1.3-80` / build163

### 性能
- 元数据与正文分离：大正文/译文落 OfflineCache，内存按需水合
- 图片 ImageIO 降采样（Feed 图标 + 阅读页配图）
- 全文抓取 RequestDeduper 去重
- 观察面：已读/收藏不再整源替换（articleFlagsEpoch）

## [1.3-82] — 构建成功 (build167 / Actions 35493905811) · 分支 ui-redesign-experiment

相对：`v1.3-81` / build164

### Changed
- **SettingsStore**：字体 / 主题 / 翻译与 AI 等偏好独立 `@Observable`；AppStore 以计算属性桥接访问
- **SessionChromeState**（既有）：刷新与列表翻译进度与订阅数据分域观察
- 设置页使用 `Bindable(settings)` 绑定偏好字段
- 列表翻译工具栏进度 `ListTranslationChromeProgress` 仅观察 `chrome`
- 阅读页翻译 / 摘要继续使用本地 `@State`，不写入 AppStore

### Fixed
- 设置子视图误注入 `store` 绑定导致编译失败（ProviderTag 等）

## [1.3-88] — 构建成功 (build173 / Actions 35524322354) · 分支 ui-redesign-experiment

相对：`v1.3-87` / build172

### 阅读
- 表格可视性精修：表头分隔、斑马纹、列宽估算、网格线与外边框
- 点击配图全屏查看：双指缩放、拖动、双击放大/复位；尝试更高清解码

## [1.3-87] — 构建成功 (build172 / Actions 35523135145) · 分支 ui-redesign-experiment

相对：`v1.3-86` / build171

### 图片 / Visual Capitalist
- 整页收集 og:image、uploads、锚点大图并插入文首（解决正文有字无图）
- Photon 与源站 URL 互备重试；加载中/失败占位可点重试
- 阅读解析优先大图 srcset；图片文件链接按配图显示

## [1.3-86] — 构建成功 (build171 / Actions 35519184531) · 分支 ui-redesign-experiment

相对：`v1.3-85` / build170

### 图片 / Visual Capitalist
- 提升 `srcset`、锚点大图、`<picture><source>` 为可用 `src`
- 清洗不再因裸 `subscribe` 误删含图正文
- 去重至少保留一张图；缺图时用 `og:image` / 页内 uploads 兜底
- Jetpack Photon（`*.wp.com`）加载使用 visualcapitalist.com Referer

## [1.3-85] — 构建成功 (build170 / Actions 35518273081) · 分支 ui-redesign-experiment

相对：`v1.3-84` / build169

### 全文抓取
- 修复自动获取被跳过：水合 RSS 摘要缓存时不再误标 `hasFullContent`
- 未真正抓成功过全文时始终自动尝试（长摘要不再冒充全文）
- 静默自动抓取在未确认全文时强制走网络
- hartpunkt.de 不再优先 WP REST（401），直接 HTML 提取

## [1.3-84] — 构建成功 (build169 / Actions 35517021723) · 分支 ui-redesign-experiment

相对：`v1.3-83` / build168

### 设置 / 备份
- 去掉「高级 / 精简」开关，设置项始终全部可见
- 设置导出 **v4**：全文 URL 前缀、源级开关与分组、翻译链、字体/语言、兴趣过滤与模型路由等完整偏好
- 主题配色精修（Forest / Sepia 深色下保持色相）

### 列表
- 取消首条 Featured 突出样式，统一 `ArticleRow`

### 全文抓取
- 误标 `hasFullContent` 阻断正文：恢复与重抓逻辑
- **hartpunkt.de** / **SpaceNews** / **NYT 中文网** 正文提取与清洗
- SpaceNews 优先 WordPress REST；段落级拼装
- 再次点击「获取全文」可 **强制重新抓取**（跳过本地缓存）

### 图片
- **Sixth Tone**：`illustrationWrap` 按 `data-index` 插入 `textImageList` 配图
- 配图请求带站点 Referer；扩展懒加载字段；expreview 容器选择器

## [1.3-83] — 构建成功 (build168 / Actions 35495833175) · 分支 ui-redesign-experiment

相对：`v1.3-82` / build167

### Added
- **MIT License**（Copyright (c) 2026 zongai）。见 [LICENSE](LICENSE)

### Performance / Architecture
- **正文按 link 统一读写**：列表只持元数据；`OfflineCache.persistArticleBody` / `loadArticleBody`；阈值约 400 字即落盘
- **feeds.json 元数据快照**：编码前剥离大正文；已读/收藏链接集即时落盘；进后台 `flushPendingFeedsPersist`
- **文章级标志索引**：`ArticleFlagsIndex` + 按源 `articleSnapshot`；未读增量维护；`articleID → feedID` 辅助索引
- **订阅分组 section 快照**：仅 feeds/排序/折叠相关字段变化时重建
- **搜索**：300ms 防抖、取消上一次；先标题/摘要，再 batch 补全文命中
- **Feed 条件请求**：ETag / Last-Modified / 304；`FeedRequestGate` 全局限流；离开订阅列表取消全量刷新
- **全文 in-flight**：同 canonical link 共享 Task；下层 RequestDeduper
- **刷新**：`nonisolated` Fetch/Parse，`Article: Sendable`，主线程只 merge
- **图片**：ImageIO thumbnail 略提清晰度（scale×1.15）
- **iCloud**：settings / catalog / readState 分档防抖推送
- **相对时间**：按分钟桶缓存格式化字符串
- **TranslationCoordinator**：引擎可用性与 failover 查询下沉（执行仍在 AppStore）

---



## [v1.3-75] — 2026-09-18

成功构建：`v1.3-75-build157`  
相对：`v1.3-74-build-20260913110855`

### Added
- 全文抓取识别 Cloudflare 人机验证，提示并用浏览器打开
- 阅读页重新翻译可选具体翻译引擎
- 阅读页状态栏/导航栏配色跟随阅读主题，提高时间与信号栏对比度

### Fixed
- 订阅列表刷新：结束系统下拉转圈，仅保留线性进度条
- 原文排版：`<a>` 包裹图片不再显示 `__IMG_0__` 字面量；折叠空行与空 figure/svg
- 长文阅读滚动卡顿：LazyVStack、解析缓存、UITextView 内容未变跳过重建

### Changed
- 列表性能：避免全库 flatMap 查文章；行 id 精简；翻译批次统一落盘；语言判定抽样
- HTML 解析正则静态缓存；长文后台解析；全量刷新进度更新去掉逐步动画

---

## [v1.3-74] — 2026-09-13

成功构建：`v1.3-74-build-20260913110855`  
相对：`v1.3-73-build-20260913074815`

### Removed
- 系统翻译（Apple Translation）整条链路与设置项；默认引擎改回 Google

### Changed
- RSSHub 请求使用 Folo Mobile UA 与 X-App-Name / X-App-Platform 头

---
## [v1.3-73] — 2026-09-13

成功构建：`v1.3-73-build-20260913074815`  
相对：`v1.3-72-build-20260913073215`

### Fixed
- 系统翻译按官方 Configuration + translationTask 重写；明确源语言；超时回退；iOS 26 直接 Session

---

## [v1.3-72] — 2026-09-13

成功构建：`v1.3-72-build-20260913073215`  
相对：`v1.3-71-build-20260913072048`

### Added
- 阅读页显示译文实际使用的翻译引擎

### Fixed
- 系统翻译卡住：translationTask 宿主、超时与失败回退

---

## [v1.3-71] — 2026-09-13

成功构建：`v1.3-71-build-20260913072048`  
相对：`v1.3-66-build-20260913053406`

### Added
- 系统翻译（Apple Translation）：默认优先本地；支持重新翻译 / 更高质量重译（跳过系统引擎）

### Fixed
- 系统翻译编译与 Menu primaryAction 参数顺序等问题

### Removed
- 背景补全：阅读页展示、摘要后自动生成、摘要嵌入与相关 AIService/AppStore API

---

## [v1.3-66] — 2026-09-13

成功构建：`v1.3-66-build-20260913053406`  
相对：`v1.3-65-build-20260913052214`

### Removed
- 背景补全：阅读页展示、摘要后自动生成、摘要嵌入与相关 AIService/AppStore API

---

## [v1.3-65] — 2026-09-13

成功构建：`v1.3-65-build-20260913052214`  
相对：`v1.3-64-build-20260913051257`

### Fixed
- 阅读页翻译按钮：译完后可在「原文 / 译文」间切换，按钮不再消失

---

## [v1.3-64] — 2026-09-13

成功构建：`v1.3-64-build-20260913051257`  
相对：`v1.3-63-build-20260913045926`

### Fixed
- 横向滑表格时不误触发换篇
- 表格内 `_IMG_O_ Israel` 等占位映射为国旗 emoji

---

## [v1.3-63] — 2026-09-13

成功构建：`v1.3-63-build-20260913045926`  
相对：`v1.3-62-build-20260913044842`

### Fixed
- 翻译时整表占位跳过，保留表格样式；增强懒加载/srcset 图片解析与 VC 特色图

---

## [v1.3-62] — 2026-09-13

成功构建：`v1.3-62-build-20260913044842`  
相对：`v1.3-61-build-20260913042456`

### Added
- 阅读页 HTML 表格渲染（`ContentBlock.table` + `ArticleTableView`）
- Visual Capitalist 等图表站：WordPress REST 按 slug 取全文；增强图/表抽取

---

## [v1.3-61] — 2026-09-13

成功构建：`v1.3-61-build-20260913042456`  
相对：`v1.3-60-build-20260913040559`

### Fixed
- 设置高级选项开关、阅读页崩溃、列表卡顿、缓存界面相关修复

---

## [v1.3-51] — 2026-09-12

成功构建：`v1.3-51-build-20260912055613`  
相对：`v1.3-50-build-20260912020652`

### Fixed
- 源图标：不再在仅解析 URL 时标记 fetchDone；优先 PNG 候选；旧失败缓存本会话可重试

### Added
- 订阅源可复制链接（长按 / 左滑）
- Substack 类源列表显示橙色标识
- 添加源失败时提示并中止（无效 HTTP、无法解析、无标题且无文章、重复源）

---

## [v1.3-50] — 2026-09-12

成功构建：`v1.3-50-build-20260912020652`  
相对：`v1.3-49-build-20260912014132`

### Added
- AI Provider 支持多模型：可配置模型列表与默认模型；对话页可按模型切换

---

## [v1.3-49] — 2026-09-12

成功构建：`v1.3-49-build-20260912014132`  
相对：`v1.3-48-build-20260911133046`

### Fixed
- 刷新时保留分组折叠/展开状态（稳定 section id，禁用刷新写入动画）
- 添加订阅未选择分组时不再误入分组（Picker 默认「未分组」）

### Changed
- 保留刷新进度条；列表结构更新不再带动折叠动画

---

## [v1.3-48] — 2026-09-11

成功构建：`v1.3-48-build-20260911133046`  
相对：`v1.3-47-build-20260910203058`

### Added
- AI 对话页（Tab）：仅限已配置 API Key 的 Provider；多轮上下文；本地历史与重命名/删除/清空
- Sixth Tone 全文：从 `__NEXT_DATA__` 提取正文与 `textImageList` 配图

### Fixed
- 源开启自动翻译时：打开文章即使标题已译，正文非目标语言仍自动翻译
- 超过 30 天的文章时间显示为具体年月日

---

## [v1.3-47] — 2026-09-10

成功构建：`v1.3-47-build-20260910203058`  
相对：`v1.3-43-build-20260910111644`

### Added
- 多 Key 自动轮询与冷却：无效 Key（约 1 小时）、限流 Key（约 5 分钟）自动跳过（AI / DeepL / Microsoft）
- 兼容 AI 思考模型：忽略 `reasoning` / Gemini `thought` parts；剥离 `<think>` 等标签，界面不展示思考过程

### Changed
- Google 翻译改回纯免 Key（`client=gtx` GET/POST），移除多 Key / 官方 API；默认串行以降低限流
- 刷新加速：最多 8 源并行；专用 Session；超时缩短；批量落盘

---

## [v1.3-43] — 2026-09-10

成功构建：`v1.3-43-build-20260910111644`  
相对：`v1.3-41-build-20260910105022`

### Changed
- Google 无 Key：优先 GET `translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=…&dt=t&q=…`（长文本回退 POST）

### Improved
- 测试 Key 时在每个 Key 行旁直接显示「可用 / 不可用」

---

## [v1.3-41] — 2026-09-10

成功构建：`v1.3-41-build-20260910105022`  
相对：`v1.3-38-build-20260910103959`

### Fixed
- 左右滑换篇后滚动回到文章开头

### Improved
- DeepL / Google / Microsoft：多 Key 失败时自动切换；Google 全失败可回退免 Key
- Lingva 公共实例更新（含 `lingva.ml`、plausibility、lunar.icu、projectsegfau、garudalinux）

---

## [v1.3-38] — 2026-09-10

成功构建：`v1.3-38-build-20260910103959`  
相对：`v1.3-35-build-20260910101755`

### Added
- 恢复 Lingva：REST v1 GET/POST，公共实例轮询 + 可选自定义实例

### Fixed
- Google 429：退避重试、降低默认并发、错误不再刷 HTML
- 翻译 / AI 测试标明每个 Key 是否可用（掩码）

---

## [v1.3-35] — 2026-09-10

成功构建：`v1.3-35-build-20260910101755`  
相对：`v1.3-32-build-20260910093639`

### Removed
- 移除当时不可用的 Lingva、LibreTranslate（原选择回退 Google）

### Fixed
- Microsoft 翻译 401：增加 `Ocp-Apim-Subscription-Region`，设置可填 Azure 区域

### Added
- 各翻译引擎「测试此引擎」连通性 / Key 检测

---

## [v1.3-32] — 2026-09-10

成功构建：`v1.3-32-build-20260910093639`  
相对：`v1.3-31-build-20260909140457`

### Added
- DeepL 多 Key + 配额耗尽切换 / 回退 Google

### Improved
- Google POST + 高连接数 Session；Microsoft 批量并行

---

## [v1.3-31] — 2026-09-09

成功构建：`v1.3-31-build-20260909140457`  
相对：`v1.3-28-build-20260909132331`

### Fixed
- 并发翻译：取消 AI 跨 Provider 分片，恢复单链路 failover
- 提高默认并发与列表批次，避免小批串行拖慢速度

### Changed
- 文章是否已翻译 / 是否需翻译以**正文**为准

---

## [v1.3-28] — 2026-09-09

成功构建：`v1.3-28-build-20260909132331`  
相对：`v1.3-21-build-20260909121250`

### Added
- AI Provider 多 API Key（轮询 / 失败切换）
- 翻译并发可配置
- 免 Key 翻译：MyMemory；Google 可不填 Key
- TTS 语速设置（0.5×～2.0×），默认 1.2×
- 刷新进度条（n/m · 源名）与动画优化

### Changed
- 优化默认翻译 / 摘要 / 解释 AI Prompt，并自动迁移旧默认模板

---

## [v1.3-21] — 2026-09-09

成功构建：`v1.3-21-build-20260909121250`  
相对：更早成功构建

### Added
- 收藏阅读页左滑下一篇收藏
- 评论：Hacker News（`<comments>` + Algolia）；Engadget 等 OpenWeb/Spot.IM
- 6 套阅读主题（Classic / Sepia / Night / Midnight / Forest / High Contrast）
- 设置：翻译目标语言、AI 输出语言
- 订阅源自动排序；阅读页下滑隐藏导航栏与 TabBar

### Fixed
- 少数派 / Foreign Policy / Foreign Affairs 全文与图片
- 开启自动翻译的源：进入列表/阅读页自动译未译内容
- 自动翻译跳过已隐藏文章；强化 HTML 去标签
- 刷新失败提示具体源名；HTTP 源 ATS；双重 Progress 转圈

### Security
- API Key 使用系统钥匙串；导出默认不含 Key；拦截私网 URL

### Changed
- 设置页层级重组；UI/UX 空状态与错误提示
- AI 测试改为针对单个 Provider

---

## [v1.3-1] — 2026-09-08

### Changed
- 版本线升至 1.3；主题、手势阅读、设置备份、Edge TTS 等里程碑能力汇总见 README

---

## [v1.2-5] — 2026-09-07

### Added
- Edge TTS、文章黑名单、源级自动翻译、图标一次获取标记等（详见该阶段提交）

---

更早版本摘要见仓库历史提交与 README「实现对照」表。
