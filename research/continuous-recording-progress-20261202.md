# 小豹B01A持续录音 · 2026-12-02进度

## 用户反馈后的产品调整

用户指出录音页测试功能太多，应由agent负责测试。已构建0.3.1 RC3：正常打开即录音页，仅保留保存位置、时长、电量、开始/停止和简短保存状态；默认10分钟自动分段。取消日常使用的30秒测试、声音确认勾选及实时资格前置门槛。测试移入诊断的默认折叠工程区域；未减少内部归属、长度、解码、磁盘和停止校验。

[精简首页截图](<evidence/simple-recording-031-final-20261202.png>) · [应用](<../tools/B01AKeeper/dist/v0.3.1-rc3/小豹连接助手.app>) · [压缩包](<../tools/B01AKeeper/dist/v0.3.1-rc3/B01AKeeper-macOS-arm64-v0.3.1.zip>) · [用户说明](<../tools/B01AKeeper/CONTINUOUS_GUIDE.md>)

## 本轮证据

- 全联编146项XCTest通过；65项pytest通过（打包3、静态UI契约9、只读资源探针53）。[发布清单](<evidence/simple-recording-release-manifest-20261202-rc3.json>)记录源码及压缩包SHA256。
- 纯Core1617/1669行，96.88%。不把Core覆盖率冒充SwiftUI、CoreBluetooth回调或真实设备覆盖。
- 最终release五页离线GUI smoke通过，默认idle、heartbeat0；缺少开麦许可的CLI请求实际拒绝退出2，没有蓝牙/录音操作。
- 独立静态审查修复：归档已封口后的冲突总长等错误必须留下session_failed，普通页不再无警告显示“已保存”；停录/退出未确认仍有更高优先级提示。
- 独立静态审查修复自动测试的退出竞态：用户关闭窗口时保留录音完成hook，等归档与报告封口后才退出，写报告期间不被terminateNow截断。复核未发现剩余确定P1；这不是硬件通过。

## Agent执行的测试入口

已准备显式授权的有限自动录音探针；正常App启动不会触发。必须完整双标记和路径参数，30至180秒，从实际start提交计时；一次ready，停止后核对尾部、模式退出及文件，断连不重开。报告分开列实际时序/长度/PCM/stop/exit，声音来源始终未确认，不把CLI参数当成功证据。所有实机调用仍需用户明确同意当前现场时段。

只读资源探针不控制录音、不读取音频/命令参数，仅采指定助手与直接FFmpeg孩子的CPU/RSS；输出0600且不覆写。实际中文路径集成发现C locale把macOS ps路径转义导致identity_changed，已真实RED→修为固定UTF-8区域设置→GREEN。后续[2秒观测](<evidence/continuous-resource-observation-20261202-utf8.jsonl>)成功，助手RSS148752KiB、未观察到FFmpeg，明确recordingVerified=false；不能据此声称录音时内存稳定或耗电通过。

## 尚缺现场证据

当前没有自动实机录音，未冒充完成跨段长录。下一步在用户同意现场许可后，由agent自动连接、计时录制、停止、检查文件和采资源，不再让用户操作测试步骤。用户只需唤醒翻译棒并授权采集现场声音。3分钟测试可以覆盖至少一次60秒本地分段与SN保活，但仍不代表全天稳定；短时电量百分比不能外推续航。

此前设计与0.3初版历史见[前一阶段](<continuous-recording-progress-20261201.md>)。

## 本轮获明确许可的实机尝试

用户选择“切换，并允许现在录3分钟”后，正常退出旧0.3面板，运行一次180秒配置的自动探针。该授权仅用于这一轮，没有自动重试。

[实际报告](<evidence/continuous-authorized-attempt1-20261202.json>)显示：连接就绪回调始终未到，record_attempted=false、start提交时间null、PCM0；270秒总期限到达后安全退出。**没有发出开麦指令、没有录到音频，也没有证明跨段成功。** [并行资源观测](<evidence/continuous-authorized-attempt1-resources-20261202.jsonl>)未看到FFmpeg孩子，不能当录音资源证据。

之后曾打开0.3.1 RC3正常简洁界面，默认不连接/不录音。只读系统检查表明Mac蓝牙开关已开启；尚不能仅凭这个判断App权限或翻译棒是否醒着。未申请额外辅助功能权限，也未绕过系统权限。下一步需要现场唤醒翻译棒、确认iPhone原App断开；重新录音须再明确当前时段许可。

## 最新0.3.2：默认文稿目录、按日自动归档

按用户新要求，不再将选保存位置作为前置。启动只计算路径，默认文稿/小豹录音棒/YYYY-MM-DD；点开始后才在后台安全创建。更改位置完全可选，连接就绪后无需选目录即可开始。权限/不可写错误明确显示并阻止设备开录，不绕过Documents权限。

每次录音的同一连续decoder、raw及PCM按真实start提交epoch加累计帧/样本共同分配日期，午夜以20ms帧边界切段，新日期保留同一sessionID；不重开麦/codec、不补零。时间区域按本场固定calendar（保留该区域DST规则），回调延迟不导致两路错日。已封段完整性清单留首日，当前目录显示/打开按最后写入帧定位，而非只看已封口WAV，修复init与start跨午夜时打开旧日的问题。

完整回归157项XCTest、66项pytest通过。真实FFmpeg公开fixture跨午夜PCM合并，与单次不停顿解码逐字节相等；UTC/上海/纽约、多日及23/25小时DST还有纯路由/合成流测试。根/日/session目录通过FD、inode、no-follow与独占创建验证，旧日句柄不无限保留，置换失败保留不完整前缀。

[默认目录首页](<evidence/daily-recording-032-default-20261202.png>)已离线检查；两个GUI smoke通过。新[0.3.2应用](<../tools/B01AKeeper/dist/v0.3.2-rc2/小豹连接助手.app>)已正常打开，未自动连接或录音；旧0.3.1仅正常退出，不强杀。签名/ZIP、哈希和纯Core1806/1865行96.84%见[发布清单](<evidence/daily-recording-release-manifest-20261202-rc2.json>)，不冒充实机长录或原生BLE覆盖。

## Round4：只读蓝牙诊断，不重复录音

新增明确CLI只读探针：独立进程只读授权/central状态、已连接列表及广告扫描；没有连接、断连、写入、通知订阅或录音API，普通App启动不触发。stdout仅有限脱敏布尔及状态，不输出名称/UUID/SN/广告载荷。Core严格参数解析独立100%行覆盖，两项请求模式XCTest与71项pytest通过，后补启动隔离契约共6项静态安全测试；正常UI smoke默认idle/heartbeat0。混用readonly与授权录音标记实际拒绝exit2，未落入录音入口。

SwiftUI SceneBuilder不支持conditional Scene的实际编译错误已修：显式只读模式由独立Cocoa main启动，完全不创建SwiftUI主窗口；普通模式仍调用原App.main。源代码与签名产物在diagnostics-r1/r2目录，未替换正常运行RC2，也未关闭用户面板。只读审查未见确定P1。

[12秒后台结果](<evidence/readonly-bluetooth-background-20261202.jsonl>)：authorization0、central_state0；[20秒请求激活结果](<evidence/readonly-bluetooth-foreground-20261202.jsonl>)仍authorization0/unknown0，明确state_callback_received=false、scanning_started=false、application_active_at_finish=false。**没有开始扫描，因此target_seen=false不能用于断言设备未醒、关机或被iPhone占用。** 两次均没有发Mic命令，也没有连接或设置变更；报告后独立进程正常退出，当前RC2面板PID73717保持原样。

授权值0对应SDK的notDetermined（尚未完成授权，而非已被用户拒绝），见[Apple官方授权状态定义](<https://developer.apple.com/documentation/corebluetooth/cbmanagerauthorization>)。旧R4与两份新版均有相同bundleID和两项蓝牙用途说明，非简单漏Info.plist声明。只读系统报告蓝牙总开关on；本助手CoreBluetooth/TCC日志分类没有命中拒绝/entitlement关键字，这也不能证明权限已授予。没有读取或修改TCC数据库、重置全局授权、启用辅助功能或绕过系统权限。

随后已请求打开系统蓝牙隐私页，用户明确回复“已允许蓝牙访问”。之后[12秒授权后复查](<evidence/readonly-bluetooth-authorized-20261202.jsonl>)真实得到authorization3(allowedAlways)、central_state5(poweredOn)、state_callback_received=true、scanning_started=true。**授权问题已解除**，不是继续把unknown误当设备不在。

本轮实际扫描中已知pinned目标、型号名称前缀和Mac已连接列表均未匹配到目标。这是有限时段的发现结果，不证明硬件损坏或唯一归因。下一步需要现场唤醒翻译棒并断开iPhone原App。用户仅允许系统蓝牙访问，不等于麦克风现场许可；未重复执行已消耗的3分钟录音授权。

## 新现场许可后的第二次3分钟实机测试：通过

用户再次明确选择“已唤醒，允许现在自动录3分钟”。先正常退出当前RC2面板，再由系统启动器运行独立有限录音进程；没有复用旧许可、没有测试失败后暗自重开。新[实机报告](<evidence/continuous-authorized-attempt2-20261202.json>)确认：

- 实际start提交后180.156秒请求停录；完整收到358000字节Siren，等于8950个40字节帧；PCM5728000字节，16倍一致，时长179秒（启动/停止差在2秒门限内）。
- sustainedBeforeEnd，尾长声明之前已有357158字节和3个实时证据窗，同一连接、没有session_failed；不是只在stop后取回一批存储数据。
- stop与exit均有设备业务确认，transport_complete和archive_complete为真，未填零或把前缀冒充完整。
- 三个WAV为60、60、59秒，单一decoder会话完成两次60秒测试档分段；不是声称已经实机录过默认600秒段或真实午夜。

[文件元数据核验](<evidence/continuous-attempt2-file-metadata-20261202.json>)只读44字节WAV头与文件大小，不读取PCM内容：16kHz/单声道/16位PCM、RIFF大小、数据字节、三份raw对应计数和完整manifest均吻合；目录0700、文件0600、无符号/硬链接。没有播放、转写或上传，没有主观确认人声/声源身份。

随后对已结束并归档的WAV进行了[纯本地数值统计](<evidence/continuous-attempt2-signal-statistics-20261202.json>)：这一步会在本地程序中流式读取PCM，只输出聚合统计，不把任何样本交给模型。三段均非全零、非恒定；RMS约−49.6／−48.1／−46.2dBFS，削波样本0%。它证明有变化的有效波形，不证明具体人声身份，也不是听音评价。仍没有播放、转写或上传。

[原始只读资源样本](<evidence/continuous-authorized-attempt2-resources-20261202.jsonl>)及[资源边界汇总](<evidence/continuous-attempt2-resource-summary-20261202.json>)：34次5秒间隔样本，App+直接FFmpeg采样RSS峰值143.875MiB；观测窗口App约35.76%单核，decoder约0.23%单核（只计连续观测delta，未含最后退出间隔，不能当精确总CPU）。内存本次观测没有持续增长，但短时采样不证明全天。资源采样exit1是目标App安全收尾后process_gone，已核实对应本次已完成录音，不是录音失败。

电量首/末显示87%，仅能报告百分比读数未变化，**不能据此声称零耗电或推算续航**。CPU占用不低，保留为已知性能边界；静态审查发现FF12逐通知Published赋值和重复证据文案，估计20字节档约106通知/s，但未做归因profiling，不能把实测CPU全部归给UI。没有修改本次已验证的实现去冒称优化效果。

已将本次8份已结束文件（含3 WAV+3 Siren+manifest/events）按独占创建安全复制到文稿/小豹录音棒/<归档日期>/session-<会话UUID>（路径占位符，非真实值），原私有临时目录保留。注意这是测试后文件归档，不冒充Native App在Documents TCC权限下的实际写入测试；正常使用仍由App在点开始后后台创建目录，拒绝文稿权限时不得开Mic。

普通RC2面板已恢复，默认不连接/不开麦。现有固件持续本地录音的基础可用版本具备实机跨段、长度/停录/退出、资源观察证据；全天稳定性、实际600秒段、实机午夜、手动睡眠及续航未实测，保留边界，不擅自追加录音。

最终[完整回归记录](<evidence/continuous-final-regression-20261202.log#L401-L409>)确认158项XCTest与72项pytest通过，未让用户执行测试界面或验证勾选。文件夹门槛已取消；默认按日目录和日切由离线/真实codec合成样本覆盖；3分钟蓝牙实机证据覆盖接收、两次分段、完整收尾及实际资源观察。以此完成当前“持续本地录音基础版”验收，不把它扩张成全天稳定性或续航保证；AI语音输入仍不推进，CPU非必要UI发布优化作为后续性能工作。

## 0.3.3：连接后自动读取和刷新状态

按最新用户需求增加只读自动状态维护：连接就绪优先电量，再固件／资源／遮罩SN／名称／音量／休眠／灯／充电。电量约30秒更新，动态状态约60秒，电量旁显示最后成功读取时间。忙时跳过不积压，断线停止timer、reset计划并清除旧电量，重连重新首读；所有请求走原共享ATT队列。动态状态包含串行SN，避免频繁电量panel lease推迟原heartbeat导致设备缺少保活。录音期暂停普通批读，仅原录音维护将电量间隔由60改30秒，ACK/stop/exit序列不改。

纯调度器真实missing-type RED→GREEN，4项组合测试覆盖19/19行100%，包括优先级、30/60边界、busy、缺少/晚出现特征、NaN/inf、时间回拨和重连reset。完整162项XCTest、77项pytest通过，Core96.91%行覆盖（不冒充Native覆盖）。独立静态审查无确定P1，普通默认启动idle/heartbeat0的GUI smoke通过，混用只读连接与录音标记实际exit2拒绝。

用户当前旧面板经只读进程检查无FFmpeg后正常退出，新[0.3.3 RC1应用](<../tools/B01AKeeper/dist/v0.3.3-rc1/小豹连接助手.app>)已打开。用严格单标记--connect-readonly只请求连接并保留正常面板；没有调用录音、修改设置，也没有复用旧麦克风许可。

[发布与实机只读证据](<evidence/automatic-status-release-manifest-20261202-rc1.json>)：初始8/8状态读取成功，60秒动态批次6/6成功；已观察8次电量86%读取，间隔30.09、30.00、30.00、30.99、30.03、29.97、30.99秒，说明同一电量值也确实定时重读而非只缓存显示。新面板保持连接供用户使用，电量更新时间直接可见。不声称新3.3已重做录音或强制断线实测；录音基础仍引用前述3.2受许可实机证据，新的维护间隔经单ATT设计／静态隔离和完整回归检查。
