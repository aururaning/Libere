# Libere 0.7.8（build 38）验证

2026-12-04。207 项 XCTest、3104 项原生断言、19 项桥接测试及 macOS SDK 构建通过。`Libere 0.7.8 (38)` 完成优化编译、严格签名校验，并通过 `package-mac.py` 解包与逐文件 SHA-256 一致性校验。

- **多窗口与 Agent 路由验证**：`AgentNativeChecks`（57 项）验证双窗口独立加载不同目录、重复路径拒绝、`/v1/workspaces` 枚举及在焦点位于窗口 B 时按 `workspaceID` 精准写入窗口 A；`test_agent_bridge.py`（19 项）验证 `LIBERE_WORKSPACE_ID` 查询参数与状态锁定。
- **全量回归**：85 个 Swift 文件、207 项 XCTest、3104 项原生断言及 19 项 Python 测试全部通过。

限制说明：安全作用域书签测试与真实本地网络 HTTP/MCP 传输在默认无授权/无监听环境中跳过；安装包为临时签名，未经 Apple 公证。
