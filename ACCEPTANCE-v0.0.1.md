# metrics-http v0.0.1 实机验收成果

**日期：2026-11-30（EST）｜版本：v0.0.1（Bash）｜状态：功能验收完成，代码冻结基线已确定**

## 1. 最终裁定

本版本在 Raspi4 的 Debian Trixie aarch64 Incus 容器 `rpi:nbd-server` 上完成本地核心功能、真实 systemd 生命周期、Collector 失败隔离及远程 Prometheus 抓取验收。正式部署的三个文件在实验前后 SHA-256 一致；本次冻结不修改其内容。

S01–S07 在已测试范围内通过，S04 的非法请求错误响应允许 TCP Reset；S05-B 仅实测单来源并发限制；S07 已证明 Prometheus 正常抓取并存储 `up` 样本，未提交 `metrics_http_demo` 独立查询及样本计数截图，不将其单独入库查询或五分钟无缺样本作为已验收事实。S08 的本地版本归档完成；远端发布状态以仓库 commit/tag 为准。首次 GitHub 写入曾返回 403，属于发布权限问题，不影响验收裁定。本裁定不等同于 NBD 业务 Collector 已验收或生产监控已启用。

## 2. 冻结的职责边界

```text
Prometheus → metrics.socket (Accept=yes)
           → metrics@.service (单连接实例)
           → metrics-http /absolute/collector [ARGS...]
           → Collector stdout + exit status
           → HTTP response → 实例退出
```

- systemd 负责 TCP 监听、按需激活、连接限额、资源及生命周期保护。
- metrics-http 只负责有限 HTTP 解析、本地固定 argv 调用、完整结果缓冲与交付。不解析指标语义、不聚合、不重试、不产生业务零值。
- Collector 独立负责读取事实和生成合法 UTF-8 Prometheus Text Format 0.0.4；stdin 为 `/dev/null`，stderr 进入 Journal，退出码 0 才可发布结果。空正文允许，但不意味着存在有效业务样本。
- 无专用常驻 HTTP 进程、timer、中间指标文件、跨请求缓存、Python 或其他额外语言环境；仅 Bash、GNU coreutils、systemd 和本地 Collector。NBD 不是硬依赖。

## 3. 冻结文件与默认参数

| 正式文件 | 安装路径 | 模式 |
|---|---|---|
| `usr/local/libexec/metrics-http` | `/usr/local/libexec/metrics-http` | 0755 |
| `etc/systemd/system/metrics.socket` | `/etc/systemd/system/metrics.socket` | 0644 |
| `etc/systemd/system/metrics@.service` | `/etc/systemd/system/metrics@.service` | 0644 |

文件部署时应使用 root:root 属主。原始实机部署曾显示 UID/GID 1000033:1000033，已提出修正命令，但未收到属主回读证据，正式部署前需核验。测试脚本和文档不属于运行依赖。

SHA-256（S01、S05-B-r2 实机核验与冻结包一致）：

```text
fdbe478bb52efa5b2a36e81c88a9277bb8a44bb0e5fb836cf19634992155aff3  usr/local/libexec/metrics-http
b048595a81ff902f98e890ef38100744df1a707d1602541f432a6b94c319e955  etc/systemd/system/metrics.socket
81febedc8f3f7f33c03d99de61daf47c3a2fa228fe562243ce16f49e8ec26b1a  etc/systemd/system/metrics@.service
```

| 参数 | 冻结默认值 |
|---|---|
| HTTP | GET /metrics，HTTP/1.0 或 1.1，单连接单请求 |
| 请求行 / 请求头总量 | 2048 B（不含 CRLF）/ 8192 B（含 CRLF） |
| 请求 / 采集 / 写出期限 | 2s / 4s / 1s，各段 timeout kill 宽限 0.2s |
| 最大正文 | 1 MiB |
| 总连接 / 单来源 | 8 / 4 |
| RuntimeMaxSec / TimeoutStopSec | 8s / 1s |
| TasksMax / MemoryMax | 16 / 64M，每实例 |
| KillMode | control-group |
| 通用监听默认 | 127.0.0.1:9014 |
| 默认 Collector | `/usr/bin/echo "metrics_http_demo 1"` |
| Prometheus 实验配置 | interval=15s, timeout=10s |

冻结的是实现与默认值，不是所有平台的性能保证；部署可按业务单独审核调整参数。HTTP 200 使用 `text/plain; version=0.0.4; charset=utf-8`，CRLF 头部、准确的字节 Content-Length、Connection: close。错误响应 400/404/405/503；405 带 Allow: GET。

## 4. 实机环境及验收证据

控制节点 Sandbox01 / Workspace01；被测节点 `rpi:nbd-server`（eth0 172.16.16.119，eth1 172.19.19.119）；Bash 5.2.37，systemd 257.13-1~deb13u1，aarch64。中央 Prometheus 位于 `ct:observability`，Podman 容器 `obs-prometheus`。远程客户端 curl 8.14.1。日志时间为 EST 或 Prometheus UTC，以下实验时刻使用 EST。

| 阶段 | 验收事实 | 裁定 |
|---|---|---|
| 离线 | 34 项 Bash 用例（含长度边界、NUL、末尾 LF、超时、阻塞写出）；冻结归档时重新运行 34/34 | PASS |
| S01 | 依赖存在、Bash 语法有效、三个文件指纹一致；PID 1 监听，空闲实例 0 | PASS |
| S02 | 首次真实 HTTP 200，20 字节正文 `metrics_http_demo 1\n` | PASS |
| S03 | 五次追加请求均 200；NAccepted 1→6，NConnections=0，六个实例自主退出 | PASS |
| S04 | 10/10 状态行符合预期；其中 E/G/H 三项 Reset；慢请求 2.128s 返回 400；最终 NAccepted=16、NConnections=0、NRefused=0 | 有边界通过 |
| S05-A | 8/8；动态数据两次不同；非零退出、部分输出、采集超时及超限均完整 503；原 Collector 恢复 | PASS |
| S05-B1 | 四个同来源连接完整 200，第五个被拒绝（rc=141，NRefused 增 1） | PASS |
| S05-B2 | 临时 2s 外层期限故障注入；Result=timeout，SIGTERM 无效的 sleep 被 SIGKILL，cgroup 删除，MainPID=0 | PASS |
| S05-B3 | r2 恢复 echo、原始指纹一致；随后专项审核并清除历史 failed 实例 28 | PASS |
| S06 | Sandbox01 curl 访问 172.16.16.119:9014，完整 200 | PASS |
| S07 | 中央 Prometheus 通过 172.19.19.119:9014 抓取 UP 1/1；一次 scrape 399ms；5m 窗口已有 up 样本最小值为 1；最终无 failed 单元 | PASS（抓取与 up 样本） |
| S08 | 冻结包、指纹、验收定稿；按系统目录树归档 | 本地完成；远端以 commit/tag 为准 |

### 4.1 性能及失败隔离

S02/S03 六次 `Starting` 至 `Deactivated successfully` 生命周期约 128–150ms，平均约 142ms；不是 CPU 时间、网络 RTT 或正式 NBD Collector 耗时。S05-A 两次动态正文分别为 `1796025250.191078` 和 `1796025251.376291`（epoch 秒），证明该实验每次重新采集。四类失败的正文均为 `Service Unavailable\n`（20 B），严格检查 TCP 返回码、字节长度及正文；未泄漏部分指标。

休眠 20s 的实验 Collector 在 4.191s 内返回 503。1 MiB+1 B 的输出超限测试耗时 2.351s，Journal 记录累计 CPU 3.315s、峰值内存 5M（约 5 MiB）。两者均正常回收服务实例。上述值仅是本次样本。

### 4.2 外层保护、验收工具缺陷与退役

B2 使用 `/run/systemd/system/metrics@.service.d/` 临时 override（RuntimeMaxSec=2s），不改变正式 8s 参数。第一次脚本使用 `test -s cgroup.procs` 误判虚拟文件，导致脚本提前退出；r2 改为实际读取 PID 列表。此前还有一次历史实例 28 的预期 timeout。Journal 分别证明实例 28、33、35 的故意忽略 SIGTERM 子进程 PID 27936、29091、30169 被 SIGKILL。

r2 的 B3 最初未断言 failed 实例列表为空；最终通过专项审核补足：实例 28 MainPID=0、ControlPID=0、ControlGroup 为空，临时目录与实验 drop-in 无残留，进程检索无输出，`system-metrics.slice` 无子实例、cgroup.procs 为空。针对实例 28 执行 reset-failed 后，列表为 0 loaded units。原始 Journal 保留，不做全局 reset-failed，不清理其他业务状态。

### 4.3 网络与中央 Prometheus 接入

初始 loopback 用于本地验收，S06 使用 eth0 地址。S07 中曾有 scrape_config_files YAML 顶层列表错误（必须使用 `scrape_configs:`），promtool 拦截，未执行 HUP。另一次目标 172.19.19.119:9014 返回 connection refused，符合此前只绑定 eth0 的配置；用户明确 eth0 缺回程路由、eth1 为 19 网段。后续按双网 IPv4 监听方案调整后，19 网段目标 UP；未提供最终 `ss` / drop-in 回读，因此不把具体最终绑定地址当作独立实测事实。未要求修改 NBD 或静态路由。

实验 job 的有效配置结构：

```yaml
scrape_configs:
  - job_name: "metrics-http-test"
    scrape_interval: 15s
    scrape_timeout: 10s
    metrics_path: /metrics
    scheme: http
    static_configs:
      - targets: ["172.19.19.119:9014"]
```

Prometheus `scrape_config_files` 加载此文件需校验后 reload；不是 file_sd 自动发现。最后截图 `min_over_time(up{job="metrics-http-test"}[5m]) = 1`，说明窗口内所有**已有** up 样本均为 1，不证明恰有 20 个样本或没有漏采。最后用户回读：`NConnections=0, NAccepted=29, NRefused=0, ActiveState=active, SubState=listening`，无 failed 实例。监听重启前后的累计计数不能直接相加（早期实验记录 37/2）。实际业务样本 `metrics_http_demo` 独立查询及 `count_over_time` 未提交，列为可选补证，不阻塞本次通用交付冻结。

## 5. 已知适用边界（必须随版本保留）

1. **非法请求 TCP Reset**：解析器可提前拒绝，关闭时可能仍有未读字节；错误响应尽力交付，不能保证完整 400。S04 的三次 Reset 与该机制吻合，未抓包确认因果。原验收脚本末尾 exec 掩盖 cat 返回码，因此仅证明状态行符合预期，不认定完整响应。合法 GET 未观察到此问题。不为非法请求增加无界 drain。
2. **Bash 大正文 CPU 开销**：接近 1 MiB 时 CPU 开销明显，已实测超限拒绝；上限是保护边界，不是推荐日常正文大小或吞吐保证。适用短时、小体积专项 Collector；不替代大型 Exporter。完整 1 MiB 成功正文只离线验证，未实机专项压测。
3. **多来源总并发**：MaxConnections=8 已配置，但仅实测单来源 MaxConnectionsPerSource=4；不同来源共同达到 8 的边界未测，不将配置存在写成已实测。TasksMax/MemoryMax 的极限触发、全部网络异常和重启自启未专项验收。
4. **Incus 安全覆盖**：`/run/systemd/system/service.d/zzz-lxc-service.conf` 中有 `NoNewPrivileges=no` 等覆盖。真实 DynamicUser 配置下请求已成功，但最终有效安全属性未逐项读回；不能保证所有沙箱属性按原文生效。正式 Collector 的最小权限另行审核，不修改容器全局 drop-in 或放开 NBD 私有状态。默认非特权、无 TLS/认证，仅可信受控网络；按需绑定地址或防火墙限制来源。
5. **协议及进程边界**：仅 GET /metrics，不支持请求体、keep-alive、pipeline、压缩、TLS、认证及其他路由。检查 NUL、长度、非空正文末尾 LF，不验证完整 UTF-8、Prometheus 指标语法或完整 RFC Host/URI 语义；Collector 自行保证。空正文允许；失败不会伪造指标。已开始发送的响应若写出超时可能截断；外层强制终止可能无 HTTP 正文（B2 transport rc=0 但空正文），不属于成功 scrape。不可中断内核 I/O 不保证硬实时终止。
6. **环境及日志**：正式实机仅覆盖 Debian Trixie/aarch64/systemd 257；其他平台需自行核验。频繁 socket activation 会产生 systemd Journal 记录，长期日志量未专项测量，不等同于零运行开销。

## 6. 冻结与发布原则

三份正式文件按 SHA-256 冻结，测试工具修订、README 状态更新、验收文档不改变产品二进制指纹。保留通用默认 loopback；实际监听地址、Collector 绑定和权限为业务部署层配置，不将环境特定 drop-in 或 Prometheus 实验配置固化进通用服务单元。

GitHub 仓库：`https://github.com/SiliCAT/metrics-http`。首次发布尝试因 integration 权限不足返回 HTTP 403；此为历史记录。后续按系统目录树重新组织正式文件，SHA256SUMS 及离线测试路径同步调整，三份产品文件内容不变。远端发布以实际 commit 及 v0.0.1 tag 回读为准。

## 7. 后续部署边界

当前为演示 Collector + 实验 job，最后一次 socket enabled 状态未回读（最初为 disabled）；本轮不主动 enable 或停止服务。下一工程 `nbd-metrics` 独立开发，以只读方式获取 NBD 实时事实；不接触产品锁、不探测 NBD 数据端口、不改变产品状态。历史退出质量仍由独立日志链路承担。业务采集器及权限、指标准确性完成验收后，再切换正式 job、退役实验 job 并按部署需要 enable socket。

## 8. 原始证据索引

- S01–S03：用户提供 `粘贴的文本 (1)(20261130-074655).txt`，实机 Journal 02:41–02:46。
- S04：`粘贴的文本 (1)(20261130-075007).txt`，02:49。
- S05-A：`粘贴的文本 (1)(20261130-075442).txt`，02:54。
- S05-B：会话中 S05-B 与 r2 控制台输出，02:58、03:01、03:04；随后残留审核输出。
- S06：会话中 Sandbox01 curl 完整响应。
- S07：`粘贴的文本 (1)(20261130-084452).txt`（配置失败与现有配置）；用户截图 `image(20261130-084827).png`（DOWN）、`image(20261130-085322).png`（UP）、`image(20261130-085931).png`（5m min=1）及最终 socket 回读。
- 设计依据：《极简通用 HTTP 指标发布器（metrics-http）》概念性框架设计草案 v0.0.1，2026-11-27；Bash 候选工程原始 README 与源代码。

以上为证据索引，原始日志和截图仍保存在会话中；冻结工程不附带原始控制台日志或截图。验收裁定基于已收到的实测证据，未执行额外远程命令或替用户修改现场部署。
