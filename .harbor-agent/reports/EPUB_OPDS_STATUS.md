# EPUB / OPDS 任务总览（ai/epub-o1）

## 已完成

| 编号 | 内容 |
|------|------|
| E0–E4 | 本地图、Readium 原型、Locator、搜索/书签/高亮/笔记/导出、进度拖动 |
| E5 | 正式 `BookTranslationService` 章节翻译（当前 Locator）；预览提取仍保留；**默认引擎仍 legacy** |
| E6 | `readium_state.json` + **merge(LWW updatedAt)** 单测；**跨设备 iCloud 未接** |
| O0–O4 | 凭据同源、解析、浏览、队列、多选、封面缓存、目录搜索 |

## 人工关卡

### K1 真机 — Readium 原型
1. 设置 → 阅读引擎 → Readium，打开 EPUB
2. 分页/滚动、目录、书签、搜索、高亮、杀进程恢复位置

### K2 真机 — 翻译与朗读
1. 经典引擎 vs Readium「翻译当前章节」对照
2. 通过后再改默认引擎与正式 TTS

## 未完成（需 K1/K2）
- 默认引擎切换为 Readium
- Edge TTS / BookTTSController 迁 Readium 高亮
- iCloud 推送 `readium_state` 快照
