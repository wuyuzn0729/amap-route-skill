# amap-route

一个给 AI Agent 用的高德自驾路线比价技能。核心不是「帮你查路线」，而是**把导航 App 不展示的那条更便宜的路算出来，并教你怎么在 App 里把它钉回来**。

实测案例：同一条约 600 km 的跨省长途，导航首推 606.6 km / 342 元，枚举出的备选 606.9 km / 239 元。**里程几乎一样，多花 103 元只买到一个「推荐」标签。**

## 它在解决什么问题

高德 App 的备选路线按「几何差异最大化」筛选：从候选里挑彼此最不像的两条，相似度高的那条被淘汰。所以——**便宜的方案常常不在 App 里，不是因为它贵，是因为它长得太像首推**。

API 侧不受这个限制。`/v5/direction/driving` 返回的 `route.paths` 是 1~3 条，`paths[1]` 里经常躺着省一百多块的那条。把它找出来只是第一步，还要在 App 里用「途经点」把它钉住，否则导航照样把你带回贵的路。

## 能力清单

- **起点精确化**：`level=道路` 时补 POI 搜索，避免只定位到路中线
- **多策略枚举**：`strategy` 跑 32 / 1 / 35 / 36，`paths` 全部遍历，不取第一条就完事
- **费用自校验**：`steps[].cost.tolls` 逐段累加对上 `cost.tolls`，差值 < 2 元才算可信
- **走廊归组比价**：按途经城市分簇，同走廊比费率，跨走廊按「差额 ÷ 多用分钟 × 60」折成时薪
- **途经点选点**：从省钱方案的 polyline 上找分歧段的中段服务区，零绕行复现
- **沿线天气**：高德（相态/官方口径）+ Open-Meteo（逐小时/能见度）双源，冲突取保守
- **App 落地**：手动途经点的三级递进方案 + URI 唤起 + 分段导航兜底

## 目录

```
SKILL.md                      技能主体（14 条硬约束 + 六步主流程）
references/api-fieldmap.md    v5 参数表、返回字段树、infocode 错误码
references/app-vs-api.md      App 筛选机制、URI API 限制、实测失效案例
references/weather.md         取日规则、配额表、双源核验规则
scripts/route-weather.ps1     一条命令抓沿线天气
```

## 安装

把整个目录放进你的 Agent 技能目录即可，例如：

```bash
# Claude Code / OpenCode / 类似的本地 Agent
mkdir -p .agents/skills
git clone https://github.com/<you>/amap-route-skill .agents/skills/amap-route
```

技能会被该目录下的 `AGENTS.md` / `SKILL.md` 机制自动加载。

## 准备

1. 到 [高德开放平台](https://lbs.amap.com) 注册，完成个人实名认证
2. 控制台 → 应用管理 → 创建应用 → 添加 Key
3. **服务平台必须选「Web 服务」**。选成 Web端(JS API) / Android / iOS 会报 `INVALID_USER_KEY` 或 `USERKEY_PLAT_NOMATCH`
4. 把 Key 放进环境变量 `AMAP_KEY`，或写在本地 `.env`（**不要提交进 git**）

额度：驾车路径规划不限量；地理编码 15 万/月；天气预报 5000/月；并发 3 QPS。一次完整比价约 10~15 次调用。

验证是否调通：

```bash
curl "https://restapi.amap.com/v3/geocode/geo?key=$AMAP_KEY&address=杭州市西湖区"
# 返回 "status":"1" 就是通了
```

## 快速开始

```
帮我规划一次长途自驾，起点和终点是 XXX 和 YYY，后天出发。
```

Agent 会按 `SKILL.md` 的六步走：定位 → 枚举 → 走廊归组 → 途经点测算 → 天气核查 → 输出方案 + App 卡点。

## 需要什么环境

能跑代码的 Agent（Claude Code、Codex CLI、OpenCode 之类），或者你自己会 curl / Python / PowerShell。**网页版对话助手做不了**——它没有「循环调接口 + 批量算 + 加途经点验证」的能力。

## 三条最容易踩的坑

| 坑 | 表现 | 处理 |
|:--|:--|:--|
| `waypoints` 用竖线 `\|` 分隔 | 不报错，路线看着正常，但根本没经过途经点 | 分隔符必须是分号 `;` |
| `infocode=10021` | `paths` 返回空 | 并发限频，隔 1~2 秒重试同一策略，别当成「无解」 |
| 取 `path.duration` | KeyError | `duration` 在 `cost` 里，path 根级没有 |

## 免责

所有数据来自高德开放平台与 Open-Meteo 的公开接口，仅供出行参考。实际路况、费率、限行政策会变，**途经点必须每次自己实测**——参考文档里的成功卡点只能当候选，不能当结论。过路费以收费站实收为准。

## License

MIT
