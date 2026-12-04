# 小豹 AI 翻译棒 App 静态逆向：阶段结论

日期：2026-11-30（Asia/Shanghai）。对象：Android `com.zhytek.translator` v1.2.7 / 42。只分析下载样本，**未执行 APK、未连接或写入蓝牙设备、未调用原 App 的云端服务**。实物 B01A 尚未与样本实际配对，以下是 App 实现证据，不是本机固件验证。

## 后续实物验证更新

用户授权后首次只读 GATT 枚举成功：名称 `小豹AI翻译棒录音版\u{04}`，服务/特征与本报告吻合，标准信息为 STAROT / AI Translator / Rev.D / Firmware 1.0 / Software 0.03.27。已正常断开，没有发送绑定/录音指令或订阅通知。详见[实物验证报告](<gatt-readonly.md>)。下文“尚未连接”等属于静态分析阶段的历史状态；业务绑定和音频解码仍未验证。

## 深入续研更新：离线解码原型已运行

已完成[绑定认证深追](<binding-deep.md>)及[原生编解码静态分析](<native-codec-deep.md>)；新增[电脑端离线解码工具](<decode_siren.py>)，使用本机已有FFmpeg通用Siren解码器，不运行Android库。24段App内置提示音数据中22段严格转为完整PCM WAV，2段被拒绝；这不是实物录音验证，也未证明与原App位精确一致。22项测试通过，标准库测得97.4%行覆盖。详见[本轮结果与用法](<continuation-results.md>)。

绑定码已定位为原Android App私有数据库中的缓存字段，但尚未读取任何真实用户数据、没有取得绑定码实值。本轮没有新增蓝牙操作或云端业务调用。下一步先确认用户手机平台和原App录音是否可用。

## 新分支重要修正（优先阅读）

现存iOS“小豹翻译”的目录包标识为 `com.cmcm.cmtranslator`，并非此前旧样本。已从同包名Android1.1.6另一来源的完整方法中核对手机号+密码登录及独立SDK默认绑定值。**账号token/id与BLE绑定值不能混同；此前旧样本依赖登录返回码的结论不能泛化到新分支。**本轮没有读取/发送用户提供的凭据，也未写入蓝牙。详见[新版核对与下一步](<cmcm/README.md>)及[绑定链](<cmcm/new-binding-notes.md>)。B01A接受默认值尚未验证，不能直接声称免登录可用。

## 结论摘要

1. **找到实际配套 App 和录音实现了，不再只是网页描述。**App 通过 BLE 接收音频、在手机解码并写 WAV，随后从手机本地列表分享导出。不是把设备当作标准蓝牙耳机/系统麦克风。
2. **电脑按键语音输入值得继续研究，但还没有可用驱动。**已定位服务、特征、连接初始化和接收链路；剩下实物识别、绑定认证、音频解码移植及实测。不能承诺只凭 UUID 就能录音。
3. **未找到设备离线文件列表/下载链路。**当前跟踪的录音列表来自手机本地数据库，代码在手机侧创建 WAV；这不等于证明 B01A 硬件绝不支持离线录音。
4. **原先未确认候选的证据不足。**App 的扫描过滤值是 `FF10`，不是仅凭 `FF00`；还过滤 RSSI 和名称末尾的控制字节。之前候选广播仅见 `FF00`，不能作为目标连接；候选名称与实测信号不公开。
5. **独立客户端仍有绑定认证障碍。**App 用登录返回的 16 字节绑定码初始化连接，“跳过登录”路径仍发起服务器登录请求。服务器是否存活、设备能否在没有该码时正常接受音频控制，目前没有验证。

## 下载与可信度

从[西西历史页面](https://m.cr173.com/x/784775)取得第三方历史安装包，实测 MD5 与页面一致。包内名称为“小豹翻譯棒”，包名与历史线索相同；但没有已知官方签名指纹用于比对，**不能称为官方已认证或安全检测通过**。

- [原始 APK](<apk/com.zhytek.translator-1.2.7.apk>)（仅作分析样本，不建议直接在日常手机安装）
- [来源、摘要、证书及反编译限制](<evidence/provenance.md>)
- [机器可读元数据](<evidence/apk-metadata.json>)

## 蓝牙身份：更有用的新线索

- [BleScanModel:22](<jadx/sources/com/zhytek/ble/b/f.java#L22>) 设置广告筛选值 `65296 = 0xFF10` 和 RSSI 阈值 `-70 dBm`。
- [广告筛选:29–69](<jadx/sources/com/starot/lib_ble/baseble/a/a/a.java#L29-L69>) 要求非空名称；检查 16 位服务 UUID 广告 AD type `0x02`，若不存在则检查 `0x03`；弱于 -70 的设备被排除。这是该版 App 的策略，不是 BLE 设备本身的能力边界。
- [扫描回调:73–108](<jadx/sources/com/zhytek/ble/b/f.java#L73-L108>) 将通过过滤的设备加入列表，自动连接分支另外检查名称转十六进制后的最后字节为 `04`。**不是可见字符串“04”**；该表达式存在反编译临时变量缺失，已用[fallback:143–150](<evidence/BleScanModel-fallback.java#L143-L150>)及[HexUtil:42–50](<jadx/sources/com/starot/lib_ble/baseble/b/b.java#L42-L50>)核对。
- 不能把上述条件当作唯一硬件鉴别依据：固件/版本可能不同，广播字段可能变化，名称还可修改。应结合用户实物开关机/按键时间窗口对照。

### 通信 UUID（来自 App，不是实物 GATT 枚举）

| 用途 | 服务 | 特征 |
|---|---|---|
| 命令 | `FF00` | `FF01` 写入、`FF02` 通知 |
| 音频/数据 | `FF10` | `FF11` 写入、`FF12` 通知 |
| 电量 | `180F` | `2A19` |

完整 UUID 使用蓝牙基 UUID `0000xxxx-0000-1000-8000-00805f9b34fb`。常量见[配置](<jadx/sources/com/zhytek/ble/config/a.java>)及[服务常量](<jadx/sources/com/zhytek/ble/config/b.java#L16-L25>)；读写及协议细节见[蓝牙分析报告](<ble-analysis.md>)。

## 录音：明确是怎样实现的

- [RecordPresenter:149–175](<jadx/sources/com/zhytek/translator/d/l.java#L149-L175>)：第 0 组数据到达时生成手机侧 `record/<timestamp>.wav`，创建本地 `RecordPenModel` 记录，再逐组解码和写文件。
- [WavUtil:57–75](<jadx/sources/com/zhytek/commond/m.java#L57-L75>)：经编解码器处理后将 PCM 写入本地文件。
- [WAV 头:107–123](<jadx/sources/com/zhytek/commond/m.java#L107-L123>)：16 kHz、单声道、16 bit、小端 PCM。
- [分享导出:401–425](<jadx/sources/com/zhytek/translator/d/k.java#L401-L425>)：手机本地路径，经 FileProvider 和 `ACTION_SEND`，MIME `audio/x-wav`。
- [UI 文案:154](<jadx/resources/res/values/strings.xml#L154>)明确提示设备与手机断开会中断录音并保存；[271](<jadx/resources/res/values/strings.xml#L271>)标注单次最大 2 小时。这是本 App 模式，不应套用此前老款资料的“30 秒限制”。

解码涉及 JNI 原生库，不能直接拿 ARM Android `.so` 当作 macOS 库使用。具体帧结构、JNI 入口、编码家族线索和限制见[音频分析报告](<audio-analysis.md>)。不能仅依据库名或 `.g722` 扩展名断言可直接用标准 G.722 解码。

## 登录与绑定：独立复用的关键风险

[连接初始化:128–161](<jadx/sources/com/zhytek/ble/b/c.java#L128-L161>)注册通知并发送初始化命令；[208–231](<jadx/sources/com/zhytek/ble/b/c.java#L208-L231>)读取 `LoginResult.deviceBindCode`，将其十六进制转换后的 16 字节放入 `0D` 命令。

- [UserConfigComponent:120–129](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L120-L129>)保存登录响应中的绑定码；[111–112](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L111-L112>)从本地配置恢复。
- [跳过登录:350–355](<jadx/sources/com/zhytek/translator/activity/login/LogInAct.java#L350-L355>)仍调用 type `10` 登录；[登录流程:313–336](<jadx/sources/com/zhytek/translator/d/g.java#L313-L336>)保存响应；[请求实现:48–79](<jadx/sources/com/zhytek/translator/c/g.java#L48-L79>)指向 `/v1/api/user/login`。

这是静态代码证据，**没有尝试登录，没有测试服务停运与否，也没有尝试猜码或绕过绑定**。若用户曾正常使用原 App，后续可在用户授权下分析自己的本地缓存/抓包，判断是否能复用已存码，不应先清数据或解绑。

## B01A 适用范围

没有找到明确的 `B01A` 字符串。[设备类型代码:150–160](<jadx/sources/com/zhytek/component/b.java#L150-L160>)从 SN 识别 `B02A` 为青春版，其余归 BASE。它说明 App 存在多机型分支，**不能直接证明所有 BASE 分支就是本机 B01A**。仍需实物只读设备信息与固件版本交叉确认。

## 下一步建议

1. 优先做纯扫描：按键/唤醒前后记录全部广播，重点观察 `FF10`、完整名称字节和 RSSI 变化；不过滤其它广播以免漏掉不同固件。
2. 只有确认设备身份并得到连接授权后，做服务枚举和标准设备信息只读查询。不要直接运行原 App 全初始化序列，因为其中包含绑定码和模式写入，并非只读。
3. 如确认匹配，先解决用户自己的绑定状态，再抓取一段通知原始音频，验证序号、分组和解码输出。
4. 首个可交付原型应是“设备按键→电脑接收→一段可播放 WAV”，再做 ASR 与文本输入；暂不优先做虚拟麦克风，更不需要刷机。

所有协议条目目前仅为静态分析依据，尚无本机通信测试通过的结论。

## 固件可行性专项调研（2026-11-30晚）

用户要求先调研而非刷写。已交叉核对新旧App的FEF5/SUOTA状态机、XOR校验、固件下载路由与恢复缺口；目前只有上传协议，没有匹配B01A的镜像、芯片/启动验证或可靠备份救砖方案。另找到新版“即将休眠→读取私有SN保活”的免刷机线索，但没有实机验证，更不等于从无广播休眠状态远程唤醒。详见[总报告与后续门槛](<firmware-feasibility.md>)、[新版详细证据](<firmware-ota-new.md>)、[旧版详细证据](<firmware-ota-old.md>)、[公开资料核验边界](<firmware-reference/public-reference-notes.md>)。没有新增蓝牙操作、账号使用、固件业务API调用或刷写。原计划的单轮绑定握手已由用户推迟到明早。

## 实机绑定成功（2026-12-01）

用户当日上午授权后，[单轮握手结果](<pair-once-result.md>)取得设备明确回复 `0C 01`：SDK内置默认绑定值被这支B01A接受，无需账号密码。两条初始化/非录音绑定命令后正常断开；没有录音/保活/OTA或私有SN读取。公开材料仅保留结果概要，不披露精确现场时间或原始扫描材料地址。这更新了前文“默认值未实测”的历史状态，但不证明永久绑定、自动重连或音频可用；后续操作需单独确认。


