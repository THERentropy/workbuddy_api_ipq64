# workbuddy-ipq64

> 上游：**[yreidev/workbuddy2api-panel](https://github.com/yreidev/workbuddy2api-panel)**（`main` 分支，原 `Sliverkiss/workbuddy2api` 的面板分支，经 `linguo2625469` 一系演进而来）。
> 内嵌 `/panel/` 管理面板（React，构建产物 `go:embed`）与任务中心接口，本插件对接的是这一版。

## 能做什么

| 能力 | 说明 |
| --- | --- |
| 服务生命周期 | 页面一键启停 / 重启、开机自启、5 分钟看门狗自动拉起 |
| 端口收敛 | 上游网关固定只监听 `127.0.0.1:7863`，对外只暴露自研代理端口（默认 `17863`） |
| 网页内加号 | 生成 OAuth 授权链接 → 浏览器登录 → 轮询落盘 `auths/workbuddy-<uid>.json` |
| 账号池状态 | 健康 / 限流冷却 / 积分冷却 / 降权 / 熔断 / 禁用、冷却剩余、成功率、积分与总额度、模型级限额台账、凭证有效期 |
| 成长任务 | 「成长任务」页扫描全账号待办（成长 17 项 + 小程序口径的开学季），一键排队执行，实时看队列进度 |
| 成长任务自动排程 | 上游 1.16 起自带成长排程，但配置在它自己的 livecfg 里；插件用 dbus + cron 接管调度，并在渲染配置时把上游那份关掉，避免一天扫两遍队列。每自然日只跑一次，默认关 |
| 刷新余额 | 走上游面板全量查余额（余额恢复的冷却账号自动解冻） |
| 上游面板入口 | 状态页一键打开上游内嵌 `/panel/`（用任一把分发密钥登录），配置/日志/模型路由/代理池一应俱全 |
| 多密钥分发 | 每把密钥独立有效期、最大 IP 数、IP 白名单、模型白名单、Token 配额；库中仅存 SHA-256，明文只展示一次 |
| 调用审计 | 记录密钥、来源 IP、模型、状态码、首字延迟、耗时、Token、实际扣费（上游 `usage.credit`），JSONL 按天滚动 |
| 可视化设置 | 定时任务（含夜猫子 / 余额后台刷新 / 成长任务自动完成）、并发与熔断降权、软限流冷却、上游三段超时、出站指纹、会话粘性、数据目录迁移等 |
| 固件皮肤 | 自动适配 asuswrt / rog / tuf / ts 皮肤（主色变量统一，按钮/描边/高亮一起跟随） |

## 架构

```
下游客户端 ──► wb2api-ctl serve :17863  ──► wb2api（上游） 127.0.0.1:7863 ──► CodeBuddy
               多密钥鉴权·限流·审计            账号池·协议转换·内嵌 /panel/
                      │
                      └─► <数据目录>/audit/audit-YYYYMMDD.jsonl
                          <数据目录>/keys.json（SHA-256）

软件中心页面 Module_workbuddy.asp ──► POST /_api/ ──► workbuddy_*.sh ──► wb2api-ctl 子命令
                                  └──► GET /_temp/workbuddy_*.json（脚本输出）
                                          ├─ workbuddy_task.sh ──► wb2api-ctl panel /panel/api/*
                                  └─ workbuddy_schedule.sh（cron 到点）──► workbuddy_task.sh now
```

上游内嵌面板的两条通道：

- `GET /panel`、`GET /panel/*`（不含 `/panel/api`）：纯静态资源（`index.html`、`assets/` 下带哈希的
  JS/CSS、`theme-init.js`、favicon，都不含密钥），代理层匿名放行，浏览器才能打开。前端是 React
  产物，路径随构建变，所以放行规则是「`/panel/` 前缀的 GET，排除 `/panel/api`」，不要写死文件名；
- `GET/POST /panel/api/*`：仍走本插件的分发密钥鉴权，转发时把 `Authorization` 换成上游 `api_key`，
  所以面板里填**任一把 `sk-…` 分发密钥**即可管理。

- **为什么要有 `wb2api-ctl`**：上游只有一个管理员 `api_key`（面板里那套密钥是它自己的
  `data/api_keys.json`，和本插件的分发密钥互不相通，也不带 IP 白名单/审计），多密钥 / 配额 / 审计
  无法靠配置实现；同时路由器上既没有 `python3` 也没有 `jq`，用 busybox `sed/awk` 解析 JSON 极易出错。
  所以用一个 Go 静态二进制同时承担「反向代理鉴权网关 + 所有 JSON 处理」。
- **流式不破坏**：代理层使用 `FlushInterval: -1` 立即 flush，SSE 原样透传；用量数据靠 64KB 环形缓冲从响应尾部抓取，不缓存整条流。

## 目录结构

```
.
├── guard/                         自研 Go 模块（纯标准库，零第三方依赖）
│   ├── main.go                    子命令分发
│   ├── common.go                  环境变量、原子写、JSON 弱类型取值
│   ├── config.go                  渲染/合并上游 config.json（保留未知字段）
│   ├── login.go                   OAuth 登录编排 + 账号列表/删除/签到
│   ├── status.go                  查询上游 /healthz、/status、/v1/models
│   ├── keys.go                    多密钥库 + 全局 IP 策略
│   ├── ipfilter.go                CIDR 解析与匹配
│   ├── audit.go                   审计写入 / tail / 聚合统计 / 清理
│   ├── proxy.go                   反向代理：鉴权 → 限流 → 转发 → 审计（/panel/ 静态资源匿名放行）
│   ├── panel.go                   透传上游内嵌面板 /panel/api/*（成长任务扫描 / 队列 / 余额刷新）
│   └── migrate.go                 数据目录迁移
├── workbuddy/                     插件包源（build_ipq64.sh 会渲染成安装包）
│   ├── .valid                     平台标识，内容为 ipq64
│   ├── install.sh / uninstall.sh  安装与卸载
│   ├── version                    插件版本
│   ├── res/icon-workbuddy.png     软件中心图标
│   ├── webs/Module_workbuddy.asp  管理页面
│   ├── bin_64/                    CI 产物落点（wb2api、wb2api-login、wb2api-signin、wb2api-ctl）
│   └── scripts-ipq64/             平台脚本（构建时复制为 scripts/）
│       ├── workbuddy_task.sh      成长任务：scan / run / queue / now
│       └── workbuddy_schedule.sh  成长任务自动排程：sync / show / run / now（cron）
├── .github/workflows/build-ipq64.yml  交叉编译 + 打包 + Release
├── build_ipq64.sh                 打包脚本（对齐 rogsoft 约定）
├── check.sh                       本地自检
├── config.json.js                 软件中心插件元数据（打包时生成）
└── version                        版本号 + 安装包 md5
```

## 编译与打包

推荐复刻后直接用 GitHub Actions：推送或打 tag 后，workflow 会

1. 检出上游 `yreidev/workbuddy2api-panel`（默认 `main`，可手动指定 ref）；
2. 先构建面板前端（`web/` → `internal/panel/dist`），否则二进制里的面板只有「前端还没有构建」提示页；
3. `GOOS=linux GOARCH=arm64 CGO_ENABLED=0` 静态编译 `cmd/server`、`cmd/login`、`cmd/signin`，
   并断言二进制里带了 `/panel/assets/`；
4. 编译 `guard/` 为 `wb2api-ctl`；
5. 把二进制 UPX 压缩（或 gzip 成 `.gz`）；
6. 执行 `build_ipq64.sh` 产出 `workbuddy.tar.gz`、`version`、`config.json.js`，打 tag 时自动发布 Release。

> 上游演进：`Sliverkiss/workbuddy2api`（已删库）→ `linguo2625469/workbuddy2api-panel`
> （2026-10-21 停更）→ 现用 `yreidev/workbuddy2api-panel`（`main`，AGPL-3.0-only）。
> 这一版相对上一版的主要变化：面板前端换成 React（必须先 `npm build`）、Go 版本到 **1.26**
> （`go.mod` 带 `replace ... => ./third_party/req`，必须整仓检出）、新增密钥库/代理池/模型路由/
> 自更新/多类日志留存；`server.max_body_mb` 被移除、`run_queue` 去掉了 `school` 参数
> （开学季并入成长任务列表）、`schedule` 新增了成长任务排程（插件侧已关掉，见上）。

本地打包（需 `go` 1.26、`node` 22+ 与 `sh`）：

```sh
# 1. 构建面板前端（产物进 internal/panel/dist，go:embed 打包时读取）
git clone https://github.com/yreidev/workbuddy2api-panel.git /tmp/wb2api && cd /tmp/wb2api
cd web && npm ci --no-audit --no-fund && npx vite build && cd ..

# 2. 编译上游
export GOOS=linux GOARCH=arm64 CGO_ENABLED=0
go build -trimpath -ldflags="-s -w" -o <仓库>/workbuddy/bin_64/wb2api        ./cmd/server
go build -trimpath -ldflags="-s -w" -o <仓库>/workbuddy/bin_64/wb2api-login  ./cmd/login
go build -trimpath -ldflags="-s -w" -o <仓库>/workbuddy/bin_64/wb2api-signin ./cmd/signin

# 3. 编译自研控制二进制
cd <仓库>/guard && go build -trimpath -ldflags="-s -w" -o ../workbuddy/bin_64/wb2api-ctl .

# 4. 压缩（默认 UPX，见下一节；保守方案可改 gzip）
upx --best --lzma <仓库>/workbuddy/bin_64/*

# 5. 打包
cd <仓库> && sh build_ipq64.sh

# 6. 自检
sh check.sh
```

## 体积

jffs 分区通常只有几十 MB，软件中心的安装空间要求是「解压后大小 + 安装包大小」。

### 方案：UPX 4.2.4（默认），gzip 作为回退

aarch64 静态二进制用 UPX 加壳有已知风险（[upx/upx#758](https://github.com/upx/upx/issues/758) 报告 4.2.2 会 SIGILL），所以**版本必须钉死在 4.2.4**，且升级前要在真机复测。

4.2.4 已在目标机型实测通过（TUF_6500 / ARMv8 rev4 / aarch64 / kernel 5.4.277）：

| 测试项 | 结果 |
| --- | --- |
| `version` / `key list` / `status` | 输出与未压缩版一致 |
| 连续执行 30 次（退出路径） | 0 次异常退出 |
| `serve` 长驻 + HTTP + 信号退出 | 正常服务、干净退出 |
| UPX(ctl) + UPX(login) 走真实 TLS | 成功取到 OAuth 授权链接 |

| 二进制 | 原始 | UPX 后 | gzip 后 |
| --- | --- | --- | --- |
| wb2api（旧上游网关） | 6.81 MB | 1.89 MB | 2.76 MB |
| wb2api-login | 4.69 MB | 1.40 MB | 2.01 MB |
| wb2api-signin | 4.81 MB | 1.46 MB | 2.09 MB |
| wb2api-ctl | 5.38 MB | 1.59 MB | 2.29 MB |
| **合计** | **21.7 MB** | **6.3 MB** | **9.2 MB** |

> ⚠️ 上表是 `Sliverkiss` 时代的实测值，**只作对比，不代表当前体积**。`yreidev` 版把面板前端换成
> React 产物并用 `go:embed` 打包，又引入了 gin / utls / quic / redis / CLIProxyAPI 等依赖，
> `wb2api` 会明显变大（上游官方 linux-arm64 发行包 gzip 后就有 **9.3 MB**）。
> **实际大小以 CI 打印的 `du -sh workbuddy/bin_64` 为准**，装之前先看 `df -h /koolshare`。
> UPX 4.2.4 在大二进制上的行为尚未在本机型复测过，`pack=gzip` 回退包也一并保留。

安装需求（jffs 常驻 + 安装包）：旧上游是 UPX 6.3 MB / 安装需求 12.7 MB；新版预计 jffs 常驻
**10 MB 量级**、安装需求 **20 MB 以上**（解压后 + 安装包），jffs 紧张时不要装。

**脚本同时兼容两种包型**：`wb_prep` 先找 `bin/<name>.gz`（gzip 包）解压到 `/tmp/wb-bin`，找不到就直接用 `bin/<name>`（UPX 包）。要出 gzip 包，在 Actions 手动触发时把 `pack` 填 `gzip`。

其余节流措施：

- 只打包 4 个二进制，未使用的 `cmd/credit`（积分日报）、`cmd/trial`（global 加油包）不打包；
- 审计日志默认 3 天、单文件 2 MB（jffs 最多约 6 MB）；
- 上游四类日志留存（请求记录 / 任务 / 系统 / 积分）默认合计上限可达 190 MB，`cfg render` 已逐类
  压到 2 MB、数天（见 `guard/config.go`），别在面板里放大；
- 服务日志固定写 `/tmp`（内存盘），不占 jffs。


## 安装

- **方式一**：软件中心 → 离线安装 → 选择 `workbuddy.tar.gz`。
- **方式二**：上传到路由器 `/tmp` 后手动安装：

```sh
cd /tmp && tar -zxf workbuddy.tar.gz && chmod +x workbuddy/install.sh && sh workbuddy/install.sh
```

安装脚本会校验平台：必须是存在 `/koolshare`、内核 ≥ 4.1 且 `uname -m` 为 `aarch64/arm64/armv8l` 的机器。

## 卸载

软件中心有一条硬性规则（`ks_app_remove.sh`）：

```sh
ENABLED=$(dbus get <module>_enable)
if [ "${ENABLED}" == "1" ]; then
	echo "插件已经开启！你必须先将其关闭后才能进行卸载操作！"
	quit_ks_uninstall          # 直接退出，连插件的卸载脚本都不会被调用
fi
```

所以**插件处于开启状态时，软件中心根本不会调用本插件的 `uninstall.sh`**。

正确步骤：

1. 插件页面右上角的开关**拨到关闭**——拨动即生效（会立即写 dbus 并停止服务），不需要再点「保存并应用」
2. 回软件中心执行卸载

卸载行为：停服务、清 iptables 规则与 watchdog、删除全部文件（`/koolshare/bin/wb2api*`、`/koolshare/scripts/workbuddy_*`、`/tmp/wb-bin`、页面与图标），并清理 `workbuddy_*` 与 `softcenter_module_workbuddy_*` 的 dbus 键。

**数据目录默认保留**（凭证 / 密钥 / 审计日志）。要一并删除：

```sh
sh /koolshare/scripts/uninstall_workbuddy.sh --purge   # 需在卸载前执行
# 或卸载后手动
rm -rf /koolshare/etc/workbuddy
```

## 使用

1. 软件中心打开「WorkBuddy 网关」，打开右上角开关，点「启动」。
2. 「账号池」→「添加账号」→ 获取授权链接 → 浏览器登录 →「我已完成登录」。
3. 「密钥管理」→「新建密钥」，拿到明文（`sk-...`）后妥善保存，关闭后不可再查看。
4. 下游客户端配置：

```bash
OPENAI_BASE_URL=http://<路由器IP>:17863/v1
OPENAI_API_KEY=sk-xxxxxxxx   # 插件分发的密钥，不是上游 api_key
```

5. 「统计与日志」查看调用量、成功率、首字延迟、消耗积分与逐条审计。
6. 「成长任务」→「扫描待办」看各账号还没做完的成长/开学季任务 → 选并发 →「一键完成待办」，
   页面会显示队列进度（账号内串行、账号间并行）。任务是幂等的，重复点不会重复扣资源。
   「立即自动跑一次」等价于自动排程到点触发的那一次（带每自然日判重）。
7. 需要更细的面板操作（模型档位、在线改配置、分频道日志）时，在「状态总览 → 上游内嵌面板」
   打开 `http://<路由器IP>:17863/panel/`，登录时填任一把 `sk-…` 分发密钥。

### 数据存放

默认 `/koolshare/etc/workbuddy`（jffs，重启保留）。上游的 `state.json` 落盘较频繁，插了 U 盘建议在「设置 → 数据存放」把目录改到 `/tmp/mnt/<盘符>/workbuddy` 并点「迁移到该目录」，减少闪存写入。

服务运行日志固定写 `/tmp/workbuddy.log`（内存盘，超过 512KB 自动截断），不占用闪存。

### 存放内容

```
<数据目录>/
├── config.json     上游网关配置（由插件渲染，0600）
├── keys.json       本插件的分发密钥库（仅 SHA-256，0600）
├── guard.json      全局 IP 策略
├── auths/          账号凭证 workbuddy-<uid>.json（0600）
├── data/state.json 上游账号池状态
├── data/model.json 模型上下文/输出上限缓存（上游按需拉取后原子写回）
├── data/api_keys.json  上游面板自己的密钥库（与分发密钥互不相通）
├── data/proxies.json   上游面板的代理池（按号代理，可选）
├── request-logs/   上游请求记录（留存已被插件压到 3 天 / 2 MB）
├── runtime-logs/   上游任务与系统日志（7 天 / 各 2 MB）
├── credit-logs/    上游积分获取流水（30 天 / 2 MB）
└── audit/          本插件的调用审计 audit-YYYYMMDD.jsonl
```

卸载默认保留数据目录；需要彻底清理请 `sh /koolshare/scripts/uninstall_workbuddy.sh --purge`（脚本卸载后已删除，可在卸载前执行）。

## 二进制说明

| 文件 | 来源 | 作用 |
| --- | --- | --- |
| `wb2api` | 上游 `cmd/server` | 账号池 + OpenAI 协议转换 + 内嵌 `/panel/` 面板，只监听 127.0.0.1 |
| `wb2api-login` | 上游 `cmd/login` | OAuth 设备授权的 `url` / `poll` 子命令 |
| `wb2api-signin` | 上游 `cmd/signin` | 批量手动签到（`signin [-proxies data/proxies.json] <凭证目录>`） |
| `wb2api-ctl` | 本仓库 `guard/` | 代理鉴权网关 + 配置渲染 + 登录编排 + 密钥 + 审计 |

> 上游还有 `cmd/credit`（积分日报）、`cmd/trial`（global 加油包），插件页面未使用，为省空间不打包。

## 许可

- 本插件自身代码：**MIT**，见 `LICENSE`。
- 打包进安装包的上游二进制（`wb2api` / `wb2api-login` / `wb2api-signin`）来自
  [yreidev/workbuddy2api-panel](https://github.com/yreidev/workbuddy2api-panel)，
  自 v1.4.0 起为 **AGPL-3.0-only**。许可证全文与署名随包分发在
  `workbuddy/LICENSE.workbuddy2api-panel`、`workbuddy/NOTICE.workbuddy2api-panel`；
  Release 说明里同时给出该次构建对应的上游 commit，可据此取得完整源码。
- 插件与上游是两个进程、仅通过 HTTP 通信，插件不含上游源码的任何修改。

## 合规与免责

- 本插件是**非官方**网关，使用 CodeBuddy 账号作为上游，**仅限本人授权账号、本机 / 私有环境使用**；请勿共享、转售或用于违反上游平台服务条款的用途。
- 凭证以明文保存在 `auths/`（权限 0600），请妥善保管，不要把端口与密钥暴露到公网。
- 上游已明确反对把该项目用于批量注册、售卖额度或卡密分发；本插件只做单机自用包装，不做任何账号池出租、代充或分发业务。
- 项目仅供个人学习研究使用，作者不对账号风险、使用结果承担任何责任。
