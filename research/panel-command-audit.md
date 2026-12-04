# B01A 设备面板命令静态审计

## 范围与适用性

仅静态阅读反编译代码与纯 Swift 编解码测试；未扫描/连接蓝牙、操作 GUI、执行目标 App、联网、升级或试发命令。未读取认证文件或私有研究目录。本次新增纯 API，传输、队列、Model/UI 由主线程集成。

用户已实测本机初始化18、默认绑定0D、0C01、0F、11、12；这不是本次新测试的结果。设备广播尾04对应SDK Version1，不是“B01A型号天然Version2”。[BleDeviceVersion:7–26](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/scan/config/BleDeviceVersion.java#L7-L26>) 定义Version1=4、Version2=5，兼容6为Version1。

## 请求与回复对照

下表 `H` 为 [BleCmdHelper](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java>)；回复分派依据 [Config:26–50](<cmcm/alternate-jadx/sources/d/y/f/a/a/b/c.java#L26-L50>)。数值均为十六进制字节；文中的秒数、包大小、页数为十进制。

| API | 请求包 | 回复opcode/严格接受shape | 发送源与解析源 |
|---|---|---|---|
| readSN | `0F` | `0F + 非空UTF8文本` | [H:209–216](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L209-L216>)；[s:11–20](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/s.java#L11-L20>) |
| readFirmware | `11` | `11 + 非空UTF8文本` | [H:193–198](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L193-L198>)；[j:11–16](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/j.java#L11-L16>) |
| readResource | `12` | `12 + 非空UTF8文本` | [H:201–206](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L201-L206>)；[r:12–15](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/r.java#L12-L15>) |
| readVolume / setVolume(n) | `03` / `03 n` | **`01 n`**，仅2字节，n=0…4 | [H:277–288](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L277-L288>)；[w:11–16](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/w.java#L11-L16>)；[VoiceSize:4–18](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/cmd/eums/VoiceSize.java#L4-L18>) |
| readSleep / setSleep(seconds) | `04` / `04 + 4字节LE秒数` | **`02 lowByte`**，仅2字节，B4→180、2C→300、58→600、84→900；2C修正有下述限制 | [H:299–336](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L299-L336>)；[i:12–13](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/i.java#L12-L13>)；[SleepTime:4–17](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/cmd/eums/SleepTime.java#L4-L17>) |
| readName | `21` | `21 + UTF8名称`，总长2…28；去尾零及单个尾04，其余控制字符拒绝 | [H:75–82](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L75-L82>)；[g:11–16](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/g.java#L11-L16>) |
| setName(name) | `15 + UTF8 + 04 + 补零`，**固定28字节** | **`15 01`→acknowledged(true)，`15 00`→false**，其它nil；不是name回复 | [H:368–376](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L368-L376>)；[h:11–14](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/h.java#L11-L14>) |
| readLamp / setLamp(open) | `16` / `16 00`开、`16 01`关 | `16 00/01`，仅2字节；lamp(true/false) | [H:85–90](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L85-L90>)、[H:264–274](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L264-L274>)；[m:11–18](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/m.java#L11-L18>) |
| readCharging | `25` | `25 00/01/02`→未充电/充电中/充满，仅2字节 | [H:185–190](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L185-L190>)；[b:11–16](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/b.java#L11-L16>)；[Charging:4–10](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/cmd/eums/Charging.java#L4-L10>) |
| setPacketSize(size) | `20 code`，20/40/80字节→code0/1/2 | `20 code`，仅2字节、code0…2→packetSize(20/40/80) | [H:471–473](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L471-L473>)；[SpeedType:4–18](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/version/enums/SpeedType.java#L4-L18>)；[t:10–24](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/t.java#L10-L24>) |
| deviceInfoPage(page) | `27 page`，page仅0…255 | `27 complete advance payload…`，complete仅0/1；advance限0…127；未完成须非空、正advance且下一页不越255 | [H:397–402](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L397-L402>)；[f:17–33](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/f.java#L17-L33>) |
| languageMD5 | `30 + ASCII(n=lang i=v) + 补零`，40字节 | `30 + 32个ASCII十六进制字符`（可尾零填充），返回languageMD5 | [H:93–97](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L93-L97>)；[l:11–16](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/l.java#L11-L16>) |
| record(action) | `14 action`，拒绝0、开始1、停止2、进入3、退出4、推送确认5 | `14 action`，仅2字节且与当前命令action一致；recordingState | [H:71–73](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L71-L73>)、[H:141–175](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L141-L175>)；[o:15–58](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/o.java#L15-L58>) |
| stopIncomingData | `26` | 仅单字节`26`→stoppedData（保守shape，待实机确认是否带payload） | [H:223–233](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L223-L233>)；[e:12–25](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/e.java#L12-L25>) |

## 关键差异、限制与防误判

1. **请求opcode不等于回复opcode**：音量03→01，休眠04→02。04/05是音频确认/flow，[Config:30–33](<cmcm/alternate-jadx/sources/d/y/f/a/a/b/c.java#L30-L33>) 和 [AudioConfirm:11–30](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/a.java#L11-L30>) 明确区分。不会把任何04帧当休眠读值。
2. **休眠SDK缺陷**：写包官方预设180=B4 00 00 00、300=2C 01 00 00、600=58 02 00 00、900=84 03 00 00。SDK回复只取首数据字节，且把2C错误映射FIFTEEN(900)。本实现按四个预设互异低字节修正2C→300；这是基于写包的数学唯一映射，**尚待实机写后读回验证，不是新实测结论**。只支持这四个值；其他写值throw unsupported，未知回复nil。写ACK与读回使用同一shape，但保存/恢复原值仍应另发readSleep验证，不接受5字节猜测回复。
3. **名称**：SDK helper仅分配28字节并复制调用方字符串，不自动加04，也不保护溢出。按任务明确要求保留本机Version1尾04：显示名最多26 UTF8字节，用户不得自带协议控制字节，不截断；空名允许编码（尚未试机，UI可另限制）。readName仅display去尾零/一个尾04，非中间字节清洗；SDK原解析直接返回原始文本，去尾是面板显示策略。名称ACK源码将任意Java正signed byte当成功，面板更保守只接00/01，没有证据证明02是合法成功码；未伪造名称已更新，须再readName。
4. **音量**：公开Int取真实wire等级0…4，不是百分比，也不是1…5；不沿用SDK越界默认level_1。灯true编码0（不是1）。充电是枚举0/1/2，不是电池百分比。
5. **传输包大小**：命令是20（十进制32），**不是13**；不能从方法名SpeedMode推成音量/播放速度。Version1回复调整360字节组内20/40/80分包；Version2走不同缓存辅助路径，面板只编码/报告，不修改接收器。非法尺寸throw unsupported。
6. **设备信息分页**不是Flash备份/内存转储。SDK追加payload到字符串buffer并按signed advance请求下一页；面板返回原始chunk，不自动分页、不拼成文件、不导出。对未知complete值、负signed advance、无进展页与越界下一页保守nil；这是本地安全约束而非额外硬件能力声明。
7. **语言MD5**查询的是`n=lang i=v`语言配置，不是固件校验/完整性证明。SDK仅按字符串返回；面板保守限定32位hex，其他文本nil。该helper本身无Version1保护，不代表已确认本机支持。
8. **录音控制**存在SDK模式切换、数据接收器与回调副作用；本API只有14控制包/确认，不声称已完成录音存储/实时流。SDK拒绝命令发送时错误登记RECORD_END，而解析登记RECORD_REFUSED；面板按wire action0严格匹配。旧版本还见record状态6，但新版无相应action，故nil。
9. **停止传入数据**SDK没有检查ACK payload语义，Version2额外清接收缓存；面板只接单字节26，不虚构00/01含义。若真实设备回复带payload会超时并需静态/实测补证，不能自动放宽。
10. `PanelReply.acknowledged(Bool)`是相对最初需求列表的唯一新增reply case，用于名称写ACK，避免队列永远超时。其余公开枚举、`packet()`、`expectedOpcode`、中文`label`、`isMutation`均保留要求。中文label不嵌入SN值、用户名称或其他设备标识。SN文本保留wire的X前缀；与SDK [s:14–16](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/s.java#L14-L16>) 自动删X不同，避免不可逆改变标识。
11. 文本统一严格UTF8、非空、无控制字符；普通文本回复上限512字节，名称总长上限28；尾零作为填充去除。SDK未提供这些总长约束，属于保守本地边界，可能拒绝未来扩展shape。未知/畸形均nil，无日志/文件写入。

## Version1 / Version2 与旧源码对照

- 公共SparkSDK [setDevName/setLite/setSleepTime/setVoiceSize:262–288](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java#L262-L288>) 只是委托同一helper，未证明每台硬件所有指令都可用。
- Version1对notifyFileStart/notifyFinish/notifyStart直接success、不发Version2的31文本控制包：[H:108–138](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L108-L138>)。学习UI/语言切换也有Version1跳过：[H:487–494](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L487-L494>)、[H:616–628](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L616-L628>)。不把这些高级Version2语义套到本机。
- AudioConfirm04在Version1交给旧音频发送器，在Version2交给数据通道；停止26在Version2清理额外缓存：[AudioConfirm:12–30](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/a.java#L12-L30>)、[DataStop:15–23](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/e.java#L15-L23>)。
- 旧 [BleCmdModel:103–109](<jadx/sources/com/zhytek/ble/b/b.java#L103-L109>) 同样27分页/26停止；[旧:162–169](<jadx/sources/com/zhytek/ble/b/b.java#L162-L169>) 同样0F/11/12；[旧:180–230](<jadx/sources/com/zhytek/ble/b/b.java#L180-L230>) 同样03/04与休眠LE写包；[旧:233–260](<jadx/sources/com/zhytek/ble/b/b.java#L233-L260>) 灯开0关1及音量；[旧:276–305](<jadx/sources/com/zhytek/ble/b/b.java#L276-L305>) 有20模式0/1/2且名称支持28/20两种总长，不能用旧20字节名称格式替代本机28字节要求。
- 旧 [CmdParse:74–156](<jadx/sources/com/zhytek/ble/b/a.java#L74-L156>) 也将01/02分派为音量/休眠，04独立音频；旧17是音质K08/K16：[旧:175–182](<jadx/sources/com/zhytek/ble/b/a.java#L175-L182>)，不能误当packetSize。旧record允许额外状态6：[旧:195–216](<jadx/sources/com/zhytek/ble/b/a.java#L195-L216>)，新版不据此猜新状态。

## 测试记录与交接

- 三个目标文件最初glob均不存在。先创建 [DeviceProtocolTests](<../tools/B01AKeeper/Tests/DeviceProtocolTests.swift>)，后实现 [DeviceProtocol](<../tools/B01AKeeper/Core/DeviceProtocol.swift>)。
- 首轮RED：`swift test --filter DeviceProtocolTests` exit1（并行新增AudioReceiverTests缺少其尚未落地类型，构建先被阻断）；独立swiftc typecheck也出现PanelCommand/DeviceProtocol/PanelRecordAction不存在，但初次缺XCTest搜索路径，随后补齐overlay路径排除了该环境问题。不能把这次构建失败称为“所有断言已运行的RED”。
- 初版实现GREEN：同一过滤命令，5 tests / 0 failures，2026-12-01 13:08:27本地时间；编译1.48秒，测试约0.002秒。此版本尚未包含后续由主线程确认的20包大小、2C→300、名称acknowledged。
- 收到主线程明确禁止共享SwiftPM后停止编译；上述三项修正已先更新对应测试再实现，最终版本由主线程统一跑过滤测试。**最终版本尚未在本子线程再次编译，勿将初版5通过冒称最终验证。**
- 当前5个测试方法覆盖：全部read包与非同值reply opcode；音量/休眠/页边界；全部record action；UTF8名称26/27字节与多类控制字符；04音频误判防护；严格标量/长度；文本/MD5/分页畸形；20/40/80模式映射；名称ACK00/01与未知02拒绝。无硬件依赖、不试发。
