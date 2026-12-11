# route-weather.ps1 — 按路线自动抓沿线天气（高德 adcode + 4 天窗口校验）
#
# 用法：
#   .\route-weather.ps1 -Origin <起点lon,lat> -Dest <终点lon,lat> -Date <YYYY-MM-DD>
#   .\route-weather.ps1 -Origin ... -Dest ... -Date <YYYY-MM-DD> -Waypoints <途经点lon,lat>
#
# 行为：
#   1. v5 驾车 route（strategy 32）带 show_fields=cities，直接拿 steps[].cities 里的 adcode
#   2. 串行查 v3/weather/weatherInfo（间隔 350ms，满足 3 QPS）
#   3. 若目标日期不在高德返回的 4 天里 → 报错退出码 2，并提示改用联网检索
#   4. 顺带对比 Open-Meteo（免 key），两源相态冲突时标 CONFLICT，取保守
#
# 退出码：0 成功；2 目标日期超出高德 4 天窗口；3 其它失败

param(
  [Parameter(Mandatory=$true)][string]$Origin,
  [Parameter(Mandatory=$true)][string]$Dest,
  [Parameter(Mandatory=$true)][string]$Date,
  [string]$Waypoints = '',
  [string]$Strategy = '32',
  [int]$PathIndex = 0,
  [switch]$SkipOpenMeteo,
  [switch]$Json
)

[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

# --- key：优先环境变量 AMAP_KEY，其次当前目录 .env ---
$key = $env:AMAP_KEY
if (-not $key) {
  $p = Join-Path (Get-Location) '.env'
  if (Test-Path $p) {
    $m = Select-String -Path $p -Pattern 'AMAP_KEY\s*=\s*(\S+)'
    if ($m) { $key = $m.Matches[0].Groups[1].Value }
  }
}
if (-not $key) { Write-Error 'AMAP_KEY 未找到（.env 或环境变量）'; exit 3 }

if ($Date -notmatch '^\d{4}-\d{2}-\d{2}$') { Write-Error "Date 需为 YYYY-MM-DD：$Date"; exit 3 }

# --- 1. 路线 + 沿线城市 adcode（零额外调用） ---
$u = "https://restapi.amap.com/v5/direction/driving?key=$key&origin=$Origin&destination=$Dest&strategy=$Strategy&cartype=0&show_fields=cost,cities"
if ($Waypoints) { $u += "&waypoints=$Waypoints" }
$route = Invoke-RestMethod $u
if (-not $route.route.paths -or $route.route.paths.Count -eq 0) { Write-Error '路线无返回'; exit 3 }
$path = $route.route.paths[$PathIndex]
if (-not $path) { $path = $route.route.paths[0] }

$stops = New-Object System.Collections.Generic.List[object]
$seen  = New-Object System.Collections.Generic.HashSet[string]
foreach ($st in $path.steps) {
  foreach ($c in $st.cities) {
    if ($c.adcode -and $seen.Add($c.adcode)) {
      $stops.Add([pscustomobject]@{ adcode = $c.adcode; city = $c.city })
    }
  }
}
if ($stops.Count -eq 0) { Write-Error 'route 未返回 cities，检查 show_fields'; exit 3 }

# 补目的地区县：route 的 cities 只到地市，终点的区县要靠逆地理编码补一次
Start-Sleep -Milliseconds 350
$re = Invoke-RestMethod "https://restapi.amap.com/v3/geocode/regeo?key=$key&location=$Dest&extensions=base"
if ($re.regeocode -and $re.regeocode.addressComponent -and $re.regeocode.addressComponent.adcode) {
  $da = $re.regeocode.addressComponent.adcode
  if ($da -and -not $seen.Contains($da)) {
    $dn = $re.regeocode.addressComponent.district
    $stops.Add([pscustomobject]@{ adcode = $da; city = $dn; isDest = $true })
  }
}

# --- 2. 先查第一段，校验 4 天窗口 ---
function Get-Forecast($adcode) {
  $wu = "https://restapi.amap.com/v3/weather/weatherInfo?key=$key&city=$adcode&extensions=all"
  for ($i = 0; $i -lt 2; $i++) {
    $r = Invoke-RestMethod $wu
    if ($r.status -eq '1' -and $r.forecasts) { return $r.forecasts[0] }
    Start-Sleep -Milliseconds 500
  }
  return $null
}

$first = Get-Forecast $stops[0].adcode
if (-not $first) { Write-Error '天气接口无返回（status=0），稍后重试'; exit 3 }
$window = @($first.casts | ForEach-Object { $_.date })
if ($window -notcontains $Date) {
  Write-Host "[OUT_OF_WINDOW] 高德预报窗口：$($window -join ' / ')，目标日期 $Date 不在其中。"
  Write-Host "高德天气只有未来 4 天，超出窗口请改用联网检索（websearch），不要用高德硬查。"
  exit 2
}

# --- 3. 串行补齐其余城市 ---
$rows = New-Object System.Collections.Generic.List[object]
$today = $window[0]
foreach ($s in $stops) {
  $f = if ($s.adcode -eq $stops[0].adcode) { $first } else {
    Start-Sleep -Milliseconds 350
    Get-Forecast $s.adcode
  }
  if (-not $f) { Write-Warning "取不到 $($s.city) 的预报"; continue }
  $c = $f.casts | Where-Object { $_.date -eq $Date } | Select-Object -First 1
  if (-not $c) { Write-Warning "$($s.city) 缺 $Date"; continue }
  $rows.Add([pscustomobject]@{
    adcode    = $s.adcode
    city      = $s.city
    date      = $Date
    day       = $c.dayweather
    night     = $c.nightweather
    tmin      = [int]$c.nighttemp
    tmax      = [int]$c.daytemp
    wind      = "$($c.daywind)$($c.daypower)级"
    source    = 'amap/CMA'
  })
}

# --- 4. Open-Meteo 交叉核验（按城市名补坐标） ---
if (-not $SkipOpenMeteo) {
  try {
    $cu = "https://restapi.amap.com/v3/geocode/geo?key=$key&address="
    $pts = @()
    foreach ($r in $rows) {
      Start-Sleep -Milliseconds 350
      $g = Invoke-RestMethod ($cu + [uri]::EscapeDataString($r.city))
      if ($g.geocodes -and $g.geocodes.Count -gt 0) {
        $ll = $g.geocodes[0].location.Split(',')
        $pts += [pscustomobject]@{ row = $r; lon = $ll[0]; lat = $ll[1] }
      }
    }
    if ($pts.Count -gt 0) {
      $lats = ($pts | ForEach-Object { $_.lat }) -join ','
      $lons = ($pts | ForEach-Object { $_.lon }) -join ','
      $ou = "https://api.open-meteo.com/v1/forecast?latitude=$lats&longitude=$lons" +
            "&daily=weather_code,precipitation_sum,precipitation_probability_max,temperature_2m_min,temperature_2m_max" +
            "&timezone=Asia%2FShanghai&start_date=$Date&end_date=$Date"
      $om = Invoke-RestMethod $ou
      $omArr = @($om)
      if ($omArr.Count -eq 1 -and $pts.Count -eq 1) { $omArr = @($omArr[0]) }
      for ($i = 0; $i -lt $pts.Count -and $i -lt $omArr.Count; $i++) {
        $d = $omArr[$i].daily
        if (-not $d) { continue }
        $pts[$i].row | Add-Member -NotePropertyName om_code   -NotePropertyValue $d.weather_code[0] -Force
        $pts[$i].row | Add-Member -NotePropertyName om_precip -NotePropertyValue $d.precipitation_sum[0] -Force
        $pts[$i].row | Add-Member -NotePropertyName om_tmin   -NotePropertyValue $d.temperature_2m_min[0] -Force
        $pts[$i].row | Add-Member -NotePropertyName om_tmax   -NotePropertyValue $d.temperature_2m_max[0] -Force
        # 相态保守判定：高德说雪/雨夹雪而 Open-Meteo 说雨 → CONFLICT
        $amapSnow = ($pts[$i].row.day + $pts[$i].row.night) -match '雪'
        $omSnow   = ($d.weather_code[0] -in 71,73,75,77,85,86)
        if ($amapSnow -ne $omSnow) {
          $pts[$i].row | Add-Member -NotePropertyName conflict -NotePropertyValue 'YES' -Force
        }
      }
    }
  } catch {
    Write-Warning "Open-Meteo 交叉核验失败（不影响主结论）：$($_.Exception.Message)"
  }
}

# --- 5. 输出 ---
if ($Json) {
  [pscustomobject]@{
    route   = @{ distance_km = [math]::Round([double]$path.distance/1000,1); duration_min = [math]::Round([double]$path.cost.duration/60); tolls = [double]$path.cost.tolls }
    window  = $window
    stops   = $rows
  } | ConvertTo-Json -Depth 5
  exit 0
}

"[HIGH] route: {0:N1}km {1:N0}min toll={2}元  stops={3}" -f ([double]$path.distance/1000),([double]$path.cost.duration/60),[double]$path.cost.tolls,$rows.Count
"[HIGH] 高德预报窗口: $($window -join ' / ') ; 查询日期: $Date"
""
"{0,-10} {1,-8} {2,-6} {3,-6} {4,-8} {5,-10} {6}" -f '城市','adcode','白天','夜间','气温','风','交叉核验'
"{0,-10} {1,-8} {2,-6} {3,-6} {4,-8} {5,-10} {6}" -f '----','------','----','----','----','--','--------'
foreach ($r in $rows) {
  $t = "{0}~{1}C" -f $r.tmin,$r.tmax
  $chk = if ($r.conflict -eq 'YES') {
    "CONFLICT om:$($r.om_code) $($r.om_tmin)~$($r.om_tmax)C $($r.om_precip)mm"
  } elseif ($r.om_code -ne $null) {
    "ok om:$($r.om_code) $($r.om_precip)mm"
  } else { '-' }
  "{0,-10} {1,-8} {2,-6} {3,-6} {4,-8} {5,-10} {6}" -f $r.city,$r.adcode,$r.day,$r.night,$t,$r.wind,$chk
}
""
"[HIGH] 冲突判定规则：取保守（高德说雨夹雪/雪时以高德为准）"
