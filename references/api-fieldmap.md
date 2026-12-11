# 高德 Web 服务接口字段与坑

## 地理编码

`GET restapi.amap.com/v3/geocode/geo?key=&address=&city=`

返回 `geocodes[]`，关键字段：

| 字段 | 说明 |
|:--|:--|
| `location` | `经度,纬度`（GCJ-02） |
| `level` | 匹配级别：`门牌号` > `兴趣点` > `住宅区` > `乡镇` > `村庄` > `道路`；只有 `道路` 级不可直接用于长途规划（只定位到路中线），`乡镇`/`村庄` 级精度够用 |
| `formatted_address` | 规范化地址 |

`status=1` 才是成功，`count=0` 表示未匹配。

## POI 搜索（校正起点用）

`GET restapi.amap.com/v3/place/text?key=&keywords=&city=&citylimit=true`

返回 `pois[]`：`name` / `address` / `location` / `adname`。同名小区常有东西南北区多个条目，按用户描述选。

## 驾车路径规划 v5

`GET restapi.amap.com/v5/direction/driving`

| 参数 | 值 | 说明 |
|:--|:--|:--|
| `origin` / `destination` | `lon,lat` | 必填 |
| `strategy` | 见下表 | 默认 32 |
| `cartype` | 0 燃油 / 1 纯电 / 2 插混 | 影响收费与限行 |
| `waypoints` | `lon,lat;lon,lat` | **分号分隔，不是竖线**；最多 16 个。竖线 `\|` 会被**静默忽略**——不报错，返回的路线看着正常但不经过任何途经点 |
| `show_fields` | `cost,cities,navi` | **不传 `cost` 就拿不到收费** |
| `plate` | 车牌号 | 规避限行路段 |
| `avoidpolygons` | 区域坐标串 | 避让施工/禁行 |

### strategy 枚举（实测行为）

| 值 | 含义 | 实测特征 |
|:--|:--|:--|
| 0 | 速度优先 | 常与 32 同结果 |
| 1 | 费用优先 | 可能返回 **0 元**全国道方案 |
| 2 | 常规最快 | 单条 |
| 32 | 高德推荐 | 默认，返回 1～3 条 |
| 33 | 躲避拥堵 | 常与 32 完全一致 |
| 34 | 高速优先 | 常与 32 一致 |
| 35 | 不走高速 | 可能返回 **0 条** |
| 36 | 少收费 | 单条，常是 9 元级全国道 |
| 38 | 速度最快 | 常与 32 一致 |

**结论**：32/33/34/38 结果高度重合，跑一档即可代表；真正拉开差距的是 1 / 35 / 36。`paths` 数量为 0 时不要当故障，是该策略下无可行方案——**但先排除限频**，见下方错误码。

### 错误码与限频（`status=0` 时必看 `infocode`）

| infocode | info | 含义 | 处理 |
|:--|:--|:--|:--|
| 10000 | OK | 成功 | — |
| 10001 | INVALID_USER_KEY | key 无效/类型错（需 Web 服务类型） | 换 key，别重试 |
| 10003 | DAILY_QUERY_OVER_LIMIT | 当日额度用尽 | 停，次日再跑 |
| 10004 | ACCESS_TOO_FREQUENT | 单位时间访问过多 | 隔 1～2 秒重试 |
| 10009 | USERKEY_PLAT_NOMATCH | key 平台与服务不匹配 | 换 Web 服务 key |
| 10021 | CUQPS_HAS_EXCEEDED_THE_LIMIT | **并发超限**，该策略返回空 `paths` | 隔 1～2 秒**重试同一策略**，不许跳过 |
| 10044 | USER_DAILY_QUERY_OVER_LIMIT | 个人 key 日配额耗尽 | 停 |
| 20003 | UNKNOWN_ERROR | 偶发 | 重试 1 次，仍失败如实报 |

**关键**：限频返回的空 `paths` 和「该策略无可行方案」在字段上无法区分，只能靠 `infocode`。串行调用 + 每次间隔 0.3～0.35 秒是本 key 的稳妥值，不用按 1.2 秒那么保守。

### 返回结构（v5）

```
route.paths[]            ← 数组，1~3 条，必须全遍历
  distance              总距离（米）
  cost.duration         总耗时（秒）
  cost.tolls            总收费（元）
  cost.toll_distance    收费路段长度（米）
  cost.traffic_lights   红绿灯数
  steps[]
    instruction         导航指令全文
    road_name           ← 道路名，字段名是 road_name 不是 road
    step_distance       本段距离（米）
    cost.tolls          本段分配值（非累计，勿单段报数）
    cost.duration
    cities[]            本段所在城市，含 adcode/city/districts
    navi.action         转向动作
```

`route.cities` 在 v5 驾车里常为 `null`，途经城市要从 `steps[].cities` 聚合。

## 距离测量

`GET restapi.amap.com/v5/direction/distance?...&type=1`

`type`：0 直线 / 1 驾车 / 3 步行。用于快速估里程，不做收费。

## 天气（出发前可查）

`GET restapi.amap.com/v3/weather/weatherInfo?key=&city=<6位adcode>&extensions=all`

`extensions=base` 实时实况，`all` 为**未来 4 天**预报（白天/夜间现象 + 气温 + 风力）。只到区县级、无逐小时，月配额 5000。完整用法见 `weather.md`。

## 校验基准（量级判断，不是硬标准）

- 高速费 **0.45～0.5 元/km** 是平原常态；超过 **0.6 元/km** 通常含跨江跨湖桥隧专项加收。
- 收费里程 ÷ 总里程 低于 **0.85** → 说明有大量落地段，要查是哪一段。
- 总收费 = 各段 `cost.tolls` 累加；对不上说明返回被截断。
