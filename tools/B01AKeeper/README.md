# 小豹录音 · macOS 原生应用

当前源码版本 **0.4.3**。本目录包含小豹 B01A 的 SwiftUI/AppKit 界面、CoreBluetooth 适配、本地录音归档以及逐条确认的可选云处理。

完整功能、日常操作、隐私边界与已知限制见[仓库首页](<../../README.md>)；会话、OSS、Paraformer-v2 和 Qwen Plus 用法见[转写与 AI 指南](<AI_GUIDE.md>)。

## 当前行为

- 正常启动不自动连接、不自动录音；录音始终由用户发起。
- 默认 10 分钟分段，一次会话固定在启动日目录，跨午夜不拆散目录。
- 安全停止后自动合并完整音频，保留分段；任务忙时排队，不覆盖归属不明的输出。
- 录音库支持标题、音频目录、结果查看和确认后整体移到废纸篓。部分早期归档格式仍有兼容限制。
- 云处理必须另行确认，停止等待不等于取消云任务；云端 OSS 对象不会自动删除。
- 处理状态位于固定高度底栏，不在导航上方临时插入；选中详情使用稳定占位。

设备校验要求本机确认的目标身份，不是连接任意同名设备的通用客户端；移至其他设备或 Mac 时须重新确认目标。公共构建不包含真实设备配置，无有效配置时连接入口应拒绝，不能移除安全校验。

## 构建与本地测试

要求 Apple Silicon / macOS 14+、Xcode Command Line Tools / Swift、Python 3，以及已安装的 FFmpeg 公共 `libavutil` 头文件和兼容动态库。构建不会自动安装依赖；当前打包不收集整个运行库，运行机器同样需要该依赖。

从本目录执行：

```bash
python3 run_tests.py
# Swift 参数直接透传：
python3 run_tests.py --enable-code-coverage
python3 -m pytest -q

# 使用自己的签名证书；将占位符替换成完整 SHA-1。
python3 build_app.py --signing-identity '<YOUR_CERTIFICATE_SHA1>' \
  --release-dir dist/local-build
```

[测试入口](<run_tests.py>)先用[现有构建函数](<build_native_decoder.py>)生成包目录下的 `.build/native/B01ASirenDecoder`，再运行 Swift 测试。它通过 `sysctl hw.optional.arm64` 判断 Apple Silicon，并显式使用 `/usr/bin/arch -arm64 /usr/bin/xcrun swift test`，避免 Rosetta/Conda Python 的继承架构影响 xctest；Intel 与非 macOS 平台未验证、不承诺支持。脚本从任意工作目录调用都会固定在包目录执行，`--help` 不编译或运行测试。若直接运行底层 `swift test`，必须先准备 native helper。

完整测试还使用已安装的 `/opt/homebrew/bin/ffmpeg` 或 `/usr/local/bin/ffmpeg` 作 legacy reference；应用运行只需兼容的 `libavutil`，不需要 FFmpeg 命令行。脚本不调用 brew、不联网或安装依赖，不读取签名、用户 profile 或云配置，不启动 App/BLE。离线测试不需要真实设备或云服务；[夹具](<Tests/Fixtures/SirenReference/>)仅含公共 APK 提示音及合成参考数据，不含用户录音、不进入 App 安装包，也不依赖被 Git 忽略的研究资源。

可单独执行启动器 mock 回归（不调用编译器或 SwiftPM）：`python3 -B -m unittest test_run_tests -v`。

显式选择临时签名，仅用于隔离的开发测试：

```bash
python3 build_app.py --ad-hoc --release-dir dist/local-test-build
```

构建输出包含应用和 ZIP；若输出已存在，脚本拒绝覆盖。应用的界面名称为“小豹录音”，历史兼容的应用包文件名仍为“小豹连接助手.app”。不要用不同证书或临时签名覆盖已有安装；蓝牙权限、Bundle 身份及钥匙串授权可能受影响。

### 公共与私有构建隔离（本轮实现约定）

以下为源码改造的实现/验收规则，本文未执行构建或安装验证：

- [打包脚本](<build_app.py>)新增 `--local-profile <绝对路径>`；仅在显式传入时只读加载仓库外的 `~/Library/Application Support/XiaoBaoRecorder/local-profile.json`。文件须为当前用户所有、权限 `0600`，不得改写或自动探查真实配置。
- schema 为 `schemaVersion: 1`，必需字段 `deviceUUID`、`bundleIdentifier`，可选 `signingIdentity`。密钥仍保存在 Keychain，不进 profile。
- 无 profile：公共 Bundle ID 为 `org.xiaobao.recorder`，不含真实设备配置，可编译、可运行离线测试，但连接入口拒绝直至完成有效配置。
- 有 profile：私有构建保留原本机 Bundle ID、凭据 service 及签名行为；不得用公共身份覆盖已有安装或更改其数据。
- 包内 `DeviceProfile.json` 只包含 `deviceUUID`；不得包含完整 profile、签名字段或其它本机配置。私有应用/ZIP 不发布；示例及 tests 由源码实现提供，本文不创建私有配置文件。

本轮只处理当前文件，**没有清理已公开 Git 旧历史**；后续重写历史须另行确认，不 commit/push/改历史，也不操作已安装 App 或数据。

### 原生离线布局回归

可对构建后的应用可执行文件运行以下参数。只有 `--smoke-test` 模式会使用合成会话并隔离真实设备、真实录音库和云凭据。

```text
--smoke-test --smoke-cycle-tabs --smoke-window-size small
--smoke-test --smoke-library-selection --smoke-window-size small
--smoke-test --smoke-busy-navigation --smoke-window-size small
```

也应以 `large` 窗口重复；忙闲回归模拟三次会话从列表移除直至空库，不执行真实文件删除。需要输出布局证据时，额外传入 `--smoke-layout-dir`，目录必须预先创建、为空且仅本人可访问。

布局回归通过不代表真实云调用、实际蓝牙录音或所有系统权限组合都已经通过。

## 源码入口

- [包配置](<Package.swift>)、[打包脚本](<build_app.py>)与[本地解码器构建](<build_native_decoder.py>)。
- [应用入口](<Sources/AppMain.swift>)、[设备控制器](<Sources/KeeperModel.swift>)与[界面](<Sources/KeeperView.swift>)。
- [会话模型](<Sources/SessionWorkspaceModel.swift>)、[录音库](<Sources/SessionLibraryView.swift>)和[云服务设置](<Sources/CloudSettingsView.swift>)。
- [归档](<Core/ContinuousArchive.swift>)、[合并](<Core/SessionAudioMerge.swift>)、[废纸篓操作](<Core/SessionTrash.swift>)及[云流程](<Core/RecorderCloudWorkflow.swift>)。
- [测试目录](<Tests/>)、[解码器来源与许可证说明](<NativeSiren/NOTICE.txt>)。

本机签名配置、云凭据、录音、构建产物和原始诊断材料不应提交。共享诊断或扫描输出前，需检查设备名称、标识、家庭环境信息和本机路径；忽略规则并不会自动脱敏已经写进文档或历史的内容。

[旧面板说明](<PANEL_GUIDE.md>)与[旧连续录音说明](<CONTINUOUS_GUIDE.md>)保留作历史参考，其中“尚不支持录音/云服务”、按午夜拆分、旧解码依赖等描述不代表当前版本。
