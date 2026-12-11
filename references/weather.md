# 沿途天气核查（高德天气接口 + Open-Meteo 交叉核验）

路线算完后如果用户要「出发那几天天气怎么样」，或者要给出出发时间建议，走这套。核心是**两个源各管一半**：高德（中央气象台）管相态和官方口径，Open-Meteo 管逐小时和能见度。

## 一、取日规则（先定查哪天，再谈怎么查）

| 用户说法 | 查哪天 |
|:--|:--|
| 没说日期 | **次日**。今天 11 号就查 12 号，输出里注明「按明天 12-12 查的」 |
| 明确日期（「后天」「13 号」「下周一」） | 对应那天，先把相对日期换算成 YYYY-MM-DD |
| 「这周末」「这几天」 | 落到具体日期，必要时逐日都查，横向比 |
| 目标日期 > 4 天 | **不调高德**，转 websearch 联网，并说明高德只覆盖 4 天 |

不要因为用户没提天气就跳过；也不要在超窗时用高德硬查出个空结果。

## 二、配额与限流（个人 Key 控制台实测）

| 服务 | 月配额 | 并发 | 用不用省 |
|:--|--:|--:|:--|
| 驾车/骑行/步行/公交路径规划 | 不限（null） | 3 | 不用省 |
| 地理编码 | **150000** | 3 | 宽松，注意别循环跑 |
| 逆地理编码 | 不限 | 3 | 不用省 |
| 关键字搜索 / 周边搜索 / ID 查询 / 输入提示 | 不限 | 3 | 不用省 |
| 多边形搜索 | **5000** | 3 | 要省 |
| **天气预报** | **5000** | 3 | **要省**：≈166 次/天，一次任务 10 城就用掉 10 次 |
| 坐标转换 / 行政区域 / IP 定位 / 静态地图 | 不限 | 3 | 不用省 |
| JS 地图图面初始化 | 1500000 | 10 | 与本技能无关 |
| 智能硬件定位 | 0 | 0 | 未开通 |

由此得出的两条纪律：

1. **天气只查一次**。同一批城市同一天不要重复调；先把日期、沿线城市定死，再一口气抓完。
2. **adcode 从路线返回值里拿，不要用逆地理编码去反推途经城市**。`v5/direction/driving` 的 `show_fields=cities` 已经给了 `steps[].cities[].adcode`，白算一遍纯浪费（虽然逆地理编码不限量，但慢且无必要）。终点区县例外：route 只到地市，区县要靠一次 regeo 补。

## 三、高德天气接口

`v3/weather/weatherInfo`，和高德其它 Web 服务同一个 key，**不需要额外开通**。

### 预报（未来 4 天）

```
https://restapi.amap.com/v3/weather/weatherInfo?key=<key>&city=<adcode>&extensions=all
```

返回结构（已实测）：

```
forecasts[0].city        "某市"
forecasts[0].adcode      "411500"
forecasts[0].reporttime  "<抓取时间>"
forecasts[0].casts[]     定长 4 条，每天一条
  date / week
  dayweather / nightweather      中文天气现象，如「雨夹雪」「大雪」「中雨」
  daytemp / nighttemp            整数摄氏度
  daytemp_float / nighttemp_float
  daywind / nightwind / daypower / nightpower    风向、风力「1-3」级
```

### 实况

```
https://restapi.amap.com/v3/weather/weatherInfo?key=<key>&city=<adcode>&extensions=base
```

```
lives[0].city / weather（现象）/ temperature / winddirection / windpower
lives[0].humidity / reporttime
```

判断当天能不能走、有没有雾，先看 `lives[0].weather`——实况出现「雾」「霾」比预报更有价值。

### 硬性要点

1. **`city` 用 6 位 adcode，不是城市名**。城市名偶尔也能过，但 adcode 稳定。段落沿线取地级市，终点乡镇取区县。
2. **区县级 adcode 也有 4 天预报**，不是只有市级。实测区县级代码（如 4xxxxx）正常返回，所以不必退到地级市凑数。
3. **只到市级/区县级行政点，没有逐小时、没有降水量、没有能见度、没有坐标**。想知道「上午 9 点过某座城市时雨多大」它答不了。
4. **只有 4 天**。问第 5 天以后没有数据，直接说没有，不要拿别的源冒充官方口径。
5. `status=0` 偶发（限流/瞬时失败），隔 300～500 ms 重试一次即可，不要当成「高德不支持天气」——这个误判过。

## 四、Open-Meteo（补逐小时与能见度）

免费、无 key、支持一次多坐标、按经纬度取点，正好补高德缺的那一半。

```
https://api.open-meteo.com/v1/forecast
  ?latitude=30.27,31.23,32.06
  &longitude=104.07,106.55,108.94
  &daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,
         precipitation_probability_max,wind_speed_10m_max,wind_gusts_10m_max,visibility_max
  &hourly=precipitation,precipitation_probability,temperature_2m,visibility,wind_gusts_10m
  &timezone=Asia/Shanghai&start_date=YYYY-MM-DD&end_date=YYYY-MM-DD
```

多组经纬度用逗号拼接，返回是一个数组，顺序与入参一致。常用 weather_code 对照：

| code | 含义 | code | 含义 |
|--:|:--|--:|:--|
| 45 / 48 | 雾 / 雾凇 | 71 / 73 / 75 | 小 / 中 / 大雪 |
| 51 / 53 / 55 | 小 / 中 / 大毛毛雨 | 80 / 81 / 82 | 小 / 中 / 强阵雨 |
| 61 / 63 / 65 | 小 / 中 / 大雨 | 85 / 86 | 小 / 大阵雪 |

## 五、两个源怎么用（不许只用其中一个）

- **相态（雨/雨夹雪/雪）和官方口径 → 取高德**。实测同一天同一地，Open-Meteo 给「小雨、0.4~2.1 ℃」，高德给「雨夹雪、0~1 ℃」。**冲突时取更保守的那份**，因为要用户开车。
- **逐小时、时段选择、能见度、阵风 → 取 Open-Meteo**。用它排出「几点过哪个城市、那会儿雨多大、能见度多少」。
- **两个源都不给权威路面状况**。气温在 0 ℃ 上下且有降水时，一律按「桥面/背阴路面可能薄冰或雨夹雪」提示，这是路况常识，不是预报。
- 高德给的是「白天/夜间」二段，节律粗。用 Open-Meteo 的逐小时去补「白天里哪几小时最差」，但**不要把逐小时的气温当成相态依据**。

## 六、现成脚本

`scripts/route-weather.ps1` 把上面这些串成一条命令：

```powershell
.\.agents\skills\amap-route\scripts\route-weather.ps1 `
  -Origin <起点lon,lat> -Dest <终点lon,lat> `
  -Date <YYYY-MM-DD> -Waypoints <途经点lon,lat>
```

参数：`-Origin/-Dest` 必填（`lon,lat`）；`-Date` 必填 `YYYY-MM-DD`；`-Waypoints` 钉死推荐走廊；`-PathIndex` 选第几条备选（默认 0）；`-Strategy` 默认 32；`-SkipOpenMeteo` 跳过交叉核验；`-Json` 输出结构化结果。

它做的事：

1. v5 路线 → 从 `steps[].cities` 抽 adcode（0 额外调用）→ regeo 补终点区县（1 次）
2. 先查第一段，若目标日期不在返回的 4 天里 → 打印窗口并 **exit 2**，提示改 websearch
3. 串行查各城（350 ms 间隔），输出城市/adcode/白天/夜间/气温/风
4. 自动对 Open-Meteo 交叉核验，相态冲突标 `CONFLICT`

实测输出里，中间两个城市会被标成 `CONFLICT`——高德说夜里雨夹雪、Open-Meteo 说纯雨，这正是需要取保守的场景。

## 七、输出方式

沿线按通过时段列表，每行给：路段 / 通过时段 / 天气 / 气温 / 能见度 / 阵风。表头注明数据来源（高德=中央气象台，Open-Meteo=ECMWF/ICON）。

必须单独写的风险项：

1. **终点段低温**。末段县乡道弯多、无路灯，气温趋近 0 ℃ 且有降水 → 薄冰风险，要求天亮时走完。
2. **低能见度**。能见度 2～3 km 加大雨，跟车距离翻倍、别开远光；雾天还要提示高速可能限行。
3. **侧风**。跨江跨河大桥段阵风 35 km/h 以上要提。
4. **雪后次日**。如果到达日之后一天转雪，明确说「次日不建议再走」，别让用户以为第二天更好。

用户如果问「哪天走最好」，把出发日前后各 2 天拉出来横向比，给一张小表 + 一句结论，不要只答出发那天。
