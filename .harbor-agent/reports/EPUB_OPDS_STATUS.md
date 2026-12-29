# EPUB / OPDS 任务总览（ai/epub-o1）

## 已完成

| 编号 | 内容 |
|------|------|
| E0–E4 | Readium 原型、Locator、搜索回退、书签/高亮、进度 |
| E5 | 章节翻译 + **Edge TTS**（[SwiftEdgeTTS](https://github.com/herrkaefer/SwiftEdgeTTS) 1.4+）+ 跟读下划线 |
| E6 | 本地 readium_state + merge LWW |
| O0–O4 | OPDS 全链路 |

## 朗读
- Readium：Edge TTS（原文/译文/双语）+ 系统 TTS 备用；当前段正文下划线跟读
- 默认引擎仍 **legacy**，待 K1/K2 通过后再切换

## 人工关卡
- **K1** Readium 全流程（书签/高亮/搜索/位置/翻译/Edge TTS/书架菜单）
- **K2** 经典 vs Readium 对照；通过后可切默认引擎与 iCloud 进度同步

## 产品待决（不做默认切换）
- 默认阅读引擎 → Readium
- readium_state 跨设备 iCloud 推送
