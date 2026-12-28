# EPUB / OPDS 任务总览（ai/epub-o1）

## 已完成

| 编号 | 内容 |
|------|------|
| E0–E4 | Readium 原型、Locator、搜索回退、书签/高亮、进度 |
| E5 | 章节翻译 + **Edge TTS 朗读本章**（BookTTSController，共享缓存） |
| E6 | 本地 readium_state + merge LWW |
| O0–O4 | OPDS 全链路 |

## 朗读
- Readium：Edge TTS（原文/译文/双语，依赖已译缓存）+ 系统 TTS 备用
- 跟读高亮装饰仍弱于经典引擎（当前显示「当前段」文本）
- 默认引擎仍 **legacy**，待 K1/K2

## 人工关卡
- K1 Readium 全流程
- K2 经典 vs Readium 翻译与 Edge TTS 对照
