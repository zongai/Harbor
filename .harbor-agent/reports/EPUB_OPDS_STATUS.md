# EPUB / OPDS 任务总览（ai/epub-o1）

基线：feature/harbor-refactor → ai/epub-o1  
最新成功提交以 CI 为准。

## 已完成（代码 + 曾通过 Verify）

| 编号 | 内容 |
|------|------|
| E0/E1 | Readium 3.11.1、导航器、Locator 落盘、目录跳转 |
| E2 | ReaderEngine 设置（默认 legacy） |
| E3 | 显隐工具栏、进度条、外链确认、脚注 sheet |
| E4 | 搜索、书签、选区高亮、decorations、笔记、Markdown 导出 |
| E5 | 脚手架：文本/目录预览（未接正式翻译/TTS，未改默认引擎） |
| E6 | 本地 readium_state 快照（未接 iCloud 跨设备） |
| O0–O4 | 同源凭据、ReadiumOPDS、搜索/网格列表、详情、队列、多选、封面缓存 |

## 人工关卡

- **K1**：真机试用 Readium 原型（分页/滚动/书签/搜索/高亮）
- **K2**：对照经典引擎翻译与朗读后再改默认引擎

## 未完成

- E5 正式接入 BookTranslationService / BookTTS
- E6 iCloud 推送与合并
- 高亮 Decoration 点击回调、进度条拖动跳转
