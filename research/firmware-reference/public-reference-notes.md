# 固件调研：公开资料与核验边界

日期：2026-11-30（Asia/Shanghai）。未操作翻译棒、未读取用户凭据、未调用固件发布/下载业务接口，未执行外部升级程序。

## 已完整读取的公开资料

1. [BleuIO_SUOTA_Updater 开源实现](https://github.com/smart-sensor-devices-ab/BleuIO_SUOTA_Updater/blob/master/BleuIO_SUOTA_Updater.py)（[原始文本](https://raw.githubusercontent.com/smart-sensor-devices-ab/BleuIO_SUOTA_Updater/master/BleuIO_SUOTA_Updater.py)）：MIT许可，可用于**协议族对照**。其[九个UUID常量](<BleuIO_SUOTA_Updater.source.txt#L104-L112>)（MEM_DEV/GPIO_MAP/MEM_INFO/PATCH_LEN/PATCH_DATA/SERV_STATUS、VERSION、PD_CHAR_SIZE、MTU）均与已记录的B01A FEF5特征标识相符。本机另有L2CAP_PSM标识，但该参考脚本没有定义它，不能以此脚本交叉确认这一项。此项目面向BleuIO产品，**不是B01A固件或可直接运行的B01A升级方案**；它的300KB上限、分区、bank等不可套用。仅将其[源码保存为非可执行文本](<BleuIO_SUOTA_Updater.source.txt>)作静态核对，没有执行升级程序。
2. [2018拆解第一页](https://news.mydrivers.com/1/593/593283.htm)明确产品标签是**LBFY01XK**；[第二页](https://news.mydrivers.com/1/593/593283_1.htm)说明DA14681、CS47L35、GD25Q80等。两页本轮均完整抓取；**不能作为用户B01A的主板、容量、引脚或镜像布局证据**。
3. [2018DP8586认证聚合索引](https://cmiitid.cn/2018-8586)：本轮全文抓取，显示B01A、北京金山安全软件有限公司、发证2018-12-03。它是第三方索引，不是本次取得的官方测试报告；未提供芯片、PCB照片或固件。
4. [Renesas DA14681产品页](https://www.renesas.com/en/products/da14681)：抓取工具仅返回标题，故没有依赖它的正文来断言本机功能。

## 只找到检索摘要、没有取得全文的资料

- [UM-B-056 DA1468x Software Developer’s Guide](https://www.renesas.com/en/document/mas/um-b-056-da1468x-software-developers-guide?r=1600761)：搜索摘要列SUOTA、分区和镜像header章节；web_fetch不支持PDF，本机下载得到HTTP403，已停止，没有绕过。未保存成PDF或提取正文。
- [UM-B-044 DA1468x Software Platform Reference](https://www.renesas.com/en/document/mas/um-b-044-da1468x-software-platform-reference?r=1600286)：搜索摘要列出Secure Boot、固件认证和防回滚，web_fetch不支持PDF；因前项下载被拒绝，未继续本机抓取。这只能提示平台可能存在安全启动配置，不能证明B01A开启或关闭、也不能作为实机镜像格式依据。

因此报告对签名、回滚和救砖均保留未知，不把搜索摘要当作已验证的B01A能力。需要后续取得合法公开全文或匹配的实际固件/硬件证据，再作精确判断。

## 定向检索范围与未命中说明

本轮检索了“小豹+B01A+固件/升级/刷机/拆机”、B01A+firmware、2018DP8586、B01A+DA14681、starot translator firmware、以及SUOTA特征完整UUID。**没有找到可验证的B01A开源固件、主板专用烧录引脚图、救砖教程或直接公开匹配镜像。**这不是不存在的证明。B01A查询有大量Toshiba硬盘固件和其它产品同名命中，全部排除，不下载/套用。
