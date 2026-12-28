# EPUB / OPDS 任务总览（ai/epub-o1）

## 已完成

| 编号 | 内容 |
|------|------|
| E0–E4 | 本地图、Readium 原型、Locator、搜索回退磁盘、书签/高亮/笔记、进度拖动、工具栏浮动恢复 |
| E5 | 正式章节翻译管线；系统 TTS 可读当前章；默认引擎仍 **legacy** |
| E6 | `readium_state.json` + merge LWW；**iCloud 推送未接** |
| O0–O4 | 凭据、解析、浏览、队列、封面缓存、目录搜索、入库去重 |

## 书架
- 导入去重（标题+大小+作者）
- `deduplicateBooks()`：启动静默 + 书架菜单「清理重复书籍」

## 人工关卡
- **K1** 真机 Readium 全流程
- **K2** 翻译/朗读对照后改默认引擎与 Edge TTS

## 未完成（需 K1/K2）
- 默认引擎 Readium
- Edge TTS 高亮跟读
- iCloud 同步 readium_state
