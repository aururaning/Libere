# Libere 0.7.5（build 35）验证

2026-11-29。206 项 XCTest、3091 项原生断言、18 项桥接测试、WebKit 公式排版验证及 macOS SDK 构建通过。`Libere 0.7.5 (35)` 完成优化编译、严格签名校验，并通过 `package-mac.py` 解包与逐文件 SHA-256 一致性校验。

- **Markdown / LaTeX 扩展验证**：`FormulaRenderingTests` 与 `MarkdownTests` 新增 `\dots` 全系列、`\|`、`\not`、可伸缩箭头、盒式/删除线装饰、嵌套 `aligned`/`cases`/`array`/`rcases`/`dcases`、行距与注释及独立环境块用例；`MathRenderChecks` 验证 19 组公式及 3 组 `\text{}` 间距在 WebKit 下正常排版无错误高亮。
- **Office 预览与双击打开**：`GenericFileNativeChecks`（95 项）验证 `.docx`/`.doc`/`.pptx`/`.ppt`/`.xlsx`/`.xls` 索引尺寸、外部打开回调、`OfficeQuickLookHost` 挂载/卸载安全性及原文件字节不变，保持 `AttachmentFormat(filename:) == nil` 安全边界。
- **PDF 同步翻页、文本框命中与连续缩放**：`AttachmentPagingNativeChecks`、`PDFInputNativeChecks`、`CanvasZoomNativeChecks`（346 项）、`ContentSelectionNativeChecks`、`PDFPreviewNativeChecks`（581 项）等原生套件全部通过。

限制说明：安全作用域书签测试与真实本地网络 HTTP/MCP 传输在默认无授权/无监听环境中跳过；真实多页 Office QuickLook 内部滚动与本机第三方应用拉起依赖用户系统环境与对应软件；安装包为临时签名，未经 Apple 公证。
