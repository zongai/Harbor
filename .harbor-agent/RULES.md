# Harbor Agent 执行规则（优先级高于仓库内其他约定）

项目：Harbor（观澜），SwiftUI RSS 阅读器，iOS 18+，单 App Target，Swift 5 语言模式。

## 与 docs/PROJECT_RULES.md 的关系
该文件要求构建前打 tag、升版本号、发布后更新 SideStore。**本任务流程中一律不执行这些动作**。
其余代码风格约定（SwiftUI、可访问性、Keychain/缓存前缀 harbor.*）照常遵守。

## 禁止
- git push、打 tag、触发任何 GitHub Actions（推送由调度脚本负责）。
- 修改 sidestore-apps.json、CHANGELOG.md、README.md、.github/、版本号（MARKETING_VERSION、CURRENT_PROJECT_VERSION）。
- 修改 .harbor-agent/ 下除 reports/ 以外的文件。
- 删除或跳过已有测试、放宽断言来让验收通过。
- 引入第三方依赖。
- 更改已有持久化格式、UserDefaults 键、钥匙串键、文件路径。需要时写 BLOCKED。

## 工作方式
1. 先读任务列出的文件及其调用方，复核任务里的描述是否仍然成立；不成立就按实际代码处理并在报告中说明。
2. 只做本任务范围内的改动。范围外的问题记入报告，不顺手改。
3. 修 Bug 先写能复现的测试（测试 Target 建立之后）。
4. 工程文件是旧式结构（objectVersion 56）：**新增 .swift 文件必须手动登记到 project.pbxproj**
   （PBXFileReference、PBXBuildFile、PBXGroup、对应 Target 的 Sources）。漏登记的文件不会参与编译。
5. 不要自行 commit。

## 结束时必须写报告 .harbor-agent/reports/<任务号>.md
包含：改动摘要、改动文件、新增测试、无法自动验证的项（需要真机或人工）、发现但未处理的问题。
如果无法在规则内完成，报告第一行写 `BLOCKED: 原因`，不要勉强实现。
