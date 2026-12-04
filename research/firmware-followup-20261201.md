# 保持连接期间的固件续研（2026-12-01）

用户反馈Mac连接助手已连上，并要求继续研究。本轮保持助手原样运行，**没有新建蓝牙会话、停止/更新助手、读取进程状态、发送设备命令、改设置、录音或刷写**。沿用此前已授权取得的私有元数据，只有原App升级服务的有界只读查询与静态/公开资料核对；未使用账号密码、存储认证配置或私有存储列表。

## 本轮确实补齐的结论

### 1. 固件与资源参数没有传反

源码从0x11/0x12通知、各回调字段、调用处反转到最终JSON字段已经完整核对：[请求链](<firmware-version-routing.md#L19-L36>)最终是 `firm=0.03.27`、`res=0.01.38`。SN处理仅剥除单个大写X，项目算法新旧一致；没有在客户端把0.*转换成A.*。

### 2. “最新”是服务器判定，不是App比较出了两个版本相等

国内[主分支](<cmcm/alternate-jadx/sources/d/y/m/g/E.java#L18-L22>)直接信任响应的latest_version/mandatory；[提示界面](<cmcm/alternate-jadx/sources/com/starot/model_main/activity/MainAct.java#L180-L201>)只显示latest_firm。代码未把实际firm/res与latest_firm/latest_res比较。详情及界面/异步限制见[路由报告](<firmware-version-routing.md>)。

因此“latest_version=true，同时A.01.05/A.01.03与实机版本不同”不是本工具计算版本号时制造的矛盾；但后端为何给出这种组合仍未证明。不能断言旧机型不支持、服务端默认值、未登录降级、A版本适配或当前真已最新。

### 3. 排除了一项请求格式差异，响应仍相同

初次人工请求把无账号会话的at/id显式设为null。进一步恢复[MapSerializer的真实分支](<evidence/MapSerializer-fallback-20261201.java#L349-L362>)并对照[公开同版本实现](https://raw.githubusercontent.com/alibaba/fastjson/1.2.61/src/main/java/com/alibaba/fastjson/serializer/MapSerializer.java)，确定所读App默认跳过null map项。

主线程据此仅省略at/id，**SN、机型、真实版本和国内客户端标识/版本全部不变**，对同一个有效TLS原App域名再做一次未登录检查。返回[安全摘要](<evidence/firmware-domestic-omitted-null-safe-20261201.json>)依旧：

- HTTP200、ret0。
- latest_version=true、mandatory=false。
- latest_firm=A.01.05、latest_res=A.01.03。
- firm/res均为空字符串，没有实际下载URL。

这说明本次所核对结果未因显式null/缺键差异而改变，不意味着已证明后端规则或已登录结果。没有尝试伪造旧版本、其它SN或不同机型诱导链接，没有账号登录。

### 4. 国际旧发布服务再次未取得响应

第二次仍按真实派生的STAROT/B01AJ、源码Android1.1.6/android查询原 `release/app` 地址，只发送产品级参数、不发送完整SN。此次[安全结果](<evidence/firmware-international-attempt2-safe-20261201.json>)为8秒ReadTimeout；没有自动重试、重定向、第二阶段release/device或改猜其它域名端口。

两次请求超时加强了“当前无法从该入口获得清单”的证据，仍不足以断言永久停服或所有服务失效。

## 镜像来源：目前没有新的可验证候选

- 对两份完整既有APK直接枚举ZIP成员，不只是看JADX导出结果。[资源调查](<evidence/firmware-apk-resource-survey-20261201.json>)中旧样本43个assets、新样本129个assets，按固件/镜像/发布清单名称没有候选。最大未知二进制属于已知腾讯壳payload/壳库，不能当固件。
- 对可解析、大小受限的assets JSON继续按固件键、项目与确切版本查找：[JSON调查](<evidence/firmware-json-resource-survey-20261201.json>)旧19份、新18份，没有显式匹配。**没有对每个不透明二进制完整证明“不可能含镜像”**，这只是有界名称和JSON内容检索。
- [公开包源追踪](<firmware-public-followup.md>)没有找到可验证匹配B01AJ的公开固件、资源包、历史发布或可信摘要。日本销售方[产品页](http://www.cheetahtalk.jp/product/)有固件升级说明，但型号明确B02J，不能把它当作本机B01A/B01AJ的镜像来源。第三方App安装包MD5也不是设备固件摘要。
- 没有猜Azure对象名、枚举容器、使用APK内嵌存储key或尝试其它型号/通用SUOTA固件。

## 一项独立源码疑点，不解释国内响应

国际兼容分支将列表各项latest与**首项latest**比较，而不是与当前res-firm比较；非空普通列表第一项必匹配自己，新版还可能重复回调。见[具体代码与证明边界](<firmware-version-routing.md#L58-L64>)。本轮未收到国际清单，且该路径与国内CheckBean不同，**不能拿这处疑点解释国内A版本，也不能据此挑包或判定兼容**。

## 现在应怎样继续

1. 当前能安全推进的连接保持与按键体验，先观察已运行助手的心跳计数、重连次数和实际连续时间；本轮没有读取它的运行状态或更改它，用户“已连上”不等于已证明数小时稳定。
2. 固件研究最有价值的新输入是**明确标注B01AJ的原厂镜像/发布清单，或用户合法持有的升级缓存**。可离线解析，不需要打断当前连接。
3. 若要继续认证相关查询，必须先明确是否确有必要及授权范围；本次无依据保证账号登录能得到URL，不把使用密码当成默认下一步。
4. 真正刷写之前仍缺镜像匹配、镜像头/验签、芯片/分区与备份救砖证据；本轮没有消除这些门槛。

**阶段结论：参数和App判定路径已核清，固件下载链依然缺真实可验证文件。连接保持助手保持不动；不把空地址填成猜测包，不把服务器布尔标记当刷机许可。**
