# iStocksUITests（UI 测试 target 占位）

UI 测试基于 `XCUITest`，只能在 **Xcode 工程**中运行，无法通过纯 Swift Package Manager 承载。

## 集成方式

在具备 Xcode 的 macOS 环境中：

1. 打开由 `Package.swift` 生成的工程，或将本仓库迁移为标准 Xcode App 工程（详见根目录 `README.md` 的「工程结构」说明）。
2. 在 Xcode 中新增一个 **UI Testing Bundle** target（File ▸ New ▸ Target ▸ UI Testing Bundle）。
3. 将本目录下后续新增的 UI 测试用例（如 `iStocksUITests.swift`）加入该 target。
4. 核心 UI 测试场景（对应任务 14 端到端校验）：
   - 搜索 → 添加自选
   - 打开股票详情 → 查看行情 / K 线 / 基本面 / 深度分析
   - 设置价格提醒
   - 修改设置（刷新间隔 / 涨跌配色 / 默认市场）

> 说明：当前开发环境为 Windows，未安装 Xcode / xcodebuild，故 UI 测试 target 以占位形式登记，待 macOS + Xcode 环境中补全。
