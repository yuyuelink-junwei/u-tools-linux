# 更新日志

本文档由相邻版本脚本逐行 diff 整理。四个脚本均无内置版本历史注释，以下结论全部来自代码对比。

## 1.5.0

三大占位模块落实为真实功能，并新增 6 个通用辅助函数。

### 新增

- **Docker 真实安装**（`docker_install`）：Debian/Ubuntu 系安装 `docker.io`（先装 ca-certificates、curl）；RPM 系下载 Docker CE 官方仓库文件（Fedora 用 fedora 源）后安装 docker-ce 全家桶；已安装时改为询问是否启动并启用服务；安装前备份已有 docker-ce.repo，下载失败不覆盖原文件。
- **FTP**（`ftp_install_configure` / `ftp_menu`）：vsftpd 安装与安全默认配置，关闭匿名访问与 FTP 写入、启用本地用户与 chroot 隔离、被动端口 30000–30100/tcp；修改前备份、失败回滚；子菜单含安装配置、状态、启动、停止、重启、开机启动、查看配置文件。
- **Samba**（`samba_install` / `samba_create_share` / `samba_menu`）：安装 Samba，创建用户受限共享（默认只读、可选读写、仅指定 Linux 用户可访问、guest 禁止、create mask 0640，`testparm` 校验失败自动回滚）；子菜单含安装、创建共享、设密码、查看配置、testparm 检查、状态、重启、开机启动。
- **NFS**（`nfs_install` / `nfs_add_export` / `nfs_menu`）：NFS 服务端安装；添加导出规则（客户端限 IPv4/CIDR、默认只读、固定 `root_squash,sync,no_subtree_check`，`exportfs -ra` 应用、失败回滚，`0.0.0.0/0` 需额外确认）。
- **SRS 6 推流**（`srs_install` / `srs_menu`）：基于 Docker 部署 `ossrs/srs:6`，容器名 srs，`--restart unless-stopped`，发布 1935 与 8080，HTTP API 1985 仅绑定 `127.0.0.1`；子菜单含部署、状态、启动、停止、重启、日志、删除容器（保留镜像）。
- **通用辅助函数**（供新服务模块复用）：`install_packages`（统一软件包安装入口）、`backup_config_file`（配置备份，`/var/backups/u-tools-services`，权限 700，文件名带时间戳）、`set_config_key`（键值配置写入）、`service_start_enable`（`systemctl enable --now` 封装）、`valid_service_path`（安全绝对路径校验）、`is_ipv4_cidr`（IPv4/CIDR 校验）。

### 优化

- `docker_menu` 第 1 项由占位提示改为调用真实的 `docker_install`。
- `file_service_menu` 整体重写，FTP/Samba/NFS 三项由占位提示改为真实子菜单入口；输入读取与无效选项处理与其他菜单统一。
- `stream_menu` 改为直接调用 `srs_menu` 的薄包装，各操作统一加成功/失败提示与确认（停止、删除需确认）。

### 行为变化

- 文件服务与推流服务从“仅显示后续加入提示”变为可实际安装、配置并管理服务的完整功能。
- 推流菜单新增“删除 SRS 容器（保留镜像）”操作。
- 内置自测新增 `is_ipv4_cidr` 与 `valid_service_path` 用例。
- 主菜单结构不变（仍为 10 项），安全管理 21 项不变。

## 1.4.0

安全管理由 5 项扩展为 21 项。

### 新增

- 原 5 项 Fail2ban 菜单整体下沉为子菜单 `ssh_protection_menu`（SSH 防爆破管理），功能本身不变。
- **SSH 加固**（`security_ssh_harden`）：向 `/etc/ssh/sshd_config.d/90-utools-security.conf` 写入 `PermitRootLogin no`、`PubkeyAuthentication yes`、`MaxAuthTries 3`、`LoginGraceTime 30`、`X11Forwarding no`，明确不关闭密码认证；要求主配置包含 `sshd_config.d/*.conf` 的 Include 否则拒绝修改；修改前备份、`sshd -t` 校验、失败自动回滚。
- **SSH 配置审计**（`security_ssh_audit`）：`sshd -t` 语法检查并用 `sshd -T` 输出关键有效配置。
- **防火墙规则审计**（`security_firewall_audit`）：按 UFW → firewalld → nftables → iptables 的顺序取本机可用工具只读展示。
- **IP 黑名单管理**（`security_ip_rule`）：封禁/解封单个 IPv4，后端按 UFW → firewalld rich rule → Fail2ban 自动选择，封禁前提示确认不是当前管理出口 IP。
- **IP 白名单放行**（`security_ip_allow_rule`）：通过 UFW 或 firewalld 放行指定 IPv4 来源访问所有端口（带“并非仅允许 SSH”的明确警告）。
- **系统账户与权限审计**（`security_account_audit`）：UID 0 账户、可登录 Shell 账户、空密码账户、sudo 配置文件与最近 15 条登录记录。
- **系统安全基线检查**（`security_baseline_audit`）：ASLR、ptrace_scope、IPv4 转发、rp_filter、core 转储限制、关键文件权限及高风险服务启用状态，只读。
- **文件完整性检测**（`security_file_integrity`）：仅调用已安装的 AIDE 执行 `--check`，未安装或无基线数据库时只提示，不自动安装/初始化。
- **Rootkit 检测**（`security_rootkit_scan`）：优先用已安装的 rkhunter，否则用 chkrootkit，两者皆无时只提示，不自动下载或执行第三方脚本。
- **系统更新检查**（`security_updates_check`）：只预览不安装（apt 用 `apt-get -s upgrade` 模拟升级，dnf/yum 查询 security 更新）。
- **端口与网络安全检查**（`security_ports_audit`）：用 `ss`（缺失时用 netstat）输出监听端口与进程。
- **登录与 sudo 日志审计**（`security_login_audit`）：优先用 journalctl 查近 24 小时 SSH/sudo/认证失败日志，否则读 auth.log 或 secure，并附 lastb 失败登录记录。
- **Docker 安全检查**（`security_docker_audit`）：逐容器告警特权（privileged）模式、未显式指定运行用户、挂载 Docker Socket 三类风险。
- **内核安全参数检查**（`security_kernel_audit`）：输出 10 项 sysctl 当前值，不自动修改。
- **安全配置备份**（`security_config_backup`）：将 etc/ssh、etc/fail2ban、etc/ufw、etc/firewalld、etc/sysctl.conf、etc/sysctl.d 打包到 `/var/backups/u-tools-security/security-config-<时间戳>.tar.gz`。
- **安全配置恢复**（`security_config_restore`）：只接受备份目录内 `security-config-*.tar.gz` 路径，校验通过后解压覆盖，恢复后不自动重启服务。
- **一键安全体检报告**（`security_full_report`）：只读汇总主机名、系统、内核、SSH 语法、Fail2ban、防火墙、ASLR、UID 0 账户、监听套接字数与容器数。
- **SSH 公钥授权审计**（`security_ssh_key_audit`）：列出 root 与各家目录的 authorized_keys 文件权限与公钥指纹，不打印完整公钥内容。
- **SUID/SGID 文件审计**（`security_suid_audit`）：列出根文件系统前 150 项。
- **定时任务审计**（`security_scheduled_audit`）：只读列出 cron 目录与 systemd timers，不执行或删除任务。

### 行为变化

- 安全管理菜单从 5 项变为 21 项，菜单层级加深一级：Fail2ban 功能入口由“主菜单 → 安全管理”变为“主菜单 → 安全管理 → SSH 防爆破管理（Fail2ban）”。
- 主菜单本身无变化（仍为 10 项）。

## 1.3.0

新增安全管理菜单与 Fail2ban SSH 防爆破全套功能（纯新增，无既有逻辑改动）。

### 新增

- **安全管理**（全新模块）：主菜单新增第 10 项“安全管理”，`security_menu` 内含 SSH 防爆破（Fail2ban）5 项功能。
- **Fail2ban 安装与 SSH jail 配置**（`ssh_protection_configure`）：可交互设置失败上限（默认 5，范围 1–20）、统计窗口（默认 10 分钟）、封禁时长（默认 60 分钟）与可信 IPv4 白名单，自动识别 SSH 监听端口，配置写入 `/etc/fail2ban/jail.d/utools-sshd.local`，校验失败自动回滚原配置；RPM 系仓库找不到 Fail2ban 时自动尝试启用 EPEL 后重试安装。
- **状态查看**（`ssh_protection_status`）：查看 Fail2ban 服务与 sshd jail 状态。
- **日志查看**（`ssh_protection_logs`）：查看最近 80 行 Fail2ban 日志（优先 journalctl，缺失时读 `/var/log/fail2ban.log`）。
- **解除封禁**（`ssh_protection_unban`）：按 IPv4 解除 sshd jail 封禁。
- **停用**（`ssh_protection_disable`）：停止并禁用 Fail2ban 服务（不卸载软件包）。
- **整数范围校验**（`valid_integer_range`）：供防爆破参数输入校验使用的辅助函数。

### 行为变化

- 主菜单输入提示由 `[0-9]` 改为 `[0-10]`。
- 内置自测新增 `valid_integer_range` 用例，自测通过文案增加“安全配置参数”字样。

## 1.2.0（基线）

主菜单 1–9 项：系统管理、磁盘管理、网络管理、软件管理、Docker 管理、服务管理、文件服务、推流服务、系统维护。

- **系统**：系统信息、软件源管理（apt/rpm 换源、备份与恢复）。
- **磁盘**：磁盘列表、分区、格式化、挂载、卸载、fstab 查看。
- **网络**：网络信息、网卡管理、静态 IP（含 Netplan 支持）、DNS 设置、路由管理、防火墙。
- **软件**：常用软件状态展示 + 分类入口（部分为展示/占位）。
- **Docker**：容器列表、启停、重启、日志、磁盘占用、清理；“Docker 安装”仅为占位提示。
- **服务**：基于 systemd 的服务状态、启动、停止、重启、启用、禁用。
- **文件服务**：FTP / Samba / NFS 三个占位提示，无实际功能。
- **推流**：SRS 占位菜单（安装项仅提示后续接入，其余为直接调用 docker 命令的简易实现）。
- **维护**：系统更新、清理缓存、查看 /var 占用、系统日志、重启、关机。
- **基础能力**：发行版识别（`detect_os`）、输入校验函数、内置自测（`UTOOLS_SELF_TEST=1`）、非 TTY 拒绝运行。
