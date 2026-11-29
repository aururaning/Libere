# Libere 0.7.5

版本 0.7.5（build 35），2026-11-29。

## 本次更新

- **Markdown 与离线 LaTeX 公式全量扩展**：补全 `\dots`（含 `dotsb`/`dotsc`/`dotsi`/`dotsm`/`dotso`/`hdots`/`iddots`）、双竖线 `\|`、`\not` 否定算符、`\overbrace`/`\underbrace`、可伸缩带标签箭头（`\xrightarrow`/`\xleftarrow` 等）、`\boxed`/`\cancel`/`\textcolor`/`\phantom`、`\pmod`/`\bmod`、扩展函数算子与希腊/逻辑/箭头符号表，支持多层嵌套环境、`array` 列对齐、`\\[6pt]` 可选行距、行内 `%` 注释以及 Markdown 独立数学环境块。
- **Office 三件套预览与双击本机编辑**：支持 `.doc`/`.docx`、`.ppt`/`.pptx`、`.xls`/`.xlsx` 在画布与阅读器内原生 QuickLook 预览；双击（或点击打开按钮）直接通过本机对应应用打开原文件编辑，不修改原文件字节或创建工作镜像。
- **PDF 双向同步翻页、页码跳转与全屏缩略图**：画布预览页与全屏/独立阅读器指向同一页码并实时同步（锁定时画布预览保持固定）；支持直接在底栏及阅读器页码框输入跳转，全屏阅读提供缩略图网格视图。
- **底层体验与缩放优化**：统一连续等比例画布缩放（保持文字、Markdown、公式、PDF 与随航手写坐标一致）、修复文本框前 4 行命中/选择、完善收起/展开 Z 序置顶与纵向无限画布 `O(B+A)` 自动扩缩。

## 验证

206 项 XCTest、3091 项原生检查、18 项桥接测试、19 组 WebKit 公式检查和 macOS SDK 构建通过。正式安装包 `Libere-0.7.5-arm64.pkg` 已解包逐文件比对及严格签名校验，`LIBERE_INPUT_TRACE` 未编入正式版。

## 安装

保存并退出旧版后安装 `Libere-0.7.5-arm64.pkg`（Apple Silicon Mac，macOS 14 及以上）。安装包为临时签名（`ad-hoc`），尚未经过 Apple 公证；首次打开若提示未验证开发者，可在系统「隐私与安全性」中点击仍要打开。
