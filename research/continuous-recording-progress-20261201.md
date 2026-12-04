# B01A持续录音：实现进度与验证门槛

## 当前阶段：0.3候选版已构建，等待用户切换与现场验证

0.3 RC1已集成GUI、持续录音生命周期和30秒实时资格门槛，并保留新图标；当前用户应用尚未自动切换。不能把下面的离线证据称作实机持续录音成功。没有自动启动麦克风、改绑定、刷机、OTA或云上传。用户提供过4.06秒WAV，已核对16kHz/单声道/PCM16与文件长度；没有播放或分析私人录音内容。

### 已实现的基础

- [流式重组器](<../tools/B01AKeeper/Core/AudioReceiver.swift>)：沿用20/40/80通知、序号回绕、360净字节组和全部ACK；streaming模式立即交付完整连续组，只保留最多3组。结束时仍需0B总长，finish只交付未输出的尾部，不重发前缀。
- [单进程流式解码](<../tools/B01AKeeper/Core/SirenStreamDecoder.swift>)：整个录音只用一个已有本地FFmpeg保持codec状态，输入和输出分别有固定排队限额；只允许pipe协议，不用shell，不下载任何二进制。40压缩字节对应320样本，16kHz下为2000压缩字节/秒、32000 PCM字节/秒。
- [私有归档](<../tools/B01AKeeper/Core/ContinuousArchive.swift>)：唯一0700会话目录、0600文件、排他创建、inode核对及独占改名；原始Siren与PCM分别精确切段。默认600秒，WAV保持16kHz/mono/16bit。磁盘失败保留已有片段，损坏.part不得冒充完成WAV。
- [有界桥接管道](<../tools/B01AKeeper/Core/ContinuousRecordingPipeline.swift>)：串行IO队列独占归档，先保存确认的压缩前缀，再喂同一解码器；PCM回调仅有界入队，约1Hz进度只使用一个合并定时器。只有传输总长、解码器、PCM样本比与归档全部通过才能标整场complete。
- [录音归属与时序状态机](<../tools/B01AKeeper/Core/RecordingFlowScope.swift>)：没有用户开始授权、enter确认和start提交，不接受会话；start业务确认前不允许持久化为已确认录音。重复0901在已有数据后视为歧义，不盲目拼接/重置；冲突长度或倒退时钟失败关闭。
- [自测与恢复结果](<../tools/B01AKeeper/Core/SelfTestOutcome.swift>)已接入面板控制器：主流程失败但原值恢复成功只能显示“已恢复”，不能显示整轮自测通过；恢复读回与真正改动验证区分。

## 已得到的离线证据

1. 两种通知档位各14,400,000字节、40,000组加速重组，等效Siren两小时字节量，反复序号回绕，留存≤1080字节。不是两小时实录，也不证明硬件能持续发送。
2. [公开提示音解码探针](<evidence/continuous-decoder-probe.py>)与[结果](<evidence/continuous-decoder-probe-result.json>)：输入尚未EOF就得到PCM；忽略一帧声明长度的管道输出与原有限文件解码比特一致；已知坏样本被拒绝。不使用用户音频。
3. 独立管道测试以公开fixture模拟631.76秒音频，默认600秒精确分段，PCM字节数为压缩字节数16倍，且前缀与连续解码参考相同。只等待计算/IO时间，没有实际等待631秒或操作设备。
4. 审查发现并发append/finish可让EOF越过已接纳尾帧；确定性XCTest先真实RED断言失败，改为同锁接纳/入队/EOF后GREEN。归档空会话不得complete也有真实RED→GREEN覆盖。
5. 本轮最终统一SwiftPM：125项XCTest全部通过（46.74秒），图标打包3项pytest通过；[纯Core覆盖证据](<evidence/continuous-core-coverage-phase1-20261201.json>)为1533/1584行，96.78%。这明确不包含GUI/CoreBluetooth回调或实机覆盖；测试只编译App，没有启动它。

## 必须先实机确认的前提

阅读真实新旧Java后可证明SDK有按组增量回调、解码和写文件路径，但无法据此证明这台固件在当前00绑定下于stop之前持续上行。单次WAV成功也可能来自停录后的上传。

源码索引：
- [旧完整组立即交付](<jadx/sources/com/zhytek/ble/a/e.java#L69-L114>)、[新录音组回调](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/g.java#L67-L130>)、[录音页按组解码写文件](<cmcm/alternate-jadx/sources/d/y/p/f/t.java#L146-L163>)。
- [新0901重置逻辑](<cmcm/alternate-jadx/sources/d/y/f/a/g/g/h.java#L260-L273>)与[旧版重复0901拼接](<jadx/sources/com/zhytek/ble/a/e.java#L268-L304>)存在差异，故持续模式先按歧义失败关闭。
- [手机侧2小时策略](<cmcm/alternate-jadx/sources/d/y/p/f/t.java#L103-L121>)是App策略，不是B01A硬件上限；没有静态证据证明内部容量、10min硬件切段或固件长录时限。
- [14状态解析](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/o.java#L20-L52>)表明exit还会清理会话，应按“请求停止→排空并校验→退出”处理，不能一停就exit截尾。

最小现场门槛：用户明确开始一轮约30秒验证（不是程序自动录音），只记录相对单调时间、start/stop回执、0901/0B、FF12净字节与完整组数；必须在stop及0B之前跨至少三个时间窗持续增长，不能将单次突发或stop后上传判为live。声音归属仍由用户现场对照确认，不自动播放或上传。

03绑定只是SDK可见策略，不是已证明的固件必要条件；不得为验证静默改绑。设备邀请14 05也不等同用户同意，不能自动接受。

## 已接入RC1的GUI与生命周期（待现场验证）

- 保留既有新图标和默认空闲启动。用户选择本地保存文件夹并明确开始后才发录音指令；默认10分钟滚动，测试可选1分钟。
- 使用本轮新管道，不积累整场rawPackets或递归timer列表；显示运行时长、实际收到的音频时长、输出目录、封段数和异常。
- 录音期间普通keeper计时器被面板租约暂停，需在同一串行命令队列明确调度SN保活；电量读取也要遵守单ATT所有者，不能与ACK/终止命令乱序。
- 用户Stop优先停止设备，继续有界接收已发送尾部，待总长与解码封口后再exit；“本地文件完整”和“设备已确认停录”是独立事实。强制退出/断线不能宣称设备必然停止。
- 默认断线不偷偷开启新麦克风。若提供自动续录，必须在本次开始时明确选入，分开新会话并记录间断，不把断线两边拼为无缝WAV；系统睡眠/退出结束本次意图。
- 录音时阻止Mac自动系统睡眠只能使用有期限的进程级电源断言，并在确认界面告知；手动睡眠、合盖或退出仍可能中断，需明确提示。
- 先通过上述时序门槛，再由用户授权长录时段，验证至少一次跨段、停止尾部、资源占用和电量变化。未观察到的硬件限制仍须如实列明。

## RC1补充验证

- 完整联编后126项XCTest、3项打包pytest通过，release构建/签名校验成功；[清单](<evidence/continuous-release-manifest-20261201-rc1.json>)记录源码与ZIP哈希，纯Core1541/1593行、96.74%，不冒充GUI或蓝牙覆盖。
- 五页默认空闲GUI smoke全部通过，录音页截图已人工检查可阅读且可滚动；未启动蓝牙或麦克风。
- 磁盘/背压错误新增独立control queue提前通知，不等解码器EOF或归档封口才请求Mic停止；有冻结IO队列的确定性回归。
- 原生集成只读独立复核未发现确定P1；取消prepare在start未提交时不再多等15秒。远端Mic停录确认与scope失败、整场本地完整性仍分开记载。
- [用户说明](<../tools/B01AKeeper/CONTINUOUS_GUIDE.md>)列出切换、验证、声音对照、长录与现场未验证边界。没有自动切换用户正在使用的旧App，也没有自动实机录音。
