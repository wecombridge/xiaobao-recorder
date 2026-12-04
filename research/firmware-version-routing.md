# 固件版本与项目路由：仅静态源码核对

## 范围与结论

本轮只读 `research/cmcm/alternate-jadx` 的两块真实 DEX 反编译源码（类头分别注明 classes.dex/classes2.dex）、旧 `research/jadx` 与[既有实机结果](<device-versions-and-ota-result.md#L5-L45>)。未读 SN、auth.md、research/private；未运行 App、连接脚本、蓝牙/设备/GUI/进程控制，未调用 API，未使用内嵌存储认证配置。

**核心结论：国内 `latest_version` 是服务器返回的判定，App 没有用 `latest_firm/latest_res` 与当前版本再比较。旧 B01A、新版项目或 appId 导致服务端默认结果，均尚不能由客户端源码证明。** 已知此次 `ret=0/latest_version=true/mandatory=false` 与 `A.01.05/A.01.03`、空 firm/res 可以在此客户端模型内并存；不能从中推出这两个 A 版本适配实机，也不能证明当前实机确实最新。

## 1. 国内字段：反序列化、分支与展示

- [CheckBean:10–59](<cmcm/alternate-jadx/sources/com/starot/model_main/bean/CheckBean.java#L10-L59>) 将 firm/res、latest_firm/latest_res、latest_version、mandatory 定义为独立字段；getter 仅返回字段，不比较版本；setter 同样直接赋值（[78–95](<cmcm/alternate-jadx/sources/com/starot/model_main/bean/CheckBean.java#L78-L95>)）。Java boolean 默认 false，**没有 true 默认值**。
- HTTP 响应经 [BeanObserver:24–35](<cmcm/alternate-jadx/sources/d/c/a/l/g/b.java#L24-L35>) `new Gson().fromJson(...)` 直接交给业务 callback；解析失败进入 onError，不构造 A 版本 fallback。[MainModel callback:34–38](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L34-L38>) 也只透传对象。
- 主界面只在 `ret==0 && !latest_version && mandatory` 时展示强制升级（[MainPresenter:18–22](<cmcm/alternate-jadx/sources/d/y/m/g/E.java#L18-L22>)）；因此本次响应不会触发该强制升级分支。
- [MainAct:180–201](<cmcm/alternate-jadx/sources/com/starot/model_main/activity/MainAct.java#L180-L201>) 用 latest_firm 填提示文案；不是数值比较。该 App 树中 getLatest_res 命中只有三个模型 getter，未见业务消费。
- 我的设备页 [ConnectFgPresenter callback:18–25](<cmcm/alternate-jadx/sources/d/y/n/e/j.java#L18-L25>) 按 ret 和 latest_version 分支；错误时关闭/报错，不制造成功版本。
- “我的”页存在特殊 UI 行为：[MeFragment:355–376](<cmcm/alternate-jadx/sources/com/starot/model_main/fragment/MeFragment.java#L355-L376>) 的 true/false 分支显示同一 `dev_update_study` 文案；[P:19–24](<cmcm/alternate-jadx/sources/d/y/m/g/P.java#L19-L24>) ret 非零提示错误后没有 return，仍调用视图。这可影响界面表达，但**不会改写服务器 JSON**。
- 实际升级入口传的是 `result.res/result.firm`，并非 latest_*（[Q:116–121](<cmcm/alternate-jadx/sources/d/y/m/g/Q.java#L116-L121>)、[I:128–133](<cmcm/alternate-jadx/sources/d/y/m/g/I.java#L128-L133>)）。故仅有版本标题不能替代下载参数；本次这两个参数为空。

## 2. 参数顺序与版本规范化

### 国内 firm/res 没有颠倒

完整可核对链：

**主界面从命令返回值追到 POST：** [I:31–33](<cmcm/alternate-jadx/sources/d/y/m/g/I.java#L31-L33>) `getFirmVersion(new G)`；[G:19–22](<cmcm/alternate-jadx/sources/d/y/m/g/G.java#L19-L22>) 将回复写 `I.f6297d`，再 `getResVersion(new F)`；[F:18–22](<cmcm/alternate-jadx/sources/d/y/m/g/F.java#L18-L22>) 将资源回复写 `I.e` 后调用 `I.b`；[I:76–82](<cmcm/alternate-jadx/sources/d/y/m/g/I.java#L76-L82>) 以 `f6297d,e` 调用 MainModel；[g:47–50](<cmcm/alternate-jadx/sources/d/y/m/f/g.java#L47-L50>) 交换构造 `f(str2,str)`；[f:26–29、54–55](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L26-L55>) 最终写 firm=原固件回复、res=原资源回复。底层 [sendFirmwareVersion/sendResourceVersion:193–203](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L193-L203>) 明确命令字节分别为十进制17/18，即 **POST firm 对应 0x11，res 对应 0x12**；不是按反编译变量名猜测。

其他入口交叉核对：

1. [Q:38–45](<cmcm/alternate-jadx/sources/d/y/m/g/Q.java#L38-L45>) 调用 model(activity, DevInfo.b(), DevInfo.e(), callback)。[DevInfo:121–146](<cmcm/alternate-jadx/sources/d/y/h/c/b.java#L121-L146>) 说明 b()=firm，e()=res（e() getter 另见 [42–44](<cmcm/alternate-jadx/sources/d/y/h/c/b.java#L42-L44>)）。
2. [MeFragmentModel:101–104](<cmcm/alternate-jadx/sources/d/y/m/f/k.java#L101-L104>) 把这两个入参以 `str2,str` 传入请求 callback。
3. [j:25–29](<cmcm/alternate-jadx/sources/d/y/m/f/j.java#L25-L29>) 捕获 a=res、b=firm；[49–56](<cmcm/alternate-jadx/sources/d/y/m/f/j.java#L49-L56>) 写 firm=b、res=a。中间反转被写 map 时反转抵消。
4. 设备页独立核对：[m:42–46、57–62](<cmcm/alternate-jadx/sources/d/y/n/e/m.java#L42-L62>) 发起读取并用 e,f 查询；[e:18–20](<cmcm/alternate-jadx/sources/d/y/n/e/e.java#L18-L20>) e=firm，[f:18–20](<cmcm/alternate-jadx/sources/d/y/n/e/f.java#L18-L20>) f=res；[model:12–15](<cmcm/alternate-jadx/sources/d/y/n/d/b.java#L12-L15>) 再交换，[request:51–58](<cmcm/alternate-jadx/sources/d/y/n/d/a.java#L51-L58>) 最终 firm=原第一参、res=原第二参。主界面 model/callback 也是同结构（[g:47–50](<cmcm/alternate-jadx/sources/d/y/m/f/g.java#L47-L50>)、[f:26–29、50–57](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L26-L57>)）。

固件/资源 BLE 解析只是取回复首字节之后 `new String(...)`，直接回调（[FirmwareVersionCmdParse:11–16](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/j.java#L11-L16>)、[ResourceVersionCmdParse:12–15](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/r.java#L12-L15>)）。上述请求链未 trim、去前导零、大小写转换、十六/十进制重编码或把 0.* 改成 A.*。因此没有源码依据把 `0.03.27` 与 `A.01.05` 解释成同一个版本。

JSON 请求由 HashMap 按命名字段构造，不是位置参数：[ObservableProvider:53–58](<cmcm/alternate-jadx/sources/d/c/a/l/f/a.java#L53-L58>) Fastjson 序列化成 application/json；[ApiService:22–23](<cmcm/alternate-jadx/sources/d/c/a/l/d/a.java#L22-L23>) 为请求 body。映射语义与 JSON 字段出现顺序应区分。

### null map 值与实际 JSON 的边界

请求 callback 确实把 at/id 的读取结果放进 map，但 **map 里存在值为 null 的键，不等于最终 JSON 必含显式 `"at":null,"id":null`**。本次人工请求明确带 null（[既有报告:26–28](<device-versions-and-ota-result.md#L26-L28>)），不能直接表述为与 App 线级字节完全相同。

真实 classes.dex 中 [FastJSON JSON:47–59](<cmcm/alternate-jadx/sources/com/alibaba/fastjson/JSON.java#L47-L59>) 标明 1.2.61，DEFAULT_GENERATE_FEATURE 没有 WriteMapNullValue；[toJSONString:258–259](<cmcm/alternate-jadx/sources/com/alibaba/fastjson/JSON.java#L258-L259>) 不传额外 feature。但 [MapSerializer:36–45](<cmcm/alternate-jadx/sources/com/alibaba/fastjson/serializer/MapSerializer.java#L36-L45>) 核心 write 方法反编译失败，现有 Java 文本看不到 null-entry 分支。**因此可明确默认特性未开启，不能仅据此把“App 必省略 null 键”提升为此份源码已完整证明的事实**；需对应 DEX 指令/可信同版本实现的离线复核（本轮未执行）。同样，后端是否区分缺键与显式 null，需要服务端契约；没有证据把本次 A 版本归因于这一差异。

## 3. SN 的 X 前缀、项目与设备代际不是同一条路由

- [SNCmdParse:11–20](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/s.java#L11-L20>) 先对回复 payload 转字符串，再仅删除**单个大写 X 前缀**，之后回调；不 trim、不删除小写 x、不无限剥离 X。这里只描述算法，不读取或回显本机 SN。
- 国际 release/app 使用全局 SN 的前两字符；ZY 用 `[2,7)+[11,13)`，LX 用 `[2,5)+[11,13)`，B0 用 `[0,4)+[5,6)` 并将 manufacturer 改为 STAROT（[k:60–84](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L60-L84>)）。只检查 null/empty，未检查足够长度，未知前缀留下 project=null；不自动把外壳 B01A 改成固定项目。
- 旧版同样有 B0→STAROT 与完全相同的项目截取（[旧 k:29–51](<jadx/sources/com/zhytek/translator/c/k.java#L29-L51>)）。因此 **B01AJ 不是仅新 App 才出现的客户端算法**；本次真实 SN 已由既有研究派生 STAROT/B01AJ（[实机报告:9–12](<device-versions-and-ota-result.md#L9-L12>)），本轮不复读 SN。
- 国内 ota_check **不发送 manufacturer/project**，而是 appId、app_version、完整解析后的 sn、system、firm/res、at/id（[f:45–57](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L45-L57>)）。客户端不能告诉我们服务端是否用 SN 截取得到 B01AJ，是否采用另一机型映射，或是否对未知 SN 给默认版本。
- `ota_check`/`baiyang_check` 是 `SparkSDK.getVersion()==Version1` 的代际选择，不是依据 SN 前缀选择（[g:47–50](<cmcm/alternate-jadx/sources/d/y/m/f/g.java#L47-L50>)）。Version2 请求 kernel/rootfs，Version1 请求 firm/res（[f:50–58](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L50-L58>)）。不能把新版 App、B01AJ 项目和 Version2 等同。

## 4. APP 标识的确不同，默认响应假说仍未证明

- [MyApp:122–133](<cmcm/alternate-jadx/sources/com/starot/spark_new_app/MyApp.java#L122-L133>) 配置包标识 com.cmcm.cmtranslator、版本 1.1.6、国内 cmt/2/api 基址；[BuildConfig:8–17](<cmcm/alternate-jadx/sources/d/y/y/a.java#L8-L17>) 是非 debug、非 dev、非 inter、product=true。
- [StaticConfig:23–25](<cmcm/alternate-jadx/sources/d/y/h/b/c.java#L23-L25>) 的 API appId 根据 isInter 分两种；本次应取国内分支。该 API appId 与包名不是同一字段。此处只定位普通产品标识的来源，不使用存储 key 或认证配置。
- 国际请求不带国内 appId；其 manufacturer/project 来自 SN，release=当前 App 版本、type=android（[国际 callback:40–44](<cmcm/alternate-jadx/sources/d/y/h/k/a.java#L40-L44>)）。旧版 release 固定 1.2.7，旧基址 prod.translate.starot.com:5002（[旧 k:45–51](<jadx/sources/com/zhytek/translator/c/k.java#L45-L51>)）；新版基址为 137.116.130.235:6001（[k:82–84](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L82-L84>)）。这些是**渠道/服务契约差异的事实**，不是服务端错误路由的证据。

## 5. 国际接口另一套“最新”算法及可见缺陷

国际接口不返回国内 CheckBean 语义，App 本地把 `res + "-" + firm` 与 `appSupportRelease[0].latest` 作**精确字符串相等**。新版传参先在 [k:87–88](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L87-L88>) 交换为 res,firm，再在 [b:54–60](<cmcm/alternate-jadx/sources/d/y/h/k/b.java#L54-L60>) 拼接并比较；旧版明确 i()资源在前、h()固件在后（[旧 k:68–71](<jadx/sources/com/zhytek/translator/c/k.java#L68-L71>)）。不作语义版本排序。

**可复核的源码疑点：** 不相等时，循环比较 `it.next().getLatest().equals(latest)`，这里 latest 是列表首项 latest，不是当前 res-firm（[新版 b:65–85](<cmcm/alternate-jadx/sources/d/y/h/k/b.java#L65-L85>)；[旧 k:72–88](<jadx/sources/com/zhytek/translator/c/k.java#L72-L88>)）。对于非空、非 null 的通常列表，首项必匹配自己，从而进入“非强制”分支；新版没有旧版的 break，重复 latest 还可能导致多次回调。不能据日志“lastVersion in service”认定实际当前版本在兼容表里。此为反编译 Java 层明确证据；最终证明原字节码行为仍需对应 smali/DEX 控制流核验。

release/device 从首个兼容项取 manufacturer/project/latest（[k:159–166](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L159-L166>)）；下载选择仅判断固件与资源 release 是否相等（[k:126–145](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L126-L145>)），没有 A/0 转换。这些路径均在成功取得兼容表之后；本次 release/app 是 ReadTimeout，不能拿这一缺陷解释此次国内 JSON。

## 6. fixture、固定 fallback 与异步覆盖：证据边界

- 在两棵 Java 源码中搜索 `A.01.05`、`A.01.03` 无命中；alternate 的 latest_* 字段命中为三个 Bean，业务调用集中在上述界面；对 `d/y` 搜索 `new CheckBean`、setLatest_*、固定实机版本、mock/fixture 无命中。**未发现把本次 A 版本硬编码注入的 App 侧测试夹具或 fallback**；这不是对未提供后端、其他 APK、native 库或历史镜像的不存在证明。
- HTTP 失败回调直接转失败（[f:61–63](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L61-L63>)）；国际失败也只调用无参错误/结束 callback（[b:89–95](<cmcm/alternate-jadx/sources/d/y/h/k/b.java#L89-L95>)）。未见超时自动填 latest_version=true 或固定 A 版本。
- 确有异步共享状态：设备页 `getSn/getFirmVersion/getResVersion` 连续发起（[m:42–46](<cmcm/alternate-jadx/sources/d/y/n/e/m.java#L42-L46>)），回调分别写 e/f，用户点击时读取这两个字段（[m:57–62](<cmcm/alternate-jadx/sources/d/y/n/e/m.java#L57-L62>)）；“我的”页还在连接后延迟获取 firm，成功时覆盖全局 firm（[Q:95–114](<cmcm/alternate-jadx/sources/d/y/m/g/Q.java#L95-L114>)、[M:18–22](<cmcm/alternate-jadx/sources/d/y/m/g/M.java#L18-L22>)）。这些说明时间窗口或缓存输入可能性，**尚不能证明此次有错误输入/被覆盖**。
- “我的”页 e()==null 时只发资源读取，所给 [O:19–20](<cmcm/alternate-jadx/sources/d/y/m/g/O.java#L19-L20>) 成功回调为空；否则才发检查（[Q:38–45](<cmcm/alternate-jadx/sources/d/y/m/g/Q.java#L38-L45>)）。属于客户端路径不完善的静态证据，不是服务器默认结果的证据。
- 上述异步操作均是源码描述，本轮未执行。没有发现业务 callback 覆写 latest_*；不存在足够证据声称 release/app 晚到的响应改写国内 ota_check 结果。

## 7. 哪些必须依赖后端或可信镜像才能证实

1. 国内服务怎样解析 SN、是否支持旧 B01A/B01AJ、国内 appId/1.1.6 是否命中默认记录：需对应服务端路由/数据库记录或可审计服务日志。仅单次 ret0 响应不足。
2. `latest_version=true` 是真实版本相等、无可发布包、未登录降级响应还是未知项目默认值：需后端字段契约及该次请求的决策日志。客户端仅信任布尔值。
3. A.01.05/A.01.03 的真实机型、区域、Bootloader/Flash/协议适配，以及与 0.* 版本的关系：需匹配项目的 release/app 兼容表、release/device 元数据及可信固件/资源镜像和可核验版本头。版本文字不能证明兼容。
4. firm/res 为空的确切原因与是否存在可下载历史版本：需发布数据库/镜像目录及权限契约；不能拼接对象地址、使用内嵌存储认证配置或伪造旧版本作为证明。
5. 国际服务是否仍运行：现有一次 ReadTimeout 只能说明该次未取得响应，不能证明停服。

**最终判断：** 已排除所读请求链明显 firm/res 颠倒及 App 把 0.* 改写成 A.* 的证据；已找到国际兼容判断的比较对象疑点与若干异步/界面缺陷。仍未找到足以把本次结果归因为旧机型、新项目、appId、测试 fixture 或固定 fallback 的证据。保持“端点可响应、没有可用包、适配与真实最新状态未证实”的结论。

## 8. 主线程后续补证：null省略已复核，真实查询结果不变

前文第2节记录的是子任务最初仅有的Java展示代码限制。主线程随后用已有JADX的fallback模式静态恢复同一DEX中的MapSerializer，没有运行目标代码：[分支349–362](<evidence/MapSerializer-fallback-20261201.java#L349-L362>)明确在value为null且WriteMapNullValue未启用时跳回迭代，跳过该项。结合JSON.java默认feature及不传额外feature的调用链，支持未登录键缺失时省略at/id，而非人工显式null。公开[FastJSON 1.2.61对应实现](https://raw.githubusercontent.com/alibaba/fastjson/1.2.61/src/main/java/com/alibaba/fastjson/serializer/MapSerializer.java)也已全文fetch，分支一致；未执行该库。

据此，主线程在保持真实SN、固件0.03.27、资源0.01.38、国内App标识/版本不变时，执行了一次省略at/id的未登录检查。TLS保持验证，不跟随重定向、不自动重试、不使用密码。返回[脱敏摘要](<evidence/firmware-domestic-omitted-null-safe-20261201.json>)仍为HTTP200、ret0、latest_version=true、mandatory=false、A.01.05/A.01.03且firm/res均为空。所核对结果未因这项序列化修正而改变，不能将本次版本差异归因于显式null。没有捕获原App完整HTTP流量，不声称所有传输字节/headers都相同，也没有验证已登录请求会相同。

此补证未连接蓝牙、未打断正在运行的连接助手、未下载固件或刷写。原始响应继续只保存在受限private目录，不回显SN或私有URL。

