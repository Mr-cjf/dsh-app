# SSH interop fixture（真实 OpenSSH loopback 端点）

为后继 **Rust async actor + FRB** 互通验收准备的一次性真实 `sshd` 端点。它是**证据来源**，不是通过标准：fixture 起得来只说明端点可用，不说明任何客户端实现已通过验收。

## 边界

- **仅 POSIX**：WSL2 或 Linux。`os.name != "posix"` 时构造即 `FixtureError`，不 skip、不降级、不假装成功；原生 Windows 的 OpenSSH `sshd` 语义不同，不支持。
- 只监听 `127.0.0.1`，端口由内核分配（bind 后立即释放再交给 sshd），从不监听 `0.0.0.0`。
- 一个 fixture = 一个 `sshd` 进程组 + 一个 `mkdtemp` 临时目录；`close()` 幂等，异常路径也走 `finally`。
- 不创建系统用户、不改系统 sshd 配置、不 sudo、不改密码、不写 `~/.ssh/authorized_keys`。以**当前用户**的公钥认证，`AuthorizedKeysFile` 指向临时目录内的绝对路径，`StrictModes no` 仅此 fixture 生效。
- 不用密码/KBI：`UsePAM no`、`PasswordAuthentication no`、`KbdInteractiveAuthentication no`。需要这两类认证时属于另一个能力（须有可安全隔离的用户），不在本文件声明范围内。
- 所有凭据运行时生成，源码无秘密。**本模块从不打开私钥文件**；`ssh-keygen` 生成 ed25519 host key 与用户 key，落在临时目录（目录 0700，文件 0600）。host key 在 `close()` 时随临时目录删除。
- 日志写调用者指定的**仓外** artifact 目录（在仓库内会被拒绝），按 `run-<UTC>-<pid>/` 隔离，内含 `sshd.log`（DEBUG3）与 `ssh-fixture.json`。输出经过 `redact()`：PEM 块与 `password/passphrase/token/secret=...` 形状的值不出现。stdout 不输出口令，descriptor 里也没有口令。
- root 场景：若 `euid == 0` 且 `/run/sshd` 不存在，直接报错要求宿主用惯常方式（如 `sudo mkdir -p /run/sshd`）准备好；fixture 自己不 sudo 绕过。

## 调用方式

作为进程级 runner（推荐，给未来 FRB/native driver 用）：

```bash
python3 tooling/ssh-interop/sshd_fixture.py \
  --sshd /usr/sbin/sshd \
  --ssh-keygen /usr/bin/ssh-keygen \
  --ssh /usr/bin/ssh \
  --compression yes \
  --rekey-limit 32K \
  --artifacts /var/tmp/dsh-ssh-artifacts \
  -- /path/to/driver --driver-arg
```

也可 `PYTHONPATH=tooling/ssh-interop python3 -m sshd_fixture ...`（单文件模块，无需包安装）。

协议：

1. fixture 启动并就绪后，向 stderr 打一行 `{"event":"ready", "descriptor":..., "host":..., "port":..., "username":..., "host_key_fingerprint":..., "server_log":...}`。
2. descriptor JSON 路径通过环境变量交给 driver：`DSH_SSH_FIXTURE_DESCRIPTOR`；提供了 `--ssh` 时另有 `DSH_SSH_FIXTURE_SSH`。driver 的 stdin/stdout/stderr 直接继承。
3. driver 用 argv 传参（无 shell、不拼秘密），退出码原样成为 fixture 的退出码；stderr 再打一行 `{"event":"done","driver_exit":N}`。
4. 无论 driver 成败、无论是否抛异常，fixture 都 `SIGTERM` 进程组 → 5s → `SIGKILL` 进程组 → 再扫一次组内残留（per-connection 子进程），然后删临时目录。
5. 出错时 stderr 打 `error: ...`（已 redact），退出码 2。**不要**在 README/日志/driver 输出里 dump 私钥。

作为库：

```python
from sshd_fixture import SshdFixture

with SshdFixture(sshd="/usr/sbin/sshd", ssh_keygen="/usr/bin/ssh-keygen",
                 artifacts="/var/tmp/dsh-ssh-artifacts") as fx:
    d = fx.descriptor          # host/port/fingerprint/key 路径/日志/PID
    connect(d["host"], d["port"], d["user_private_key"], d["host_key_fingerprint"])
# 退出 with 即停止 sshd 并清理
```

只解析一份已完成的日志（非 POSIX 也可用，便于 CI 后处理）：

```bash
python3 tooling/ssh-interop/sshd_fixture.py --summarize-log /var/tmp/dsh-ssh-artifacts/run-.../sshd.log
```

输出 JSON；`status` 为 `ok`（有 loopback 监听 + 至少一次连接完成版本交换）时退出 0，否则 `unknown` 退出 1。

## descriptor 字段

| 字段 | 含义 |
| --- | --- |
| `schema` | 描述符版本，当前 `1` |
| `host` / `port` | 恒为 `127.0.0.1` 与内核分配的端口 |
| `username` | 当前 POSIX 用户（`AllowUsers` 同值） |
| `host_key_type` | 恒为 `ssh-ed25519` |
| `host_key_fingerprint` | **公钥 blob** 的 SHA256，`SHA256:<base64 去 padding>`；用标准库从 `.pub` 第二字段算出，并用 `ssh-keygen -lf -E sha256` 交叉校验，不一致即失败 |
| `host_public_key` | host 公钥 `.pub` 绝对路径（临时目录内） |
| `user_public_key` / `user_private_key` | 测试用户 key 路径（临时目录，0600，随 fixture 删除） |
| `authorized_keys` | 临时目录内的 authorized_keys 绝对路径 |
| `server_config` | 本次一次性 config 路径 |
| `server_log` | DEBUG3 日志绝对路径（artifact 目录） |
| `pid_file` / `sshd_pid` | PidFile 路径与 fixture 直接持有的 sshd 主进程 PID |
| `sshd_binary` / `ssh_client` | 实际使用的绝对路径（`ssh_client` 可为 null） |
| `compression` / `rekey_limit` / `log_level` | 生效值，`log_level` 恒为 `DEBUG3` |
| `sshd_version` | **本机** `sshd` 自己的版本号，按启动日志里 `Local version string SSH-2.0-<version>` 取 `<version>`（旧版 `sshd version <token>` 亦兼容）；两者都没有则为 null。不会拿 `Remote ... remote software version`（那是客户端）顶替；未知日志给 null，不编造 |
| `artifact_dir` / `started_at` | 本次 artifact 目录与 UTC 启动时间 |

`<artifact_dir>/ssh-fixture.json` 是同一份 descriptor（0600）。就绪时先写一次（此时还没有客户端，`sshd_version` 通常为 null）；driver 结束后会再写一次，把运行日志里才出现的 `sshd_version` 补进同一个文件。字段与 schema 不变。

## 服务器观测摘要

`summarize_debug_log()` 是纯函数，从 DEBUG3 日志计数：

- 监听地址/端口、`connections`、`closed_connections`、`remote_version`
- `userauth_requests` 总数与按 method 分桶（`userauth-request for user ... method ...`）
- `accepted_publickey`
- `kexinit_sent` / `kexinit_received`、`newkeys_sent` / `newkeys_received`（用于确认双向 rekey：一次初始 KEX + 至少一次重协商）
- `compression`：`client->server` / `server->client` 各自协商出的 compression 值，取自 `debug1: kex: <direction> cipher: <c> MAC: <m> compression: <value>` 行末的 `<value>`（`cipher`/`MAC` 夹在中间，不能把它们的值当 compression）。只认这两个方向的**同一行完整格式**，不会跨行拼读，也不会把另一方向或 `kex: algorithm:` / `kex: host key algorithm:` 行读进来。每次 KEX 覆盖同名方向，所以多轮 rekey 后只保留**每方向的最后一次**值；最后一次是 `none` 不能反证此前从未压缩。
- `global_requests`（如 `keepalive@openssh.com`、`tcpip-forward`、`direct-tcpip` 相关）与 `disconnects`

**关键约定**：`status` 只有在「监听确为 127.0.0.1」+「connections > 0」+「见到 remote software version」时才为 `ok`，否则 `unknown`。**不要把 `unknown` 或某个方法未命中读成「0 次认证」** —— 版本/日志格式未命中可能只是解析没匹配上。断言前先确认 `status == "ok"`。

## 后继验收矩阵（fixture 提供端点与证据，不断言客户端通过）

每行都要在 driver 结束后用 `--summarize-log` 取证据，再结合 driver 自身上报结果判定。

| 验收点 | driver 动作 | 服务器侧可机械检查的证据 |
| --- | --- | --- |
| TOFU probe | 只做 host key 校验后断开，**不**发起 userauth（连 `none` 也不发） | 退出前 `userauth_requests == 0`；且 `connections >= 1`、`status == "ok"` |
| host key pin 不匹配 | 用错误 pin 连接 | 同上：`userauth_requests == 0`（TCP 可以建立，认证不得开始） |
| exec 大 stdout/stderr | 执行同时输出大量 stdout 与 stderr 的命令 | `userauth_methods` 含 `publickey`、`accepted_publickey >= 1`、`connections >= 1` |
| direct-tcpip 拒绝 reason 2 | 请求到不可达目标 | `global_requests` 出现对应 forward 记录；driver 侧断言 reason == 2 |
| 半关闭 | 客户端 `write` 后 shutdown 发送方向，继续读 | `disconnects` 记录；driver 侧读到 EOF 与剩余数据 |
| close 打断阻塞读 | 在阻塞读中途关闭连接 | `closed_connections >= 1`；driver 侧读到关闭而不是挂死 |
| passive done / late wait | 驱动侧被动事件 | 日志有对应连接生命周期；driver 侧 future 状态 |
| ping 真实回复 | 发送 keepalive 全局请求 | `global_requests` 含 `keepalive@openssh.com`，driver 侧收到成功回复 |
| 加密私钥在 TCP 前拒 | 用带口令的私钥 | `connections == 0`（客户端本地失败，不建 TCP） |
| 压缩 on/off × server yes/no | 四种组合各起一次 fixture | `compression` 双向值与期望一致，或协商后为空 |
| 双向 rekey | 传输足够数据触发 rekey（`RekeyLimit 32K`） | `kexinit_sent >= 2` 且 `kexinit_received >= 2`，`newkeys_*` 对应 ≥2 |

## 明确不声明

- 本 fixture **不能证明** actor/FRB 任何行为正确；它只提供真实端点和日志证据。判定永远在 driver 侧 + 上述观测的组合。
- 本轮**不含** native API driver（依赖尚未冻结的接口），也不含任何 fake sshd 行为模拟。
- 不支持密码/KBI 认证、不支持多用户、不支持系统级 sshd 复用。
- 日志格式随 OpenSSH 版本变化：解析器只认上述已知行，未命中就给 `unknown`，不会把未知当零。

## 首次验证命令（下一会话执行，本轮未运行）

```bash
# 0) 纯解析单测（标准库 unittest，不起 sshd、不联网）
python3 tooling/ssh-interop/test_sshd_fixture.py -v

# 1) 语法检查（不启动任何东西）
python3 -m py_compile tooling/ssh-interop/sshd_fixture.py

# 2) 一次 fixture 启动内完成真实公钥登录（driver 自己读 descriptor）
#    WORK 用 mktemp -d 独占，避免覆盖固定路径；artifact 目录在仓外
ARTIFACTS=/var/tmp/dsh-ssh-artifacts
WORK=$(mktemp -d)
cat > "$WORK/driver.py" <<'PY'
import json, os, pathlib, subprocess, sys, tempfile

d = json.loads(pathlib.Path(os.environ["DSH_SSH_FIXTURE_DESCRIPTOR"]).read_text(encoding="utf-8"))
host, port, user = d["host"], d["port"], d["username"]
ssh = os.environ.get("DSH_SSH_FIXTURE_SSH") or "ssh"
pub = pathlib.Path(d["host_public_key"]).read_text(encoding="utf-8").strip()

with tempfile.TemporaryDirectory(prefix="dsh-ssh-driver-") as tmp:
    # 本次任务专属 known_hosts：只用 descriptor 的 host 公钥，严格 pin
    kh = pathlib.Path(tmp) / "known_hosts"
    kh.write_text(f"[{host}]:{port} {pub}\n", encoding="utf-8")
    os.chmod(kh, 0o600)
    r = subprocess.run(
        [
            ssh, "-p", str(port),
            "-i", d["user_private_key"],
            "-o", "StrictHostKeyChecking=yes",
            "-o", f"UserKnownHostsFile={kh}",
            "-o", "BatchMode=yes",
            "-o", "IdentitiesOnly=yes",
            f"{user}@{host}", "echo", "dsh-ssh-ok",
        ],
        capture_output=True, text=True,
    )
    out = r.stdout.strip()
    if r.returncode != 0 or out != "dsh-ssh-ok":
        print(f"ssh failed: exit={r.returncode} stdout={out!r}", file=sys.stderr)
        sys.exit(1)
    print(out)  # 固定短标记；不打印 descriptor 或私钥
PY

python3 tooling/ssh-interop/sshd_fixture.py \
  --sshd /usr/sbin/sshd --ssh-keygen /usr/bin/ssh-keygen \
  --compression yes --rekey-limit 32K \
  --artifacts "$ARTIFACTS" \
  -- python3 "$WORK/driver.py"

# 3) driver 退出后端点与 key 已随 fixture 清理，只能单独汇总那次日志
RUN=$(ls -td "$ARTIFACTS"/run-* | head -1)
python3 tooling/ssh-interop/sshd_fixture.py --summarize-log "$RUN/sshd.log"
```

预期：步骤 0/1/2 退出 0；步骤 2 的 driver 只输出 `dsh-ssh-ok`，fixture 的 `done` 事件带 `driver_exit=0`，凭据来自 descriptor 的 `user_private_key`/`host_public_key`，`known_hosts` 为 0600 且仅含 `[127.0.0.1]:<port>`，不建到其他主机的连接。步骤 3 输出 `"status": "ok"`、`accepted_publickey >= 1`、`userauth_methods` 含 `publickey`；`compression` 是日志里实际协商值（客户端没提议压缩时就是 `none`），末值不能反证认证前或全 rekey 矩阵。**端点随 driver 退出消失，不要在 fixture 外再连；driver 失败时不要删 artifact 重试，先看其中的 `sshd.log`。**
