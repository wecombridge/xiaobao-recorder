# 小豹录音 · B01A / macOS

将小豹翻译棒录音版 **B01A** 连接到 Mac，接收实时录音、保存本地音频，并可在逐条确认后调用云服务生成逐字稿、摘要和会议纪要。

当前源码版本：**0.4.3**。这是非官方研究项目，不是原厂客户端，也不是 CB08/QS668 录音卡方案。

## 当前功能

- **原生 Mac 界面**：录音、录音库、概览和设置；正常启动不自动连接或录音。
- **实时录音**：通过 BLE 接收音频，本地 Siren 解码为 16 kHz、单声道、PCM16 WAV。
- **会话归档**：默认 10 分钟分段；一次录音固定在启动日的独立会话目录，跨午夜不拆散目录。
- **自动合并**：停止并完成封口后生成完整音频，保留原始压缩数据和 WAV 分段；忙时排队，不自动补静音掩盖缺帧。
- **录音库**：查看会话、编辑标题、打开目录、查看处理结果；支持再次确认后将受支持的会话整体移到系统废纸篓。
- **可选云处理**：私有 OSS 上传 → Paraformer-v2 转写 → Qwen Plus 摘要、纪要与待办。每条录音都需单独确认上传及费用。
- **恢复与安全**：文件完整性校验、任务检查点、已知云任务恢复查询；未知付费请求不会无提示重复提交。

0.4.3 将处理状态放在固定底栏，避免删除等忙闲切换挤动整排导航；同时保留录音详情区域的稳定占位。

## 使用边界

- 目前仅有特定 B01A 样机的验证，不保证其他机型、固件或每台 B01A 都兼容。
- 设备身份必须来自本机确认的受限配置，不能在公共源码或文档内固化真实设备白名单。**换设备或换 Mac 前须重新确认身份；无有效设备配置时连接入口应拒绝，不能取消身份校验或连接身份不明的外设。**
- 这是依赖 Mac 持续连接的实时录音方案，不等于已支持导出设备内的离线录音文件，也不是系统虚拟麦克风。
- 不刷固件、不登录厂商账号、不集成飞书。设备完全停止广播时，程序不能保证远程唤醒。
- Mac 合盖、手动休眠、蓝牙断开、磁盘不足等仍可能中断录音；恢复连接不会自动重新开麦。
- 早期归档格式的删除和跨日处理存在兼容限制，不能将“可显示”理解为一定能合并、上传或删除。不要直接改名 `.part` 文件冒充完整音频。

## 日常使用

1. 确保原手机 App 已断开占用；必要时按设备原有方式唤醒广播。
2. 打开应用并允许 macOS 蓝牙权限，点击连接。
3. 确认录音场景获得许可后，点击开始录音。
4. 点击停止，等待保存和自动合并完成；不要强制退出保存中的程序。
5. 在录音库查看音频与产物。只有需要云转写时，才配置自己的云服务并确认处理该条录音。

默认保存位置采用用户文稿目录，不绑定某个用户名：

```text
~/Documents/小豹录音棒/
└── YYYY-MM-DD/
    └── session-<UUID>/
        ├── manifest.json / events.jsonl
        ├── compressed-*.siren
        ├── pcm-*.wav
        ├── audio.wav                 # 完整性校验通过后自动合并
        └── ai/run-*/                 # 用户确认云处理后生成
```

具体结果文件、费用、云端对象保留与恢复规则见[转写与 AI 指南](<tools/B01AKeeper/AI_GUIDE.md>)。

## 隐私与云服务

- 默认录音和合并都在本机完成，不因停止录音自动上传。
- 启用云处理后，**原始音频会离开本机进入用户配置的 OSS/语音服务，逐字稿会提交给大模型**；请先取得必要许可。
- DashScope API Key 和 OSS AK/SK由用户自行配置，保存在本机钥匙串；仓库不提供账号或密钥。区域、桶名、API 地址与目录前缀等非密钥配置保存在本机偏好设置。
- OSS 对象不会自动删除；签名链接到期不等于音频已删除。请自行设置最小权限和对象生命周期。
- 「停止等待」不代表撤销已提交的云任务，也不保证停止服务商计费。
- AI 生成内容可能存在识别、责任人或日期错误，不能替代人工核对。
- 当前公开文档已按设备标识与邻近环境类别脱敏，但**本轮没有清理已公开 Git 旧历史，历史重写须后续另行确认**。准备公开镜像前仍须审查源码、构建产物与历史，不能只检查密钥或依赖忽略规则。

## 构建

本仓库以源码为主，构建产物不纳入 Git；不要将文档里的本地输出路径理解为已发布的安装包。

要求：

- Apple Silicon Mac、macOS 14 或以上；其他架构未验证。
- Xcode Command Line Tools / Swift 工具链、Python 3。
- 已安装的 FFmpeg 公共 `libavutil` 头文件与动态库。当前脚本检查 Homebrew 的常见前缀，不自动下载安装依赖，也不将该动态库完整打入应用包；**运行解码器的机器也需要兼容的运行库**。
- 正式构建使用你自己的有效代码签名身份；不要提交证书私钥或本机签名配置。

```bash
cd tools/B01AKeeper
python3 run_tests.py
# Swift 参数可直接透传，例如：python3 run_tests.py --enable-code-coverage
python3 -m pytest -q

# 将占位符替换成你自己的证书 SHA-1；发布目录已存在时会拒绝覆盖。
python3 build_app.py --signing-identity '<YOUR_CERTIFICATE_SHA1>' \
  --release-dir dist/local-build
```

[测试入口](<tools/B01AKeeper/run_tests.py>)先调用现有本地构建逻辑生成包目录下的 `.build/native/B01ASirenDecoder`，再以原生 arm64 启动 Swift 测试，避免 Rosetta/Conda Python 影响 xctest 架构；从其他目录通过脚本路径调用也会固定在包目录运行。直接使用底层 `swift test` 前须先准备该 native helper。`--help` 不编译或运行测试。

完整离线测试还需要已安装在 `/opt/homebrew/bin/ffmpeg` 或 `/usr/local/bin/ffmpeg` 的 FFmpeg 作为 legacy reference；应用运行的解码依赖是 `libavutil`，无需 FFmpeg 命令行程序。测试不需要真实设备、云配置、签名身份或用户 profile，不启动 App/BLE。夹具为[公共 APK 提示音和合成参考数据](<tools/B01AKeeper/Tests/Fixtures/SirenReference/>)，不是用户录音，不进入 App 安装包；无需被忽略的研究原始资源。脚本不调用 brew、不联网、不自动安装依赖。Intel 与其他平台未验证，不承诺支持。

仅用于隔离的本机开发测试时，可显式选择临时签名：

```bash
python3 build_app.py --ad-hoc --release-dir dist/local-test-build
```

**不要用临时签名或其他证书直接覆盖已有安装。** 签名、Bundle ID 或钥匙串 service 的变化可能影响蓝牙授权和已有凭据访问，需要独立安装或迁移方案。打包脚本本身不安装应用、不操作蓝牙、不开始录音。

### 公共构建与本机私有 profile（实现约定）

本轮源码改造须遵守以下规则；本节是实现与验收约定，不代表本文已验证构建或安装：

- [打包脚本](<tools/B01AKeeper/build_app.py>)新增 `--local-profile <绝对路径>`，显式读取仓库外的 `~/Library/Application Support/XiaoBaoRecorder/local-profile.json`；不得自动读取真实配置。输入须为当前用户所有、权限 `0600` 的文件，只读使用，不改写。
- profile 字段为 `schemaVersion: 1`、`deviceUUID`、`bundleIdentifier`，可选 `signingIdentity`。实际设备 UUID 只保留于本机；密钥仍在 Keychain，不得进入 profile。
- 不传 profile 的公共构建使用 Bundle ID `org.xiaobao.recorder`，不含真实设备配置，仍可编译和运行离线测试；连接入口必须拒绝，直至完成有效配置。
- 带 profile 的私有构建保留原本机 Bundle ID、凭据 service 与签名行为，避免破坏已有授权；本轮不安装或替换已安装 App，不迁移其数据。
- 应用包内 `DeviceProfile.json` 只写入 `deviceUUID`；该 JSON 不包含完整 profile、`bundleIdentifier`/签名字段或其它本机配置。Bundle ID 仍正常用于应用身份，不将完整 profile 作为资源打包。私有安装包及其 ZIP 不得发布。
- 示例与测试由源码实现提供；本文不创建任何私有配置或真实示例文件。此规则不构成读取钥匙串或私钥的许可。

## 目录与文档

| 入口 | 内容 |
| --- | --- |
| [应用开发说明](<tools/B01AKeeper/README.md>) | 构建、测试与源码入口 |
| [转写与 AI 指南](<tools/B01AKeeper/AI_GUIDE.md>) | 会话、确认、费用、完整性和任务恢复 |
| [核心逻辑](<tools/B01AKeeper/Core/>) | 录音、存储、合并、删除和云处理 |
| [原生界面](<tools/B01AKeeper/Sources/>) | SwiftUI / AppKit / CoreBluetooth 适配 |
| [测试](<tools/B01AKeeper/Tests/>) | 合成数据与模拟服务回归 |
| [研究资料](<research/README.md>) | 协议和解码研究；历史结论以当时阶段为准 |
| [解码器来源与许可](<tools/B01AKeeper/NativeSiren/NOTICE.txt>) | FFmpeg 衍生部分、修改说明及许可证边界 |

历史的[面板指南](<tools/B01AKeeper/PANEL_GUIDE.md>)和[连续录音指南](<tools/B01AKeeper/CONTINUOUS_GUIDE.md>)记录了旧版本行为，不能替代上面的当前说明；它们可能引用未纳入仓库的本地证据。

## 验证与许可

离线测试使用合成 PCM、公开参考向量、模拟 HTTP 和原生窗口布局检查。它们不表示所有蓝牙异常、真实付费云任务或全天无人值守场景均已验证；新增真机录音或云测试应另行明确授权。

解码器衍生源码有独立许可证和署名要求，详见[NOTICE](<tools/B01AKeeper/NativeSiren/NOTICE.txt>)与[LGPL 许可证](<tools/B01AKeeper/NativeSiren/COPYING.LGPLv2.1>)。研究引用代码的原始版权与许可应保留；不要据此推定整个仓库都适用同一个许可证。
