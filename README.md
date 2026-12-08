# fnmongodb — 飞牛 fnOS 原生 MongoDB 8 应用

在飞牛 fnOS 上以**原生进程**（非 Docker）方式运行 MongoDB 8.0 LTS 的完整应用包工程。
与 [fnOS-MySQL](https://github.com/xiaolu12-up/fnOS-MySQL) 同一套架构，针对 MongoDB 做了对应改造。

- 应用包名：`asia.xiaoxaio.mongodb`
- 应用版本：`8.0.34-1`（fnOS 要求 `x.y.z[-r]` 格式，对应 MongoDB 的 `8.0.34`）
- 数据库引擎：MongoDB `8.0.34`（8.0 LTS 系列，由 `scripts/fetch-mongodb.ps1 -Version` 决定）
- 目标系统：fnOS `1.2.1200` 及以上（本工程按 `1.2.1202` 验证口径编写）
- 运行方式：Native（`cmd/` 生命周期脚本 + `target/` 内二进制）

---

## 1. 先看结论

飞牛 fnOS 官方**没有**提供 MongoDB 运行时，也没有 MongoDB 中间件：

- 「运行时环境」只提供 Python / Node.js / Java；
- 「中间件服务」只有 Redis / MinIO / RabbitMQ。

因此本应用沿用 fnOS-MySQL 的模式：**把 MongoDB 官方 Linux tarball 打包进应用的 `app/` 目录**，
由 `cmd/main` 以包用户身份直接启动 `mongod`，数据目录放在应用数据卷 `var/` 中。

应用**不是** Docker 容器，不依赖 `docker-project` 资源，也不需要 `install_dep_apps`。

随包分发的三个官方归档（安装时解压，不打断官方发行结构）：

| 归档 | 内容 | 解压到 | 用途 |
| --- | --- | --- |安装时解压的说明 |
| `app/mongodb.tar.xz` | MongoDB 服务端 | `target/mongodb/` | `mongod` |
| `app/mongosh.tar.xz` | mongosh Shell | `target/mongosh/` | 账号初始化与命令行管理 |
| `app/tools.tar.xz` | Database Tools | `target/tools/` | mongodump / mongorestore / mongoimport / mongoexport |

## 2. 依据的官方文档条款

| 设计点 | 依据 |
| --- | --- |
| 应用目录、生命周期脚本、退出码 0/1/3 | [应用框架](https://developer.fnnas.com/docs/core-concepts/framework) |
| `manifest` 字段、`platform`、`service_port`、`ctl_stop` | [Manifest](https://developer.fnnas.com/docs/core-concepts/manifest) |
| `TRIM_APPDEST` / `TRIM_PKGETC` / `TRIM_PKGVAR` / `TRIM_TEMP_LOGFILE` | [环境变量](https://developer.fnnas.com/docs/core-concepts/environment-variables) |
| 包用户运行、禁止长期 root | [应用权限](https://developer.fnnas.com/docs/core-concepts/privilege)、[FAQ](https://developer.fnnas.com/docs/faq) |
| `data-share`、`usr-local-linker` | [应用资源](https://developer.fnnas.com/docs/core-concepts/resource) |
| 安装/配置/卸载向导收集参数 | [用户向导](https://developer.fnnas.com/docs/core-concepts/wizard) |
| 64/256 包图标规格 | [图标](https://developer.fnnas.com/docs/core-concepts/icon) |
| `fnpack create/build --nosign`、打包检查表 | [fnpack](https://developer.fnnas.com/docs/cli/fnpack) |
| `appcenter-cli install-fpk` | [appcenter-cli](https://developer.fnnas.com/docs/cli/appcentercli) |
| Native 应用完整示例 | [Native 应用案例](https://developer.fnnas.com/docs/examples/native) |

## 3. 运行架构

安装后由 fnOS 生成的标准目录（见「应用框架」）：

```
/var/apps/asia.xiaoxaio.mongodb
├── cmd/                     # 生命周期脚本（本工程 fnmongodb/cmd）
├── config/privilege         # run-as=package
├── config/resource          # data-share + usr-local-linker
├── manifest
├── target -> /vol{n}/@appcenter/fnmongodb     # 本工程 app/ 的内容
│   ├── mongodb/             # 安装时从 mongodb.tar.xz 解压的官方服务端
│   ├── mongosh/             # 安装时从 mongosh.tar.xz 解压的 mongosh
│   ├── tools/               # 安装时从 tools.tar.xz 解压的数据库工具
│   ├── mongodb.tar.xz / mongosh.tar.xz / tools.tar.xz  # 官方归档的 xz 重压缩版（内容不变，约 130MB）
│   ├── bin/                 # fnmongosh / fnmongodump / fnmongorestore / ... 包装脚本
│   └── scripts/common.sh    # 脚本公共库
├── etc   -> /vol{n}/@appconf/fnmongodb        # mongod.conf（600，整份由应用生成）
├── var   -> /vol{n}/@appdata/fnmongodb        # data/ run/ log/
├── tmp   -> /vol{n}/@apptemp/fnmongodb        # mongod 临时目录
├── home  -> /vol{n}/@apphome/fnmongodb
└── shares/                                  # 声明的共享目录 fnmongodb/backup
```

关键约定：

- **数据目录**：`$TRIM_PKGVAR/data`，`chmod 700`，卸载时默认保留。
- **pid**：`$TRIM_PKGVAR/run/mongod.pid`（mongod.conf 的 `processManagement.pidFilePath`）。
- **日志**：`$TRIM_PKGVAR/log/mongod.log`（MongoDB 自身日志）、`app.log`（生命周期脚本日志）。
- **备份**：mongodump 输出可写入共享目录 `fnmongodb/backup`，文件管理器中直接可见。

## 4. 权限与安全模型

`config/privilege`：

```json
{ "defaults": { "run-as": "package" }, "username": "fnmongodb", "groupname": "fnmongodb" }
```

- `mongod` 以专用包用户运行，**不以 root 运行**——这既是官方建议，也是上架硬性要求（FAQ：长期以 root 运行的服务不能上架）。
- 若框架以 root 执行生命周期脚本，`common.sh` 的 `run_as_app` 会自动 `runuser -u "$TRIM_USERNAME"` 降权；同时仅在这种情况才 `chown` 数据目录，包用户执行时不会误报权限错误。
- MongoDB 自身账号体系独立于 NAS 账号：管理员密码在安装向导中设置，**不落盘**（启停通过 pid 文件 + SIGTERM，不需要数据库凭据）。
- `bindIp` 由向导「监听范围」决定：`localhost` → `127.0.0.1`；`lan` → `0.0.0.0,::`；
  `ipv4` → `0.0.0.0`；`ipv6` → `::`（四个挡位，配置表单另有 `keep` 保持不变）。
  MongoDB 账号本身**不区分来源主机**（没有 MySQL 那样的 `user@host`），能否远程连接完全由 `bindIp` 决定。
  注意：`net.ipv6` 默认 false 时 mongod 会**忽略 bindIp 里的 `::`**，因此生成的配置显式写 `ipv6: true`；
  单写 `0.0.0.0` 只覆盖 IPv4，纯 IPv6 访问（如只有 AAAA 记录的域名）必须包含 `::`。
- 与 MySQL 版不同，本应用**不提供 per-账号来源选项**——MongoDB 的授权模型里账号与主机无关，
  网络层访问控制交给 fnOS 防火墙 / 路由器端口映射策略。
- 开启鉴权（`security.authorization: enabled`）。
- 应用不使用用户文件授权，因此 `disable_authorization_path=true`。

> 注意：端口一旦开放到局域网，安全性完全由 MongoDB 账号密码决定。请勿使用弱密码，也不要在路由器上把 27017 直接映射到公网。

### 账号与授权

安装向导创建两类账号：

| 账号 | 角色 | 用途 |
| --- | --- | --- |
| 管理员账号（默认 `admin`） | `root` on `admin` 库 | 全部权限，日常管理用 |
| 业务账号（默认 `app`） | `readWrite` on 业务库 | 只能读写指定的业务库 |

业务库按 MongoDB 惯例**延迟创建**：写入第一条数据后才真正出现。

### 应用设置里能改什么

安装后可在「应用设置」中调整：服务端口、监听范围（keep / localhost / lan）、WiredTiger 缓存、
管理员新密码（留空不改）、管理员账号名（改名会删除旧管理员并按新账号+新密码重建）、是否创建/同步业务账号、库名/账号/密码（留空不改）。

保存后 `config_callback` 会：停库 → 重写 `mongod.conf` → 按需通过**无鉴权临时实例**同步账号 → 启动。
账号类改动**不需要旧密码**（临时实例绕过鉴权）；库名/账号/密码三者齐全才会动业务账号，全留空则完全不碰。

业务库相关字段带了 `showWhen` 条件显示（`wizard_create_db` 为 true 时显示）；
`showWhen` 不在公开文档的字段清单里，fnpack 会原样接受，但系统界面是否按它隐藏字段尚未验证——
若不生效，字段照常显示，功能不受影响。

监听范围的配置表单默认值为 `keep`（保持当前设置），避免"只改端口"把监听范围意外收窄。

## 5. 生命周期脚本职责

| 脚本 | 本工程做的事 |
| --- | --- |
| `install_init` | 校验端口范围（1024–65535）、管理员账号格式与密码长度、两次一致、端口未被其他程序占用 |
| `install_callback` | 解压三个官方归档 → `ldd` 依赖检查 + AVX 指令集检查 → 生成 `mongod.conf` → 无鉴权临时实例创建管理员与业务账号 → 冒烟启动 |
| `main start` | 确保二进制已解压、校验 `mongod.conf`，以包用户后台启动 `mongod`，等 ping 就绪（最多 120s） |
| `main stop` | 读 pid 文件，SIGTERM 优雅关库，120s 未退出再 SIGKILL |
| `main status` | pid 存活且 `/proc/<pid>/comm == mongod` 才返回 0，否则 3 |
| `config_init` | 校验端口、监听范围、缓存、账号字段格式；改名需同时提供新密码 |
| `config_callback` | 停库 → 重写 `mongod.conf` → 按需临时实例同步账号 → 按需重启 |
| `upgrade_init` | 停止服务，备份 `mongod.conf` 到 `mongod.conf.pre-upgrade` |
| `upgrade_callback` | 强制重新解压三个归档、确保配置存在、版本方向检查、重启服务 |
| `uninstall_init` | 停止 `mongod`（校验 comm，避免 pid 复用误杀），备份配置到 var |
| `uninstall_callback` | 仅当用户在卸载向导勾选「同时删除数据库数据」时删除 `var/data`，且做路径边界校验 |

所有脚本遵循官方要求：失败时把**可读的错误信息**写入 `TRIM_TEMP_LOGFILE` 后再以非零码退出。

### 账号初始化与找回密码

账号初始化/同步的核心思路（对应 MySQL 版的 `--skip-grant-tables` 临时实例）：

1. 停止主实例（WiredTiger 独占数据目录）。
2. 生成 `run/mongod-init.conf`：同端口、`bindIp 127.0.0.1`、**无 security 块**、独立日志 `log/mongod-init.log`。
3. 启动临时实例，`mongosh` 执行生成的 JS（含 createUser / updateUser / dropUser，密码经转义）。
4. 停止临时实例，删除临时配置与 JS；主实例带鉴权重启。

账号名保存在 `var/.admin-user`，`config_init` 用它判断"改名需要新密码"。

## 6. 构建

### 6.1 前置

- Windows 开发机（PowerShell 5.1+）、`curl.exe`、`tar.exe`（Windows 10+ 自带）
- `fnpack` Windows 版：本工程已下载到 `_vendor/fnpack.exe`（来源：[fnpack 1.3.4](https://static2.fnnas.com/fnpack/fnpack-1.3.4-windows-amd64)）

### 6.2 三步构建

```powershell
# 1) 下载 MongoDB 8.0.34 官方 tarball（server/mongosh/tools，共约 152MB（xz 重压缩），安装时解压）
powershell -ExecutionPolicy Bypass -File scripts/fetch-mongodb.ps1 -Arch x86

# 2) 生成 64/256 包图标（首次或改图标时）
powershell -ExecutionPolicy Bypass -File scripts/make-icons.ps1

# 3) 规范化行尾并打包（默认 --nosign 调试包，结束后自动修正包内权限位）
powershell -ExecutionPolicy Bypass -File scripts/build.ps1
```

产物：`fnmongodb/asia.xiaoxaio.mongodb.fpk`（约 152MB）。

> **安装时解包**：三个官方归档以 xz 重压缩版放入 `app/`，完整保留官方二进制、插件与符号链接。
> 安装或升级时由 `install_callback` / `upgrade_callback` 解压到 `target/{mongodb,mongosh,tools}`
> （解压后约 790MB，xz 解压约需 1-3 分钟）。

> **权限位说明**：Windows 不保存 Unix 权限位，`fnpack` 在 Windows 上打出的包里 `cmd/*` 全是 0666，
> 装到 fnOS 后脚本无法执行。`scripts/build.ps1` 会在打包后调用 `scripts/fix-fpk-modes.py`
> 把 `cmd/*`、`app.tgz/bin/*`、`app.tgz/{mongodb,mongosh,tools}/bin/*` 改成 0755，并重算 manifest 的 `checksum`
> （该字段是 `app.tgz` 的 MD5，重写压缩包后必须同步，否则安装校验会失败）。
> 另一个必须保持的约束：**`.fpk` 本身是 gzip 压缩的 tar**，重写后仍要按 gzip 输出，
> 否则 fnOS 会提示「不是有效的 fpk 文件」。
> **签名包不能重新打包**（会破坏签名）。签名包改用 `scripts/patch-signed-modes.py`：
> 它只改 tar 头部的 mode 字段并重算头部校验和，文件内容一个字节不动，
> 因此 `META-INF/checksums.json` 里的 SHA256 全部成立、`signature.json` 依旧有效。

> `fetch-mongodb.ps1 -Arch arm` 会同步把 `manifest.platform` 改为 `arm`。
> **一个应用包只能包含一种架构**——官方 FAQ 明确：填 `all` 不会让原生应用自动兼容两种架构，应分别打包。
> ARM 构建取自 `ubuntu2204` aarch64（mongosh 为 `linux-arm64`，tools 为 `ubuntu2204-arm64`）。

### 6.3 安装测试

```bash
# 真机上
appcenter-cli install-fpk fnmongodb.fpk
# 或带向导参数的非交互安装
appcenter-cli install-fpk fnmongodb.fpk --env config.env
```

`config.env` 示例（含密码，不要提交到仓库）：

```ini
wizard_port=27017
wizard_admin_user=admin
wizard_admin_password=ChangeMe_2026
wizard_admin_password_confirm=ChangeMe_2026
wizard_bind_scope=localhost
wizard_cache_mb=512
wizard_create_db=true
wizard_db_name=appdb
wizard_db_user=app
wizard_db_password=ChangeMeToo_2026
wizard_db_password_confirm=ChangeMeToo_2026
```

## 7. 安装后自检清单

- [ ] 应用中心能安装、显示「运行中」，`main status` 返回 0
- [ ] `ss -ltnp | grep 27017` 看到 `mongod` 且属主是 `fnmongodb`
- [ ] `ps -o user,comm -p $(cat /var/apps/asia.xiaoxaio.mongodb/var/run/mongod.pid)` 显示 `fnmongodb mongod`
- [ ] `fnmongosh -u admin -p` 能登录，`db.version()` 返回 8.0.34
- [ ] 建库建集合后重启应用，数据仍在
- [ ] 在应用设置里改端口并保存，服务自动重启并监听新端口
- [ ] `fnmongodump -u admin -p --authenticationDatabase admin -o /var/apps/asia.xiaoxaio.mongodb/shares/backup/full-$(date +%F)` 成功
- [ ] 卸载时不勾选删除数据 → 数据目录仍在；勾选 → 数据目录被删除

## 8. 日常运维

```bash
# 本机登录（fnmongosh 已预置端口，无需指定 --host/--port）
fnmongosh -u admin -p

# 允许某台机器远程连接：监听范围改 lan 后，用管理员账号授权
fnmongosh -u admin -p
> use admin
> db.createUser({user: "app2", pwd: "强密码", roles: [{role: "readWrite", db: "appdb"}]})

# 全量备份（写入共享目录，文件管理器里可见）
fnmongodump -u admin -p --authenticationDatabase admin -o /var/apps/asia.xiaoxaio.mongodb/shares/backup/full-$(date +%F)

# 恢复
fnmongorestore -u admin -p --authenticationDatabase admin --drop /var/apps/asia.xiaoxaio.mongodb/shares/backup/full-YYYY-MM-DD
```

---

### 安装位置、卸载保留与版本升降

**安装位置**：`manifest` 的 `install_type` 留空，fnOS 会在安装时让你选择存储空间（文档口径：空值=安装时由用户选择）。数据目录 `var` 与配置 `etc` 都跟随安装卷，所以"装到哪块盘"要在安装这一步决定。

**卸载保留**：卸载时默认保留 `var/data`（数据库文件）和 `var/mongod.conf.preserved`（`uninstall_init` 自动备份的配置副本）；只有勾选「同时删除数据库数据」才会真正删除。重装时若数据目录已存在，会沿用原 `mongod.conf`（缺失则从备份恢复），并按本次向导同步账号、重置管理员密码。

**升级**：数据与配置原样保留；同一 8.0 系列内小版本升级 mongod 启动时自动处理。

**降级**：MongoDB 不支持降级。数据文件被新版本 mongod 写入后，旧版本无法启动；要回退只能在升级前用 mongodump 备份，再删库恢复。每次成功启动会把实际版本写入 `var/.mongodb-version`，`upgrade_callback` 会比对并在检测到降级时写警告日志。

## 9. 需要向官方/真机确认的事项

以下是文档未写明、而本实现必须依赖的点。工程已做防御性兼容，但**上架前必须逐条验证**：

1. **生命周期脚本的执行身份**
   文档只说明 `TRIM_RUN_USERNAME`「在特权操作中可能不同」，未明确 `run-as=package` 时 `cmd/*` 是以 root 还是应用用户执行。
   本工程两种都兼容（`is_root` 分支 + `runuser` + 条件 `chown`），但请在真机上用 `id -u` 打印确认。

2. **fnOS 1.2.1202 的基础发行版与 glibc 版本**
   ubuntu2204 构建要求 `glibc >= 2.35` 与 OpenSSL 3.x（Debian 12 基座满足）。若设备为 Debian 11 基座，
   `ldd` 会报 `libssl.so.3` / `GLIBC_2.35` 缺失——`install_callback` 会自检并以可读错误中止，
   但**上架前请在目标设备实际跑一次**。老基座可改用 `ubuntu2004` 构建（OpenSSL 1.1），需同步改 fetch 脚本。

3. **CPU 指令集**
   MongoDB 5.0+ 在 x86_64 上强制要求 AVX。`install_callback` 会读 `/proc/cpuinfo` 前置检查；ARM64 无此限制。

4. **Windows 打包的可执行位**
   已确认：`fnpack` 在 Windows 上把包内所有文件打成 0666。本工程用 `scripts/fix-fpk-modes.py` 在打包后修正为 0755。
   但**签名包无法后处理**，正式发布必须在 Linux 上打包。请在真机确认 `cmd/main` 能被执行。

5. **FPK 体积限制**
   三个官方归档合计约 152MB（xz 重压缩版；解压后约 790MB）。开发者中心对上传包大小是否有限制，文档未说明，需在开发者中心确认。

6. **`service_port` 与配置向导的联动**
   `service_port=${wizard_port}` 依赖 fnOS ≥ 1.2.1200（本机 1.2.1202 满足）。但**在应用设置里改了端口后，manifest 的 `service_port` 是否会按新值重新解析**，文档未说明——若不会，端口占用检查会滞后一次配置。

7. **向导 `switch` 字段的提交值格式**
   文档只说「布尔风格选项」，未给出提交值。脚本对 `true/1/yes/on` 均做了兼容。

8. **上架审核策略**
   本应用无 Web UI，只提供 TCP 数据库端口。应用中心是否接受此类纯服务型应用，需要与审核方确认（文档没有禁止，但也没有正面案例）。

## 10. 已知限制

- **无 Web 管理界面**：工程刻意不引入 Python/Node 运行时依赖，保持"纯原生"。需要图形化管理请自行部署 Mongo Express 或使用桌面客户端（如 MongoDB Compass）。
- **单节点 standalone**：不支持副本集/分片。NAS 场景数据量小，standalone 是合理的默认；副本集需要多实例协同，且 MongoDB 事务/Change Stream 需要副本集才能启用。
- **重装会重置管理员密码**：保留数据重装时，安装向导里填写的管理员密码**会**被应用（通过无鉴权临时实例同步），业务账号同样按向导重建。这也是一种找回密码的途径。
- **管理员密码不在应用设置之外修改**：避免把密码明文落盘。修改方式：`fnmongosh -u admin -p` 后执行 `db.changeUserPassword("admin", "新密码")`。
- **单实例、单数据目录**：不支持多实例或把数据目录指向其他存储卷。
- **许可证**：MongoDB 社区版为 **SSPL v1**（不是 OSI 开源许可证）。分发本应用包时必须随包提供许可证文本（官方 tgz 内含 `LICENSE-Community.txt`），并在应用描述中说明内置的是 MongoDB 社区版。封装部分（本工程的 manifest/cmd/wizard 等）为 MIT。

## 11. 工程结构

```
.
├── fnmongodb/                     # 应用包目录（fnpack build 的 --directory）
│   ├── manifest
│   ├── ICON.PNG / ICON_256.PNG
│   ├── LICENSE
│   ├── config/{privilege,resource}
│   ├── wizard/{install,config,uninstall}
│   ├── cmd/{install_init,install_callback,main,config_init,config_callback,
│   │        upgrade_init,upgrade_callback,uninstall_init,uninstall_callback}
│   └── app/
│       ├── mongodb.tar.xz / mongosh.tar.xz / tools.tar.xz  # fetch-mongodb.ps1 放入的官方包，安装时解压
│       ├── scripts/common.sh
│       └── bin/{fnmongosh,fnmongodump,fnmongorestore,fnmongoimport,fnmongoexport}
├── scripts/
│   ├── fetch-mongodb.ps1    # 下载 MongoDB 官方 tarball 并放入 app/
│   ├── make-icons.ps1       # GDI+ 绘制 64/256 图标
│   ├── build.ps1            # 规范化行尾 + fnpack 打包 + 修正权限位
│   ├── fix-fpk-modes.py     # 修正 fpk 内文件权限位
│   └── patch-signed-modes.py # 签名包权限位修补（不破坏签名）
└── _docs/llms-full.txt      # 飞牛官方开发文档快照（入库存档，便于全文检索索引）
```

## 12. 仓库与同步

- **主仓库（SHA-1，含签名材料 `signing/`）**：Gitea `http://xiaoxaio.asia:3000/fnOS/MongoDB.git`，`git push gitea main`。**私有仓库，勿公开**。
- **GitHub（不含签名材料）**：`https://github.com/xiaolu12-up/MongoDB`（SHA-1 对象格式）镜像，同步方法：

  ```bash
  git archive HEAD | tar -x -C _gh
  rm -rf _gh/signing
  sed -i '/!signing\/developer.key/d; /!signing\/developer.crt/d' _gh/.gitignore
  cd _gh && git add -A && git commit -m "sync: 同步主仓库" && git push origin main
  ```
