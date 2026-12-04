# B01A 面板受控短录音：接收协议审计（纯离线）

## 结论与上线门槛

**SDK Version1 的序号、360-byte 分组与 ACK 位图在新旧两份真实反编译源码中一致，足够实现有边界、拒绝缺包的纯 Swift 重组器；不等于 B01A 实机兼容性或可播放已经验证。** 本次仅新增 [接收器](<../tools/B01AKeeper/Core/AudioReceiver.swift>)、[离线测试](<../tools/B01AKeeper/Tests/AudioReceiverTests.swift>) 和本报告。未修改现有模块，未触碰认证资料或 private 目录；没有蓝牙、GUI、网络、进程控制、执行目标 App、实际录音或执行 FFmpeg。

优先风险：

1. **20/40 bytes 是 BLE 通知整包尺寸，40-byte Siren 帧是 codec 帧尺寸，二者绝非同一个边界。** 默认 SDK 是20，收到 `20 01` 才是40；即使初始化器按要求默认40，面板也必须使用确证的协商值创建接收器，未知时不得擅自按40拼接。
2. **绑定包末字节03是否是录音必要条件，静态证据不足。** 旧 App 录音状态绑定03、新 SDK提供布尔参数选择03；它们并未证明普通绑定00后 `14 03` 必定失效，也没有证明两种设置等价。不得为录音静默改绑定、重连或试探固件。缺此先决证据时，UI应明确标为实验功能/不可保证，而不是承诺能录。
3. 接收正确仅产生连续压缩字节，不保证 codec 兼容。若尺寸协商、会话归属、总长或固件行为不符，应只保留经用户同意的**有界原始通知**，标记不完整/不可播放；禁止伪造 PCM 或填零后宣称成功。

## 真实源码证据

依据既有 [音频分析](<audio-analysis.md>)、[BLE分析](<ble-analysis.md>) 进一步直接阅读旧 v1.2.7 源码及新 SDK Version1 分支；不是只依赖报告转述。jadx 输出仍属于静态证据，未重新反编译或执行 Android native 库。

### 路由与会话

- 命令 FF01/FF02、数据 FF11/FF12 常量见新 [BleConstant:10–22](<cmcm/alternate-jadx/sources/d/y/f/a/g/b/a.java#L10-L22>)；新 [BleService:24–30](<cmcm/alternate-jadx/sources/d/y/f/a/e/i.java#L24-L30>) 明确区分 Version2 路径与 Version1 `CurrentMessage.b`，不能把二代协议混用。
- 旧 [CurrentMessage:194–213](<jadx/sources/com/zhytek/ble/a/e.java#L194-L213>)：开始会话重置接收状态；没有会话不接收数据；`0B`长度由1..4字节 little-endian 解析。新 [CurrentMessage:119–139](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/h.java#L119-L139>) 与 [长度解析:221–223](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/h.java#L221-L223>) 相同。
- 旧 [0901分支:268–304](<jadx/sources/com/zhytek/ble/a/e.java#L268-L304>)：首次 `09 01` 开始，重复0901允许拼接，并非每次都清空。因此调用者只对真正新会话 `begin()`；UI Start不等于设备0901。FF02控制包绝不能喂给 `ingest`，只有FF12通知可喂。
- `0B`是压缩净数据总长，不含BLE序号。调用方须先检查通知至少5字节，用 UInt32 LE读取，转 Int 后先限额，再调用 `finish(expectedBytes:)`。不要把 `14 02` 停止状态本身当完整性证明。新 [0B处理:142–171](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/h.java#L142-L171>) 还有短于720字节清理等产品策略；本接收器不复制这种UI阈值。

### 序号与360净字节边界

- 旧 [AudioBuffer:43–56](<jadx/sources/com/zhytek/ble/a/a.java#L43-L56>)、新 [reset:52–58](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/d.java#L52-L58>) 把组起点设0；旧 [advance:60–73](<jadx/sources/com/zhytek/ble/a/a.java#L60-L73>)、新 [advance:61–74](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/d.java#L61-L74>) 按实际连续通知数推进 `%256`。**组间不重置，首字节不是组号。** 下行 [分帧器:130–144](<jadx/sources/com/zhytek/ble/a/d.java#L130-L144>) 也对每通知序号+1、写入低8位，佐证同一序号模型。这里是 SDK 期望的固件合同，不是已测固件承诺。
- 当前起点前后规则不是任意排序：旧 [接纳窗口:81–104](<jadx/sources/com/zhytek/ble/a/a.java#L81-L104>)、新 [窗口及缓存:175–198](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/d.java#L175-L198>) 接纳从组起点开始的三个组通知范围，模256回绕，右端不含。
- 每组360净字节。旧 [拼组:153–185](<jadx/sources/com/zhytek/ble/a/a.java#L153-L185>)、新 [拼组:106–139](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/d.java#L106-L139>) 去掉每通知首字节，最后一个通知只取组剩余字节，不能把填充当音频。
- 新 [默认/组数计算](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/h.java#L8-L27>) 与旧 [配置](<jadx/sources/com/zhytek/ble/config/b.java#L10-L12>)、[组数计算](<jadx/sources/com/zhytek/ble/config/b.java#L34-L45>) 一致：`ceil(360/(packetSize-1))`。

| 整包尺寸 | 每通知最大净载荷 | 每组通知数 | 完整组最后通知净载荷 | 完整位图 |
|---|---:|---:|---:|---|
| 20 | 19 | 19 | 18 | FF FF E0 |
| 40 | 39 | 10 | 9 | FF C0 00 |
| 80 | 79 | 5 | 44 | F8 00 00 |

新 [SpeedCmdParse:14–23](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/t.java#L14-L23>) 明确 `20 01→40`、`20 02→80`、其余→20。旧 [发送20协商:195–205](<jadx/sources/com/zhytek/ble/b/c.java#L195-L205>) 确认请求字节；需以响应为准，不按请求/ATT MTU猜测。

### 08 ACK（已逐位核实）

旧 [ACK:120–141](<jadx/sources/com/zhytek/ble/a/a.java#L120-L141>)、新 [ACK:82–103](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/d.java#L82-L103>) 完全一致：

```
08 startSequence bitmap0 bitmap1 bitmap2
slot i → bitmap[i/8] 的 (7-i%8) 位；1=已收到
slot序号=(startSequence+i)%256
```

位图只描述**当前一组**（最多19通知），不是三个组，也不是24个音频帧。先按旧组起点生成ACK再推进，见新 [AudioCache:87–103](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/e.java#L87-L103>)。新 [CurrentMessage:67–70](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/g.java#L67-L70>) 仅Version1发送此ACK，旧 [回调:69–72](<jadx/sources/com/zhytek/ble/a/e.java#L69-L72>) 亦发送同一包。缺包重试由外层约500ms计时，见旧 [BleReceiveData:98–122](<jadx/sources/com/zhytek/ble/a/c.java#L98-L122>)、新 [计时器:74–85](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/a/f.java#L74-L85>)。

### 14录音与record03边界

新 [录音发送接口:141–174](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L141-L174>) 明确 `14 03 enter`、`14 01 start`、`14 02 stop`、`14 04 exit`。自动设备录音邀请不可当作用户同意。旧 [录音分析控制表](<audio-analysis.md#L20>) 另列00取消、05同意邀请。

旧 [绑定:220–231](<jadx/sources/com/zhytek/ble/b/c.java#L220-L231>) 在录音页面状态选择末字节03，否则00。新 [绑定构包:422–447](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L422-L447>) 布尔参数z2同样控制03/00。这是**App选择策略，不是固件验证必要性**。独立 `recordIn` 仅发送14 03，没有在该方法内重绑；这也不能反向证明所有调用前置路径未绑定03。结论保持未知。

## 新增纯Swift API与保守差异

[AudioReceiver](<../tools/B01AKeeper/Core/AudioReceiver.swift>) 不依赖Foundation/CoreBluetooth；具有要求的公共初始化器、begin、ingest、finish以及只读totalBytes。`AudioReceiveResult`只有ACK/计数/静态错误，无音频内容。

- `totalBytes`与`acceptedBytes`是唯一已保留净字节（含尚未连续的未来组缓存），不含序号、完整组最后通知的填充或重复数据。
- 组内重排、三个组接纳窗口、序号跨255回绕；同序号同内容去重，不像旧代码把重复通知重复计数。冲突重复、非法尺寸、超限为sticky failure，begin才重置。旧通知超出窗口丢弃并返回当前组位图。
- 只复制与包长度一致的实际数据。不填补洞，不把部分组最后通知的未知字节猜作填充，不把“日志声称写尾包”当实现证据。旧 [尾包录音分支:53–66](<jadx/sources/com/zhytek/ble/a/e.java#L53-L66>) 只有日志；新 [尾包回调:23–60](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/g.java#L23-L60>) 才有更多录音路径，不能概括为所有版本可靠。
- **附加 `acknowledgements:[[UInt8]]`**：一次补洞可能完成多个已缓存组，调用方须按顺序发送所有完成组ACK。`ack`只是最后一个兼容字段。未完成组也提供当前位图；外层可保留并按SDK的500ms重试节奏调度，完整组ACK应立即发送，避免逐通知写命令造成写队列洪泛。本结构不执行任何调度。
- `finish(expectedBytes:)`仅在总净长度精确一致、所有剩余通知连续时返回字节；失败不销毁状态，外层可在限时内等重传再试。无总长只允许完整组。成功后关闭会话并释放内部音频数组。**面板不得把无总长的finish成功当成完整录音证明**；受控录音必须等待0B并传总长。
- 末组可为80、359等任意实际净长；解码器另行要求非空且40整除。这种分层不会把不完整codec帧当可解码音频。
- 协议本身没有会话ID/CRC；跨完整256序号周期的极端迟到包、相同序号来自前会话等不可仅凭一字节辨别。外层须隔离会话、停止后拒绝通知、处理断连与超时，不可宣称密码学完整性或抗任意重放。

## 离线TDD与验证

先glob确认三目标不存在，再写测试。实现前编译测试得到RED：`cannot find AudioReceiver / AudioReceiveResult`；初次独立XCTest构建还发现必须指定Xcode overlay以及Darwin无XCTMain，因此最终测试文件提供不依赖XCTest运行器的独立条件入口，正常SwiftPM模式仍为XCTest。

另补“359-byte末组占满全部通知槽”与“短组后又跟完整组不应视为有效尾部”两项回归：每项先运行得到断言RED（exit133），再分别修正短末组判定和尾组边界，重新GREEN。

```sh
swiftc -parse-as-library -D AUDIO_RECEIVER_STANDALONE \
  tools/B01AKeeper/Core/AudioReceiver.swift \
  tools/B01AKeeper/Tests/AudioReceiverTests.swift \
  -o /tmp/b01a-audio-receiver-tests
/tmp/b01a-audio-receiver-tests
```

结果：7个测试方法全部通过，覆盖20/40/80、MSB位图、重复/冲突、缺包后补、三个组缓存、270通知跨256回绕、80/359-byte尾组、完整组填充截断、非法参数/长度/容量、状态重置。`swiftc -profile-generate -profile-coverage-mapping` 加 llvm-profdata/llvm-cov：**110/110行100%，23/23函数100%，regions 98.73%**；Swift coverage没有输出分支覆盖，不能把它说成100%分支覆盖。也单独完成正常XCTest模式typecheck，未使用SwiftPM共享构建目录或执行App。构建产物仅在/tmp。

## 无Python的Siren→WAV路径与许可边界

现有 [decode_siren.py:29–80](<decode_siren.py#L29-L80>) 是离线实验，不是接收器。可直接在Swift实现相同RIFF carrier生成和严格WAV校验，再用已有 [/opt/homebrew/bin/ffmpeg](</opt/homebrew/bin/ffmpeg>) 的**受限Process**解码，不需要Python或下载第三方库。本轮只用 `test -x` 确认该路径可执行，未运行FFmpeg、未检查其编译配置，故不声称当前二进制已验证带siren解码器。

建议后续单独授权实现：

1. 收到连续净字节且非空、40整除、限额后才生成私有临时目录与carrier。WAV carrier tag `0x028E`只为demux；强制generic `siren`，绝不让系统按MSN Siren默认解码。
2. 固定绝对可执行路径、参数数组（不用shell、PATH解析或用户自定义命令），本地file输入输出；参数沿用 `-nostdin -hide_banner -v warning -xerror -n -max_size 40 -c:a siren -i <carrier> -c:a pcm_s16le <new.wav>`。更进一步限制协议为本地file、输出限额、超时和stderr限额；用户撤销时仅终止本次专属解码子进程。此处只是设计，未执行任何Process或进程控制。
3. 退出码必须0，任何stderr诊断都拒绝；自行解析输出RIFF，验证PCM1、16kHz、mono、16bit、精确 `compressed.count/40*320` samples及对应数据字节数。不能只看FFmpeg exit0、扩展名或生成了文件。输出仅原子写入用户批准的新文件，失败不暴露半成品。
4. 固定帧40→640 PCM仅有App包装代码与选定打包提示音样本的实验依据；脚本明确未与真实B01A录音/原App位精确对比。严格解码成功也不自动证明录音内容与时长来自当前设备。
5. App不下载/打包Android .so、Siren库或FFmpeg。用户既有FFmpeg作为外部工具，可避免把特定第三方二进制随App重新分发，但**不等于消除许可或专利义务**。FFmpeg具体LGPL/GPL/非自由选项取决于该二进制实际配置；若将来分发、静态/动态链接或复制实现，须另核对许可证、版权声明、源码/可重链接义务与codec专利辖区。本轮未核验其构建配置，也不提供法律结论。反编译源码仅作互操作研究证据，不能据此复制/再分发其闭源音频实现。

最终面板应先保证用户明确短录音同意、可见倒计时与硬时限、Stop/异常清理、只记录计数和错误、未经同意不留存音频；原始通知与解码文件同样属于敏感音频。只要协商/record03/固件兼容性尚有未证实项，必须保留“不承诺可播放”的降级路径。
