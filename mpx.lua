-- 10 Million Pixels - "Pixel Perks" sidecar (data-write shape, no code patches).
-- Loaded by 10MillionPixels.CT. Global: MPX.
--
--   MPX.on(name) / MPX.off(name)   toggle perks        MPX.buy(name)  shop purchase
--   MPX.menu()                      inject the in-game overlay (menu\bin\MpxMenu19.dll, F8)
--   MPX.shutdown()                  restore every stat and stop
--
-- Ball stats: every active perk / timed effect contributes modifiers {field, mul, add, ball}.
-- Each tick the stack is folded onto a remembered base per ball.field and written. If the game
-- changes a field (upgrade bought) the new value becomes the base. A field no modifier touches
-- any more is restored. Bases persist to mpx-bases.txt so a value the game saved while a perk
-- was on is not scaled twice next session.

if MPX and MPX.shutdown then pcall(MPX.shutdown) end
MPX = { active = {}, effects = {}, fails = 0, ranks = {}, stat = {} }
local M = MPX
local DIR = MPX_DIR or ""   -- set by the .CT loader
local BASEFILE = DIR .. "mpx-bases.txt"
local MENUDLL = DIR .. [[menu\bin\MpxMenu19.dll]]
local BALLS = { "orange","green","red","yellow","blue","pink","gray","purple","golden","silver" }
local TICK = 0.5
local offs = {}
local now = 0             -- sidecar clock (seconds since load, advanced by tick)

local function say(s) print("[MPX] " .. s) end
local noticeSeq = 0
local function notice(s, kind)  -- kind: ok | gold | bad
  noticeSeq = noticeSeq + 1; M.lastNotice = s; M.lastKind = kind or "ok"; say(s)
end
M.notice = notice
local function fmt(n)
  local s = tostring(math.floor(n)); local r
  repeat s, r = s:gsub("^(%d+)(%d%d%d)", "%1,%2") until r == 0
  return s
end

-- ================================================================== mono plumbing
-- Cached: the pipe is only (re)launched when it is actually gone. Calling
-- mono_enumDomains every tick could return empty under concurrent pipe use
-- (bridge + timer), and relaunching then tore the pipe down under other callers
-- ("global monopipe" nil errors). An empty enum with a live pipe is a transient.
local function ensureMono()
  if monopipe and M.domain then return true end
  local d = monopipe and mono_enumDomains and mono_enumDomains()
  if not d or not d[1] then
    if monopipe and M.domain then return true end
    if not LaunchMonoDataCollector() then return false end
    d = mono_enumDomains()
    if not d or not d[1] then return false end
    offs = {}
  end
  mono_setCurrentDomain(d[1]); M.domain = d[1]
  return true
end

local function cls(name)
  local c = mono_findClass("", name)
  if not c or c == 0 then error("class not found: " .. name) end
  return c
end

local function field(cname, fname)
  local k = cname .. "." .. fname
  if offs[k] then return offs[k] end
  for _, f in ipairs(mono_class_enumFields(cls(cname)) or {}) do
    if f.name == fname then offs[k] = f.offset; return f.offset end
  end
  error("field not found: " .. k)
end

local function static(cname, fname)
  local base = mono_class_getStaticFieldAddress(M.domain, cls(cname))
  if not base or base == 0 then return nil end
  return base + field(cname, fname)
end

local function inst(cname, fname)
  local a = static(cname, fname or "Instance")
  local p = a and readPointer(a)
  if not p or p == 0 then return nil end
  return p
end
M.inst = inst

local function pm() return inst("PointsManager", "<Instance>k__BackingField") end

local function listOf(obj, cname, fname)  -- List<Vector2> -> count, items array base
  local lst = readPointer(obj + field(cname, fname))
  if not lst or lst == 0 then return 0 end
  return readInteger(lst + 0x18) or 0, readPointer(lst + 0x10)
end

-- ================================================================== game snapshot
local G = {}
local function snapshot()
  local p = pm(); if not p then return false end
  G.pm = p
  G.bank  = readInteger(p + field("PointsManager", "pixelsAvailable")) or 0
  G.mined = readInteger(p + field("PointsManager", "totalPixelsMined")) or 0
  G.total = readInteger(p + field("PointsManager", "totalPixelsFromStart")) or 0
  G.left  = readInteger(p + field("PointsManager", "pixelsLeft")) or 0
  G.pps   = readFloat(p + field("PointsManager", "pixelsPerSec")) or 0
  local t = 0
  for _, c in ipairs({ { "GoldenPixelManager", "goldenPixelPositionsLeft" }, { "SilverPixelManager", "silverPixelPositionsLeft" } }) do
    local m = inst(c[1]); if m then t = t + (listOf(m, c[1], c[2])) end
  end
  G.treasure = t
  local f = 0
  for _, c in ipairs({ { "GoldenPixelManager", "goldenPixelsDiscovered" }, { "SilverPixelManager", "silverPixelsDiscovered" } }) do
    local arr = readPointer(static(c[1], c[2]) or 0)
    if arr and arr ~= 0 then
      local n = readInteger(arr + 0x18) or 0
      local b = n > 0 and readBytes(arr + 0x20, n, true) or {}
      for i = 1, #b do if b[i] ~= 0 then f = f + 1 end end
    end
  end
  G.found = f
  return true
end

local ourBankDelta = 0
local function addBank(n)  -- our own writes; excluded from purchase detection
  local a = G.pm + field("PointsManager", "pixelsAvailable")
  local cur = readInteger(a) or 0
  writeInteger(a, cur + n)
  writeBytes(G.pm + field("PointsManager", "pixelsChanged"), 1)   -- LateUpdate refreshes the UI
  ourBankDelta = ourBankDelta + n
  G.bank = cur + n
end

local function spend(cost)
  if G.bank < cost then return false end
  addBank(-cost); return true
end

local function costOf(pct, min) return math.max(min, math.floor((G.bank or 0) * pct)) end  -- stakes only
-- pixels/s averaged over the last 5 min (or what history exists). Slow on purpose: idling 60 s
-- or emptying the bank right before a buy must not crash prices or contract targets.
local function rate() return M.avgRate and M.avgRate(300) or 0 end
local function bankRef() return math.max(G.bank or 0, M.bankPeak and M.bankPeak(300) or 0) end
-- price = max(min, secs of 5-min average income, pct of the 5-min bank peak)
local function costOf2(secs, pct, min) return math.max(min, math.floor(secs * rate()), math.floor(bankRef() * pct)) end

-- ================================================================== base persistence
local bases = {}  -- "ball.field" -> { base=, written= }
do
  local f = io.open(BASEFILE, "r")
  if f then
    for line in f:lines() do
      local k, b, w = line:match("^(%S+)%s+(%S+)%s+(%S+)$")
      if k then bases[k] = { base = tonumber(b), written = tonumber(w) } end
    end
    f:close()
  end
end
local basesDirty = false
local function saveBases()
  if not basesDirty then return end
  local f = io.open(BASEFILE, "w"); if not f then return end
  for k, v in pairs(bases) do
    if v.written then f:write(string.format("%s %.9g %.9g\n", k, v.base, v.written)) end
  end
  f:close(); basesDirty = false
end

local function same(a, b) return a and b and math.abs(a - b) <= math.max(1e-4, math.abs(b) * 1e-5) end

-- ================================================================== ball field folding
local FIELDS = { speedMult = "float", recallCooldown = "int", hitSpread = "int", hitSpreadDamage = "int",
                 poisonSpreads = "int", lightningRate = "float", damage = "int",
                 lightningDamage = "int", poisonDamage = "int", piercingDamage = "int",
                 recallMaxCapacity = "int", speedOverTimeMult = "float", boostDuration = "int" }
M.FIELDS = FIELDS
local MINS = { recallCooldown = 3 }   -- floor for reductions; never raises a base already below it

-- One place for the value a modifier produces (fold writes it, tooltip shows it).
local function applyMod(fname, kind, base, mul, add)
  local new = base * mul + add
  if kind == "int" then new = math.floor(new + 0.5) end
  if MINS[fname] then new = math.max(math.min(MINS[fname], base), math.min(new, base)) end
  return new
end
M.applyMod = applyMod

local function ballData()
  local bs = inst("BallStats"); if not bs then return nil end
  local out = {}
  for _, b in ipairs(BALLS) do
    local p = readPointer(bs + field("BallStats", b .. "Data"))
    if p and p ~= 0 then out[b] = p end
  end
  return out
end

local function rd(kind, a) if kind == "float" then return readFloat(a) else return readInteger(a) end end
local function wr(kind, a, v) if kind == "float" then writeFloat(a, v) else writeInteger(a, v) end end

local function fold(mods)
  local bd = ballData(); if not bd then return end
  for b, p in pairs(bd) do
    for fname, kind in pairs(FIELDS) do
      local mul, add, touched = 1, 0, false
      for _, m in ipairs(mods) do
        if m.f == fname and (not m.ball or m.ball == b) then
          mul = mul * (m.mul or 1); add = add + (m.add or 0); touched = true
        end
      end
      local k = b .. "." .. fname
      local okf, fo = pcall(field, "BallData", fname)   -- a field missing on this build: skip silently
      local a = okf and (p + fo) or nil
      local cur = a and rd(kind, a)
      local e = bases[k]
      if touched and cur then
        -- The game applies upgrades with += on the live (already modified) value, so carry the
        -- delta into the base instead of adopting the scaled value as the new base.
        if not e then e = { base = cur }; bases[k] = e; basesDirty = true
        elseif e.written and not same(cur, e.written) then
          e.base = e.base + (cur - e.written)
          if kind == "int" then e.base = math.floor(e.base + 0.5) end
          basesDirty = true
        end
        local new = applyMod(fname, kind, e.base, mul, add)
        if not same(cur, new) then wr(kind, a, new) end
        if e.written ~= new then e.written = new; basesDirty = true end
      elseif e and a then                             -- no longer modified: restore
        if same(cur, e.written) then wr(kind, a, e.base) end
        bases[k] = nil; basesDirty = true
      end
    end
  end
end

-- ================================================================== timed effects
local function effect(name, secs, mods, label)
  local e = M.effects[name]
  if e then e.untilT = e.untilT + secs; e.total = (e.total or secs) + secs else
    M.effects[name] = { untilT = now + secs, total = secs, mods = mods, label = label }
  end
end
local function left(t) return math.max(0, math.ceil(t - now)) end

-- Insurance Policy (id 30): pays half a lost stake back while the policy runs.
local function insurePay(stake)
  if M.insuredUntil and now < M.insuredUntil and stake and stake > 0 then
    local back = math.floor(stake * 0.5)
    addBank(back); notice("Insurance paid " .. fmt(back), "gold")
  end
end

-- ================================================================== perks
-- kind T = toggle (mods(self) returns modifiers while on; step(self) runs each tick)
-- kind B = shop item (price() -> cost, buy(self) -> ok, msg)
local PERKS, ORDER = {}, {}
local IDS = {}
local function def(id, name, p)  -- ids index the overlay req[] (0..61; 62/63 reserved) and must be unique
  assert(id >= 0 and id <= 61, "perk id out of range: " .. name)
  assert(not IDS[id], "duplicate perk id " .. id .. ": " .. name .. " vs " .. tostring(IDS[id]))
  IDS[id] = name; p.id = id; p.name = name; PERKS[name] = p; ORDER[#ORDER + 1] = p
end

def(0, "overclock", { kind = "T", title = "Overclock", desc = "All balls move 20% faster.",
  mods = function() return { { f = "speedMult", mul = 1.2 } } end })

def(1, "quickrecall", { kind = "T", title = "Quick Recall", desc = "Recall cooldown a third shorter (never under 3 s).",
  mods = function() return { { f = "recallCooldown", mul = 0.67 } } end })

def(2, "shrapnel", { kind = "T", title = "Shrapnel", desc = "Splash hits reach one extra pixel.",
  mods = function() return { { f = "hitSpread", add = 1 } } end })

def(3, "plague", { kind = "T", title = "Plague Bloom", desc = "Poison spreads one extra generation.",
  mods = function() return { { f = "poisonSpreads", add = 1 } } end })

def(4, "storm", { kind = "T", title = "Static Storm", desc = "Lightning procs 50% more often.",
  mods = function() return { { f = "lightningRate", mul = 1.5 } } end })

def(5, "haste", { kind = "T", title = "Golden Haste", desc = "Golden/silver break cinematic 60% shorter.",
  step = function(self)
    local ga, sa = static("GoldenPixelManager", "breakingTime"), static("SilverPixelManager", "breakingTime")
    self.g = self.g or readFloat(ga); self.s = self.s or readFloat(sa)
    writeFloat(ga, self.g * 0.4); writeFloat(sa, self.s * 0.4)
  end,
  off = function(self)
    if self.g then writeFloat(static("GoldenPixelManager", "breakingTime"), self.g) end
    if self.s then writeFloat(static("SilverPixelManager", "breakingTime"), self.s) end
    self.g, self.s = nil, nil
  end })

-- Compound Interest ranks: {interval s, % of bank, cap in seconds of income}
local INTEREST = { { 30, 0.01, 75 }, { 25, 0.015, 125 }, { 20, 0.02, 200 }, { 18, 0.025, 300 }, { 15, 0.03, 450 }, { 15, 0.035, 400 }, { 14, 0.04, 350 }, { 13, 0.045, 300 }, { 12, 0.05, 250 }, { 10, 0.06, 200 } }
def(6, "interest", { kind = "T", title = "Compound Interest", desc = "Every 30 s, +1% of your banked pixels, no cap. Half while idle. Ranks: II 25 s/1.5%, III 20 s/2%, IV 18 s/2.5%, V 15 s/3%, VI 15 s/3.5%, VII 14 s/4%, VIII 13 s/4.5%, IX 12 s/5%, X 10 s/6%.",
  ranked = true, maxRank = 10,
  step = function(self)
    local T = INTEREST[M.ranks.interest or 1]
    self.next = self.next or now + T[1]
    if now < self.next then return end
    self.next = now + T[1]
    if G.bank < 100 then return end
    local recent = M.minedOver(30) or 0
    local gain = G.bank * T[2] * (recent > 0 and 1 or 0.5)   -- uncapped; half while idle
    gain = math.floor(gain)
    if gain <= 0 then return end
    addBank(gain); self.total = (self.total or 0) + gain
  end,
  status = function(self) return "+" .. fmt(self.total or 0) .. "  next " .. left(self.next or now) .. "s" end })

def(7, "tides", { kind = "T", title = "Tides", desc = "The tide turns every 45 s. Flood: +25% speed and +1 splash reach. Ebb: +1 damage and +20% recall speed. Always something on.",
  mods = function()
    if math.floor(now / 45) % 2 == 0 then
      return { { f = "speedMult", mul = 1.25 }, { f = "hitSpread", add = 1 } }
    end
    return { { f = "damage", add = 1 }, { f = "recallCooldown", mul = 0.8 } }
  end,
  status = function()
    local flood = math.floor(now / 45) % 2 == 0
    return (flood and "Flood" or "Ebb") .. "  turns in " .. math.ceil(45 - now % 45) .. "s"
  end })

def(8, "favoured", { kind = "T", title = "Favoured Colour", desc = "Every 2 min one random ball colour deals double damage for 60 s.",
  step = function(self)
    self.next = self.next or now + 5
    if now >= self.next then
      self.ball = BALLS[math.random(1, 8)]   -- the 8 regular colours
      self.untilT = now + 60; self.next = now + 120
      say("favoured: " .. self.ball)
    end
    if self.untilT and now >= self.untilT then self.ball = nil end
  end,
  mods = function(self) return self.ball and { { f = "damage", mul = 2, ball = self.ball } } or {} end,
  status = function(self)
    if self.ball then return self.ball:upper() .. " x2  " .. left(self.untilT) .. "s" end
    return "next in " .. left(self.next or now) .. "s"
  end })

def(9, "echo", { kind = "T", title = "Golden Echo", desc = "Breaking a golden or silver pixel sets off a 30 s frenzy: +50% speed, double lightning.",
  onTreasure = function() effect("echo", 30, { { f = "speedMult", mul = 1.5 }, { f = "lightningRate", mul = 2 } }, "Echo") end })

def(10, "rubberband", { kind = "T", title = "Endgame Momentum", desc = "Past 50% cleared, damage rises with progress, up to +50% at the end.",
  frac = function() return G.total > 0 and G.mined / G.total or 0 end,
  mods = function(self)
    local c = self.frac()
    return c > 0.5 and { { f = "damage", mul = 1 + (c - 0.5) } } or {}
  end,
  status = function(self)
    local c = self.frac()
    return string.format("%.1f%% cleared, +%d%% dmg", c * 100, math.floor(math.max(0, c - 0.5) * 100))
  end })

def(11, "rebate", { kind = "T", title = "Buyer's Rebate", desc = "20 s after you buy something, 10% of the price comes back. Rank II: 15% after 15 s. Rank III: 20% after 10 s.",
  queue = {}, ranked = true,
  onPurchase = function(self, amt)
    local T = ({ { 20, 0.10 }, { 15, 0.15 }, { 10, 0.20 } })[M.ranks.rebate or 1]
    self.queue[#self.queue + 1] = { t = now + T[1], n = math.floor(amt * T[2]) }
  end,
  step = function(self)
    for i = #self.queue, 1, -1 do
      local q = self.queue[i]
      if now >= q.t then addBank(q.n); self.total = (self.total or 0) + q.n; table.remove(self.queue, i) end
    end
  end,
  status = function(self)
    local pend = 0; for _, q in ipairs(self.queue) do pend = pend + q.n end
    return (pend > 0 and ("pending " .. fmt(pend) .. "  ") or "") .. "+" .. fmt(self.total or 0)
  end })

def(49, "compass", { kind = "T", title = "Silver Compass", desc = "Gravity balls steer toward the nearest silver pixel.",
  step = function(self)
    if M.active.goldcompass then self.n = 0; return end
    local sm = M.inst("SilverPixelManager", "Instance"); if not sm then return end
    local ns, sa = listOf(sm, "SilverPixelManager", "silverPixelPositionsLeft")
    if ns < 1 or not sa then self.n = 0; return end
    local S = {}
    for i = 0, ns - 1 do S[i + 1] = { readFloat(sa + 0x20 + i * 8), readFloat(sa + 0x24 + i * 8) } end
    local bm = M.inst("BallManager", "Instance"); if not bm then return end
    local nb, ba = listOf(bm, "BallManager", "ballList"); if not ba then return end
    local og, op, od = field("Ball", "isGravityBall"), field("Ball", "simPosition"), field("Ball", "shootingDirection")
    local c = 0
    for i = 0, nb - 1 do
      local b = readPointer(ba + 0x20 + i * 8)
      if b and b ~= 0 and (readBytes(b + og, 1) or 0) ~= 0 then
        local x, y = readFloat(b + op), readFloat(b + op + 4)
        local dx0, dy0 = readFloat(b + od), readFloat(b + od + 4)
        if x and dx0 then
          local best, bx, by = math.huge, 0, 0
          for _, t in ipairs(S) do local d = (t[1] - x) ^ 2 + (t[2] - y) ^ 2; if d < best then best, bx, by = d, t[1] - x, t[2] - y end end
          local m = math.sqrt(dx0 * dx0 + dy0 * dy0); if m < 1 then m = 8 end
          local l = math.sqrt(bx * bx + by * by)
          if l > 0.01 then writeFloat(b + od, bx / l * m); writeFloat(b + od + 4, by / l * m); c = c + 1 end
        end
      end
    end
    self.n = c
  end,
  status = function(self) return (self.n or 0) .. " balls steering" end })

-- ---------------------------------------------------------------- v4 perks
def(35, "momentum", { kind = "T", title = "Momentum", desc = "Every 60 s you go without buying anything, all balls gain +5% speed (max +30%). Any purchase resets it.",
  onPurchase = function(self) self.since = now end,
  mods = function(self)
    self.since = self.since or now
    local k = math.min(6, math.floor((now - self.since) / 60))
    return k > 0 and { { f = "speedMult", mul = 1 + 0.05 * k } } or {}
  end,
  status = function(self) return "+" .. (5 * math.min(6, math.floor((now - (self.since or now)) / 60))) .. "% speed" end })

def(36, "overflow", { kind = "T", title = "Overflow", desc = "A full vault hits harder: every 3 min of income sitting in your bank gives +1 damage to all balls (max +3).",
  mods = function()
    local r = rate(); if r <= 0 then return {} end
    local k = math.min(3, math.floor((G.bank or 0) / (180 * r)))
    return k > 0 and { { f = "damage", add = k } } or {}
  end,
  status = function()
    local r = rate(); local k = r > 0 and math.min(3, math.floor((G.bank or 0) / (180 * r))) or 0
    return "+" .. k .. " damage"
  end })

-- Tithe ranks: {share of every bank gain, payout multiplier}
local TITHE = { { 0.05, 3 }, { 0.06, 3.5 }, { 0.07, 4 }, { 0.08, 5 }, { 0.10, 6 } }
def(37, "tithe", { kind = "T", title = "Treasure Tithe", ranked = true, maxRank = 5,
  desc = "5% of all your income (every gain to your bank) drips into a jar. Breaking a golden or silver pixel pays the jar out x3. Ranks: II 6% x3.5, III 7% x4, IV 8% x5, V 10% x6.",
  jar = 0,
  step = function(self)
    local b = G.bank or 0
    if self.lastB and b > self.lastB then
      local n = math.floor((b - self.lastB) * TITHE[M.ranks.tithe or 1][1] + (self.frac or 0))
      self.frac = ((b - self.lastB) * TITHE[M.ranks.tithe or 1][1] + (self.frac or 0)) - n
      if n > 0 then addBank(-n); self.jar = self.jar + n; b = b - n end
    end
    self.lastB = b
  end,
  onTreasure = function(self)
    if self.jar > 0 then local n = math.floor(self.jar * TITHE[M.ranks.tithe or 1][2]); addBank(n); self.lastB = (self.lastB or 0) + n
      M.notice("Tithe jar paid out +" .. fmt(n), "gold"); self.jar = 0 end
  end,
  off = function(self) self.lastB = nil end,   -- the jar is kept (and carried across reloads) until a treasure pays it
  status = function(self) local T = TITHE[M.ranks.tithe or 1]
    return math.floor(T[1] * 100) .. "%  jar " .. fmt(self.jar) .. " (pays " .. fmt(math.floor(self.jar * T[2])) .. ")" end })

def(38, "secondwind", { kind = "T", title = "Second Wind", desc = "If your income falls below half your 5-minute average for 20 s, every ball gets 30 s of +50% speed and +1 damage. 2 min cooldown.",
  step = function(self)
    local avg = rate(); local cur = (M.minedOver(10) or 0) / 10
    if avg <= 0 or (self.cd and now < self.cd) then self.low = nil; return end
    if cur < avg * 0.5 then
      self.low = self.low or now
      if now - self.low >= 20 then
        effect("secondwind", 30, { { f = "speedMult", mul = 1.5 }, { f = "damage", add = 1 } }, "Second Wind")
        M.notice("Second Wind!", "gold"); self.cd = now + 150; self.low = nil
      end
    else self.low = nil end
  end,
  status = function(self)
    if self.cd and now < self.cd then return "cooldown " .. math.ceil(self.cd - now) .. "s" end
    return self.low and ("slump " .. math.floor(now - self.low) .. "/20s") or "ready"
  end })

def(39, "magnet", { kind = "T", title = "Ball Magnet", desc = "Active tool: hold V to pull balls near your cursor toward it (Shift+V pushes them away). Costs 0.5 s of income per second held.",
  addr = function(self, f)
    local c = mono_findClass("", M.CLS); if not c or c == 0 then return nil end
    local base = mono_class_getStaticFieldAddress(M.domain, c); if not base or base == 0 then return nil end
    for _, x in ipairs(mono_class_enumFields(c) or {}) do if x.isStatic and x.name == f then return base + x.offset end end
  end,
  step = function(self)
    self.a = self.a or { on = self:addr("magnetOn"), held = self:addr("magnetHeld"), n = self:addr("magnetBalls") }
    if not self.a.on then return end
    writeInteger(self.a.on, 1)
    local h = readFloat(self.a.held) or 0
    self.n = readInteger(self.a.n) or 0
    if h > 0 then
      writeFloat(self.a.held, 0)
      local cost = math.floor(h * math.max(2, 0.5 * rate()))
      if cost > 0 then
        if (G.bank or 0) < cost then writeInteger(self.a.on, 0); return end
        addBank(-cost); self.spent = (self.spent or 0) + cost
      end
    end
  end,
  off = function(self) if self.a and self.a.on then writeInteger(self.a.on, 0) end; self.a = nil end,
  status = function(self) return "hold V  -  " .. (self.n or 0) .. " balls  -  spent " .. fmt(self.spent or 0) end })

-- ---------------------------------------------------------------- AoE tools (overlay statics toolMask/toolFired/...)
local toolA = nil
local function toolAddr(f)
  toolA = toolA or {}
  if toolA[f] ~= nil and toolA.cls == M.CLS then return toolA[f] end
  if toolA.cls ~= M.CLS then toolA = { cls = M.CLS } end
  local c = mono_findClass("", M.CLS); if not c or c == 0 then return nil end
  local base = mono_class_getStaticFieldAddress(M.domain, c); if not base or base == 0 then return nil end
  for _, x in ipairs(mono_class_enumFields(c) or {}) do if x.isStatic then toolA[x.name] = base + x.offset end end
  return toolA[f]
end
local function toolBit(bit, on)
  local a = toolAddr("toolMask"); if not a then return end
  local v = readInteger(a) or 0
  v = on and (v | bit) or (v & ~bit)
  writeInteger(a, v)
end
local function toolTake(i)  -- uses since last read
  local p = toolAddr("toolFired"); local arr = p and readPointer(p); if not arr or arr == 0 then return 0 end
  local n = readInteger(arr + 0x20 + i * 4) or 0
  if n > 0 then writeInteger(arr + 0x20 + i * 4, 0) end
  return n
end
local function charge(self, cost) cost = math.min(cost, G.bank or 0); if cost > 0 then addBank(-cost); self.spent = (self.spent or 0) + cost end end
local function toolPerk(id, name, title, desc, bit, extra)
  local d = { kind = "T", title = title, desc = desc,
    off = function(self) toolBit(bit, false) end,
    status = function(self) return (self.uses or 0) .. " uses  -  spent " .. fmt(self.spent or 0) end }
  for k, v in pairs(extra) do d[k] = v end
  local inner = d.step
  d.step = function(self) toolBit(bit, true); inner(self) end
  def(id, name, d)
end

toolPerk(40, "shockwave", "Shockwave", "Active tool: tap X to blast every ball near the cursor outward at double speed. 8 s cooldown, costs 10 s of income per blast.", 1, {
  step = function(self) local n = toolTake(0); if n > 0 then self.uses = (self.uses or 0) + n; charge(self, n * math.max(200, math.floor(10 * rate()))) end end })

toolPerk(41, "vortex", "Vortex", "Active tool: hold Z to spin balls near the cursor into an orbit around it, carving a ring. Costs 0.5 s of income per second held.", 2, {
  step = function(self)
    local a = toolAddr("vortexHeld"); if not a then return end
    local h = readFloat(a) or 0
    if h > 0 then writeFloat(a, 0); self.uses = (self.uses or 0) + h; charge(self, math.floor(h * math.max(2, 0.5 * rate()))) end
  end,
  status = function(self) return string.format("%.0f s held  -  spent %s", self.uses or 0, fmt(self.spent or 0)) end })

toolPerk(42, "teleport", "Ball Recall Gate", "Active tool: tap K to teleport every ball on the map to your cursor. 45 s cooldown, costs 60 s of income.", 4, {
  step = function(self) local n = toolTake(2); if n > 0 then self.uses = (self.uses or 0) + n; charge(self, n * math.max(1000, math.floor(60 * rate()))); if M.shake then pcall(M.shake, 0.4) end end end })

toolPerk(43, "surge", "Power Surge", "Active tool: tap J to supercharge the ball colours inside the cursor circle: +1 damage and +30% speed for 15 s. 30 s cooldown, costs 30 s of income.", 8, {
  step = function(self)
    local n = toolTake(3); if n <= 0 then return end
    self.uses = (self.uses or 0) + n; charge(self, n * math.max(500, math.floor(30 * rate())))
    local a = toolAddr("surgeMask"); local mask = a and readInteger(a) or 0
    if a then writeInteger(a, 0) end
    local names = {}
    for i = 0, 9 do
      local SC = { [0] = "orange", "green", "red", "yellow", "blue", "pink", "gray", "golden", "purple", "silver" }
      if mask & (1 << i) ~= 0 and SC[i] then
        local c = SC[i]; names[#names + 1] = c
        effect("surge_" .. c, 15, { { f = "damage", add = 1, ball = c }, { f = "speedMult", mul = 1.3, ball = c } }, "Surge " .. c)
      end
    end
    if #names > 0 then M.notice("Power Surge: " .. table.concat(names, ", "), "gold") end
  end })

-- ---------------------------------------------------------------- v5 perks: ball census mechanics
local SCOL = { [0] = "orange", "green", "red", "yellow", "blue", "pink", "gray", "golden", "purple", "silver" }
local census = { t = -99, n = {}, total = 0 }
local function ballCensus()  -- per-colour live ball counts from BallManager.ballList, refreshed every 2 s
  if now - census.t < 2 then return census end
  census.t = now; census.n = {}; census.total = 0
  local bm = M.inst("BallManager", "Instance"); if not bm then return census end
  local nb, ba = listOf(bm, "BallManager", "ballList"); if not ba then return census end
  local oc = field("Ball", "ballColor")
  for i = 0, nb - 1 do
    local b = readPointer(ba + 0x20 + i * 8)
    if b and b ~= 0 then local c = SCOL[readInteger(b + oc) or -1]; if c then census.n[c] = (census.n[c] or 0) + 1; census.total = census.total + 1 end end
  end
  return census
end
local BASE8 = { "orange", "green", "red", "yellow", "blue", "pink", "gray", "purple" }

def(51, "underdog", { kind = "T", title = "Underdog", desc = "The base colour with the fewest balls on the map (at least 1) gets +50% speed and +2 damage.",
  mods = function(self)
    local c = ballCensus(); local best, bn
    for _, k in ipairs(BASE8) do local n = c.n[k] or 0; if n > 0 and (not bn or n < bn) then best, bn = k, n end end
    self.pick = best
    return best and { { f = "speedMult", mul = 1.5, ball = best }, { f = "damage", add = 2, ball = best } } or {}
  end,
  status = function(self) return self.pick and ("underdog: " .. self.pick) or "no balls" end })

def(52, "majority", { kind = "T", title = "Majority Rule", desc = "The colour with the most balls on the map gets +1 damage, +2 if it holds over half of all balls.",
  mods = function(self)
    local c = ballCensus(); local best, bn = nil, 0
    for _, k in ipairs(BASE8) do local n = c.n[k] or 0; if n > bn then best, bn = k, n end end
    self.pick = best
    if not best then return {} end
    return { { f = "damage", add = (bn * 2 > c.total) and 2 or 1, ball = best } }
  end,
  status = function(self) return self.pick and ("ruling: " .. self.pick) or "no balls" end })

def(53, "gravflip", { kind = "T", title = "Gravity Flip", desc = "Every 30 s every gravity ball reverses its pull, digging back the way it came.",
  step = function(self)
    self.next = self.next or now + 30
    if now < self.next then return end
    self.next = now + 30
    local bm = M.inst("BallManager", "Instance"); if not bm then return end
    local nb, ba = listOf(bm, "BallManager", "ballList"); if not ba then return end
    local og, od = field("Ball", "isGravityBall"), field("Ball", "shootingDirection")
    local k = 0
    for i = 0, nb - 1 do
      local b = readPointer(ba + 0x20 + i * 8)
      if b and b ~= 0 and (readBytes(b + og, 1) or 0) ~= 0 then
        local x, y = readFloat(b + od), readFloat(b + od + 4)
        if x then writeFloat(b + od, -x); writeFloat(b + od + 4, -y); k = k + 1 end
      end
    end
    self.flipped = k
  end,
  status = function(self) return "flip in " .. math.ceil((self.next or now) - now) .. "s  (" .. (self.flipped or 0) .. " last)" end })

def(54, "numbers", { kind = "T", title = "Strength in Numbers", desc = "+1% speed for every 10 balls on the map (max +25%).",
  mods = function(self)
    local k = math.min(25, math.floor(ballCensus().total / 10)); self.k = k
    return k > 0 and { { f = "speedMult", mul = 1 + k / 100 } } or {}
  end,
  status = function(self) return ballCensus().total .. " balls  +" .. (self.k or 0) .. "%" end })

def(55, "minimalist", { kind = "T", title = "Minimalist", desc = "Every empty loadout slot gives all balls +8% speed. With 3 or more empty slots, +1 damage too.",
  mods = function(self)
    local e = math.max(0, (M.slotsMax and M.slotsMax() or 0) - (M.slotsUsed and M.slotsUsed() or 0)); self.e = e
    local t = {}
    if e > 0 then t[1] = { f = "speedMult", mul = 1 + 0.08 * e } end
    if e >= 3 then t[#t + 1] = { f = "damage", add = 1 } end
    return t
  end,
  status = function(self) return (self.e or 0) .. " empty slots" end })

def(56, "wildcard", { kind = "T", title = "Wildcard", desc = "Every 2 minutes this slot copies the stat bonuses of a random other unlocked perk you don't have on.",
  mods = function(self)
    if not self.copy or now >= (self.next or 0) then
      local pool = {}
      for _, p in ipairs(ORDER) do
        if p.kind == "T" and p.mods and p.name ~= "wildcard" and not M.active[p.name] and M.isUnlocked and M.isUnlocked(p.name) then pool[#pool + 1] = p end
      end
      self.copy = #pool > 0 and pool[math.random(#pool)] or nil; self.next = now + 120
      if self.copy then M.notice("Wildcard is now " .. self.copy.title, "gold") end
    end
    if not self.copy then return {} end
    local ok, t = pcall(self.copy.mods, self.copy); return ok and t or {}
  end,
  status = function(self) return self.copy and (self.copy.title .. "  " .. math.ceil((self.next or now) - now) .. "s") or "nothing to copy" end })

-- ---------------------------------------------------------------- homing: steer gravity balls at targets
-- Priority when several are on: golden > silver (compass) > upgrade > vein; lower ones stand down.
local HOMING = { "goldcompass", "compass", "upgradehunter", "veinseeker" }
local function homingYield(me)
  for _, n in ipairs(HOMING) do if n == me then return false end; if M.active[n] then return true end end
  return false
end
local function gravityBalls(fn)  -- fn(ball, x, y, dirAddr, mag) for every gravity ball
  local bm = M.inst("BallManager", "Instance"); if not bm then return 0 end
  local nb, ba = listOf(bm, "BallManager", "ballList"); if not ba then return 0 end
  local og, op, od = field("Ball", "isGravityBall"), field("Ball", "simPosition"), field("Ball", "shootingDirection")
  local c = 0
  for i = 0, nb - 1 do
    local b = readPointer(ba + 0x20 + i * 8)
    if b and b ~= 0 and (readBytes(b + og, 1) or 0) ~= 0 then
      local x, y = readFloat(b + op), readFloat(b + op + 4)
      local dx, dy = readFloat(b + od), readFloat(b + od + 4)
      if x and dx then
        local m = math.sqrt(dx * dx + dy * dy); if m < 1 then m = 8 end
        if fn(b, x, y, b + od, m) then c = c + 1 end
      end
    end
  end
  return c
end
local function aim(dirA, m, vx, vy)
  local l = math.sqrt(vx * vx + vy * vy); if l < 0.01 then return false end
  writeFloat(dirA, vx / l * m); writeFloat(dirA + 4, vy / l * m); return true
end
local function homeToNearest(pts)
  if #pts == 0 then return 0 end
  return gravityBalls(function(_, x, y, dA, m)
    local best, bx, by = math.huge, 0, 0
    for _, t in ipairs(pts) do local d = (t[1] - x) ^ 2 + (t[2] - y) ^ 2; if d < best then best, bx, by = d, t[1] - x, t[2] - y end end
    return aim(dA, m, bx, by)
  end)
end
local function vec2List(cname, fname)
  local mgr = M.inst(cname, "Instance"); if not mgr then return {} end
  local n, a = listOf(mgr, cname, fname); local t = {}
  if not a then return t end
  for i = 0, n - 1 do t[#t + 1] = { readFloat(a + 0x20 + i * 8), readFloat(a + 0x24 + i * 8) } end
  return t
end
local function world()  -- worldTiles Tile[,] (36-byte structs, [x,y] row-major, data at +0x20); coords = floor(world + size/2)
  local wm = M.inst("WorldManager", "Instance"); if not wm then return nil end
  local ws = readInteger(wm + field("WorldManager", "worldSize")); local wt = readPointer(wm + field("WorldManager", "worldTiles"))
  if not ws or not wt or wt == 0 then return nil end
  return wm, ws, wt
end

def(57, "goldcompass", { kind = "T", title = "Golden Compass", desc = "Gravity balls steer toward the nearest golden pixel. Takes priority over the other homing perks.",
  step = function(self) self.n = homeToNearest(vec2List("GoldenPixelManager", "goldenPixelPositionsLeft")) end,
  status = function(self) return (self.n or 0) .. " balls homing" end })

def(58, "upgradehunter", { kind = "T", title = "Upgrade Hunter", desc = "Gravity balls steer toward the nearest upgrade pixel still on the map.",
  step = function(self)
    if homingYield("upgradehunter") then self.n = 0; self.note = "standing down"; return end
    self.note = nil
    if not self.pts or now >= (self.refresh or 0) then
      self.refresh = now + 3; self.pts = {}
      local wm, ws, wt = world(); if not wm then return end
      local n, a = listOf(wm, "WorldManager", "upgradeTiles"); if not a then return end
      for i = 0, n - 1 do
        local e = a + 0x20 + i * 36
        local cx, cy = readInteger(e + 4), readInteger(e + 8)
        local cur = cx and readInteger(wt + 0x20 + (cx * ws + cy) * 36)
        if cur and cur >= 700 and cur < 800 then self.pts[#self.pts + 1] = { readFloat(e + 12), readFloat(e + 16) } end
      end
    end
    self.n = homeToNearest(self.pts)
  end,
  status = function(self) return self.note or ((self.n or 0) .. " balls  -  " .. (self.pts and #self.pts or 0) .. " upgrades left") end })

def(59, "veinseeker", { kind = "T", title = "Vein Seeker", desc = "Every 2 s each gravity ball sniffs 16 directions and turns toward the one with the most unmined pixel health nearby.",
  step = function(self)
    if homingYield("veinseeker") then self.n = 0; self.note = "standing down"; return end
    self.note = nil
    self.next = self.next or now
    if now < self.next then return end
    self.next = now + 2
    local wm, ws, wt = world(); if not wm then return end
    local half = ws / 2
    self.n = gravityBalls(function(_, x, y, dA, m)
      local bestS, bx, by = 0, 0, 0
      for k = 0, 15 do
        local a = k * math.pi / 8; local cx, cy = math.cos(a), math.sin(a); local sum = 0
        for r = 4, 40, 4 do
          local tx, ty = math.floor(x + cx * r + half), math.floor(y + cy * r + half)
          if tx >= 0 and ty >= 0 and tx < ws and ty < ws then
            local e = wt + 0x20 + (tx * ws + ty) * 36
            local t = readInteger(e)
            if t and t > 0 and t ~= 1000 then sum = sum + math.max(1, readInteger(e + 20) or 1) end
          end
        end
        if sum > bestS then bestS, bx, by = sum, cx, cy end
      end
      return bestS > 0 and aim(dA, m, bx, by)
    end)
  end,
  status = function(self) return self.note or ((self.n or 0) .. " balls sniffing") end })

-- ---------------------------------------------------------------- shop
def(20, "frenzy", { kind = "B", title = "Frenzy Draught", desc = "45 s of +40% speed and +50% damage. Stacks time.",
  price = function() return costOf2(90, 0.04, 100) end,
  buy = function(self)
    if not spend(self.price()) then return false end
    effect("frenzy", 45, { { f = "speedMult", mul = 1.4 }, { f = "damage", mul = 1.5 } }, "Frenzy")
    return true
  end,
  status = function(self)
    local e = M.effects.frenzy
    return (e and (left(e.untilT) .. "s left  ") or "") .. fmt(self.price())
  end })

def(21, "demolition", { kind = "B", title = "Demolition Charge", desc = "40 s of +3 splash reach and +1 splash damage.",
  price = function() return costOf2(90, 0.03, 80) end,
  buy = function(self)
    if not spend(self.price()) then return false end
    effect("demolition", 40, { { f = "hitSpread", add = 3 }, { f = "hitSpreadDamage", add = 1 } }, "Demolition")
    return true
  end,
  status = function(self)
    local e = M.effects.demolition
    return (e and (left(e.untilT) .. "s left  ") or "") .. fmt(self.price())
  end })

def(22, "bounty", { kind = "B", title = "Bounty Contract", desc = "Stake 10% of your bank. Break a golden or silver pixel within 5 min for 2.5x the stake (bonus capped at 2 min of income). Can't post within 60 s of a Divination.",
  price = function() return costOf(0.10, 100) end,
  buy = function(self)
    if self.stake then return false, "a bounty is already posted" end
    if M.divinedT and now < M.divinedT + 60 then return false, "too soon after a Divination" end
    local c = self.price()
    if not spend(c) then return false end
    self.stake, self.untilT = c, now + 300; return true
  end,
  step = function(self)
    if self.stake and now >= self.untilT then
      notice("Bounty expired", "bad"); insurePay(self.stake); self.stake = nil
    end
  end,
  onTreasure = function(self)
    if self.stake then
      local pay = self.stake + math.min(math.floor(self.stake * 1.5), math.floor(120 * rate()))
      addBank(pay); notice("Bounty paid " .. fmt(pay), "gold"); self.stake = nil
    end
  end,
  status = function(self)
    return self.stake and ("posted " .. fmt(self.stake) .. "  " .. left(self.untilT) .. "s") or fmt(self.price())
  end })

def(23, "wager", { kind = "B", title = "Double or Nothing", desc = "Stake 15%. Beat 110% of your usual minute (best of last minute and 5-min average) in the next 60 s to win the stake back doubled.",
  price = function() return costOf(0.15, 100) end,
  buy = function(self)
    if self.untilT then return false, "a wager is already running" end
    local past = M.minedOver(60)
    if not past then return false, "needs 60 s of play first" end
    local avg60 = 60 * rate()
    if past < 0.5 * avg60 then return false, "mine steadily first" end
    local c = self.price()
    if not spend(c) then return false end
    self.stake, self.target, self.start, self.untilT = c, math.floor(math.max(past, avg60, 1000) * 1.1), G.mined, now + 60
    return true
  end,
  step = function(self)
    if not self.untilT or now < self.untilT then return end
    local got = G.mined - self.start
    if got > self.target then addBank(self.stake * 2); say("wager WON: " .. got .. " vs " .. self.target)
    else say("wager lost: " .. got .. " vs " .. self.target); insurePay(self.stake) end
    if got > self.target then M.stat.wagerwins = (M.stat.wagerwins or 0) + 1; M.saveUnlocks() end
    self.last = got > self.target and "won" or "lost"
    self.untilT = nil
  end,
  status = function(self)
    if self.untilT then return fmt(G.mined - self.start) .. "/" .. fmt(self.target) .. "  " .. left(self.untilT) .. "s" end
    return (self.last and (self.last .. "  ") or "") .. fmt(self.price())
  end })

def(24, "divination", { kind = "B", title = "Divination", desc = "Reveals direction and distance to the nearest hidden golden or silver pixel from where you're looking.",
  price = function() return costOf(0.20, 200) end,
  buy = function(self)
    M.divinedT = now   -- blocks a Bounty for 60 s (set on any attempt; harmless if it fails)
    local cc = inst("CameraController", "<Instance>k__BackingField")
    if not cc then return false, "camera not found" end
    local ca = cc + field("CameraController", "cameraTargetPosition")
    local cx, cy = readFloat(ca), readFloat(ca + 4)
    local best, bk
    for _, c in ipairs({ { "GoldenPixelManager", "goldenPixelPositionsLeft", "golden" }, { "SilverPixelManager", "silverPixelPositionsLeft", "silver" } }) do
      local m = inst(c[1])
      if m then
        local n, arr = listOf(m, c[1], c[2])
        for i = 0, n - 1 do
          local x, y = readFloat(arr + 0x20 + i * 8), readFloat(arr + 0x24 + i * 8)
          local d = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2)
          if not best or d < best.d then best = { d = d, x = x - cx, y = y - cy }; bk = c[3] end
        end
      end
    end
    if not best then return false, "nothing left to find" end
    if not spend(self.price()) then return false end
    local dirs = { "east", "north-east", "north", "north-west", "west", "south-west", "south", "south-east" }
    local ang = math.atan2 and math.atan2(best.y, best.x) or math.atan(best.y, best.x)
    local dir = dirs[(math.floor((ang / (2 * math.pi)) * 8 + 0.5) % 8) + 1]
    self.msg = string.format("%s, %d px %s", bk, math.floor(best.d), dir)
    self.untilT = now + 60
    say("divination: " .. self.msg)
    return true
  end,
  status = function(self)
    if self.untilT and now < self.untilT then return self.msg end
    return fmt(self.price())
  end })

-- ---------------------------------------------------------------- expansion: toggles
local ENUM = { [0] = "orange", "green", "red", "yellow", "blue", "pink", "gray", "golden", "purple", "silver" }

local function shake(v)  -- cosmetic: the game's own camera-shake static decays by itself
  pcall(function() writeFloat(static("CameraController", "cameraShake"), v) end)
end
M.shake = shake

def(12, "heat", { kind = "T", title = "Hot Streak", desc = "Mine faster than your 2-minute average to build Heat (max 5). Each level: +6% speed, +10% damage. Slack off and it cools.",
  h = 0, acc = 0,
  step = function(self)
    local recent, base = M.minedOver(10), M.minedOver(120)
    if not recent or not base or base <= 0 then return end
    local ratio = (recent / 10) / (base / 120)
    self.acc = self.acc + TICK
    if ratio >= 1.1 and self.acc >= 10 then self.h = math.min(5, self.h + 1); self.acc = 0
    elseif ratio < 0.7 and self.acc >= 5 then self.h = math.max(0, self.h - 1); self.acc = 0
    elseif ratio >= 0.7 and ratio < 1.1 then self.acc = 0 end
    self.ratio = ratio
  end,
  mods = function(self)
    if self.h == 0 then return {} end
    return { { f = "speedMult", mul = 1 + 0.06 * self.h }, { f = "damage", mul = 1 + 0.10 * self.h } }
  end,
  off = function(self) self.h = 0 end,
  status = function(self) return string.rep("*", self.h) .. string.rep(".", 5 - self.h) .. string.format("  %.0f%%", (self.ratio or 0) * 100) end })

def(13, "loyalty", { kind = "T", title = "Loyalty", desc = "Stick with one base ball colour: it gains +1% damage per 20 s held, up to +30%. Switching resets it.",
  step = function(self)
    local bs = inst("BallShooting", "<Instance>k__BackingField")
    local btn = bs and readPointer(bs + field("BallShooting", "activeBallButton")); local idx = btn and btn ~= 0 and readInteger(btn + field("BallButton", "ballColor"))
    local b = idx and ENUM[idx]
    if b ~= self.ball then self.ball, self.since = b, now end
  end,
  bonus = function(self) return self.ball and math.min(0.30, (now - (self.since or now)) / 2000) or 0 end,
  mods = function(self)
    local b = self:bonus()
    return (self.ball and b > 0) and { { f = "damage", mul = 1 + b, ball = self.ball } } or {}
  end,
  status = function(self)
    if not self.ball then return "merged ball - no bonus" end
    return string.format("%s +%d%%", self.ball, math.floor(self:bonus() * 100))
  end })

def(14, "lucky", { kind = "T", title = "Lucky Seven", desc = "Every 7th purchase is refunded, up to the average of your last 7 purchases.",
  n = 0, ring = {},
  onPurchase = function(self, amt)
    table.insert(self.ring, amt); if #self.ring > 7 then table.remove(self.ring, 1) end
    self.n = self.n + 1
    if self.n >= 7 then
      self.n = 0
      local s = 0; for _, v in ipairs(self.ring) do s = s + v end
      local back = math.floor(math.min(amt, s / #self.ring))
      addBank(back); shake(0.6); M.notice("Lucky Seven! " .. fmt(back) .. " refunded", "gold")
    end
  end,
  status = function(self) return self.n .. "/7" end })

def(15, "nightshift", { kind = "T", title = "Night Shift", desc = "Between 22:00 and 06:00 (your clock): +10% speed and poison spreads +1.",
  night = function() local h = tonumber(os.date("%H")); return h >= 22 or h < 6 end,
  mods = function(self)
    return self.night() and { { f = "speedMult", mul = 1.1 }, { f = "poisonSpreads", add = 1 } } or {}
  end,
  status = function(self) return self.night() and "on shift" or ("off until 22:00") end })

def(16, "milestones", { kind = "T", title = "Milestones", desc = "Every 1% of the world cleared pays a bonus that grows each milestone (5% of the segment, +0.5% per milestone).",
  step = function(self)
    if G.total <= 0 then return end
    local m = math.floor(G.mined * 100 / G.total)
    if not self.last then self.last = m; return end   -- no back-pay for progress made before enabling
    while self.last < m do
      self.last = self.last + 1
      local seg = G.total / 100
      local pay = math.floor(seg * (0.05 + 0.005 * self.last))
      addBank(pay); shake(0.4); M.notice(self.last .. "% cleared: +" .. fmt(pay))
    end
  end,
  status = function(self)
    if not self.last or G.total <= 0 then return "" end
    local nextAt = (self.last + 1) * G.total / 100
    return "next at " .. (self.last + 1) .. "% (" .. fmt(nextAt - G.mined) .. " to go)"
  end })

def(17, "aftershock", { kind = "T", title = "Aftershock", desc = "Breaking a treasure shakes the screen and grants 15 s of +2 splash reach.",
  onTreasure = function()
    shake(1.5)
    effect("aftershock", 15, { { f = "hitSpread", add = 2 } }, "Aftershock")
  end })

-- ---------------------------------------------------------------- expansion: shop
local function timedItem(id, name, title, desc, pct, min, secs, mods, income)
  income = income or 90   -- price floor in seconds of current income
  def(id, name, { kind = "B", title = title, desc = desc,
    price = function() return costOf2(income, pct * 0.5, min) end,
    buy = function(self)
      if not spend(self.price()) then return false end
      effect(name, secs, mods, title); return true
    end,
    status = function(self)
      local e = M.effects[name]
      return (e and (left(e.untilT) .. "s left  ") or "") .. fmt(self.price())
    end })
end

-- ids 33/34 (were 25/26; protocol v3 gives 25/26 to Kill Chain / Recall Rally)
timedItem(33, "thunderhead", "Thunderhead", "30 s: lightning twice as often and +2 lightning damage.", 0.07, 80, 30,
  { { f = "lightningRate", mul = 2 }, { f = "lightningDamage", add = 2 } }, 120)

timedItem(34, "miasma", "Miasma", "30 s: poison spreads +2 and +1 poison damage.", 0.07, 80, 30,
  { { f = "poisonSpreads", add = 2 }, { f = "poisonDamage", add = 1 } }, 120)

def(27, "vault", { kind = "B", title = "Vault Bond", desc = "Lock away 25% of your bank. It comes back as 112% after 5 minutes (gain capped at 300 s of your average income). One bond at a time. Rank II: 30% -> 115% in 4 min, cap 450 s. Rank III: 35% -> 118% in 3 min, cap 600 s, 2 bonds. IV: 40% -> 121% in 2.5 min, cap 750 s. V: 45% -> 124% in 2 min, cap 900 s, 3 bonds. VI: 50% -> 127% in 90 s, cap 1200 s. VII: 55% -> 130% in 75 s, cap 1500 s, 4 bonds. VIII: 60% -> 133% in 60 s, cap 1800 s. IX: 65% -> 136% in 50 s, cap 2100 s, 5 bonds. X: 70% -> 140% in 40 s, cap 2400 s.",
  bonds = {}, ranked = true, maxRank = 10,
  tier = function() return ({ { 0.25, 0.12, 300, 300, 1 }, { 0.30, 0.15, 240, 450, 1 }, { 0.35, 0.18, 180, 600, 2 }, { 0.40, 0.21, 150, 750, 2 }, { 0.45, 0.24, 120, 900, 3 }, { 0.50, 0.27, 90, 1200, 3 }, { 0.55, 0.30, 75, 1500, 4 }, { 0.60, 0.33, 60, 1800, 4 }, { 0.65, 0.36, 50, 2100, 5 }, { 0.70, 0.40, 40, 2400, 5 } })[M.ranks.vault or 1] end,
  price = function() return costOf(PERKS.vault.tier()[1], 200) end,
  buy = function(self)
    local T = self.tier()
    if #self.bonds >= T[5] then return false, T[5] > 1 and "all " .. T[5] .. " bonds are locked" or "a bond is already locked" end
    local c = self.price()
    if not spend(c) then return false end
    self.bonds[#self.bonds + 1] = { t = now + T[3], n = c + math.min(math.floor(c * T[2]), math.floor(T[4] * rate())) }
    return true
  end,
  step = function(self)
    for i = #self.bonds, 1, -1 do
      local b = self.bonds[i]
      if now >= b.t then addBank(b.n); M.notice("Vault bond matured: +" .. fmt(b.n), "gold"); table.remove(self.bonds, i) end
    end
  end,
  status = function(self)
    local s = {}
    for _, b in ipairs(self.bonds) do s[#s + 1] = fmt(b.n) .. " in " .. left(b.t) .. "s" end
    return (#s > 0 and (table.concat(s, ", ") .. "  ") or "") .. fmt(self.price())
  end })

def(28, "mystery", { kind = "B", title = "Mystery Box", desc = "5%. Could be a dud, a short frenzy, splash, lightning, double your money back, or the jackpot (5x).",
  price = function() return costOf2(45, 0.025, 50) end,
  buy = function(self)
    local c = self.price()
    if not spend(c) then return false end
    local r = math.random(100)
    local out
    if r <= 30 then out = "a moth flies out. Nothing."; insurePay(c)
    elseif r <= 55 then effect("frenzy", 20, { { f = "speedMult", mul = 1.4 }, { f = "damage", mul = 1.5 } }, "Frenzy"); out = "20 s Frenzy!"
    elseif r <= 70 then addBank(c * 2); out = "double back: +" .. fmt(c * 2)
    elseif r <= 85 then effect("demolition", 30, { { f = "hitSpread", add = 3 }, { f = "hitSpreadDamage", add = 1 } }, "Demolition"); out = "30 s Demolition!"
    elseif r <= 95 then effect("thunderhead", 30, { { f = "lightningRate", mul = 2 }, { f = "lightningDamage", add = 2 } }, "Thunderhead"); out = "30 s Thunderhead!"
    else addBank(c * 5); shake(2); out = "JACKPOT: +" .. fmt(c * 5) end
    self.last = out
    return true, nil, "Mystery Box: " .. out
  end,
  status = function(self) return (self.last and (self.last .. "  ") or "") .. fmt(self.price()) end })

-- ---------------------------------------------------------------- v3 perks
-- BallShooting.equipedBallIndex is set from BallButton.ballIndex (BallShooting.cs:305), which
-- indexes UpgradeManager.BallColor (UpgradeManager.cs:6): Orange, Green, Red, Yellow, Blue, Pink,
-- Gray, Golden, Purple, Silver, then merged colours (>= 10, no single BallData -> nil).
local IDX2COLOR = ENUM
local COLOURS8 = { "orange","green","red","yellow","blue","pink","gray","purple" }
local function equippedColour()
  local bs = inst("BallShooting", "<Instance>k__BackingField")
  local btn = bs and readPointer(bs + field("BallShooting", "activeBallButton")); local idx = btn and btn ~= 0 and readInteger(btn + field("BallButton", "ballColor"))
  return idx and IDX2COLOR[idx]
end
-- Abilities.Ability (Abilities.cs): 0 None, 1 Piericing, 2 Poison, 3 Smash, 4 Lightning, 5 Directional, 6 Speed, 7 Gravity
local function abilitiesOf(colour)  -- set of ability ints present on that colour's BallData
  local bs = inst("BallStats"); if not bs or not colour then return nil end
  local d = readPointer(bs + field("BallStats", colour .. "Data")); if not d or d == 0 then return nil end
  local arr = readPointer(d + field("BallData", "abilities")); if not arr or arr == 0 then return nil end
  local n = readInteger(arr + 0x18) or 0
  local set = {}
  for i = 0, math.min(n, 16) - 1 do local v = readInteger(arr + 0x20 + i * 4); if v and v ~= 0 then set[v] = true end end
  return set
end

def(18, "identity", { kind = "T", title = "Colour Identities", desc = "Each colour leans into its role: orange/gray +1 damage, green poison spreads +1, red splash +1, yellow lightning x1.25, blue speed x1.15, pink speed-over-time +0.15, purple boost +1 s.",
  mods = function() return {
    { f = "damage", add = 1, ball = "orange" }, { f = "poisonSpreads", add = 1, ball = "green" },
    { f = "hitSpread", add = 1, ball = "red" }, { f = "lightningRate", mul = 1.25, ball = "yellow" },
    { f = "speedMult", mul = 1.15, ball = "blue" }, { f = "speedOverTimeMult", add = 0.15, ball = "pink" },
    { f = "damage", add = 1, ball = "gray" },   -- not gravityForce: Ball.cs:538 recomputes it
    { f = "boostDuration", add = 1, ball = "purple" } } end })

def(19, "focus", { kind = "T", title = "Equipped Focus", desc = "The ball colour you have equipped gets +20% speed and +1 damage.",
  step = function(self) self.ball = equippedColour() end,
  mods = function(self)
    if not self.ball then return {} end
    return { { f = "speedMult", mul = 1.2, ball = self.ball }, { f = "damage", add = 1, ball = self.ball } }
  end,
  status = function(self) return self.ball and ("Focused: " .. self.ball) or "merged ball - no focus" end })

def(25, "chain", { kind = "T", title = "Kill Chain", desc = "Each 10 s window that out-mines the one before adds a stack (max 5): +5% speed each, splash +1 at 3+. A slower window breaks the chain.",
  stack = 0,
  step = function(self)
    if not self.wT then self.wT, self.wM = now + 10, G.mined; return end
    if now < self.wT then return end
    local d = G.mined - self.wM
    if self.prevW and d > self.prevW then self.stack = math.min(5, self.stack + 1) else self.stack = 0 end
    self.prevW, self.wT, self.wM = d, now + 10, G.mined
  end,
  mods = function(self)
    if self.stack == 0 then return {} end
    local t = { { f = "speedMult", mul = 1 + 0.05 * self.stack } }
    if self.stack >= 3 then t[2] = { f = "hitSpread", add = 1 } end
    return t
  end,
  off = function(self) self.stack, self.wT, self.prevW = 0, nil, nil end,
  status = function(self) return "Chain x" .. self.stack end })

def(29, "bloom", { kind = "T", title = "Treasure Bloom", desc = "Breaking a treasure gives your equipped colour 20 s of +1 to each of its abilities (pierce, poison, smash, lightning).",
  onTreasure = function()
    local c = equippedColour()
    local mods = {}
    local ok, set = pcall(abilitiesOf, c)
    if c and ok and set then
      local map = { [1] = "piercingDamage", [2] = "poisonSpreads", [3] = "hitSpread", [4] = "lightningDamage" }
      for v, f in pairs(map) do if set[v] then mods[#mods + 1] = { f = f, add = 1, ball = c } end end
    end
    if #mods == 0 then mods = { { f = "damage", add = 1, ball = c } } end
    effect("bloom", 20, mods, "Bloom: " .. (c or "all"))
    shake(0.4)
  end })

local function inMerge()
  local ok, v = pcall(function()
    local a = inst("AbilityMergeManager", "Instance"); if not a then return false end
    return (readBytes(a + field("AbilityMergeManager", "inMergeSequence"), 1) or 0) ~= 0
  end)
  return ok and v or false
end

def(32, "mastery", { kind = "T", title = "Merged Mastery", desc = "Golden and silver balls gain +1 damage per distinct ability they carry (max +3).",
  mods = function()
    if inMerge() then return {} end
    local t = {}
    for _, c in ipairs({ "golden", "silver" }) do
      local ok, set = pcall(abilitiesOf, c)
      local n = 0; if ok and set then for _ in pairs(set) do n = n + 1 end end
      if n > 0 then t[#t + 1] = { f = "damage", add = math.min(3, n), ball = c } end
    end
    return t
  end })

def(26, "rally", { kind = "B", title = "Recall Rally", desc = "30 s: balls that can recall get half the recall cooldown and +1 recall capacity.",
  price = function() return costOf2(60, 0.03, 800) end,
  buy = function(self)
    local bs = inst("BallStats"); local mods = {}
    for _, c in ipairs(BALLS) do
      local ok, r = pcall(function()
        local d = readPointer(bs + field("BallStats", c .. "Data"))
        return d and d ~= 0 and (readBytes(d + field("BallData", "recalling"), 1) or 0) ~= 0
      end)
      if ok and r then
        mods[#mods + 1] = { f = "recallCooldown", mul = 0.5, ball = c }
        mods[#mods + 1] = { f = "recallMaxCapacity", add = 1, ball = c }
      end
    end
    if #mods == 0 then return false, "no recalling balls" end
    if not spend(self.price()) then return false end
    effect("rally", 30, mods, "Rally"); return true
  end,
  status = function(self)
    local e = M.effects.rally
    return (e and (left(e.untilT) .. "s left  ") or "") .. fmt(self.price())
  end })

local SLOTMAX = 8
local function slotPrice(n) return n < 4 and math.floor(5000 * 3 ^ n) or math.floor(135000 * 2.5 ^ (n - 3)) end
def(50, "slot", { kind = "B", title = "Extra Slot", desc = "Permanently adds one loadout slot. Up to 8: 5K, 15K, 45K, 135K, then 338K, 844K, 2.1M, 5.3M.",
  price = function() return slotPrice(M.stat.slots or 0) end,
  buy = function(self)
    local n = M.stat.slots or 0
    if n >= SLOTMAX then return false, "all " .. SLOTMAX .. " bought" end
    if not spend(self.price()) then return false end
    M.stat.slots = n + 1; M.saveUnlocks()
    notice("Loadout slot bought (" .. M.stat.slots .. "/" .. SLOTMAX .. ")", "gold"); return true
  end,
  status = function() return (M.stat.slots or 0) .. "/" .. SLOTMAX .. " bought" end })

def(44, "overdrive", { kind = "B", title = "Overdrive", desc = "20 s of double speed for every ball. Stacks time.",
  price = function() return costOf2(120, 0.05, 1500) end,
  buy = function(self) if not spend(self.price()) then return false end
    effect("overdrive", 20, { { f = "speedMult", mul = 2 } }, "Overdrive"); return true end })

-- Golden Hour ranks: I 120 s +100% ... each rank +60 s +50% ... V 360 s +300%
local function ghRank() return (M.ranks and M.ranks.goldenhour) or 1 end
local function ghSecs() return 60 + 60 * ghRank() end
local function ghPct() return 0.5 + 0.5 * ghRank() end
def(45, "goldenhour", { kind = "B", title = "Golden Hour", ranked = true, maxRank = 5,
  desc = "For a while every pixel you mine pays out extra. Rank I: 120 s, +100%. Each rank adds 60 s and +50% (Rank V: 360 s, +300%).",
  price = function() return costOf2(150, 0.05, 2000) end,
  buy = function(self) if not spend(self.price()) then return false end
    self.untilT = math.max(self.untilT or now, now) + ghSecs(); self.lastM = self.lastM or G.mined; return true end,
  step = function(self)
    if not self.untilT or now > self.untilT then self.lastM = nil; return end
    local d = (G.mined or 0) - (self.lastM or G.mined); self.lastM = G.mined
    if d > 0 then local n = math.floor(d * ghPct()); if n > 0 then addBank(n); self.total = (self.total or 0) + n end end
  end,
  status = function(self)
    local tag = ghSecs() .. "s +" .. math.floor(ghPct() * 100) .. "%"
    if self.untilT and now < self.untilT then return math.ceil(self.untilT - now) .. "s left  +" .. fmt(self.total or 0) end
    return tag .. (self.total and ("  (+" .. fmt(self.total) .. " so far)") or "")
  end })

def(46, "feast", { kind = "B", title = "Colour Feast", desc = "Your equipped ball colour gets +2 damage for 60 s.",
  price = function() return costOf2(90, 0.04, 1000) end,
  buy = function(self)
    local bs = M.inst("BallShooting", "<Instance>k__BackingField")
    local btn = bs and readPointer(bs + field("BallShooting", "activeBallButton"))
    local idx = btn and btn ~= 0 and readInteger(btn + field("BallButton", "ballColor"))
    local SC = { [0] = "orange", "green", "red", "yellow", "blue", "pink", "gray", "golden", "purple", "silver" }
    local c = idx and SC[idx]; if not c then return false, "equip a ball colour first" end
    if not spend(self.price()) then return false end
    effect("feast_" .. c, 60, { { f = "damage", add = 2, ball = c } }, "Feast " .. c); return true, nil, "Colour Feast: " .. c .. " +2 damage"
  end })

def(47, "recallreset", { kind = "B", title = "Quick Turnaround", desc = "For 30 s every ball's recall cooldown is cut to a quarter.",
  price = function() return costOf2(60, 0.03, 800) end,
  buy = function(self) if not spend(self.price()) then return false end
    effect("recallreset", 30, { { f = "recallCooldown", mul = 0.25 } }, "Quick Turnaround"); return true end })

def(48, "futures", { kind = "B", title = "Pixel Futures", desc = "Pay now, get 130% back, dripped over the next 2 minutes. One contract at a time.",
  price = function() return costOf2(120, 0.10, 1000) end,
  buy = function(self)
    if self.left and self.left > 0 then return false, "a future is still paying out" end
    local c = self.price(); if not spend(c) then return false end
    self.left = math.floor(c * 1.3); self.per = math.ceil(self.left / 240); return true
  end,
  step = function(self)
    if not self.left or self.left <= 0 then return end
    local n = math.min(self.per, self.left); addBank(n); self.left = self.left - n
  end,
  status = function(self) return (self.left and self.left > 0) and ("paying " .. fmt(self.left) .. " more") or "" end })

def(30, "insurance", { kind = "B", title = "Insurance Policy", desc = "5 min cover: a lost wager or a dud Mystery Box pays half the stake back.",
  price = function() return costOf2(120, 0.03, 1000) end,
  buy = function(self)
    if M.insuredUntil and now < M.insuredUntil then return false, "already insured" end
    if not spend(self.price()) then return false end
    M.insuredUntil = now + 300; return true
  end,
  status = function(self)
    if M.insuredUntil and now < M.insuredUntil then return "insured " .. left(M.insuredUntil) .. "s" end
    return fmt(self.price())
  end })

local function short(n)
  n = math.floor(n or 0)
  if n >= 1e6 then return string.format("%.1fM", n / 1e6) elseif n >= 1e4 then return string.format("%.0fk", n / 1e3)
  elseif n >= 1e3 then return string.format("%.1fk", n / 1e3) end
  return tostring(n)
end

-- Contract Board: idle -> offer -> active -> (win | fail/abandon -> cooldown 60 s)
def(31, "contracts", { kind = "B", title = "Contract Board", desc = "Take a contract: hit a mining or treasure target in time for a payout. Failing or abandoning only costs a 60 s cooldown.",
  price = function() return 0 end,
  roll = function(self)
    local r = rate()
    local floor = math.max(500, math.floor(0.001 * (G.mined or 0)))
    local k = math.random(3)
    local o
    if k == 1 then local t = math.floor(math.max(floor, r * 60 * 1.3)); o = { kind = "mine", target = t, secs = 60, pay = math.floor(t * 0.25) }
    elseif k == 2 then local t = math.floor(math.max(floor, r * 180 * 1.25)); o = { kind = "mine", target = t, secs = 180, pay = math.floor(t * 0.25) }
    else o = { kind = "treasure", target = 1, secs = 600, pay = math.floor(math.max(2000, 120 * r)) } end
    self.offer, self.offerT = o, now
  end,
  buy = function(self)
    if self.active then return false, "a contract is already running" end
    if self.coolT and now < self.coolT then return false, "cooldown " .. left(self.coolT) .. "s" end
    if not self.offer then self:roll() end
    local o = self.offer
    self.active = { kind = o.kind, target = o.target, pay = o.pay, secs = o.secs, untilT = now + o.secs, start = G.mined, got = 0 }
    self.offer = nil
    return true, nil, "Contract accepted"
  end,
  abandon = function(self)
    if not self.active then return end
    self.active = nil; self.coolT = now + 60; notice("Contract abandoned", "bad")
  end,
  onTreasure = function(self) if self.active and self.active.kind == "treasure" then self.active.got = self.active.got + 1 end end,
  progress = function(self)
    local a = self.active; if not a then return 0 end
    local got = a.kind == "mine" and (G.mined - a.start) or a.got
    return math.min(1, got / math.max(1, a.target)), got
  end,
  step = function(self)
    if not (M.isUnlocked and M.isUnlocked("contracts")) then return end
    local a = self.active
    if a then
      local locked = false
      pcall(function() locked = (readBytes(static("CameraController", "inputLocked"), 1) or 0) ~= 0 end)
      if locked then a.untilT = a.untilT + TICK end   -- countdown pauses during cinematics
      local f = self:progress()
      if f >= 1 then
        addBank(a.pay); self.active = nil; self.coolT = nil
        M.stat.contracts = (M.stat.contracts or 0) + 1; M.saveUnlocks()
        shake(0.6); notice("Contract complete: +" .. fmt(a.pay), "gold")
      elseif now >= a.untilT then
        self.active = nil; self.coolT = now + 60; notice("Contract failed", "bad")
      end
    elseif not (self.coolT and now < self.coolT) then
      -- only (re)roll while the player is actually mining
      if (not self.offer or now >= (self.offerT or 0) + 300) and (M.minedOver(30) or 0) > 0 then self:roll() end
    end
  end,
  status = function(self)
    local a = self.active
    if a then
      local _, got = self:progress()
      return "Active " .. short(got) .. "/" .. short(a.target) .. " " .. left(a.untilT) .. "s"
    end
    if self.coolT and now < self.coolT then return "Cooldown " .. left(self.coolT) .. "s" end
    local o = self.offer
    if not o then return "" end
    if o.kind == "treasure" then return "Offer: Find a treasure in " .. o.secs .. "s - pays " .. short(o.pay) end
    return "Offer: Mine " .. short(o.target) .. " in " .. o.secs .. "s - pays " .. short(o.pay)
  end })

M.perks = PERKS

-- ================================================================== history (for the wager)
local hist = {}
function M.minedOver(secs)
  local t0 = now - secs
  if #hist == 0 or hist[1].t > t0 + 1 then return nil end
  for i = #hist, 1, -1 do if hist[i].t <= t0 then return G.mined - hist[i].m end end
  return nil
end
-- average pixels/s over up to `secs` (uses whatever history exists if shorter; 0 under 10 s)
function M.avgRate(secs)
  if #hist == 0 then return 0 end
  local t0, base = now - secs, hist[1]
  for i = #hist, 1, -1 do if hist[i].t <= t0 then base = hist[i]; break end end
  local span = now - base.t
  if span < 10 then return 0 end
  return math.max(0, (G.mined - base.m) / span)
end
-- highest bank seen in the last `secs`
function M.bankPeak(secs)
  local p, t0 = G.bank or 0, now - secs
  for i = #hist, 1, -1 do local h = hist[i]; if h.t < t0 then break end; if (h.b or 0) > p then p = h.b end end
  return p
end

-- ================================================================== unlocks
-- Every perk and shop item starts locked. Unlocking is a one-time pixel price (a share of your
-- LIFETIME mined pixels, so it tracks progress) plus a requirement. Persisted in mpx-unlocks.txt.
local UNLOCKFILE = DIR .. "mpx-unlocks.txt"
local T1, T2, T3, T4 = "Tier I - Basics", "Tier II - Tactics", "Tier III - Treasure", "Tier IV - Endgame"
local S1, S2 = "Market", "Black Market"
local function found() return G.found or 0 end
local function clearedPct() return (G.total or 0) > 0 and G.mined * 100 / G.total or 0 end
local unlocked = {}
local function isU(n) return unlocked[n] == true end
local function countTier(t) local n = 0; for k, u in pairs(M.UNL) do if u.g == t and isU(k) then n = n + 1 end end; return n end

M.UNL = {
  overclock = { g = T1, pct = 0.02, min = 200 }, shrapnel = { g = T1, pct = 0.02, min = 200 },
  interest  = { g = T1, pct = 0.02, min = 200 }, tides    = { g = T1, pct = 0.02, min = 200 },
  rebate    = { g = T1, pct = 0.02, min = 200 },
}
local function t2() return countTier(T1) >= 2 and clearedPct() >= 1, "needs 2 Tier I perks and 1% cleared" end
local function t3() return found() >= 1, "needs 1 golden/silver pixel found" end
for _, n in ipairs({ "quickrecall", "plague", "storm", "favoured", "loyalty", "lucky" }) do M.UNL[n] = { g = T2, pct = 0.04, min = 1500, req = t2 } end
for _, n in ipairs({ "heat", "echo", "aftershock", "haste", "milestones", "nightshift" }) do M.UNL[n] = { g = T3, pct = 0.06, min = 4000, req = t3 } end
M.UNL.rubberband = { g = T4, pct = 0.08, min = 10000, req = function() return clearedPct() >= 50, "needs 50% cleared" end }
local function needs(perk, title) return function() return isU(perk), "needs " .. title .. " unlocked" end end
M.UNL.mystery    = { g = S1, pct = 0.01, min = 100 }
M.UNL.frenzy     = { g = S1, pct = 0.03, min = 500, req = needs("overclock", "Overclock") }
M.UNL.demolition = { g = S1, pct = 0.03, min = 500, req = needs("shrapnel", "Shrapnel") }
M.UNL.vault      = { g = S1, pct = 0.03, min = 500, req = needs("interest", "Compound Interest") }
M.UNL.thunderhead= { g = S1, pct = 0.04, min = 1500, req = needs("storm", "Static Storm") }
M.UNL.miasma     = { g = S1, pct = 0.04, min = 1500, req = needs("plague", "Plague Bloom") }
M.UNL.bounty     = { g = S2, pct = 0.05, min = 3000, req = t3 }
M.UNL.wager      = { g = S2, pct = 0.05, min = 3000, req = needs("heat", "Hot Streak") }
M.UNL.divination = { g = S2, pct = 0.06, min = 4000, req = needs("bounty", "Bounty Contract") }
M.UNL.identity   = { g = T2, pct = 0.04, min = 1500, req = t2 }
M.UNL.focus      = { g = T1, pct = 0.02, min = 200 }
M.UNL.magnet     = { g = T2, pct = 0.04, min = 2500, req = t2 }
M.UNL.shockwave  = { g = T2, pct = 0.04, min = 2500, req = t2 }
M.UNL.vortex     = { g = T2, pct = 0.04, min = 2500, req = t2 }
M.UNL.surge      = { g = T3, pct = 0.06, min = 5000, req = t3 }
M.UNL.teleport   = { g = T3, pct = 0.06, min = 6000, req = t3 }
M.UNL.underdog   = { g = T2, pct = 0.04, min = 2000, req = t2 }
M.UNL.majority   = { g = T2, pct = 0.04, min = 2000, req = t2 }
M.UNL.gravflip   = { g = T2, pct = 0.04, min = 1500, req = t2 }
M.UNL.numbers    = { g = T1, pct = 0.02, min = 600 }
M.UNL.minimalist = { g = T3, pct = 0.06, min = 4000, req = t3 }
M.UNL.wildcard   = { g = T4, pct = 0.08, min = 12000, req = function() return clearedPct() >= 10, "needs 10% cleared" end }
M.UNL.goldcompass   = { g = T3, pct = 0, min = 7500, cap = 7500, req = t3 }
M.UNL.upgradehunter = { g = T2, pct = 0.04, min = 3000, req = t2 }
M.UNL.veinseeker    = { g = T2, pct = 0.04, min = 3000, req = t2 }
M.UNL.momentum   = { g = T2, pct = 0.04, min = 1500, req = t2 }
M.UNL.overflow   = { g = T2, pct = 0.04, min = 2000, req = t2 }
M.UNL.secondwind = { g = T2, pct = 0.04, min = 1500, req = t2 }
M.UNL.tithe      = { g = T3, pct = 0.06, min = 4000, req = t3 }
M.UNL.compass    = { g = T3, pct = 0, min = 5000, cap = 5000 }
M.UNL.chain      = { g = T3, pct = 0.06, min = 4000, req = t3 }
M.UNL.bloom      = { g = T3, pct = 0.06, min = 4000, req = t3 }
M.UNL.mastery    = { g = T4, pct = 0.08, min = 10000, req = function() return clearedPct() >= 25, "needs 25% cleared" end }
M.UNL.rally      = { g = S1, pct = 0.03, min = 800, req = needs("quickrecall", "Quick Recall") }
M.UNL.slot       = { g = S1, pct = 0, min = 1000, cap = 1000 }
M.UNL.overdrive  = { g = S1, pct = 0.03, min = 1500 }
M.UNL.feast      = { g = S1, pct = 0.03, min = 1000 }
M.UNL.recallreset= { g = S1, pct = 0.02, min = 800 }
M.UNL.goldenhour = { g = S2, pct = 0.05, min = 4000, req = t3 }
M.UNL.futures    = { g = S2, pct = 0.05, min = 3000, req = needs("vault", "Vault Bond") }
M.UNL.insurance  = { g = S2, pct = 0.05, min = 3000, req = needs("wager", "Double or Nothing") }
M.UNL.contracts  = { g = S1, pct = 0.03, min = 1000, req = function() return clearedPct() >= 2, "needs 2% cleared" end }
local GORDER = { [T1] = 1, [T2] = 2, [T3] = 3, [T4] = 4, [S1] = 5, [S2] = 6 }
local GROUPS = { T1, T2, T3, T4, S1, S2 }
local GCAP = { [T1] = 50000, [T2] = 250000, [T3] = 1000000, [T4] = 3000000, [S1] = 200000, [S2] = 750000 }
-- group gate progress 0..1 (numeric gates only)
local GPROG = {
  [T2] = function() return math.min(countTier(T1) / 2, clearedPct() / 1) end,
  [T3] = function() return math.min(1, found() / 1) end,
  [T4] = function() return clearedPct() / 25 end,
}

-- file: bare lines = unlocked names; "k:name=v" = keyed values (rank:<perk>=n, stat:<name>=n)
do
  local f = io.open(UNLOCKFILE, "r")
  if f then
    for l in f:lines() do
      if l:find(":", 1, true) then
        local k, n, v = l:match("^%s*(%w+):(%w+)=(%-?%d+)")
        if k == "rank" then M.ranks[n] = math.max(1, math.min(10, tonumber(v)))
        elseif k == "stat" then M.stat[n] = tonumber(v)
        elseif k == "on" then M.restore = M.restore or {}; M.restore[#M.restore + 1] = n end
      elseif l:match("%S") then unlocked[l:match("%S+")] = true end
    end
    f:close()
  end
end
local function saveUnlocks()
  local f = io.open(UNLOCKFILE, "w"); if not f then return end
  for k in pairs(unlocked) do f:write(k, "\n") end
  for k, v in pairs(M.ranks) do if v > 1 then f:write("rank:", k, "=", v, "\n") end end
  for k, v in pairs(M.stat) do f:write("stat:", k, "=", v, "\n") end
  for k in pairs(M.loadout or {}) do f:write("on:", k, "=1\n") end
  f:close()
end
M.saveUnlocks = saveUnlocks
local function unlockPrice(n)
  local u = M.UNL[n]
  return math.min(u.cap or GCAP[u.g] or math.huge, math.max(u.min, math.floor((G.mined or 0) * u.pct)))
end
local function unlockState(n)  -- ok, text
  local u = M.UNL[n]
  if u.req then local ok, why = u.req(); if not ok then return false, why end end
  local c = unlockPrice(n)
  if (G.bank or 0) < c then return false, "unlock for " .. fmt(c) .. " (have " .. fmt(G.bank or 0) .. ")" end
  return true, "unlock for " .. fmt(c)
end
M.isUnlocked = isU

-- ================================================================== ranks
local ROMAN = { "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X" }
local RSCALE = { 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5, 5.5 }
local function maxRank(p) return p.maxRank or 3 end
local function rankable(p) return ((p.kind == "T" and p.mods ~= nil) or p.ranked) and not p.norank end
local function rankOf(n) return M.ranks[n] or 1 end
local function rankPrice(n) return math.floor(unlockPrice(n) * 1.5 * rankOf(n)) end
local function rankState(n)  -- ok, text
  local p = PERKS[n]
  if not rankable(p) then return false, "not rankable" end
  local r = rankOf(n)
  if r >= maxRank(p) then return false, "MAX" end
  if r >= 4 and found() < 4 then return false, "needs 4 treasures" end
  if not isU(n) then return false, "locked" end
  if r == 2 and found() < 2 then return false, "needs 2 treasures" end
  local c = rankPrice(n)
  if (G.bank or 0) < c then return false, "Rank " .. ROMAN[r + 1] .. " for " .. fmt(c) end
  return true, "Rank " .. ROMAN[r + 1] .. " for " .. fmt(c)
end
local function scale(m, R)
  if R == 1 then return m end
  local o = { f = m.f, ball = m.ball, mul = m.mul, add = m.add }
  if m.mul and m.mul > 1 then o.mul = math.min(2.0, 1 + (m.mul - 1) * R)
  elseif m.mul and m.mul < 1 then o.mul = math.max(0.4, 1 - (1 - m.mul) * R) end
  if m.add then
    local a = m.add * R
    if FIELDS[m.f] == "int" then a = math.floor(a); if m.add >= 1 then a = math.max(1, a) end end
    if m.f == "hitSpread" then a = math.min(3, a) end
    o.add = a
  end
  return o
end
local function perkMods(p)  -- rank-scaled modifiers of one active perk
  local out = {}
  if not p.mods then return out end
  local R = rankable(p) and RSCALE[rankOf(p.name)] or 1
  for _, m in ipairs(p:mods() or {}) do out[#out + 1] = scale(m, R) end
  return out
end

function M.rank(name)
  local p = PERKS[name]; if not p then return false end
  ensureMono(); if not snapshot() then return false end
  local ok, why = rankState(name)
  if not ok then notice(p.title .. ": " .. why, "bad"); return false end
  local c = rankPrice(name)
  if not spend(c) then return false end
  M.ranks[name] = rankOf(name) + 1; saveUnlocks()
  shake(0.5); notice(p.title .. " reached Rank " .. ROMAN[M.ranks[name]], "gold")
  return true
end

-- ================================================================== loadout slots / exclusives / combos
local TIERS = { T1, T2, T3, T4 }
local function slotsMax()
  local n = 2
  for _, g in ipairs(TIERS) do if countTier(g) >= 1 then n = n + 1 end end
  return math.min(6, n) + (M.stat.slots or 0)
end
local function slotsUsed()
  local n = 0
  for k in pairs(M.active) do if PERKS[k] and PERKS[k].kind == "T" then n = n + 1 end end
  return n
end
M.slotsMax, M.slotsUsed = slotsMax, slotsUsed

M.EXCL = { heat = "chain", chain = "heat", echo = "bloom", bloom = "echo" }

local COMBOS = {
  { title = "Thunderplague", desc = "Static Storm + Plague Bloom: green lightning damage +1, yellow poison damage +1.",
    members = { "storm", "plague" },
    test = function() return M.active.storm and M.active.plague end,
    mods = { { f = "lightningDamage", add = 1, ball = "green" }, { f = "poisonDamage", add = 1, ball = "yellow" } } },
  { title = "Shrapnel Overload", desc = "Overclock + Shrapnel: red splash damage +1.",
    members = { "overclock", "shrapnel" },
    test = function() return M.active.overclock and M.active.shrapnel end,
    mods = { { f = "hitSpreadDamage", add = 1, ball = "red" } } },
  { title = "Wrecking Frenzy", desc = "Frenzy Draught + Demolition Charge running together: every ball pierces +1.",
    members = { "frenzy", "demolition" },
    test = function() return M.effects.frenzy and M.effects.demolition end,
    mods = { { f = "piercingDamage", add = 1 } } },
}
M.COMBOS = COMBOS

-- Switch off active T perks beyond the loadout, last-defined first.
local function enforceSlots()
  local mx, n = slotsMax(), slotsUsed()
  if n <= mx then return end
  for i = #ORDER, 1, -1 do
    local p = ORDER[i]
    if n <= mx then break end
    if p.kind == "T" and M.active[p.name] then
      M.active[p.name] = nil; if p.off then pcall(p.off, p) end; n = n - 1
    end
  end
  notice("Loadout is " .. mx .. " slots - extra perks switched off", "bad")
end
M.enforceSlots = enforceSlots

-- ================================================================== menu bridge
local MENU = nil
M.rows = {}
for _, p in ipairs(ORDER) do M.rows[#M.rows + 1] = p end
table.sort(M.rows, function(a, b)
  local ga, gb = GORDER[M.UNL[a.name].g], GORDER[M.UNL[b.name].g]
  if ga ~= gb then return ga < gb end
  return a.id < b.id
end)

function M.unlock(name)
  if not M.UNL[name] then error("unknown " .. tostring(name)) end
  if isU(name) then return true end
  ensureMono(); if not snapshot() then return false end
  local ok, why = unlockState(name)
  if not ok then notice(PERKS[name].title .. ": " .. why, "bad"); return false end
  local c = unlockPrice(name)
  if not spend(c) then return false end
  unlocked[name] = true; saveUnlocks()
  pcall(function() writeFloat(static("CameraController", "cameraShake"), 0.5) end)
  notice("Unlocked " .. PERKS[name].title .. " (" .. fmt(c) .. ")", "gold")
  return true
end

function M.unlockAll() for n in pairs(M.UNL) do unlocked[n] = true end; saveUnlocks() end  -- testing / sandbox

local CLS = "MpxMenu19"; M.CLS = CLS
local function menuAddrs()
  local c = mono_findClass("", CLS)
  if not c or c == 0 then return nil end
  local function arr(f) local p = readPointer(static(CLS, f)); return p and p ~= 0 and p or nil end
  local req, buf = arr("req"), arr("buf")
  if not req or not buf then return nil end
  return { req = req + 0x20, buf = buf + 0x20, bufCap = readInteger(buf + 0x18),
           len = static(CLS, "bufLen"), beat = static(CLS, "heartbeat") }
end

function M.menu()
  ensureMono()
  -- hide an older overlay build that may still be loaded in this game session
  for _, c in ipairs({ "MpxMenu", "MpxMenu2", "MpxMenu3", "MpxMenu4", "MpxMenu5", "MpxMenu6", "MpxMenu7", "MpxMenu8", "MpxMenu9", "MpxMenu10", "MpxMenu11", "MpxMenu12", "MpxMenu13", "MpxMenu14", "MpxMenu15", "MpxMenu16", "MpxMenu17", "MpxMenu18" }) do
    if (mono_findClass("", c) or 0) ~= 0 then pcall(function() writeInteger(static(c, "visible"), 0) end) end
  end
  -- injectDotNetDLL loads the assembly but (observed) does not run Init on this target,
  -- so Init is invoked explicitly; it is idempotent and only subscribes a main-thread callback.
  if (mono_findClass("", CLS) or 0) == 0 then
    injectDotNetDLL(MENUDLL, CLS, "Init", "")
    for _ = 1, 20 do if (mono_findClass("", CLS) or 0) ~= 0 then break end; sleep(100) end
  end
  local init = mono_findMethod("", CLS, "Init")
  if not init or init == 0 then error(CLS .. ".Init not found after inject") end
  mono_invoke_method(M.domain, init, 0, { { type = vtString, value = "" } })
  MENU = menuAddrs()
  if not MENU then error(CLS .. " class not visible after inject") end
  M.start()
  return true
end

local function clean(s) return (tostring(s or ""):gsub("[|\n]", " ")) end

local function cap1(s) return (s:gsub("^%l", string.upper)) end
local function num(v) if math.type and math.type(v) == "integer" then return tostring(v) end
  if v == math.floor(v) then return string.format("%d", v) end; return string.format("%.2f", v) end

local function tooltip(p)  -- ';'-joined lines for one row
  if p.kind == "B" or not p.mods then
    local t = { p.desc }
    if p.kind == "B" then local ok, c = pcall(p.price); if ok then t[#t + 1] = "Price " .. fmt(c) end end
    return table.concat(t, ";")
  end
  local parts = {}
  local okm, mods = pcall(perkMods, p)
  local bd = ballData() or {}
  if okm then
    for _, m in ipairs(mods) do
      for _, b in ipairs(BALLS) do
        if #parts >= 8 then break end
        if (not m.ball or m.ball == b) and bd[b] and FIELDS[m.f] then
          local e = bases[b .. "." .. m.f]
          local okf, fo = pcall(field, "BallData", m.f)
          local base = e and e.base or (okf and rd(FIELDS[m.f], bd[b] + fo))
          if base then
            local new = applyMod(m.f, FIELDS[m.f], base, m.mul or 1, m.add or 0)
            local s = cap1(b) .. " " .. m.f .. " " .. num(base) .. " -> " .. num(new)
            if m.mul and m.mul ~= 1 then s = s .. string.format(" (x%.2f)", m.mul) end
            parts[#parts + 1] = s
          end
        end
      end
    end
  end
  if #parts == 0 then parts[1] = p.desc end
  if rankable(p) then parts[#parts + 1] = "Rank " .. ROMAN[rankOf(p.name)] end
  return table.concat(parts, ";")
end

local function menuSync()
  if not MENU then return end
  local reqs = readBytes(MENU.req, 64 * 4, true)
  local hover = 0
  if reqs then
    for _, p in ipairs(ORDER) do
      local v = reqs[p.id * 4 + 1]
      if v and v ~= 0 then
        writeInteger(MENU.req + p.id * 4, 0)
        local ok, err = pcall(function()
          if v == 3 then M.unlock(p.name)
          elseif v == 1 and p.kind == "T" then if M.active[p.name] then M.off(p.name) else M.on(p.name) end
          elseif v == 2 and p.kind == "B" then M.buy(p.name)
          elseif v == 4 then M.rank(p.name)
          elseif v == 5 and p.name == "contracts" then PERKS.contracts:abandon() end
        end)
        if not ok then notice("error: " .. tostring(err), "bad") end
      end
    end
    if reqs[62 * 4 + 1] == 6 then writeInteger(MENU.req + 62 * 4, 0); M.panic() end
    hover = reqs[63 * 4 + 1] or 0   -- slot 63 belongs to the overlay; never cleared
  end

  local nU, nT = 0, 0
  for n in pairs(M.UNL) do nT = nT + 1; if isU(n) then nU = nU + 1 end end
  local sUsed, sMax = slotsUsed(), slotsMax()
  local full = sUsed >= sMax
  local comboOf = {}
  local cl = {}
  for _, c in ipairs(COMBOS) do
    local on = c.test() and true or false
    if on then for _, m in ipairs(c.members) do comboOf[m] = true end end
    cl[#cl + 1] = table.concat({ "C", clean(c.title), on and 1 or 0, clean(c.desc) }, "|")
  end
  local insured = M.insuredUntil and now < M.insuredUntil

  local function build(dropLockedDesc)
    local L = {}
    L[#L + 1] = "H|v3|Pixel Perks"
    L[#L + 1] = string.format("S|%s|%s|%.0f|%.2f%%|%d|%d|%d|%d|%d", fmt(G.bank or 0), fmt(G.left or 0), G.pps or 0,
      clearedPct(), nU, nT, sUsed, sMax, math.floor(G.bank or 0))
    for _, e in pairs(M.effects) do L[#L + 1] = string.format("E|%s|%d|%d|buff", clean(e.label), left(e.untilT), e.total or 1) end
    for _, b in ipairs(PERKS.vault.bonds) do L[#L + 1] = string.format("E|Bond %s|%d|300|bond", fmt(b.n), left(b.t)) end
    local ca = PERKS.contracts.active
    if ca then L[#L + 1] = string.format("E|Contract|%d|%d|contract", left(ca.untilT), ca.secs) end
    if insured then L[#L + 1] = string.format("E|Insured|%d|300|insurance", left(M.insuredUntil)) end
    L[#L + 1] = "N|" .. noticeSeq .. "|" .. (M.lastKind or "ok") .. "|" .. clean(M.lastNotice)
    for _, g in ipairs(GROUPS) do
      local cnt, anyU, need, gate = 0, false, "", true
      for _, p in ipairs(ORDER) do
        local u = M.UNL[p.name]
        if u.g == g then
          cnt = cnt + 1
          if isU(p.name) then anyU = true
          elseif need == "" and u.req then local ok, why = u.req(); if not ok then need = why or ""; gate = false end end
        end
      end
      local prog = gate and 1 or (GPROG[g] and math.max(0, math.min(1, GPROG[g]())) or 0)
      L[#L + 1] = table.concat({ "G", clean(g), (not anyU and not gate) and 1 or 0, string.format("%.2f", prog),
        clean(need), cnt, GORDER[g] }, "|")
    end
    for _, c in ipairs(cl) do L[#L + 1] = c end
    for _, p in ipairs(M.rows) do
      local u = M.UNL[p.name]
      local locked = not isU(p.name)
      local st, lockText, can = "", "", false
      local prog = ""
      if locked then
        can, lockText = unlockState(p.name)
        prog = string.format("%.2f", math.min(1, (G.bank or 0) / math.max(1, unlockPrice(p.name))))
      elseif p.status and (p.kind == "B" or M.active[p.name]) then
        local ok, s = pcall(p.status, p); st = ok and s or "?"
      end
      if not locked and p.kind == "B" then
        local ok, c = pcall(p.price)
        prog = string.format("%.2f", (ok and c > 0) and math.min(1, (G.bank or 0) / c) or 1)
      end
      local rk, rkText, canR = 0, "", false
      if rankable(p) then
        rk = rankOf(p.name); canR, rkText = rankState(p.name)
        if rk >= maxRank(p) then rkText = "MAX" end
      else rkText = "not rankable" end
      local tags = {}
      if rankable(p) then tags[#tags + 1] = "max" .. maxRank(p) end
      if p.kind == "T" and full and not M.active[p.name] then tags[#tags + 1] = "slotfull" end
      if M.EXCL[p.name] then tags[#tags + 1] = "excl:" .. PERKS[M.EXCL[p.name]].title end
      if comboOf[p.name] then tags[#tags + 1] = "combo" end
      if insured and (p.name == "wager" or p.name == "mystery" or p.name == "insurance") then tags[#tags + 1] = "insured" end
      if p.name == "contracts" then
        if ca then tags[#tags + 1] = "running"; prog = string.format("%.2f", (PERKS.contracts:progress()))
        elseif PERKS.contracts.offer then tags[#tags + 1] = "offer" end
      end
      local desc = (dropLockedDesc and locked) and "" or p.desc
      L[#L + 1] = table.concat({ "R", p.id, p.kind, M.active[p.name] and 1 or 0, clean(p.title), clean(desc), clean(st),
        locked and 1 or 0, clean(lockText), can and 1 or 0, clean(u.g), "", prog, rk, clean(rkText), canR and 1 or 0,
        clean(table.concat(tags, ",")) }, "|")
    end
    if hover > 0 then
      local hp
      for _, p in ipairs(ORDER) do if p.id == hover - 1 then hp = p end end
      if hp then local ok, t = pcall(tooltip, hp); L[#L + 1] = "T|" .. hp.id .. "|" .. clean(ok and t or hp.desc) end
    end
    return table.concat(L, "\n")
  end

  local text = build(false)
  if #text > 60000 then text = build(true) end
  local n = math.min(#text, MENU.bufCap)
  if n < #text then   -- don't cut a UTF-8 sequence: back off to before its lead byte
    local c = text:byte(n + 1)
    if c and c >= 0x80 and c < 0xC0 then
      while n > 0 and text:byte(n) >= 0x80 and text:byte(n) < 0xC0 do n = n - 1 end
      if n > 0 and text:byte(n) >= 0xC0 then n = n - 1 end
    end
  end
  local bytes = { text:byte(1, n) }
  writeBytes(MENU.buf, bytes)
  writeInteger(MENU.len, #bytes)
  writeInteger(MENU.beat, (readInteger(MENU.beat) or 0) + 1)
end

-- ================================================================== tick
local prev = nil
local function tick()
  if not ensureMono() then error("mono not available") end
  now = now + TICK
  if not snapshot() then return end

  -- events: purchases (bank fell beyond mining + our own writes) and treasure found
  if prev then
    local d = G.bank - prev.bank - (G.mined - prev.mined) - ourBankDelta
    if d < -5 then for name in pairs(M.active) do local p = PERKS[name]; if p.onPurchase then p:onPurchase(-d) end end end
    -- treasure events come from the discovered bool[] count: a world swap can shrink the
    -- positions-left lists without anything being found, and each find fires once
    local nf = (G.found or 0) - (prev.found or 0)
    -- require the positions-left count to drop too, so loading another world's discovered[] doesn't fire
    -- discovery (pixel revealed) and collection (removed from positions-left) happen at different
    -- times, so bank the discoveries as credit and fire when a collection consumes one
    local drop = (prev.treasure or 0) - (G.treasure or 0)
    if nf > 0 and nf <= 5 then M.treasureCredit = (M.treasureCredit or 0) + nf end
    local fire = 0
    if drop > 0 and drop <= 5 then fire = math.min(drop, M.treasureCredit or 0); M.treasureCredit = (M.treasureCredit or 0) - fire end
    for _ = 1, fire do
      for name in pairs(M.active) do local p = PERKS[name]; if p.onTreasure then p:onTreasure() end end
      PERKS.bounty:onTreasure()
      PERKS.contracts:onTreasure()
    end
  end
  ourBankDelta = 0

  hist[#hist + 1] = { t = now, m = G.mined, b = G.bank }
  while #hist > 0 and hist[1].t < now - 310 do table.remove(hist, 1) end

  for name in pairs(M.active) do local p = PERKS[name]; if p.step then p:step() end end
  for _, p in ipairs(ORDER) do if p.kind == "B" and p.step then p:step() end end

  for k, e in pairs(M.effects) do if now >= e.untilT then M.effects[k] = nil end end
  fold(M.collect())
  saveBases()

  prev = { bank = G.bank, mined = G.mined, treasure = G.treasure, found = G.found }
  menuSync()
end

function M.start()
  pcall(enforceSlots)
  if M.timer then return end
  M.timer = createTimer(nil, false); M.timer.Interval = TICK * 1000
  M.timer.OnTimer = function()
    local ok, err = pcall(tick)
    if ok then M.fails = 0 else
      M.fails = M.fails + 1; say("tick error: " .. tostring(err))
      if M.fails >= 5 then say("5 failures, stopping timer"); M.stop() end
    end
  end
  M.timer.Enabled = true
end

function M.stop() if M.timer then M.timer.destroy(); M.timer = nil end end

function M.on(name)
  local p = PERKS[name]; if not p or p.kind ~= "T" then error("unknown perk " .. tostring(name)) end
  if not isU(name) then notice(p.title .. " is locked", "bad"); return false end
  if M.active[name] then return true end
  local partner = M.EXCL[name]
  if partner and M.active[partner] then
    M.off(partner); notice(PERKS[partner].title .. " switched off (exclusive with " .. p.title .. ")", "ok")
  end
  local u, m = slotsUsed(), slotsMax()
  if u >= m then notice("Loadout full (" .. u .. "/" .. m .. ") - turn a perk off", "bad"); return false end
  M.active[name] = true; M.start()
  if M.loadout then M.loadout[name] = true; pcall(saveUnlocks) end
  notice(p.title .. " on", "ok")
  return true
end

function M.panic()
  for name in pairs(M.active) do
    local p = PERKS[name]
    if p.kind == "T" then M.active[name] = nil; if p.off then pcall(p.off, p) end end
  end
  pcall(function() fold(M.collect()); saveBases() end)
  notice("All perks off", "ok")
end

function M.off(name)
  local p = PERKS[name]; if not p then return end
  M.active[name] = nil
  if M.loadout and M.loadout[name] then M.loadout[name] = nil; pcall(saveUnlocks) end
  if p.off then pcall(p.off, p) end
  pcall(function() ensureMono(); snapshot(); fold(M.collect()); saveBases() end)
end

function M.collect()  -- rank-scaled perk mods, then combos, then timed effects (combos/effects unscaled)
  local mods = {}
  for name in pairs(M.active) do
    for _, m in ipairs(perkMods(PERKS[name])) do mods[#mods + 1] = m end
  end
  for _, c in ipairs(COMBOS) do if c.test() then for _, m in ipairs(c.mods) do mods[#mods + 1] = m end end end
  for _, e in pairs(M.effects) do for _, m in ipairs(e.mods) do mods[#mods + 1] = m end end
  return mods
end

function M.buy(name)
  local p = PERKS[name]; if not p or p.kind ~= "B" then error("unknown item " .. tostring(name)) end
  if not M.isUnlocked(name) then notice(p.title .. " is locked", "bad"); return false end
  ensureMono(); if not snapshot() then notice("game not ready", "bad"); return false end
  local price = p.price()
  local ok, why, said = p:buy()
  if ok then notice(said or (p.title .. " bought for " .. fmt(price)), "ok")
  else notice(p.title .. ": " .. (why or ("need " .. fmt(price) .. " pixels")), "bad") end
  M.start()
  return ok
end

-- Runtime state (vault bonds, futures, golden hour, contracts, effects, sidecar clock) is carried
-- across a reload in the CE-global MPX_CARRY so updating the script never loses in-progress things.
local CARRY_M = { "treasureCredit", "insuredUntil", "minedOver", "divinedT", "bankPeak", "avgRate" }
local SKIP = { id = 1, name = 1, title = 1, desc = 1, kind = 1, ranked = 1, maxRank = 1, norank = 1 }
local function snapshot()
  local c = { now = now, effects = M.effects, m = {}, perks = {} }
  for _, k in ipairs(CARRY_M) do if type(M[k]) ~= "function" then c.m[k] = M[k] end end
  for n, p in pairs(PERKS) do
    local t = {}
    for k, v in pairs(p) do
      if not SKIP[k] and type(v) ~= "function" and not (type(v) == "table" and v.kind and v.title) then t[k] = v end
    end
    if next(t) then c.perks[n] = t end
  end
  return c
end
function M.shutdown()
  if not M.isDown then pcall(function() MPX_CARRY = snapshot() end) end   -- a 2nd shutdown must not overwrite it
  M.isDown = true
  for name in pairs(M.active) do local p = PERKS[name]; if p.off then pcall(p.off, p) end end
  M.active, M.effects = {}, {}
  pcall(function() ensureMono(); fold({}); saveBases() end)
  M.stop()
  if MENU then pcall(function()
    local t = "H|Perks off - enable the table in Cheat Engine"
    writeBytes(MENU.buf, { t:byte(1, -1) }); writeInteger(MENU.len, #t)
    writeInteger(MENU.beat, (readInteger(MENU.beat) or 0) + 1)
  end) end
end

-- ================================================================== CE readouts / compass
function M.bind()
  ensureMono()
  pcall(enforceSlots)
  local p = pm()
  if p then
    registerSymbol("mpxPixels", p + field("PointsManager", "pixelsAvailable"), true)
    registerSymbol("mpxPixelsLeft", p + field("PointsManager", "pixelsLeft"), true)
    registerSymbol("mpxPerSec", p + field("PointsManager", "pixelsPerSec"), true)
  end
  return p ~= nil
end

function M.compass()
  ensureMono()
  local out = {}
  for _, c in ipairs({ { "GoldenPixelManager", "goldenPixelPositionsLeft" }, { "SilverPixelManager", "silverPixelPositionsLeft" } }) do
    local m = inst(c[1]); local n, arr, pts = 0, nil, {}
    if m then
      n, arr = listOf(m, c[1], c[2])
      for i = 0, math.min(n, 8) - 1 do
        pts[#pts + 1] = string.format("(%.0f, %.0f)", readFloat(arr + 0x20 + i * 8), readFloat(arr + 0x24 + i * 8))
      end
    end
    out[#out + 1] = c[1]:gsub("PixelManager", "") .. ": " .. n .. " left " .. table.concat(pts, " ")
  end
  return table.concat(out, "\n")
end

ensureMono()
math.randomseed(os.time())
M.start()
-- restore the loadout that was on when the sidecar was last shut down / reloaded
do
  if MPX_CARRY then
    local c = MPX_CARRY; MPX_CARRY = nil
    pcall(function()
      now = c.now or now
      for k, v in pairs(c.effects or {}) do M.effects[k] = v end
      for k, v in pairs(c.m or {}) do M[k] = v end
      for n, t in pairs(c.perks or {}) do local p = PERKS[n]; if p then for k, v in pairs(t) do p[k] = v end end end
    end)
  end
  local want = M.restore or {}; M.restore = nil; M.loadout = {}
  for _, n in ipairs(want) do if PERKS[n] then pcall(M.on, n) end end
  for n in pairs(M.active) do M.loadout[n] = true end
end
say("loaded")
