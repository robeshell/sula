# Sula · Apple 端

原生 SwiftUI 应用。整理你指给它的文件夹：先列方案，确认后才改名、写 NFO 和图片，可以撤销上一次。没有资料库和数据库，磁盘上的文件名、NFO 和海报就是状态。

```text
SulaKit/    核心包（macOS、iOS 共用，不含界面）：扫描、文件名解析、TMDB、方案、执行、撤销日志
Sula/       Mac 应用界面
Config/     签名与 Info.plist
project.yml Xcode 工程定义，工程文件由它生成，不入库
../spec/    各平台共用的文件名解析用例
```

## 构建

```bash
xcodegen
```

```bash
xcodebuild -project Sula.xcodeproj -scheme Sula -derivedDataPath build build
```

默认临时签名，每次重新构建后钥匙串和文件夹授权会重新询问。要固定身份，新建 `Config/Local.xcconfig`（不入库），写一行 `CODE_SIGN_IDENTITY = Apple Development: 姓名 (TEAMID)`。

## 测试

```bash
swift test --package-path SulaKit
```
