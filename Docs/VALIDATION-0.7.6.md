# Libere 0.7.6（build 36）验证

2026-11-29。207 项 XCTest、3098 项原生断言、18 项桥接测试及 macOS SDK 构建通过。`Libere 0.7.6 (36)` 完成优化编译、严格签名校验，并通过 `package-mac.py` 解包与逐文件 SHA-256 一致性校验。

- **树索引与文件夹移动事务**：`CanvasTests.testWorkspaceTreeIndexAndNonCollidingFolderMove` 验证 200+ 层级节点 `O(1)` `canPlace` / `liveSubtree`，以及虚拟目录内不同子目录同名文件（`DirA/5jia.pdf` 与 `DirB/5jia.pdf`）在移动中不发生批内目标自冲突且全部成功落盘。
- **滚轮边界穿透开关**：`SelectionScrollNativeChecks`（33 项）验证关闭 `scrollOuterCanvasAtBlockBoundary` 后继续滚动选中块边界不会引起外层页面移动。
- **进度条与既有回归**：底部状态栏及剪贴板移动/粘贴悬浮条线性进度条通过编译与 UI 校验；其余 3098 项原生断言（Office、PDF 同步翻页与缩略图、连续等比例缩放、文本框与随航手写）全部通过。

限制说明：安全作用域书签测试与真实本地网络 HTTP/MCP 传输在默认无授权/无监听环境中跳过；安装包为临时签名，未经 Apple 公证。
