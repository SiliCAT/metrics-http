# metrics-http

**v0.0.1 Bash 冻结基线** · 2026-11-30 实机功能验收完成。Git 发布状态以仓库提交及版本标签为准。详见 [实机验收成果](ACCEPTANCE-v0.0.1.md)。

面向精简 systemd Linux 环境，将任意本地 Collector 的 Prometheus 文本 stdout 转换为 HTTP `/metrics`。systemd 持有监听 socket，按 TCP 连接激活实例；Collector 负责生成事实和指标；metrics-http 只负责传输。不引入常驻 HTTP 进程、timer、中间指标文件、数据库、跨请求缓存或 NBD 依赖。

## 1. 文件及依赖

- `usr/local/libexec/metrics-http`：Bash 请求处理器，安装到 `/usr/local/libexec/metrics-http`。
- `etc/systemd/system/metrics.socket`、`etc/systemd/system/metrics@.service`：systemd 单元，安装到 `/etc/systemd/system/`。
- `test_metrics_http.sh`：独立离线测试，**不安装到生产**。

运行依赖：`/bin/bash`、GNU coreutils 的 `timeout`、`head`、`cat`、`echo`（默认演示 Collector），以及 systemd。无 Python、pip、Perl、Go、编译器、socat 或 netcat 依赖。Bash 5.2 / GNU coreutils / systemd 257 环境已离线验证；其它版本尚未逐一验收。测试另使用 grep、cmp 等基本命令；远程 HTTP 测试使用 curl（客户端工具，不是发布器依赖）。

## 2. 最小安装（测试阶段）

先确认目标路径没有其它项目占用；若已装有旧版，先停止其 socket，等待旧处理实例结束，再替换文件。默认仅监听 loopback，不自动 enable，不修改其他业务。

```bash
sudo install -D -m 0755 usr/local/libexec/metrics-http /usr/local/libexec/metrics-http
sudo install -m 0644 etc/systemd/system/metrics.socket etc/systemd/system/metrics@.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl start metrics.socket
systemctl status metrics.socket
curl -i --max-time 10 http://127.0.0.1:9014/metrics
```

预期响应（HTTP 头为 CRLF，正文末尾为 LF）：

```http
HTTP/1.1 200 OK
Content-Type: text/plain; version=0.0.4; charset=utf-8
Content-Length: 20
Connection: close

metrics_http_demo 1
```

验证后再按部署需要 `sudo systemctl enable metrics.socket`。停用新请求：`sudo systemctl stop metrics.socket`；已激活的实例可能继续至其独立期限。不要在生产上直接覆盖已有同名业务单元。

## 3. Collector 契约

```text
metrics-http /absolute/path/to/collector [ARGS...]
```

- 命令及参数由本地 systemd 配置固定指定，直接按 argv 执行，不从 HTTP 请求取得。绝对路径是首版约束。
- Collector stdin 为 `/dev/null`；stdout 仅输出合法 UTF-8 Prometheus Text Format 0.0.4；stderr 进入 Journal。发布器以 `LC_ALL=C` 工作，Collector 继承该环境；需要特定 locale 的 Collector 可自行设置。
- Collector 退出码 0 表示成功，非零表示失败；不得派生长期后台任务，不得改变被监控产品状态。
- 发布器检查 NUL、最大字节数、非空正文末尾 LF 和执行结果；**不验证 UTF-8 编码合法性或 Prometheus 指标语法**，由 Collector 保证。空正文允许，不代表业务有有效样本。
- 使用 `head -c` 限制进入 Bash 变量的字节量，NUL 在 `read -d ''` 阶段拒绝，哨兵保留全部末尾 LF。整个采集管道置于同一个 GNU timeout 预算内，等待退出成功后才发送 HTTP 200。

通过 `sudo systemctl edit metrics@.service` 配置业务绑定：

```ini
[Service]
ExecStart=
ExecStart=/usr/local/libexec/metrics-http /absolute/path/to/collector arg1
```

默认 `DynamicUser=yes`、`ProtectSystem=strict`、`ProtectHome=yes` 等为演示环境的权限基线。业务 Collector 读取私有状态所需权限须单独审核，不默认放开 root 或 NBD 私有文件权限。

远端采集通过 `sudo systemctl edit metrics.socket` 修改监听地址，例如（仅为配置格式示例）：

```ini
[Socket]
ListenStream=
ListenStream=192.0.2.10:9014
```

替换为本机实际可信网络地址，配置防火墙限制来源，再 daemon-reload 和 restart socket。无 TLS 或认证，不暴露到互联网。一个部署实例对应一个固定 Collector；首版不做路由分发。

## 4. HTTP 与保护边界

| 项目 | 冻结默认值 |
|---|---|
| HTTP | HTTP/1.0 或 1.1，GET /metrics，一条连接一次请求 |
| 请求行 / 全部请求头 | 2048 B（不含 CRLF）/ 8192 B（含全部 CRLF） |
| 请求读取总期限 | 2s，非每字节续期 |
| Collector 全管道期限 | 4s |
| 响应写出期限 | 1s |
| 每段 timeout 强制终止宽限 | 0.2s |
| 最大响应正文 | 1 MiB |
| 最大连接数 / 单来源 | 8 / 4 |
| 单实例 RuntimeMaxSec / TimeoutStopSec | 8s / 1s |
| 进程数 / 内存 | TasksMax=16 / MemoryMax=64M（每实例） |

HTTP/1.1 要求唯一非空 Host；拒绝畸形请求行、LF-only、NUL、非法头部、Transfer-Encoding、重复 Content-Length 或非零 Content-Length。仅接受精确 `/metrics` 路径。不支持请求体、keep-alive、pipeline、压缩、TLS、认证及其它路由。读取到空行即完成头部解析，不继续读入或处理随后的无声明数据；不是通用 HTTP 代理，未实现完整 RFC Host/URI 语义校验。

成功返回 200；请求错误 400，路径错误 404，方法错误 405（Allow: GET），采集非零/超时/超限或上述正文检查失败返回 503。采集失败的部分指标永不进入响应。若客户端断开、提前拒绝非法请求或输入超长仍有未读字节，错误响应仅尽力交付，可能发生 TCP Reset（实机 S04 已观察到）；若写出超时，已经开始发送的成功响应可能截断，Content-Length 不匹配使抓取失败。诊断日志不混入指标正文。systemd 的 cgroup 为进程清理的最终保护，不能保证不可中断内核 I/O 的硬实时终止。

Prometheus scrape_timeout 建议 10s，且不超过 scrape_interval；时间和并发预算为 v0.0.1 默认值；部署环境须独立审核。未授权的超时或资源限制不应通过无限放宽来绕过。

## 5. 验收

```bash
sha256sum -c SHA256SUMS
bash -n usr/local/libexec/metrics-http
bash -n test_metrics_http.sh
timeout 60s bash test_metrics_http.sh
```

当前 34 项离线用例全部通过：完整响应逐字节比较、请求异常不执行 Collector、UTF-8 多字节原样传输、多个末尾 LF、NUL、精确长度上限、Collector 非零/超时/管道残留、慢请求、阻塞响应和两次独立采集。测试使用临时目录存储对比证据，退出时删除；生产发布器不写中间文件。

此外，在 systemd 257.9 的 `systemd-socket-activate --inetd --accept` 实用工具上，使用真实 TCP 与 curl 验证两次独立 GET、404、405、停止监听后拒绝新连接，均通过。该工具不是 systemd PID 1，不能证明正式单元的 cgroup、DynamicUser 或 MaxConnections 行为。`systemd-analyze verify` 使用临时替换安装路径的副本，返回 0。真实 systemd socket/service、单来源并发限制、cgroup 清理及中央 Prometheus scrape 已在 Raspi4 aarch64 Incus 容器通过实机验收。完整结果及适用边界见 [ACCEPTANCE-v0.0.1.md](ACCEPTANCE-v0.0.1.md)。多来源总并发 8、Incus 有效安全属性、长期日志量等未专项验收。

## 6. 变更范围

从 Python 候选工程改写为 Bash，两个 systemd 单元内容保持不变。用 Bash 测试替换 Python 测试。相较于旧实现，UTF-8 合法性检查交回 Collector（遵循概念草案中业务接口边界），额外明确 NUL 拒绝和只解析一次请求头的策略。三个正式文件在实机验收前后保持字节一致。冻结归档后按系统目录树组织正式文件，并同步调整测试入口、安装说明和 SHA256SUMS 的相对路径；三个正式文件的内容与指纹不变。实际业务部署与实验 scrape job 不属于通用工程。
