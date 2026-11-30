# Libere 0.7.7（build 37）验证

2026-11-30。207 项 XCTest、3098 项原生断言、18 项桥接测试及 macOS SDK 构建通过。`Libere 0.7.7 (37)` 完成优化编译、严格签名校验，并通过 `package-mac.py` 解包与逐文件 SHA-256 一致性校验。

- **动效与命中隔离验证**：`CanvasPointerNativeChecks` 验证独立背景层阴影与选中态动效在 `0.5x` 及以上缩放比例下不干扰 `CanvasPointerSurface` 原生指针命中；`CanvasZoomNativeChecks`（346 项）、`PenInputNativeChecks`（12 项）与 `PDFPreviewNativeChecks`（581 项）确认连续等比例缩放、随航笔输入与 PDF 底栏按钮点击无回退。
- **全量回归**：85 个 Swift 文件、207 项 XCTest、3098 项原生断言及 18 项 Python 测试全部通过。

限制说明：安全作用域书签测试与真实本地网络 HTTP/MCP 传输在默认无授权/无监听环境中跳过；安装包为临时签名，未经 Apple 公证。
