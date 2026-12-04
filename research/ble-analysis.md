# 小豹翻译棒 Android v1.2.7：BLE 静态分析

范围：仅阅读现有 jadx 输出；未运行 APK、未调用接口、未扫描/连接蓝牙、未修改反编译文件。下列“实证”指 APK 反编译源码中的行为，不等于已经在 B01A 实机验证。十六进制字节均以空格分隔。

## 核心结论

1. **扫描入口实际筛选 FF10，不是 FF00。** 构造扫描回调参数 `65296`（0xFF10）、RSSI 门槛 `-70`；过滤器检查 AD type 0x02，缺失才改看 0x03，按小端 16 位 UUID 遍历。若 0x02 存在但不匹配，不会再检查 0x03。名称要求非空。实证：[BleScanModel:22](<jadx/sources/com/zhytek/ble/b/f.java#L22>)、[AdvertisementScanCallback:29–69](<jadx/sources/com/starot/lib_ble/baseble/a/a/a.java#L29-L69>)。
2. **名称不是固定“小豹”前缀。** 取 AD type 0x09（Complete Local Name），缺失返回字面量 `unkown`，不回退 type 0x08/系统缓存名称。自动连接判断把名称按默认编码转 hex 后比最后一个字节是否 `04`；这不是可见文本后缀 `04`（可见字符4是0x34）。日志虽写“04/05/06”，条件实际仅等于04。该行原有 jadx 临时变量 `r0` 瑕疵，已用独立输出的 fallback 指令核实完整比较：`hex(name).substring(hex.length()-2).equals("04")`。证据：[独立fallback:143–150](<evidence/BleScanModel-fallback.java#L143-L150>)。实证：[名称获取:151–154](<jadx/sources/com/starot/lib_ble/baseble/model/BluetoothLeDevice.java#L151-L154>)、[名称编码:42–50](<jadx/sources/com/starot/lib_ble/baseble/b/b.java#L42-L50>)、[连接候选筛选:73–108](<jadx/sources/com/zhytek/ble/b/f.java#L73-L108>)。
3. **未确认候选广播 FF00 不能认定是翻译棒。** FF00 是 APK 的命令服务之一，但不等于扫描入口所查 FF10；可见文本后缀也不等于末字节0x04。候选真实名称不公开。另一方面名称可改、设备状态可能改变，单凭当前名称或未见FF10也不能断言其绝非目标。改名实证：[改名UI:209–232](<jadx/sources/com/zhytek/translator/b/d/a.java#L209-L232>)、[改名写命令:291–305](<jadx/sources/com/zhytek/ble/b/b.java#L291-L305>)。判断边界：当前只有候选，缺少目标身份关联证据。

## 服务与特征 UUID

以下短 UUID 均扩展为 `0000xxxx-0000-1000-8000-00805f9b34fb`。常量映射实证：[SampleGattAttributes:16–25](<jadx/sources/com/zhytek/ble/config/b.java#L16-L25>)、[BleUUIDConfig:8–13](<jadx/sources/com/zhytek/ble/config/a.java#L8-L13>)。

| 用途 | 服务 | 特征 | APK 使用方式与证据 |
|---|---|---|---|
| 命令下发 | FF00 | FF01 | PROPERTY_WRITE，[BleToDeviceModel:57–69](<jadx/sources/com/zhytek/ble/b/g.java#L57-L69>) |
| 命令上行 | FF00 | FF02 | PROPERTY_NOTIFY，复制通知载荷后交给协议分发器，[BleCmdModel:46–64](<jadx/sources/com/zhytek/ble/b/b.java#L46-L64>)、[89–94](<jadx/sources/com/zhytek/ble/b/b.java#L89-L94>) |
| 音频下发 | FF10 | FF11 | PROPERTY_WRITE_NO_RESPONSE，[BleToDeviceModel:57–80](<jadx/sources/com/zhytek/ble/b/g.java#L57-L80>) |
| 音频上行 | FF10 | FF12 | PROPERTY_NOTIFY，[BleDataModel:33–51](<jadx/sources/com/zhytek/ble/b/d.java#L33-L51>) |
| 电量 | 180F | 2A19 | 读和notify；取首字节，[读取:143–158](<jadx/sources/com/zhytek/ble/b/b.java#L143-L158>)、[通知:30–60](<jadx/sources/com/zhytek/ble/b/e.java#L30-L60>) |

这证明 App 预期的接口，不证明未知广播设备提供这些 GATT 特征。FF00/FF10 是厂商自定义服务，不能单独作为型号指纹。

## 建链与绑定握手

实证：[连接回调:128–161](<jadx/sources/com/zhytek/ble/b/c.java#L128-L161>)。

1. GATT 连接后初始化命令通知、音频通知、电量通知和写通道。
2. 向 FF00/FF01 发 `18 01 00 01`，语义源码仅称“发送0x18”，不应臆称密码/校验。证据：[234–248](<jadx/sources/com/zhytek/ble/b/c.java#L234-L248>)。
3. 发18字节绑定包：`0D [16字节 deviceBindCode] [模式]`。绑定码来自用户配置中登录结果字段，经 hex 解码；模式在录音模式为03，否则00。不是从广告名称推算，也未见此处有challenge-response。证据：[208–231](<jadx/sources/com/zhytek/ble/b/c.java#L208-L231>)、[hex解码:53–65](<jadx/sources/com/starot/lib_ble/baseble/b/b.java#L53-L65>)。
4. Android SDK>21 时再发 `20 [00/01/02]`；响应 `20 01` 配40字节帧、`20 02` 配80字节帧，其余配20字节帧，组净载荷均360字节。证据：[183–205](<jadx/sources/com/zhytek/ble/b/c.java#L183-L205>)、[响应:468–478](<jadx/sources/com/zhytek/ble/b/a.java#L468-L478>)。
5. **GATT已连接不等于业务认证成功**：通知 `0C 01` 才设置连接成功；`0C 00`失败，其余第二字节拒绝。证据：[481–494](<jadx/sources/com/zhytek/ble/b/a.java#L481-L494>)。

注意：源代码调用顺序如上；notify设置和GATT写入是异步操作，本报告不把源码顺序提升为已验证的空口时序。

**离线复现限制：**绑定码不是此处本地随机生成，而是来自保存的LoginResult。登录模型向远程`/v1/api/user/login`请求LoginResult；即使type10“跳过登录”也走同一模型并保存返回配置：[登录模型:48–79](<jadx/sources/com/zhytek/translator/c/g.java#L48-L79>)、[type10与配置保存:313–336](<jadx/sources/com/zhytek/translator/d/g.java#L313-L336>)。因此静态资料不足以保证无既有有效绑定码、完全脱离云端也能完成握手；没有调用这些接口，也不建议猜码绕过绑定。

## 按键/录音/通知协议

FF02 接收数据以第0字节作为opcode分发，证据：[分发器:74–157](<jadx/sources/com/zhytek/ble/b/a.java#L74-L157>)。

- `09 01`：开启设备音频接收会话；连续收到可拼接多个数据。只有存在会话才接受FF12音频。实证：[CurrentMessage:194–209](<jadx/sources/com/zhytek/ble/a/e.java#L194-L209>)、[268–304](<jadx/sources/com/zhytek/ble/a/e.java#L268-L304>)。
- `0B [长度32位小端]`：传输数据长度，触发完整性与接收结束处理。实证：[opcode 0B处理:424–439](<jadx/sources/com/zhytek/ble/b/a.java#L424-L439>)、[长度解析:212–244](<jadx/sources/com/zhytek/ble/a/e.java#L212-L244>)。
- `14 xx`：录音状态通知；01开始、02停止、03进入、04退出、05 RECORD_05、06错误。实证：[状态映射:196–218](<jadx/sources/com/zhytek/ble/b/a.java#L196-L218>)。App也能发 `14 [00..05]`，不要把下行与上行枚举范围混为一谈：[下行:115–139](<jadx/sources/com/zhytek/ble/b/b.java#L115-L139>)。
- `24 01`：休眠前5秒提示；`25 [00/01/02]`：三态回调；`27 ...`：原始回调，单靠此类不足以命名为特定物理键。实证：[休眠:245–256](<jadx/sources/com/zhytek/ble/b/a.java#L245-L256>)、[三态:341–388](<jadx/sources/com/zhytek/ble/b/a.java#L341-L388>)、[27回调:395–412](<jadx/sources/com/zhytek/ble/b/a.java#L395-L412>)。

**推断边界：**09/0B显然关联设备端录音开始/结束，但这里没有证据将其严格对应到某个物理A/B键的“按下/松开”、长按/双击，也不能证明两颗键的方向编码。不要据此编造按键协议。

## 下行命令与音频分帧

命令直接在FF01写原始字节；当前命令层未添加统一包头、长度或CRC：[发送入口:172–177](<jadx/sources/com/zhytek/ble/b/b.java#L172-L177>)。主要命令：

| 字节 | 含义 | 证据 |
|---|---|---|
| `0F` / `11` / `12` | 查询SN / 固件 / 资源版本 | [查询:162–170](<jadx/sources/com/zhytek/ble/b/b.java#L162-L170>)；[返回:450–465](<jadx/sources/com/zhytek/ble/b/a.java#L450-L465>)：SN取19字节、版本各7字节 |
| `03` / `03 vv` | 读取/设置音量 | [读:180–185](<jadx/sources/com/zhytek/ble/b/b.java#L180-L185>)、[写:256–261](<jadx/sources/com/zhytek/ble/b/b.java#L256-L261>) |
| `04` / `04 [秒数LE32]` | 读取/设置休眠：180、300、600、900秒 | [188–230](<jadx/sources/com/zhytek/ble/b/b.java#L188-L230>) |
| `16` / `16 00或01` | 读/设置呼吸灯；true写00 | [233–253](<jadx/sources/com/zhytek/ble/b/b.java#L233-L253>) |
| `17` / `17 00或01` | 音质控制，通知第二字节>0为K08，否则K16 | [下行:264–273](<jadx/sources/com/zhytek/ble/b/b.java#L264-L273>)、[上行:175–182](<jadx/sources/com/zhytek/ble/b/a.java#L175-L182>) |
| `15 [名称字节+补零]` | 改名；整包20或28字节 | [291–305](<jadx/sources/com/zhytek/ble/b/b.java#L291-L305>) |
| `27 vv` / `26` / `02 01` | 已有发送入口，语义须追调用者，不强行命名 | [103–113](<jadx/sources/com/zhytek/ble/b/b.java#L103-L113>) |

音频下发前 `07 01`，结束 `07 02`；实证：[BleToDeviceModel:370–384](<jadx/sources/com/zhytek/ble/b/g.java#L370-L384>)。每组最多360净字节；每BLE帧首字节是循环序号，后随最多`FRAME_SIZE-1`净字节：[分帧:109–146](<jadx/sources/com/zhytek/ble/a/d.java#L109-L146>)。默认20字节帧/19字节净载荷/19帧成组，协商40/80时相应减少组帧数：[配置:10–15](<jadx/sources/com/zhytek/ble/config/b.java#L10-L15>)、[组长计算:34–45](<jadx/sources/com/zhytek/ble/config/b.java#L34-L45>)。

上行数据接收按首字节序号缓存，生成 `08 [组起始序号] [3字节位图]` 确认，位图各字节高位优先：[AudioBuffer:97–103](<jadx/sources/com/zhytek/ble/a/a.java#L97-L103>)、[120–141](<jadx/sources/com/zhytek/ble/a/a.java#L120-L141>)。App确认经FF01发回：[确认发送:69–72](<jadx/sources/com/zhytek/ble/a/e.java#L69-L72>)。下行流控 `04 ...` 的第二、三字节是设备容量LE16，≤40暂停；`04`至少7字节并含确认信息：[流控:58–80](<jadx/sources/com/zhytek/ble/a/d.java#L58-L80>)。当前opcode 0A在命令分发器里没有执行流控处理，不能仅因底层BleSendData接受0A就声称主链路已用它：[分发:95–104](<jadx/sources/com/zhytek/ble/b/a.java#L95-L104>)。

## B01A 身份识别线索

实证：SN通知 `0F`后19字节字符串进入DeviceComponent；该组件在去掉可选首字符X前先取`substring(1,5)`，仅明确将`B02A`映射LITE，其余全部BASE：[SN取值:462–465](<jadx/sources/com/zhytek/ble/b/a.java#L462-L465>)、[型号分类:150–160](<jadx/sources/com/zhytek/component/b.java#L150-L160>)。

**推断：**若SN形如`XB01A...`会落BASE，但泛化else并非B01A专用协议支持证据，亦不能认定任何BASE设备是手头B01A。未在已检索的源码中发现B01A字面量。强身份线索应来自可靠SN/已知目标MAC或可控物理状态与广播变化的关联；本次不执行任何实际验证。

## jadx 不完整性与可信度

[jadx日志:1–3](<evidence/jadx.log#L1-L3>)仅报告完成时3错误，没有逐项上下文；不能据此声称所有类完整。全树检索发现显式`JADX ERROR`至少在[Fastjson JavaBeanDeserializer:321](<jadx/sources/com/alibaba/fastjson/parser/deserializer/JavaBeanDeserializer.java#L321>)、[腾讯统计k:27](<jadx/sources/com/tencent/wxop/stat/common/k.java#L27>)，它们不是上述BLE核心链路；但这两处不能完整解释3错误。

上述已阅读BLE核心类未出现`Method not decompiled`占位；扫描f第77行仍有未定义临时变量，音频播放文件读取处也有类型推断瑕疵（[g:270–289](<jadx/sources/com/zhytek/ble/b/g.java#L270-L289>)）。因此UUID常量、明确字节数组、switch分发、SN分类结论置信度高；名称末字节判断已由独立fallback输出核实，复杂音频异常处理仍保留反编译风险。没有把复杂异常控制流当作协议证据；原反编译输出保持不变。
