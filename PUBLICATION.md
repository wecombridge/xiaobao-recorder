# 公开源码发布门禁

这是离线 Python 标准库工具，不联网、不安装依赖、不运行 SwiftPM，也不修改 Git 历史、初始化仓库、提交或配置远端。运行环境需要 Python 3.10+、Git 和支持 `O_NOFOLLOW` / directory-fd 的 POSIX 系统。

## 使用

从仓库内运行：

```sh
python3 tools/privacy_gate.py                 # 默认 --index
python3 tools/privacy_gate.py --index
python3 tools/privacy_gate.py --working-tree
python3 tools/privacy_gate.py --history
python3 tools/privacy_gate.py --working-tree --private-profile /absolute/external/profile
python3 tools/privacy_gate.py --working-tree --export /absolute/new/public-source
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tools -p test_privacy_gate.py -v
```

三种扫描模式互斥：

- `--index` 扫描完整 index 中的实际 Git blob，不是工作树文件，也不仅是本次差异；冲突 index 拒绝通过。
- `--working-tree` 只使用 Git 精确列出的 tracked + untracked、`--exclude-standard` 候选；不递归遍历任意目录。已 tracked（包括强制加入）的 ignored 文件仍然检查。缺失、不安全或符号链接候选拒绝通过。
- `--history` 检查所有 refs 可达的提交文件 blob、commit message，以及 Author/Committer 元数据；annotated tag 的 tagger 身份和 message 同样检查，身份沿用 noreply / 通用占位规则。不扫描仅在 reflog/unreachable object 中的旧对象（含已删除 tag）；直接由 tag 引用的 blob 也检查；直接或 annotated tag 引用的 tree 按该 tree 根路径递归检查文件名、内容及 symlink，不把普通子树误当成独立根而破坏精确 fixture / 版权路径语境。message / 身份检测只打印类别和短 Git object ID，不打印姓名、邮箱、tag 名或消息内容。Git replace objects 被禁用。

退出码：`0` 通过，`1` 检测到问题，`2` 参数/读取/安全校验失败。错误不输出匹配内容、敏感行、异常 repr、私有 profile 路径或值；公开安全文件可显示相对文件名和行号。导出模式连源文件名也不输出。

## 外部私有 profile

可选 `--private-profile` 复用现有构建 profile 安全 loader：外部绝对路径、无任意层级符号链接、本人所有、单硬链接的普通文件、权限 `0600`、至多 16 KiB，并验证 schema。不能指向源码仓库内。

设备 UUID、bundle identifier、可选 signing identity 与由 bundle 派生的 `.cloud` service 只在内存中作为精确 denylist；不存储值或额外 hash，不打印路径或值。UUID 和 signing fingerprint 的大小写表示也检查。所有其他协议/合成测试 UUID 不因 UUID 外形被笼统拒绝；不提供 profile 时，未知真实设备 UUID 可能无法识别。

## 安全导出

`--export` 仅能与 `--working-tree` 一起使用。先对全部精确候选的字节快照扫描，全部通过后才写出同一批字节，不重新读取源文件；保留 executable bit，不导出 `.git`、被忽略且未 tracked 的文件或外部 profile。

目标必须是仓库外绝对目录；父目录须已存在，任何路径层级的符号链接都拒绝。目标可不存在（创建为 `0700`），或为本人所有的既有空 `0700` 目录；非空、宽权限、覆盖文件均拒绝。目标子目录使用 `0700`，普通文件使用 `0644` / `0755`。请使用没有其他进程并发修改的私有目标。写入失败可能留下部分导出，必须丢弃该目录，重新选择全新目标；工具不执行自动删除。

导出之后由负责人在隔离的私有验证目录验收，再自行初始化干净历史。工具本身不执行 `git init` / commit / remote / push，更没有强推功能。

## 本地自动门禁与 CI

仓库提供提交前检查 index、推送前检查所有可达历史的两个钩子。先核对当前仓库是否已有自定义 hooks，不要覆盖其他人的钩子配置；确认后仅对此仓库启用：

```sh
git config --local core.hooksPath .githooks
# 可选：本机实际标识逐值检查；只记录外部路径，不将配置值写入源码。
git config --local xiaobao.privateProfile /absolute/external/profile
```

公版克隆不应携带该本机 Git 配置。旧历史尚未清除时 pre-push 拒绝是预期保护，不能用“只改新文件”绕过；真正替换远端要在用户确认后从已验收的干净历史操作。钩子可绕过，因此还提供只读、无业务密钥的 CI 检查；CI 不能替代推送前本机的私有标识逐值验证。

私有构建可使用 `--offline-configuration-check` 验证设备配置能被安全读取，且纯 reducer 只在已配置时允许显式请求蓝牙。它在应用模型创建前退出，不连接硬件、不读取云凭据、不打印设备或身份原值；这不是实际录音或云调用验证。

## 检测范围和边界

检测高置信 PAT、长 `sk-` token、AWS/OSS access key、私钥块、个人用户目录、非示例 MAC、个人邮箱和敏感实际文件名。敏感文件名包括 auth、环境/本地配置（含 `localconfig.js`、`*.private.json`）、设备 profile、签名标识、录音（含 `.siren` / `.pcm16le` / `.raw`）和转写/纪要实际产物（`transcript.txt` / `transcript.json` / `summary.md` / `minutes.md`）。私钥/钥匙串容器 `.p12` / `.pfx` / `.keychain` / `.keychain-db` / `.pem` / `.key` 同样拒绝。`research/private`、`research/evidence` 下及任意 `.build` / `dist` 目录内的候选均拒绝，包括强制 tracked 的 ignored 文件；这不是对源码中提到这些名称进行禁词匹配，公开的私有 profile loader helper 名称也不受影响。公开 codec 数据仅有精确路径 whitelist，不能按整个 fixture 目录放行。

第三方版权邮箱只在精确列出的上游/派生源文件、前 30 行页首块注释内且行首标明 Copyright 的行豁免；指定 libg7221 源文件另外允许精确 `Adapted by … <…> from the reference` 署名格式。文件其他位置仍扫描。已知 AppIcon iconset 的标准尺寸 Retina PNG（`@2x` 后缀）文件名仅豁免文件名邮箱匹配，图片字节中的 token、私钥或邮箱仍检查。MAC 同时检查冒号/连字符形式，混合分隔符不视作有效 MAC。示例域、明显测试地址、noreply、全零及明确公开示例 MAC 和示例用户路径允许。GitHub 组织账号名不是凭证。Git metadata 仅允许 noreply 或通用占位姓名与示例邮箱的组合。

这是附加门禁，不是绝对无隐私/密钥保证：编码、拆分、加密、二进制内容、未知凭证形态和未提供的私有标识可能漏检。工具仍检查二进制字节中的已知模式；人工审核、最小发布集合和凭证轮换不可省略。扫描进程内会暂存候选字节，超大仓库可能需要较多内存。Git 自身必须可信，partial clone 的缺失对象不应依赖联网补齐；请在离线、完整的本地仓库运行。

## 历史发布责任

`.gitignore` 只影响候选发现，不清除 index 或历史中的秘密。原本已有两次提交含旧 PII，预期原仓库的 `--history` 会失败；这不意味着当前已脱敏工作树开发失败。工作树通过不能替代 index 和历史验收。

CI 可以追加执行门禁；本地 hook 可被绕过，不能成为唯一保障。真正远端历史改写、删除远端旧对象或强推必须由负责人等待用户另行明确确认后处理，本工具不提供这类操作。

测试只创建临时合成 Git 仓库和虚构 profile，不读取真实认证文件、云配置、私钥、钥匙串或录音。覆盖率可用已有 coverage 工具测量；无需安装依赖，也可用标准库 `trace.Trace` 在内存统计行覆盖，不必生成覆盖文件。
