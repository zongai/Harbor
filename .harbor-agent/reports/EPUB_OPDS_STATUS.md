# EPUB / OPDS 任务总览（ai/epub-o1）

最新成功 Verify：`419fdaa`  
https://github.com/zongai/Harbor/actions/runs/52152093073

## 已完成

| 编号 | 内容 |
|------|------|
| E0–E4 | Readium 导航、Locator、搜索/书签/高亮/笔记/导出 |
| E5 | 脚手架（目录预览；未接正式翻译/TTS；默认仍 legacy） |
| E6 | 本地 `readium_state.json` + 单测 |
| O0–O4 | 凭据同源、OPDS 解析、浏览 UI、队列、多选、封面缓存、导入书架 |

## 人工关卡

### K1 真机 — Readium 原型
1. 设置中切换阅读引擎为 Readium，打开一本 EPUB
2. 分页/滚动切换、字号、目录跳转
3. 书签添加/跳转、全文搜索、选区高亮与笔记导出
4. 杀进程再开，位置是否恢复

### K2 真机 — 翻译与朗读对照
1. 同一本书分别用经典引擎与 Readium 做章节翻译与 TTS
2. 确认无回退后再考虑改默认引擎

## 未完成（需 K1/K2）
- 默认引擎切换
- 正式 ContentService 抽正文 → BookTranslationService / TTS
- iCloud 跨设备同步进度与标注

## 后续增量 (E3/E5 原型)
- 进度条改为可拖动 Slider（基于 last Locator 改写 totalProgression）
- 提取文本「系统 TTS」朗读预览（AVSpeechSynthesizer，非正式 Edge TTS 迁移）
- 默认引擎仍为 legacy；正式 TTS/翻译迁移仍待 K2

