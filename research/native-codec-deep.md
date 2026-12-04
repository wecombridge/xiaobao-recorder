# 小豹音频 native codec 深入静态分析

## 0. 范围、结论与证据索引

本轮先读[音频研究](<audio-analysis.md>)和[GATT只读记录](<gatt-readonly.md>)。只使用已有 Python、pyelftools、Capstone 读取 ELF 字节；JNI 表偏移另以主机 clang `-fsyntax-only` 验证。**没有运行/加载 APK 或任何目标 .so，没有蓝牙操作，没有调用 App 接口，没有安装依赖。**本文不把此前 GATT 枚举当成音频样本验证。

**新确定事项：JNI 是固定单帧 40-byte → 320 个 int16 样本的有状态接口；native 明确使用 320-bit 帧预算、14 regions、320点变换、4-bit categorization control，压缩帧按输入 byte 顺序 MSB-first 读取。它不只是“名字像 Siren”：调用结构、参数和码表与 G.722.1 参考实现路线高度吻合；但尚不能声称任何公开解码器与该版本 bit-exact。16kbps 不排除 G.722.1 派生实现。**

原件：[libnative-lib.so](<jadx/resources/lib/arm64-v8a/libnative-lib.so>)、[libG7Codec.so](<jadx/resources/lib/arm64-v8a/libG7Codec.so>)、[libCodec.so](<jadx/resources/lib/arm64-v8a/libCodec.so>)、[libmp3lame_starot.so](<jadx/resources/lib/arm64-v8a/libmp3lame_starot.so>)。下文地址均为 ELF 虚拟地址 VA，不是 ASLR 后进程地址。

可复现证据：

- [静态提取脚本](<evidence/native-static-inspect.py>)，运行 `python3 research/evidence/native-static-inspect.py`；生成各库 symbols（含原件 SHA256、DT_NEEDED、动态符号、重定位）及两个 codec 库反汇编。
- [native反汇编](<evidence/native-libnative-lib.so.disasm.txt>)、[G7反汇编](<evidence/native-libG7Codec.so.disasm.txt>)。
- [native符号/重定位](<evidence/native-libnative-lib.so.symbols.txt>)、[G7符号/重定位](<evidence/native-libG7Codec.so.symbols.txt>)、[Codec符号](<evidence/native-libCodec.so.symbols.txt>)、[LAME符号](<evidence/native-libmp3lame_starot.so.symbols.txt>)。
- [PLT/表比较脚本](<evidence/native-compare.py>)，运行 `python3 research/evidence/native-compare.py`；输出[逐表地址、长度、SHA256与相等性](<evidence/native-plt-table-comparison.txt>)。
- [JNI偏移静态编译验证](<evidence/native-jni-offset-check.txt>)：GetArrayLength=0x558、GetByteArrayRegion=0x640、SetByteArrayRegion=0x680，exit=0。只编译验证主机头布局，未链接/执行目标库。

当前目录及父目录无 Git 元数据，不能给出 git diff；本轮仅新建本文与 `evidence/native-*`，未编辑其它既有研究文件。公开参考由主线程另行保存，本文只读引用。

## 1. Java/JNI 与真实 C 接口

### 1.1 入口与 Init

[Java声明](<jadx/sources/com/starot/spark/jni/JniHelper.java#L4-L20>)是实例方法：

```text
int acodecInit()
int acodecDecode(byte[] input, int inputLen, byte[] output, int lastInt)
int acodecEncode(byte[] input, int inputLen, byte[] output, int lastInt)
```

- `Java_com_starot_spark_jni_JniHelper_acodecInit` **0x1c984** 仅一条 `b 0x104e0`；PLT 0x104e0 → `acodec_init` **0x10d2c**（[反汇编](<evidence/native-libnative-lib.so.disasm.txt#L5738-L5739>)、[PLT解析](<evidence/native-plt-table-comparison.txt#L12>)）。JNI 无句柄/配置参数，不能据此选择不同码率。
- Init 返回 0；将 **0x573a0** 的16-bit标量置0，将 **0x54008** 的4个16-bit值置1，清零 **0x573a2..0x57621** 和 **0x57622..0x578a1** 两段各640 bytes（[0x10d34–0x10d70](<evidence/native-libnative-lib.so.disasm.txt#L5026-L5046>)）。`acodec_reset` **0x10d7c** 做相同状态重置，但无 Java 声明（[反汇编](<evidence/native-libnative-lib.so.disasm.txt#L5741-L5759>)）。四个1与公开参考随机种子的用途相符，但本报告不靠初始化常量单独命名全部全局变量。
- 编码、解码 wrapper 都使用 **0x573a2** 和 **0x57622**；因此这些入口不是独立 per-instance codec context，不能安全地把两个 Java 对象当作两路独立流或并发编解码器（编码[0x10fd4–0x1100c](<evidence/native-libnative-lib.so.disasm.txt#L719-L738>)，解码[0x10f38–0x10f8c](<evidence/native-libnative-lib.so.disasm.txt#L4655-L4676>)）。桌面实现应明确 per-stream 状态，而非照搬这些 globals。

### 1.2 Decode 参数语义（第四参数不是 offset）

`Java_com_starot_spark_jni_JniHelper_acodecDecode` **0x1cb4c**：按 AArch64 JNI ABI，x0=JNIEnv*、x1=this、x2=input、w3=inputLen、x4=output、w5=lastInt。

1. `0x1cb74–0x1cb80` 保存 output/inputLen，把 **w5截为16-bit** 放入栈上局部变量。
2. `0x1cb84–0x1cbc4` 取 output 数组真实长度，new[] 临时 output，并复制整个 Java output 数组进去；`0x1cbc8–0x1cc08` 对 input 做同样的真实长度复制。
3. `0x1cc0c–0x1cc1c` 调 `acodec_decoder(inputCopy, inputLen, outputCopy, &local16)`；PLT **0x10b30** → `acodec_decoder` **0x10dc4**。
4. `0x1cc20–0x1cc40` 用 local16 的返回值作为 SetByteArrayRegion 长度，**从 output 下标0开始**复制；再 delete[] 两块内存，返回底层 ret。

完整证据：[JNI Decode](<evidence/native-libnative-lib.so.disasm.txt#L3260-L3339>)；[PLT](<evidence/native-plt-table-comparison.txt#L102-L124>)；[JNI表验证](<evidence/native-jni-offset-check.txt>)。

因此可恢复的 C 形状为 `int acodec_decoder(uint8_t *mutableInput, int_or_short inputLen, int16_t *pcmOut, uint16_t *outputBytes)`；第二参数的精确源码类型无法由优化后的 AArch64 代码确定。**该底层函数实际不使用 w1，固定处理40 bytes，固定写 *outputBytes=640，返回0。**Java第四个 int 只是被当作 out-length 初值，不是输入偏移、输出偏移、采样率、声道或输出容量；其写0的用法见[AudioConvert](<jadx/sources/com/starot/spark/a.java#L23-L35>)。这是一种不佳的 Java out-param 包装，不能原样设计桌面 API。

安全含义：JNI按数组真实长度分配，却没有在此路径显式确认 input≥40/output≥640；传入较短数组不能靠 inputLen 防止底层越界。也没有可见的一次解多帧循环。Java按40-byte切片逐帧调用，并复用640-byte输出数组，见[AudioConvert:15–37](<jadx/sources/com/starot/spark/a.java#L15-L37>)。本文未实际触发错误路径。

### 1.3 Encode

JNI Encode **0x1ca0c** 同样复制两个数组、把第四int截16-bit作为 out-length局部量；调用 `acodec_encoder` **0x10fc4**。底层固定320样本，调用 `samples_to_rmlt_coefs`（PLT **0x10810**，实函数 **0x17b5c**）和 `encoder`（PLT **0x108f0**，实函数 **0x15e2c**），预算 **320 bits**、**14 regions**；输出20个16-bit word后逐word交换两byte，写出长度40，ret=0。[JNI/编码反汇编](<evidence/native-libnative-lib.so.disasm.txt#L719-L908>)、[PLT](<evidence/native-plt-table-comparison.txt#L63-L77>)。Java正常路径每640 bytes输入生成40 bytes，见[AudioConvert:40–57](<jadx/sources/com/starot/spark/a.java#L40-L57>)。

## 2. 帧参数、字节序与可恢复位流结构

| 项目 | 原生证据 | 结论 |
|---|---|---|
| 压缩输入长度 | `acodec_decoder` **0x10df4–0x10f4c**，逐word读写偏移0..0x26；编码 **0x11154** 写0x28 | 固定40 bytes/帧；不是40-byte BLE通知 |
| bit预算 | **0x10de0/0x10dfc** 向 bitreader context +0x10 写0x140 | 320 bits/帧 |
| regions | **0x10f5c** w2=0xe传decoder | 14 |
| 变换/输出 | **0x10f80** w3=0x140传rmlt；**0x10f90–0x10f94**写0x280 | 320个16-bit样本，即640 bytes |
| 压缩字节序 | **0x10df4–0x10f4c** ldrh/rev/lsr16/strh；`get_next_bit` **0x14d3c–0x14d9c** | 外部顺序为大端16-bit word，word内bit15→bit0；等价原始byte[0] bit7→0，再byte[1] bit7→0 |
| PCM | rmlt输出到int16缓冲，JNI直接复制bytes，无再swap；目标ELF小端 | Android端输出是signed int16 little-endian；应由桌面显式序列化为LE |

上述汇总对应[decoder wrapper](<evidence/native-libnative-lib.so.disasm.txt#L4561-L4689>)、[bitreader](<evidence/native-libnative-lib.so.disasm.txt#L692-L717>)、[encoder wrapper](<evidence/native-libnative-lib.so.disasm.txt#L719-L825>)。注意底层 decoder **原地修改 input** 的word字节序；JNI用copy隔离，桌面不能误以为底层接受const。

结合[既有WAV头16kHz/16bit/mono证据](<audio-analysis.md#L37-L40>)，320样本=20ms、40bytes/20ms=16kbps；360bytes组=9帧=180ms、5760bytes PCM。**20ms/16kbps由原生帧长与Java采样率共同推出，native入口本身不传采样率。**

可恢复解析顺序（不是完整独立解码器规格）：

1. 帧首直接进入 `decode_envelope` **0x148d0**。**0x148f8–0x14994** 循环读5bits，**0x149a4** 对读数减7；后续按region走 differential-region-power Huffman tree（GOT **0x53eb0** 指向 `differential_region_power_decoder_tree`，native表 **0x37cf6**,644 bytes）。[envelope反汇编](<evidence/native-libnative-lib.so.disasm.txt#L909-L1008>)、[表比较](<evidence/native-plt-table-comparison.txt#L256>)。没有先跳过Siren微软变体的额外包头这一可见步骤。
2. `decoder` **0x14414** 在 envelope 后显式读取4bits categorization control，扣4bits预算（**0x1447c–0x14620**）；传 **16** possibilities 给 `categorize`（**0x1460c–0x1462c**）。[反汇编](<evidence/native-libnative-lib.so.disasm.txt#L4721-L4856>)。
3. 按control调整categories，调用 `decode_vector_quantized_mlt_indices` **0x14e10**（调用点 **0x146b0**, PLT **0x10990**），再 `test_4_frame_errors` **0x15960**（调用点 **0x146cc**, PLT **0x105e0**）。随后保存/恢复历史系数并将高频尾部系数清零（**0x147bc–0x147cc**）。[decoder](<evidence/native-libnative-lib.so.disasm.txt#L4857-L5024>)、[PLT](<evidence/native-plt-table-comparison.txt#L28>)。
4. `rmlt_coefs_to_samples` **0x118ac** 完成重叠变换，使用 `dct_type_iv_s` **0x13954**；非逐帧无状态PCM展开器。精确量化、noise-fill随机数、饱和/舍入和损坏帧行为还须逐函数审计，不由名字概括代替。

特别限制：wrapper给decoder的x6也是当前output临时缓冲（**0x10f68**），而decoder将其用于历史MLT系数的保存/错误恢复（**0x146dc–0x148c8**），随后同一地址又作PCM输出。不能凭公开库状态结构替换就假设错误帧输出一致；移植比较应覆盖首帧、连续帧、reset、损坏/丢帧，不只比较时长。此处指出数据流，不推测开发者意图或宣称已复现实机bug。

## 3. 关联库：同族代码不等于运行时依赖

### 3.1 libG7Codec

[DT_NEEDED清单](<evidence/native-libnative-lib.so.symbols.txt>)表明 native只依赖 mp3lame_starot/log/m/dl/c，**没有 DT_NEEDED libG7Codec 或 libCodec**。native自带完整acodec/MLT函数，不是直接转发给G7。

但G7自带 `Java_com_cm_speech_G7Codec_acodecInit` **0xe03c**、`acodec_init` **0xe498**、`acodec_decoder` **0xe548**、`acodec_encoder` **0xe6c8**。[G7符号](<evidence/native-libG7Codec.so.symbols.txt>)及[解码反汇编](<evidence/native-libG7Codec.so.disasm.txt#L4092-L4154>)也固定预算320bits、14regions、320样本/640bytes，输入调用 **0xe640** 处理20words；未因此断言G7入口完全可替换native。

**逐字节同一性比符号更强：**静态比较所有同名动态对象（不加载库），下表来自[比较输出](<evidence/native-plt-table-comparison.txt>)；地址为 native / G7。

| 对象 | VA / VA | bytes | 结果 |
|---|---|---:|---|
| differential_region_power_decoder_tree | 0x37cf6 / 0x32a2a | 644 | 相同 |
| mlt_decoder_tree_category_0 | 0x55b70 / 0x50b70 | 720 | 相同 |
| mlt_decoder_tree_category_1 | 0x55e40 / 0x50e40 | 372 | 相同 |
| mlt_decoder_tree_category_2 | 0x55fb4 / 0x50fb4 | 188 | 相同 |
| mlt_decoder_tree_category_3 | 0x56070 / 0x51070 | 2076 | 相同 |
| mlt_decoder_tree_category_4 | 0x5688c / 0x5188c | 832 | 相同 |
| mlt_decoder_tree_category_5 | 0x56bcc / 0x51bcc | 764 | 相同 |
| mlt_decoder_tree_category_6 | 0x56ec8 / 0x51ec8 | 124 | 相同 |
| samples_to_rmlt_window | 0x570f0 / 0x520f0 | 640 | 相同 |
| int_region_standard_deviation_table | 0x56f80 / 0x51f80 | 128 | 相同 |
| mlt_quant_centroid | 0x54e40 / 0x4fe40 | 256 | 相同 |

另有expected_bits/vector_dimension/step_size_inverse等同名表相同。指针表“文件字节相同”不代表重定位后的地址相同，故上表特意选择数值表。此结果证实两库共享codec表族；**不能从相同表证明编译来源、提交版本、许可证或全部算法无修改**。

### 3.2 libCodec 与 MP3/NS 分离

[libCodec动态符号和依赖](<evidence/native-libCodec.so.symbols.txt>)未出现acodec/MLT这组入口；本轮没有穷尽其中隐藏实现，不能以此证明它“不含任何相关算法”。[libmp3lame_starot](<evidence/native-libmp3lame_starot.so.symbols.txt>)提供lame/hip符号，native导入用于MP3转换路径；本次追踪的acodecDecode调用链不经过lame/hip。WebRtcNs_*同样是独立JNI处理路径，不属于40-byte位流包格式。不能因这些库共存而把输入归为MP3、Opus或WebRTC codec。

## 4. 与公开 Siren/G.722.1 实现的关系与许可证

现在有“参数 + 解析流程 + 数值表族”的静态证据，可将研究方向从泛泛Siren名字提升为 **G.722.1 fixed-point参考代码路线/派生实现的强证据**，但仍不指定某个开源仓库为二进制的唯一直接来源：

- PJSIP公开[defs.h](https://raw.githubusercontent.com/pjsip/pjproject/master/third_party/g7221/common/defs.h)对应本地[参数](<reference/pjsip-defs.h#L21-L52>)：DCT_LENGTH320、14regions、region size20、4-bit/16 possibilities，与本机调用参数一致。由14×20得280有效系数；native错误处理复制 **0x230=560bytes** 并清剩余80bytes（[0x14798–0x147cc](<evidence/native-libnative-lib.so.disasm.txt#L4947-L4960>)），进一步吻合。
- Lastique/libg7221公开[decoder.c](https://raw.githubusercontent.com/Lastique/libg7221/master/src/decoder.c)的本地[87–180](<reference/libg7221-decode.c#L87-L180>)含同序列 envelope → category-control → categorize → rate-adjust → vector-quantized decode → frame-error/error-handling；与native上述地址一一对应。文件头[6–10](<reference/libg7221-decode.c#L6-L10>)明确它改编自ITU参考代码，不是证明APK也源自Lastique。
- **16kbps不是排除项**：PJSIP公开[说明](https://docs.pjsip.org/en/latest/api/generated/pjmedia/group/group__PJMED__G7221__CODEC.html)的本地[29–37](<reference/pjsip-g7221-doc.txt#L29-L37>)列出16k采样可配置非标准16000–32000bps、400步进；[PJSIP codec配置](<reference/pjsip-g7221.c#L296-L304>)预留16kbps；[libg7221 init](<reference/libg7221-decode.c#L649-L697>)接受16000bps。因此应说“16kbps的非标准码率/派生配置”，而不是凭40B否认G.722.1关系，也不能仅凭参数给它贴标准24/32kbps互通认证。
- 通用Siren与Microsoft Siren必须区分：本机直接5bit envelope、减7、4bit category；不能见16kbps就套 `msnsiren`。主线程另行对比FFmpeg及已有合法音频；本报告不将其尚未纳入本文的测试当作证明。
- **公开可读 ≠ 无条件可商用/再分发**。[libg7221 COPYING](<reference/libg7221-COPYING>)有Polycom相关历史授权要求，且上述源文件头有版权所有声明。选择库前逐项检查源代码许可、专利/授权适用期、目标地区和发布方式；本文不提供法律结论，不复制许可不明的大段源码。不能直接将APK提取的码表/代码打包为“开源桌面库”。

尚缺证明：对公开来源全部关键数值表的完整逐表同一性、全部算术操作/舍入与随机种子对应、有效和损坏帧的PCM参考输出。本轮native↔G7表比较不是native↔公开源表比较，二者不可混写。

## 5. 最小可行桌面移植路线（离线优先）

1. **最短可用路线不是移植Android .so，而是主机已有FFmpeg的通用 `siren` 解码器候选**：先以合法已有压缩数据为输入，明确16k/mono、40-byte包边界；不自动使用Microsoft包格式。先确认20ms输出/帧、无decoder错误和正常语音，再与可合法取得的原App导出WAV作PCM对齐比较。没有参考PCM时只能叫“候选可听/结构兼容”，不能叫bit-exact。本轮不执行目标库做oracle。
2. 如果候选不兼容或需要固定点精确输出：选许可审查通过的G.722.1实现/可审计实现，从 **16000采样、16000bps、320样本、14regions、320bits** 开始；输入按原始byte的MSB-first喂bitreader，不要对已经按byte解析的实现额外swap。只移植decoder、数值表和每流状态，不要带JNI、Android日志、MP3或NS。
3. 最小桌面API建议 `decode_frame(state, input[40]) -> pcm_s16le[640]`；初始化每条独立流，连续9帧形成原App一组。边界错误必须先拒绝，残余不足40bytes缓存/显式丢弃，不能像native一样忽略长度。reset、连续性、丢帧/损坏帧策略作为测试用例单列；不要照搬共享全局和output/history别名行为而不验证。
4. 输出常规16kHz/16bit/mono WAV。**先完成纯离线批量解码器就是最小MVP**；不需要BLE、账号、App接口、虚拟麦克风、NS或MP3。仅在离线验证和新授权之后，才另行接入BLE实时组包；本轮未授权这些操作。

完成标准：可重现静态参数核对 + 已有合法多帧样本的候选解码记录 + 与可信PCM的比较或明确写明缺失。本文完成的是第一项；后两项不因静态分析自动成立。
