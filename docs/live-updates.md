# 网页自动更新与轨迹快照

更新日期：2026-12-03。

## 两条更新链路

**记录与统计**：App 通过 `/api/sync/apple-workouts` 提交数据，数据库事务成功后即可被网页读取。可见网页每 15 秒请求 `/api/health` 的轻量版本标识；只有版本变化才获取跑步、比赛、路线目录和城市数据。全部请求成功且前后版本一致，才替换页面状态并重新统计。失败保留旧数据，下轮重试。返回标签页或网络恢复时立即检查，保留所选年月、列表展开数量和侧栏滚动位置。

**轨迹图片与路线集**：同步提交后，API 写入 `server/snapshot-queue/` 通知文件。systemd path 启动后台生成任务，等待 10 秒合并连续请求，然后生成路线集和全部路线缩略图。生成期间的新通知保留到下一轮；失败保留通知并在 60 秒后重试。每日北京时间 04:00 的 timer 继续兜底，服务器关机错过的定时任务在启动后补跑。

网页每分钟重新检查图片清单和路线集快照。记录可能先出现，图片生成期间显示“正在生成”。已打开旧版网页需要先载入新版一次，此后同步数据无需手动刷新。自动更新不会强制重置正在浏览的地图视角；已经打开的单条详情可重新进入以取得最新详情。

## 生成文件

| 文件 | 用途 |
| --- | --- |
| `dist/generated/atlas.json` | 超过 10km 的去重活动、统计元数据、预投影折线 |
| `dist/generated/thumbnails.json` | 路线 ID 到 SVG 文件名的映射 |
| `dist/generated/thumbnails/*.svg` | 首页与比赛共用的缩略图，按内容哈希命名 |

生成器只读数据库中已有的路线坐标，不恢复同步时裁去的起终点。使用最多 1200 个点、等比 Mercator 投影；缩略图包含起终点标记。先写完 SVG，再原子替换清单；失败保留上一份文件。旧哈希图片保留给已打开的网页使用，目前没有自动清理任务。

## 部署

标准 `server/deploy.sh` 安装以下单元：

- `running-archive-atlas.service`：运行 `python -m server.snapshot_refresh`。
- `running-archive-atlas.path`：监听非空通知目录。
- `running-archive-atlas.timer`：每日 `04:00:00 Asia/Shanghai` 运行。

API 以 `www-data` 运行，通知目录属于 `www-data:www-data`，权限 `2775`。API 只写通知，不需要静态目录写权限或执行 systemctl 的权限。生成服务负责写入 `dist/generated/`。

部署静态文件必须排除 `generated/`，防止本地旧数据覆盖服务器快照；同步 server 目录必须排除 `snapshot-queue/`，防止删除未处理通知。标准部署脚本已配置两项排除。

标准脚本仍会迁移生成数据；仅发布网页和 API 代码时，应使用有备份的定向发布，不能为更新界面而用过期本地数据重建生产数据库。

## 检查与手动更新

在服务器执行：

```bash
systemctl status running-archive-atlas.path running-archive-atlas.timer
systemctl list-timers running-archive-atlas.timer
journalctl -u running-archive-atlas.service -n 50 --no-pager
systemctl start running-archive-atlas.service
```

service 为 oneshot，成功后显示 inactive 属于正常情况；应检查 Result、日志和文件更新时间。生成失败先检查数据库可读性、磁盘空间、生成目录权限；通知持续堆积时同时检查 path 是否启用。同步响应成功但未生成时，查看 API 日志是否出现通知写入错误，日定时任务仍会兜底。

本地生成：

```bash
python3 -m server.build_atlas --output assets/generated/atlas.json
python3 -m server.build_thumbnails --output assets/generated/thumbnails.json
```

`assets/generated/`、队列、SQLite 数据库和部署备份都不提交 Git。`.env.local` 可通过 `RUNNING_API_TARGET` 指定本地 API 地址；默认使用 8000 端口。

## 验证

后端使用 Python 3.10 或以上版本，在隔离虚拟环境安装测试依赖：

```bash
python3 -m pip install -r server/requirements-test.txt
```

```bash
npm run test:web
python3 -m unittest discover -s tests -p 'test_*.py'
npm run build
bash -n server/deploy.sh
```

测试覆盖统计口径、版本不变时避免重复拉取、更新失败保留原状态、请求合并、生成期间新通知不丢失、失败保留通知、原子快照写入和等比轨迹投影。生产验证使用真实数据库和只触发生成的通知，不插入虚假运动记录。

## 2026-10-26：手机同步 HTTP 500 修复

生产日志中 10 月 23、24 日的上传失败为
`AttributeError: 'AppleWorkoutSync' object has no attribute 'intervals'`。
同步路由已读取训练段，但生产 `schemas.py`、`models.py` 和 `routes` 表仍缺少对应字段。
请求已经通过鉴权，在数据库提交前失败；此类异常会回滚事务。

修复定向发布了配套模型及字段升级。`server/schema_upgrade.py` 只为已有
`routes` 表添加可空的 `intervals JSON` 列，不读取生成数据，不删除或重建记录。
API 启动和完整数据迁移共用该升级函数；升级检查放在 `BEGIN IMMEDIATE` 事务内，
重复执行及多个 API worker 同时启动均安全。升级失败时启动直接失败，避免继续运行不兼容模型。
标准部署脚本在重启后检查实际运行的 OpenAPI 请求模型是否包含 `intervals`。
发布同步功能时必须一起检查请求模型、ORM 模型和表结构，不能只复制路由文件。

> 2026-12-03 起列升级并入 `server/race_classifier.py` 的 `ensure_schema_columns`，
> 同时覆盖 `routes.intervals`、`run_records.race_excluded` 与 `races.customized`；
> 旧的 `server/schema_upgrade.py` 已移除。API 启动、完整迁移和管理 CLI 共用该函数，
> 并发添加同一列时以第二次 `PRAGMA table_info` 校验结果为准。

此次发布先在数据库隔离副本上验证，再停止 API、使用 SQLite backup 接口备份、
替换配套代码并启动服务；未执行生成数据重建。生产备份位于
`/opt/running-archive/backups/sync-schema-20261026-234133/`，包含原数据库、旧代码及前后数据校验结果。
无需为本次修复更换手机令牌或重装 App，失败记录可重新上传。

验证结果：本地及生产依赖版本下均通过 19 项后端测试，其中新增 8 项覆盖旧库升级、
并发升级、实际 API 启动、训练段持久化、重复同步、旧客户端无训练段、无轨迹上传、
鉴权及失败事务回滚。数据库副本完成升级后网页读取正常；上线后 342 条路线、362 条
跑步记录、11 条比赛以及个人资料、城市边界的原字段校验值均不变。
真实服务及公网 HTTPS 入口的带鉴权空批次请求返回预期 422，验证认证和路由可用且不写入虚假记录。
随后北京时间 23:42:38–23:42:39 收到 3 次真实同步请求，均返回 200，路线和跑步记录分别
增加至 345、365 条，最新 HealthKit 跑步日期为 2026-10-26，3 条路线保存了训练段。
23:43:07 网页快照生成成功，通知队列已清空，确认上传、入库与快照更新链路恢复。

## 2026-12-03：赛事管理、自动归类与海拔计算

新增网页赛事管理页 `/#/manage`：使用 `RUNNING_SYNC_TOKEN` 登录后可自动识别未归类比赛、
手动晋级/降级、创建/编辑/删除比赛，并在比赛与跑步列表间筛选。令牌默认仅存于当前标签页。
自动归类只把上午开始的 41–44km / 20–23km 跑步提升为比赛；手动降级会写入
`run_records.race_excluded`，后续同步不会再次提升同一条跑步。

服务端新增 `/api/admin/*`（Bearer `RUNNING_SYNC_TOKEN`）：`verify`、跑步增删改、
`races/auto-classify`、`runs/{id}/promote`、`races/{id}/demote` 及比赛增删改。
这些写操作在成功后请求快照刷新；自定义比赛（`races.customized`）在完整迁移重建时保留，
不会因生成的 JS 数据覆盖而丢失。同步入库也会按同一规则自动补建比赛并维护标题、城市与 PB。

海拔爬升改为优先读取 HealthKit 运动的 `HKMetadataKeyElevationAscended`；缺失时对路线海拔
做中值/均值平滑并用 2m 滞回累计，减少 GPS 抖动造成的虚高。iOS 端与网页同步使用同一口径，
但历史记录不会自动重算，除非重新同步或手动执行迁移工具。

验证：本地后端 26 项 unittest、网页 18 项测试、25 组 iOS 回归与 Vite 构建通过。
新增赛事管理尚未在真实生产库执行写入；上线前应在数据库副本演练 `promote`/`demote`、
`ensure_schema_columns` 与快照刷新，并确认 `/api/admin/*` 只暴露在 HTTPS 与令牌保护下。
