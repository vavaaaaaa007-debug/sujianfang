-- 速剪坊导入
-- 达芬奇里：先打开要放进去的时间线，再点 工作区 → 脚本 → 速剪坊导入
-- 把「速剪坊」里审核通过的视频，按系列、按序号接到当前时间线的末尾。
-- 素材放进和时间线同名的素材箱（没有就放在当前素材箱）。
-- 由「速剪坊」软件自动安装和更新，不需要手动修改。

local TAG = "[速剪坊] "
local IS_WIN = package.config:sub(1, 1) == "\\"
local DIR, DATA, DONE, LOGF
if IS_WIN then
  -- Windows：达芬奇的 Lua 打不开带中文的路径，所以数据放在只有英文的文件夹里
  DIR = (os.getenv("APPDATA") or "") .. "\\AnimQuickReview\\"
  DATA = DIR .. "resolve-import.lua"
  DONE = DIR .. "resolve-import-done.lua"
  LOGF = DIR .. "resolve-import-log.txt"
else
  local HOME = os.getenv("HOME") or ""
  DIR = HOME .. "/Library/Application Support/动画快审/"   -- 软件改名为「速剪坊」，数据文件夹沿用旧名
  DATA = DIR .. "达芬奇导入.lua"
  DONE = DIR .. "达芬奇导入_已导入.lua"
  LOGF = DIR .. "达芬奇导入日志.txt"
end

do local f = io.open(LOGF, "w"); if f then f:write(os.date("%Y-%m-%d %H:%M:%S") .. "\n"); f:close() end end
local _print = print
local function print(...)
  local t = {}
  for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end
  local line = table.concat(t, "\t")
  pcall(_print, line)
  local f = io.open(LOGF, "a"); if f then f:write(line .. "\n"); f:close() end
end

local function g(name)
  local ok, v = pcall(rawget, _G, name)
  if ok and v ~= nil then return v end
  if type(getfenv) == "function" then
    ok, v = pcall(function() return getfenv(0)[name] end)
    if ok then return v end
  end
  return nil
end

local function get_resolve()
  local app = g("resolve")
  if app ~= nil then return app end
  local ctor = g("Resolve")
  if type(ctor) == "function" then
    local ok, v = pcall(ctor)
    if ok and v ~= nil then return v end
  end
  local fu = g("fusion") or g("fu")
  if fu ~= nil then
    local ok, v = pcall(function() return fu:GetResolve() end)
    if ok and v ~= nil then return v end
  end
  return nil
end

-- 达芬奇返回的列表有时是 {对象,...}，有时是 {[对象]=数字}，统一成对象数组
local function nameOf(x)
  local ok, n = pcall(function() return x:GetName() end)
  if ok and type(n) == "string" then return n end
  return nil
end
local function objs(t)
  local o = {}
  for k, v in pairs(t or {}) do
    if nameOf(v) then o[#o + 1] = v elseif nameOf(k) then o[#o + 1] = k end
  end
  return o
end
local function filePath(it)
  local p = nil
  pcall(function() p = it:GetClipProperty("File Path") end)
  if type(p) == "table" then p = p["File Path"] end
  if type(p) == "string" and p ~= "" then return p end
  return nil
end

local function run()
  local f = io.open(DATA, "r")
  if not f then
    local d = io.open(DONE, "r")
    if d then
      d:close()
      print(TAG .. "这批已经导入过了。要再导入，请先在「速剪坊」里重新点「导入达芬奇」。")
    else
      print(TAG .. "没有找到导入数据。请先在「速剪坊」里点「导入达芬奇」。")
    end
    return
  end
  f:close()
  -- 数据文件只当数据读：放进空环境里执行，里面就算混进代码也调不到 os / io 等函数
  local fn, lerr
  if type(setfenv) == "function" then
    fn, lerr = loadfile(DATA)
    if fn then setfenv(fn, {}) end
  else
    fn, lerr = loadfile(DATA, "t", {})
  end
  if not fn then print(TAG .. "导入数据读取失败：" .. tostring(lerr)) return end
  local ok, data = pcall(fn)
  if not ok or type(data) ~= "table" or type(data.series) ~= "table" then
    print(TAG .. "导入数据读取失败：" .. tostring(data))
    return
  end
  print(TAG .. "读取到 " .. #data.series .. " 个系列（" .. tostring(data.created) .. " 准备的）")

  local resolve = get_resolve()
  if not resolve then print(TAG .. "无法连接达芬奇。") return end
  local project = resolve:GetProjectManager():GetCurrentProject()
  if not project then print(TAG .. "请先打开一个项目。") return end
  local mp = project:GetMediaPool()
  local root = mp:GetRootFolder()

  local tl = project:GetCurrentTimeline()
  local tlName = tl and tl:GetName() or nil

  -- 素材箱：和时间线同名的（在根目录下找），没有就用当前素材箱
  local bin = nil
  if tlName then
    for _, b in ipairs(objs(root:GetSubFolderList())) do
      if b:GetName() == tlName then bin = b end
    end
  end
  bin = bin or mp:GetCurrentFolder() or root
  mp:SetCurrentFolder(bin)
  print(TAG .. "素材放进素材箱「" .. tostring(bin:GetName()) .. "」")

  -- 素材箱里已有的同一文件直接复用，不重复导入
  local have = {}
  for _, c in ipairs(objs(bin:GetClipList())) do
    local p = filePath(c)
    if p then have[p] = c end
  end

  local total, miss = 0, {}
  for _, s in ipairs(data.series) do
    local paths = s.clips or {}
    local need = {}
    for _, p in ipairs(paths) do if not have[p] then need[#need + 1] = p end end
    if #need > 0 then
      for _, it in ipairs(objs(mp:ImportMedia(need))) do
        local p = filePath(it)
        if p then have[p] = it end
      end
    end
    local ordered = {}
    for _, p in ipairs(paths) do
      if have[p] then ordered[#ordered + 1] = have[p] else miss[#miss + 1] = (p:match("([^/]+)$")) end
    end
    if #ordered > 0 then
      if not tl then
        -- 没有打开的时间线：新建一条
        tlName = "速剪坊 " .. tostring(data.created or os.date("%m-%d %H:%M"))
        tl = mp:CreateTimelineFromClips(tlName, ordered)
        if not tl then print(TAG .. "新建时间线失败") return end
        project:SetCurrentTimeline(tl)
        if tonumber(s.width) and tonumber(s.width) > 0 then
          pcall(function()
            tl:SetSetting("useCustomSettings", "1")
            tl:SetSetting("timelineResolutionWidth", tostring(s.width))
            tl:SetSetting("timelineResolutionHeight", tostring(s.height))
          end)
        end
        print(TAG .. "没有打开的时间线，新建了「" .. tlName .. "」")
      else
        mp:AppendToTimeline(ordered)
      end
      total = total + #ordered
      print("  系列 " .. tostring(s.name) .. "：" .. #ordered .. " 条")
    end
  end

  print(TAG .. "完成：共 " .. total .. " 条接到时间线「" .. tostring(tlName) .. "」末尾")
  if #miss > 0 then print(TAG .. "导入失败 " .. #miss .. " 条：" .. table.concat(miss, "、")) end
  -- 标记已导入，避免重复点击把同一批再接一遍
  if total > 0 then os.remove(DONE); os.rename(DATA, DONE) end
end

local ok, err = pcall(run)
if not ok then print(TAG .. "出错：" .. tostring(err)) end
