# 继续研究：离线解码原型与绑定码路径

日期：2026-11-30（Asia/Shanghai）。本轮没有蓝牙扫描/连接/订阅/写入，也没有执行 APK 或其中的原生库、没有调用 App 业务服务。使用本机已有 FFmpeg 解码 APK 中作为数据存放的短音频提示，不执行这些数据。

## 一、得到可运行的电脑端离线解码原型

[离线解码器](<decode_siren.py>)调用本机已有 FFmpeg 的 **generic `siren`** 解码器，而不是加载 Android `.so`。目前只接收已剥除 BLE 序号/重传信息、连续排列的 **40 字节压缩帧**；不是蓝牙驱动，也不能从设备直接获取音频。

### 实测证据

对 APK 中全部23个 `.g722` 文件及无扩展名的 `checknetwork`，共24个内置提示音数据样本：

- **22/24 严格解码成功**：FFmpeg无警告/报错、输出 16 kHz / 单声道 / 16-bit PCM WAV，样本数严格等于 `压缩字节数 / 40 × 320`。
- **2/24 被拒绝**：`checknetwork_en.g722`、`tw_not_can_use_en.g722`；保留错误证据，没有静默吞掉坏帧或把短输出算成功。
- `checknetwork_en.g722` 初始宽松探测时 FFmpeg 虽然退出0，但226帧只输出225帧、少320样本，有1个解码错误。因此工具同时检查 stderr、退出码、WAV格式及完整样本数；不能只看 exit0。
- 示例 `power_not_good_en.g722`：5960压缩字节，149帧，47680个PCM样本，即2.98秒。

证据：[批量结果](<evidence/codec-probe/batch-results.json>)、[初始探测](<evidence/codec-probe/results.json>)、[单个报错流的调试日志](<evidence/codec-probe/checknetwork_en.debug.log>)、[严格工具输出的试听样本](<evidence/codec-probe/offline-demo.wav>)。

**结论边界：**这是“App内置提示音→电脑WAV”的可运行验证，不是“翻译棒实录音频→电脑”的验证。没有试听或转写核验语义，没有与原 App 解码结果逐样本比较，没有证明设备上行与所有内置提示音完全同格式；不能声称100%兼容或已经做成电脑麦克风。

### 用法

```bash
python3 research/decode_siren.py input-40byte-frames.raw new-output.wav
```

依赖本机 `ffmpeg`，需要 `siren` 解码支持。不覆盖现有输出；空数据、非40字节整数倍、超过4MB输入、解码错误、输出帧数不全均拒绝。输出成功前仅在私有临时目录处理中间文件。原始输入不被修改。

工具内部使用临时 WAV 作为定长分包容器：标签 `0x028E` 仅用于解复用，**必须以 `-c:a siren` 覆盖默认 MSN Siren 解码器**，并用 `-max_size 40` 保证每包一帧。这个中间容器本身不能当作正确编码格式交付给其它播放器。`0x028F` 在FFmpeg映射里是G.722 ADPCM，不是本次使用的算法。

### 测试与安全检查

先写[测试](<test_decode_siren.py>)并确认无实现时失败，再实现，22项测试全部通过。包括畸形帧、超长输入、容器字段、保持payload、禁止覆盖、缺解码器、超时、非零退出/退出0但有诊断、PCM格式及长度不符、两个有效真实样本和已知错误样本拒绝。

```bash
python3 -m pytest research/test_decode_siren.py -q
```

未安装任何依赖。环境有pytest但无pytest-cov/coverage，因此使用标准库trace记录执行行、dis枚举可执行行测量，75/77 = **97.4%行覆盖**，不是分支覆盖率，也不包含FFmpeg内部。见[覆盖率结果](<evidence/decoder-coverage.json>)。CLI实际生成试听样本成功。

安全复核：subprocess使用参数列表、无shell拼接；原输入路径不交给FFmpeg（使用固定临时容器）；临时目录由系统安全创建；有大小/时间限制，输出独占创建，工具不读取凭据、无联网与蓝牙代码。该原型仅面向用户本地可信样本研究，不是处理恶意多媒体输入的隔离服务。

## 二、为什么这条公开解码路线合理

前一轮只能从库符号猜MLT/Siren家族；本轮还核对了公开实现：

- [PJSIP官方文档](https://docs.pjsip.org/en/latest/api/generated/pjmedia/group/group__PJMED__G7221__CODEC.html)明确支持16kHz采样下的非标准16kbps模式，范围16000–32000、步进400，并非只有常见24/32kbps。保存的[摘录:29–37](<reference/pjsip-g7221-doc.txt#L29-L37>)可复核。
- [PJSIP实现](https://github.com/pjsip/pjproject/blob/master/pjmedia/src/pjmedia-codec/g7221.c)对应[本地:198–218](<reference/pjsip-g7221.c#L198-L218>)校验模式。公开可读不等于无需许可：PJSIP及参考库的授权要分别审核。
- [FFmpeg n8.0 Siren源码](https://github.com/FFmpeg/FFmpeg/blob/n8.0/libavcodec/siren.c)的[通用初始化:392–434](<reference/ffmpeg-siren.c#L392-L434>)使用14个regions，不使用MSN专有2bit头和4bit校验；[解码:706–822](<reference/ffmpeg-siren.c#L706-L822>)接受整个包的位数并输出320样本。
- [FFmpeg RIFF映射](https://github.com/FFmpeg/FFmpeg/blob/n8.0/libavformat/riff.c)对应[本地:587–588](<reference/ffmpeg-riff.c#L587-L588>)，区分MSN Siren和ADPCM G.722。
- [Lastique/libg7221](https://github.com/Lastique/libg7221)的[解码初始化:649–697](<reference/libg7221-decode.c#L649-L697>)也接受16kbps，但[COPYING](<reference/libg7221-COPYING>)含历史Polycom授权条款；本轮只作静态参考，未编译、未并入原型，也不对当前专利状态作结论。

本轮FFmpeg使用本机已安装的二进制；下载的公开源码仅作参考，没有运行其中的构建脚本。原生库的静态入口/位序/状态分析见[原生解码深追](<native-codec-deep.md>)，其推断与22个样本的成功结果相互支持，但不构成原App位精确兼容证明。

## 三、绑定码：找到最小数据需求，尚未取到实值

[绑定深追报告](<binding-deep.md>)明确了合法复用路线：

- Android App将登录返回的 `DeviceBindCode` 保存到自己的LitePal数据库，配置库名为 `spark.db`；预期表 `storekeyvaluemodel` 的key=`DeviceBindCode`，value是字符串文本字节。**这是源码推导，不是已查看真实数据库。**
- 重启恢复缓存后，连接可直接取这16字节码，不要求每次现场请求云端；但没有验证固件是否接受跨电脑复用、是否有绑定副作用。
- “跳过登录”仍调用云登录，不是无认证路径。录音模式只改变绑定包尾字节，仍携带绑定码。
- 不应清App数据、退出账号、重装或重新guest登录来找码，以免覆盖现有状态。
- 下一步先确认手机是Android还是iPhone，以及原App连接/录音是否真的成功；本轮不擅自读取手机私有数据、不猜码、不重新登录。

若是Android且用户已有自有离线备份，可在明确授权后仅检查本地副本中目标key是否存在、长度/格式，不打印值；若需研究真实Android数据库，届时加载数据库检查技能并先验证schema。若是iPhone，不能套Android数据库路径，需另选用户授权的备份或通信日志路线。

## 四、下一步可实施顺序

1. 用户确认手机平台及App能否实际录音；保存现有App数据，不解绑、不重装。
2. 在单独授权、最小隐私范围内取得用户自己的绑定信息或连接日志。绑定码仅留用户本机，不上传、不写研究报告。
3. 只有明确允许协议写入/通知订阅后，尝试真实业务连接并接收一小段上行压缩音频；本轮及此前只读授权均不涵盖这一步。
4. 对真实40-byte帧用本原型严格验证；有任何解码错误先保留原始证据，不静默补零、不把少帧输出当成功。
5. 首个硬件原型目标仍为“收到一段实录并生成WAV”，之后再接ASR与文本输入。
