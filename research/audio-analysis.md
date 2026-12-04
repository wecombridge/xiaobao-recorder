# 小豹翻译棒 v1.2.7：音频/录音静态分析

## 范围与结论强度

仅阅读 `research/jadx` 反编译 Java、资源和 ELF 静态符号；未执行 APK、未加载/执行 .so、未访问 App 云端、未进行蓝牙操作、未修改反编译结果。已知整包 jadx exit 1 / 3 个错误；本报告未重新反编译，Java 中的反编译异常/类型恢复问题不等于真实运行结果。以下“未找到”均是此版本可见代码中的负面证据，不是对硬件能力的证明。没有复制 API 密钥。

**核心结论：此版本明确实现的是 BLE 实时语音流在手机端解码、保存为 WAV，再由 Android 分享导出；可见的录音列表是手机本地数据库，不是设备内离线文件目录。电脑复用在协议层有研究基础，但仍缺 codec 位流兼容性和真实设备验证，不能宣称即插即用蓝牙麦克风或已支持卡内录音下载。**

## 1. 实时接收链路与协议

- 命令服务 FF00：写 FF01，通知 FF02；数据服务 FF10：写 FF11，通知 FF12。UUID 基址是标准 `0000xxxx-0000-1000-8000-00805f9b34fb`。[UUID配置](<jadx/sources/com/zhytek/ble/config/a.java#L8-L13>)、[常量](<jadx/sources/com/zhytek/ble/config/b.java#L17-L20>)。命令通知注册和发送：[BleCmdModel](<jadx/sources/com/zhytek/ble/b/b.java#L46-L64>)、[写命令](<jadx/sources/com/zhytek/ble/b/b.java#L172-L177>)；数据通知：[BleDataModel](<jadx/sources/com/zhytek/ble/b/d.java#L34-L36>)。
- 连接后分别注册命令与数据回调；数据进入 CurrentMessage → BleReceiveData → AudioCache → AudioBuffer。[连接分发](<jadx/sources/com/zhytek/ble/b/c.java#L135-L174>)、[CurrentMessage](<jadx/sources/com/zhytek/ble/a/e.java#L204-L209>)、[接收器](<jadx/sources/com/zhytek/ble/a/c.java#L78-L87>)。
- 设备 `09 01` 开始会话；未收到开始命令就来的数据不接收。`0B + uint32LE` 表示总数据长度，解析使用 byte[1..4]。连续 0901 被当作可拼接多个数据片段。[开始/结束状态](<jadx/sources/com/zhytek/ble/a/e.java#L204-L240>)、[0901](<jadx/sources/com/zhytek/ble/a/e.java#L268-L304>)；命令分发：[BLETranslator](<jadx/sources/com/zhytek/ble/b/a.java#L424-L448>)。
- 数据通知第一个 byte 是 0..255 环绕序号，后续是压缩音频；当前窗口最多接纳当前起点后 3 个组的序号范围。默认组大小 360 bytes，通知大小 20 bytes（含 1 byte 序号），默认一组 19 个通知。[默认参数](<jadx/sources/com/zhytek/ble/config/b.java#L10-L12>)、[序号窗口](<jadx/sources/com/zhytek/ble/a/a.java#L81-L105>)、[去头/拼组](<jadx/sources/com/zhytek/ble/a/a.java#L153-L186>)。
- ACK 为 5 bytes：`08, 起始序号, bitmap0, bitmap1, bitmap2`；每 bitmap 高位到低位代表顺序收到的通知，最多覆盖 24 个通知。由命令 FF01 写出。[ACK生成](<jadx/sources/com/zhytek/ble/a/a.java#L120-L141>)、[发送确认](<jadx/sources/com/zhytek/ble/a/e.java#L69-L75>)、[命令写出](<jadx/sources/com/zhytek/ble/b/g.java#L57-L70>)。缺包时每 500ms 尝试确认/请求，录音模式计数 10、普通模式 5；这不是磁盘断点续传。[超时处理](<jadx/sources/com/zhytek/ble/a/c.java#L37-L43>)、[定时器](<jadx/sources/com/zhytek/ble/a/c.java#L98-L122>)。
- 0x20 响应可选择通知大小 40/80/20 bytes，组仍 360 bytes；组通知数计算 `ceil(360/(通知大小-1))`。[协商响应](<jadx/sources/com/zhytek/ble/b/a.java#L468-L478>)、[计算](<jadx/sources/com/zhytek/ble/config/b.java#L34-L45>)。应严格按源码处理最后不足一整通知的 payload，而非把固定通知长度全部写入音频。

## 2. 录音控制和手机端文件

- App 写 `14 00/01/02/03/04/05`，分别取消/开始/停止/进入录音模式/退出/同意设备发起录音；设备 `14 06` 表示蓝牙异常发送慢。05 的注释明确“设备请求，App 回复05开始，不录音回复00”。[枚举](<jadx/sources/com/zhytek/enums/RecordEnum.java#L4-L11>)、[发送](<jadx/sources/com/zhytek/ble/b/b.java#L115-L139>)、[接收](<jadx/sources/com/zhytek/ble/b/a.java#L195-L217>)。这不是文件列表/按文件下载命令。
- RecordAct 把 App 状态 `component.a.b.c()` 置为 1，并订阅实时数据；这个 1 是录音页面/接收模式状态，**不能误认为 B01A 型号**。[初始化](<jadx/sources/com/zhytek/translator/activity/record/RecordAct.java#L139-L145>)、[状态字段](<jadx/sources/com/zhytek/component/a.java#L104-L106>)、[getter](<jadx/sources/com/zhytek/component/a.java#L176-L177>)。
- 当前接收前 2 组（另一全局布尔分支为 3 组）先缓存，第 3 组到齐才开始上层回调并补发缓存。因此按每组180ms推算，普通分支起始批量交付约需540ms，而非逐20ms低延迟直送。[缓冲逻辑](<jadx/sources/com/zhytek/ble/a/e.java#L75-L113>)。
- 回调第 0 组时创建 `record/<时间名称>.wav`、新建 RecordPenModel（user/path/type/name/timestamp），后续压缩数据解码成 PCM 写手机文件、更新波形。[回调](<jadx/sources/com/zhytek/translator/activity/record/RecordAct.java#L632-L645>)、[建文件和落库](<jadx/sources/com/zhytek/translator/d/l.java#L149-L175>)。用户文件根目录由 App 根目录与登录 userId 拼接，不是设备路径：[目录](<jadx/sources/com/zhytek/translator/d/i.java#L110-L115>)。
- 收到 0B 时结束录音，修正 WAV 头，标记 conver=1，关闭流。[停止回调](<jadx/sources/com/zhytek/translator/activity/record/RecordAct.java#L648-L651>)、[结束](<jadx/sources/com/zhytek/translator/d/l.java#L122-L146>)。按文件长度32KB/s计时，7200秒时主动停止，即上限2小时。[计时/上限](<jadx/sources/com/zhytek/translator/d/l.java#L255-L269>)。
- **尾包限制**：CurrentMessage 的 onFinish 在录音模式只记录“最后不满一个包也写入”的日志，实际没有调用录音数据回调。源码可见存在最后不足一组的数据未落盘风险；不能仅凭 TODO式日志认定已处理。[尾包分支](<jadx/sources/com/zhytek/ble/a/e.java#L53-L67>)。

## 3. 离线列表、同步、导出：避免概念混淆

- 旧列表从 LitePal 读取 RecordPenModel，条件是当前 user 与 WAV type；没有向 BLE 请求目录。[列表模型](<jadx/sources/com/zhytek/translator/c/l.java#L15-L24>)、[DB查询](<jadx/sources/com/zhytek/commond/a.java#L65-L70>)。列表文件信息/重命名/删除也都是手机本地文件操作：[文件信息](<jadx/sources/com/zhytek/translator/c/l.java#L82-L88>)、[删除/重命名](<jadx/sources/com/zhytek/translator/d/k.java#L59-L104>)。
- RecordNewList 是空壳，布局返回0，生命周期无实现；“新列表”设置不能当作已实现的设备离线列表协议。[空实现](<jadx/sources/com/zhytek/translator/activity/record/RecordNewList.java#L6-L22>)、[分支入口](<jadx/sources/com/zhytek/translator/d/l.java#L226-L235>)。
- 可搜索到的“数据同步中”界面实际读取 SN/固件/资源版本并按 SNArea 判断区域，不是录音下载队列。[界面行为](<jadx/sources/com/zhytek/translator/b/a/e.java#L94-L136>)、[设备信息请求](<jadx/sources/com/zhytek/ble/b/b.java#L162-L169>)。
- 导出是 Android `ACTION_SEND` + `EXTRA_STREAM` + `audio/x-wav`，Android≥24 经 `com.zhytek.translator.provider` FileProvider 授权分享本地文件；没有发现专用电脑导出网络协议。[导出完整实现](<jadx/sources/com/zhytek/translator/d/k.java#L401-L425>)。
- 因此本版本尚无充分证据恢复“设备内离线录音枚举、文件ID、分片下载、偏移续传、下载后删除”的协议。360-byte 组与 bitmap ACK 只是实时传输机制，不能改称卡内录音导出。

## 4. 编码参数、JNI 和兼容性

- AudioConvert 默认每40 bytes压缩帧解码为640 bytes PCM；反向编码640→40；不是 Opus API，也不是把 BLE payload 直接当 PCM。[帧处理](<jadx/sources/com/starot/spark/a.java#L15-L57>)。结合确定的16kHz/16bit/mono，640 bytes=320样本=20ms，40 bytes/20ms=16kbps，360 bytes=9帧=180ms，解码5760 bytes。
- WAV 头明确 RIFF/WAVE、PCM格式1、单声道1、采样16000、平均32000B/s、block align2、bits16；整数按低字节先写。[头字段](<jadx/sources/com/zhytek/commond/m.java#L107-L140>)。保存顺序是先写44-byte占位头，再 append PCM，结束时回填长度：[初始化](<jadx/sources/com/zhytek/commond/m.java#L32-L43>)、[解码写入](<jadx/sources/com/zhytek/commond/m.java#L57-L75>)、[修正头](<jadx/sources/com/zhytek/commond/m.java#L84-L104>)。
- JNI 类加载 native-lib，声明 acodecInit/Decode/Encode、convert 和噪声抑制接口。[声明](<jadx/sources/com/starot/spark/jni/JniHelper.java#L4-L20>)。噪声抑制可选，创建参数(16000,2)，解码数组≥5760才处理；第二参数2不应未经 native 分析就标为声道数。[创建](<jadx/sources/com/zhytek/translator/d/l.java#L167-L170>)、[调用](<jadx/sources/com/zhytek/commond/m.java#L64-L68>)。
- 对 [arm64原生库](<jadx/resources/lib/arm64-v8a/libnative-lib.so>) 仅执行主机 file/strings 静态检查：ELF aarch64 stripped，仍有动态符号 `acodec_decoder/encoder/init/reset`、`rmlt_coefs_to_samples`、`samples_to_rmlt_coefs`、`dct_type_iv_s`、`categorize`、`decode_vector_quantized_mlt_indices`，以及 WebRtcNs_*、hip_decode、lame_*。MLT/DCT/vector量化命名支持 Siren/G.722.1 家族线索，但**不能证明精确 codec 标准、位流端序、私有修改及标准解码器兼容性**；尤其本调用40B/20ms=16kbps，不能直接按常见标准G.722.1 24/32kbps配置。没有执行库，也未做反汇编参数验证。Java证据只保证此App采用上述JNI接口和帧尺寸。
- K08/K16 分支可对待发设备音频执行 decode→每隔一个16bit样本抽取→encode；这与录音保存固定16k WAV不同，应避免把8k下行分支套到录音接收。[下行分支](<jadx/sources/com/zhytek/ble/b/g.java#L297-L304>)、[抽样函数](<jadx/sources/com/starot/spark/a.java#L60-L69>)。

## 5. B01A 相关限制

在本次 Java 文本检索未发现字面 B01A 专用分支。设备 SN 分型只特别匹配 substring(1,5)==B02A → TYPE_LITE，否则 TYPE_BASE；B01A至多可能落入普通BASE，**不能据此确认任何BASE路径专属于B01A，也不能确认所有B01A固件支持录音**。[分型](<jadx/sources/com/zhytek/component/b.java#L150-L160>)。上述实时协议/文件机制是应用可见通用实现，应用配置、账户、区域和固件响应仍可能控制可达性。

## 6. 对电脑复用的评估

1. **已导出的WAV：可行性高。** 它是常规16kHz/16bit/mono PCM WAV，可导入电脑音频工具/语音识别；手机分享是源码确认的现成路径。
2. **独立电脑BLE录音导出：中等研发可行性，未验证。** 需要实现现有连接/认证前置条件、双服务通知、0901/0B会话、序号环绕与bitmap重传、360-byte拼组，以及位流兼容的桌面解码器。Android ARM库不是macOS/Windows可直接调用库；从符号猜codec后直接套标准实现风险很高。宜先离线验证合法已获样本的每帧输出与时长，再另行取得明确授权做设备实测。
3. **电脑语音输入/虚拟麦克风：额外工程。** 在正确解码基础上还须处理抖动缓存、丢包、尾帧、采样率/系统虚拟输入设备；App启动缓冲约540ms或更多，不能承诺低延迟。源码未证明设备提供标准HFP/HSP/A2DP麦克风，也未证明直接系统配对后能成为输入设备。
4. **设备离线独立录音、随后批量同步：证据不足。** 当前列表/分享都是手机存储；应先确认硬件是否有存储及对应固件，而非根据“录音笔”UI名称或“同步中”字样推导功能。
