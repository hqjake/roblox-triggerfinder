# Builds a headless Luau harness for TriggerFinder: Roblox API stub + the real script, then drives it.
import io, os, subprocess, sys

TMP = os.environ.get("TMPDIR", "/tmp")
SRC = r"C:/Users/jakek/OneDrive/Desktop/roblox lua/TriggerFinder.lua"
body = io.open(SRC, encoding="utf-8").read()

stub = r'''
-- ============ mock Roblox environment ============
local GENV = setmetatable({}, { __index = _G })
local function ggetgenv() return GENV end

local FIRED = {}          -- every remote call that reached the "server"
local NL        = {}   -- namecall method stack

local function sig()
	return setmetatable({ fns = {} }, { __index = {
		Connect = function(self, fn) table.insert(self.fns, fn) return { Disconnect = function() end } end,
		Fire = function(self, ...) for _, f in ipairs(self.fns) do task.spawn(f, ...) end end,
		Wait = function(self) local n = 0 while #self.fns == 0 and n < 50 do task.wait(0.1) n = n + 1 end end,
	} })
end

local SERVCACHE = {}
local function newsignal(inst, key)
	if not inst.__sigs[key] then inst.__sigs[key] = sig() end
	return inst.__sigs[key]
end

local function make(class, props)
	local inst = {
		__inst = true, ClassName = class, Name = class, __kids = {}, __sigs = {}, __props = {}, Parent = nil,
	}
	return setmetatable(inst, INSTANCE_MT_PROTO)
end

local REFRESH
local function refresh(inst) if REFRESH then REFRESH[inst] = true end end

local function fullname(inst)
	local parts, cur = {}, inst
	while cur do
		if cur.ClassName == "DataModel" then break end
		table.insert(parts, 1, cur.Name)
		if not cur.Parent then break end
		cur = cur.Parent
	end
	return table.concat(parts, ".")
end

local BASE = {
	Frame = { "GuiObject", "Instance" }, ScrollingFrame = { "GuiObject", "Instance" },
	TextButton = { "GuiObject", "Instance" }, TextBox = { "GuiObject", "Instance" },
	TextLabel = { "GuiObject", "Instance" }, ScreenGui = { "LayerCollector", "Instance" },
	UICorner = { "Instance" }, UIListLayout = { "Instance" }, UIStroke = { "Instance" },
	UIPadding = { "Instance" }, Part = { "BasePart", "Instance" }, Model = { "Instance" },
	RemoteEvent = { "Instance" }, RemoteFunction = { "Instance" }, Folder = { "Instance" },
	Player = { "Instance" }, PlayerGui = { "Instance" }, Service = { "Instance" }, DataModel = { "Instance" },
}
local function isa(inst, class)
	if inst.ClassName == class or class == "Instance" then return true end
	for _, b in ipairs(BASE[inst.ClassName] or {}) do
		if b == class then return true end
	end
	return false
end

-- real namecall behaviours, keyed by getnamecallmethod()'s value
local REAL = {}
REAL.FireServer = function(self, ...)
	table.insert(FIRED, { inst = self, args = table.pack(...) })
end
REAL.InvokeServer = function(self, ...)
	if rawget(self, "throw") then error("server blew up") end
	table.insert(FIRED, { inst = self, args = table.pack(...) })
	return "ok"
end
REAL.GetService = function(self, name)
	if not SERVCACHE[name] then
		local svc = make("Service", {})
		svc.Name = name
		svc.ClassName = name
		svc.Parent = self
		SERVCACHE[name] = svc
	end
	return SERVCACHE[name]
end
REAL.FindFirstChild = function(self, name)
	for _, k in ipairs(self.__kids) do if k.Name == name then return k end end
	return nil
end
REAL.WaitForChild = function(self, name)
	local f = REAL.FindFirstChild(self, name)
	if f then return f end
	local kid = make("Folder", {})
	kid.Name = name
	kid.Parent = self
	return kid
end
REAL.GetChildren = function(self) local c = {} for i, k in ipairs(self.__kids) do c[i] = k end return c end
REAL.GetDescendants = function(self)
	local out = {}
	local function walk(n) for _, k in ipairs(n.__kids) do table.insert(out, k) walk(k) end end
	walk(self)
	return out
end
REAL.Destroy = function(self)
	if self.Parent then
		for i, k in ipairs(self.Parent.__kids) do if k == self then table.remove(self.Parent.__kids, i) break end end
	end
	self.Parent = nil
end
REAL.GetFullName = function(self) return fullname(self) end
REAL.IsA = function(self, class) return isa(self, class) end
REAL.GetPropertyChangedSignal = function(self, prop) return newsignal(self, "p:" .. prop) end
REAL.CaptureFocus = function(self) end
REAL.ReleaseFocus = function(self) end
REAL.Fire = function(self, ...) newsignal(self, "Fire"):Fire(...) end

ORIG_NAMECALL_PLACEHOLDER = true
INSTANCE_MT_PROTO = {
	__index = function(self, key)
		local p = self.__props[key]
		if p ~= nil then return p end
		if REAL[key] then
			return function(s, ...)
				table.insert(NL, key)
				local r = table.pack(getmetatable(s).__namecall(s, ...))
				table.remove(NL)
				return table.unpack(r, 1, r.n)
			end
		end
		-- known signal names
		if key == "MouseButton1Click" or key == "InputBegan" or key == "InputChanged"
			or key == "InputEnded" or key == "RenderStepped" or key == "Activated" then
			return newsignal(self, key)
		end
		if key == "UIListLayout" then return REAL.FindFirstChild(self, "UIListLayout") end
		return nil
	end,
	__newindex = function(self, key, value)
		if key == "Parent" then
			if self.Parent then
				for i, k in ipairs(self.Parent.__kids) do if k == self then table.remove(self.Parent.__kids, i) break end end
			end
			rawset(self, "Parent", value)
			if value then table.insert(value.__kids, self) end
			return
		end
		if key == "Name" then rawset(self, "Name", value) return end
		local old = self.__props[key]
		self.__props[key] = value
		if old ~= value and (key == "Text" or key == "Enabled") and self.__sigs["p:" .. key] then
			self.__sigs["p:" .. key]:Fire()
		end
	end,
	__tostring = function(self) return self.Name end,
	__namecall = function(self, ...) local m = NL[#NL] return REAL[m](self, ...) end,
}

ORIG_NAMECALL = INSTANCE_MT_PROTO.__namecall
function Instance_new(class)
	local inst = make(class, {})
	if class == "ScreenGui" or class == "TextLabel" then end
	if class == "UIListLayout" then inst.__props.AbsoluteContentSize = { X = 0, Y = 0 } end
	return inst
end

-- global API
MODE_G = "@@MODE@@"
if MODE_G == "rawmt" then hookmetamethod = nil end
if MODE_G == "none" then hookmetamethod = nil rawmt_off = true end
game = make("DataModel", {})
game.Name = "game"
game.__props.PlaceId = 12345

function typeof(v) if type(v) == "table" and rawget(v, "__inst") then return "Instance" end return type(v) end
function warn(...) print("[warn]", ...) end

local ENUMFAM = setmetatable({}, { __index = function(t, fam)
	local family = setmetatable({}, { __index = function(f, item)
		local it = { Name = item, EnumType = fam }
		f[item] = it
		return it
	end })
	t[fam] = family
	return family
end })
Enum = ENUMFAM

local function vec(x, y, z) return setmetatable({ X = x, Y = y, Z = z }, { __index = {
	Magnitude = 0 } }) end
Vector3 = setmetatable({ new = function(x, y, z) return vec(x, y, z) end }, {})
Vector2 = Vector3
UDim = { new = function(s, o) return { Scale = s, Offset = o } end }
UDim2 = { new = function(a, b, c, d) return { X = { Scale = a, Offset = b }, Y = { Scale = c, Offset = d } } end,
	fromOffset = function(x, y) return UDim2.new(0, x, 0, y) end }
Color3 = { new = function(r, g, b) return { R = r, G = g, B = b } end,
	fromRGB = function(r, g, b) return { R = r / 255, G = g / 255, B = b / 255 } end }

-- executor surface
local MT = getmetatable(game)
rawset(game, "__t", nil)
function getrawmetatable(o) if rawmt_off then error("no getrawmetatable") end return getmetatable(o) end
function setreadonly() if rawmt_off then error("no setreadonly") end end
function getnamecallmethod() return NL[#NL] end
function newcclosure(f) return f end
function getgenv() return GENV end
function hookmetamethod(obj, name, fn)
	local old = getmetatable(obj)[name]
	getmetatable(obj)[name] = fn
	return old
end
local FS = {}
function writefile(p, d) FS[p] = d end
function readfile(p) return FS[p] end
function isfile(p) return FS[p] ~= nil end
local LOADS = loadstring
function loadstring(src, name)
	local f, e = LOADS(src, name)
	if f then setfenv(f, GENV) end
	return f, e
end

-- task
local CORO, QUEUE = {}, {}
task = {}
function task.spawn(f, ...) local co = coroutine.create(f) table.insert(CORO, co) local ok, a, b = coroutine.resume(co, ...) if not ok then print("TASK ERR", a) end end
function task.wait(n) coroutine.yield(n or 0) end
function task.defer(f, ...) table.insert(QUEUE, { f, ... }) end
function task.delay(_, f, ...) table.insert(QUEUE, { f, ... }) end

local function step(n)
	for _ = 1, n or 1 do
		if RSrv then newsignal(RSrv, "RenderStepped"):Fire(0.016) end
		for _, item in ipairs(QUEUE) do table.remove(QUEUE, 1) pcall(item[1], table.unpack(item, 2)) end
		for i = #CORO, 1, -1 do
			local co = CORO[i]
			if coroutine.status(co) == "dead" then table.remove(CORO, i)
			else local ok, e = coroutine.resume(co, 0.016) if not ok then print("RESUME ERR", e) end end
		end
	end
end

-- services
local Players = game:GetService("Players")
local player = make("Player", {})
player.Name = "tester"
Players.__props.LocalPlayer = player
player.Parent = Players
local pg = make("PlayerGui", {})
pg.Name = "PlayerGui"
pg.Parent = player

local RS = game:GetService("ReplicatedStorage")
local WS = game:GetService("Workspace")
local shop = make("Folder", {}) shop.Name = "Shop" shop.Parent = RS
local buyRemote = make("RemoteEvent", {}) buyRemote.Name = "BuyItem" buyRemote.Parent = shop
local spinRemote = make("RemoteEvent", {}) spinRemote.Name = "SpinWheel" spinRemote.Parent = shop
local junkRemote = make("RemoteEvent", {}) junkRemote.Name = "Ping" junkRemote.Parent = RS
local buyFunc = make("RemoteFunction", {}) buyFunc.Name = "PurchaseItem" buyFunc.Parent = shop
local actFolder = make("Folder", {}) actFolder.Name = "Props" actFolder.Parent = WS
local dottedPart = make("Part", {}) dottedPart.Name = "Buy.Item" dottedPart.Parent = shop
local instRemote = make("RemoteEvent", {}) instRemote.Name = "InstArgEvent" instRemote.Parent = shop
local touchRemote = make("RemoteEvent", {}) touchRemote.Name = "ClaimChest" touchRemote.Parent = actFolder

local HTTP = game:GetService("HttpService")
RSrv = game:GetService("RunService")
HTTP.__props.JSONEncode = function(self, v)
	local t = type(v)
	if t == "table" then
		local isarr = #v > 0
		local out = {}
		if isarr then
			for _, x in ipairs(v) do table.insert(out, self:JSONEncode(x)) end
			return "[" .. table.concat(out, ",") .. "]"
		end
		for k, x in pairs(v) do table.insert(out, string.format("%q", k) .. ":" .. self:JSONEncode(x)) end
		return "{" .. table.concat(out, ",") .. "}"
	elseif t == "string" then return string.format("%q", v)
	elseif t == "number" or t == "boolean" then return tostring(v)
	end
	return "null"
end
HTTP.__props.JSONDecode = function(self, s)
	local i = 1
	local function ws() while i <= #s and string.find(string.sub(s, i, i), "[ \t\r\n]") do i = i + 1 end end
	local parse
	local function str()
		i = i + 1
		local out = {}
		while true do
			local c = string.sub(s, i, i)
			if c == "\\" then
				local n = string.sub(s, i + 1, i + 1)
				local map = { n = "\n", t = "\t", r = "\r", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
				table.insert(out, map[n] or n)
				i = i + 2
			elseif c == '"' then i = i + 1 break
			else table.insert(out, c) i = i + 1 end
		end
		return table.concat(out)
	end
	parse = function()
		ws()
		local c = string.sub(s, i, i)
		if c == "{" then
			i = i + 1
			local obj = {}
			ws()
			if string.sub(s, i, i) == "}" then i = i + 1 return obj end
			while true do
				ws() local k = str() ws()
				i = i + 1 -- colon
				obj[k] = parse()
				ws()
				local d = string.sub(s, i, i) i = i + 1
				if d == "}" then break end
			end
			return obj
		elseif c == "[" then
			i = i + 1
			local arr = {}
			ws()
			if string.sub(s, i, i) == "]" then i = i + 1 return arr end
			while true do
				table.insert(arr, parse())
				ws()
				local d = string.sub(s, i, i) i = i + 1
				if d == "]" then break end
			end
			return arr
		elseif c == '"' then return str()
		else
			local word = string.match(s, "^[%w%.%-%+]+", i)
			i = i + #word
			if word == "true" then return true elseif word == "false" then return false
			elseif word == "null" then return nil end
			return tonumber(word)
		end
	end
	return parse()
end

local SCREENS = {}
function Instance_new_capture() end

-- ============ the script ============
Instance = { new = function(class)
	local inst = make(class, {})
	if class == "UIListLayout" then inst.__props.AbsoluteContentSize = { X = 0, Y = 0 } end
	return inst
end }

local ok, err = pcall(function()
'''

tail = r'''
end)
if not ok then print("LOAD ERROR:", err) end

-- ============ assertions ============
local fails, checks = 0, 0
local function check(name, cond, extra)
	checks = checks + 1
	if not cond then fails = fails + 1 print("FAIL  " .. name .. (extra and ("  -> " .. tostring(extra)) or "")) end
end

local G = GENV
local MODE = MODE_G
local HOOKLESS = MODE == "none"
local T = G.TriggerFinder
check("script booted", ok, err)
check("no boot error captured", G.__tf_err == nil, G.__tf_err)
check("gui created", pg.__kids[1] ~= nil and pg.__kids[1].Name == "TriggerFinder")

if T then
	step(3)
	local function findButton(root, label)
		for _, k in ipairs(root:GetDescendants()) do
			if k.ClassName == "TextButton" and k.__props.Text == label then return k end
		end
		return nil
	end
	-- capture
	buyRemote:FireServer(5, "sword")
	spinRemote:FireServer(true)
	step(8)
	local st = T.state
	check("captured buy trigger", #st.order == 2, "entries=" .. #st.order)
	local entry = st.order[1]
	check("capture kept args", entry and entry.args and entry.args.n == 2 and entry.args[1] == 5,
		entry and tostring(entry.args and entry.args[1]))

	-- render
	local body = nil
	for _, k in ipairs(pg.__kids[1]:GetDescendants()) do
		if k.ClassName == "ScrollingFrame" then body = k break end
	end
	check("rows rendered", body and #body.__kids > 0, body and #body.__kids)
	do
		local classes = {}
		for _, k in ipairs(body and body.__kids or {}) do
			table.insert(classes, k.ClassName .. ":" .. tostring(k.__props.Text))
		end
		print("DBG tab=" .. tostring(T.state.tab) .. " order=" .. #T.state.order .. " kids=" .. table.concat(classes, "|")
			.. " dirty=" .. tostring(T.state.dirty) .. " conns=" .. tostring(#(newsignal(RSrv, "RenderStepped").fns))
			.. " rows=" .. tostring(G.TriggerFinder.gui ~= nil))
		for _, l in ipairs(T.state.log) do print("LOG " .. l) end
	end

	local rowFire = body and findButton(body, "▶")
	check("row has fire button", rowFire ~= nil)
	local before = #FIRED
	print("DBG rowFire=" .. tostring(rowFire and rowFire.ClassName) .. " cls=" .. tostring(rowFire and rowFire.__props.Text)
		.. " sigs=" .. tostring(rowFire and rowFire.__sigs.MouseButton1Click and #rowFire.__sigs.MouseButton1Click.fns))
	if rowFire then rawget(rowFire.__sigs, "MouseButton1Click"):Fire(); step(2) end
	for _, l in ipairs(st.log) do print("LOG2 " .. l) end
	-- (direct-fire probe moved to the end)
	check("row fire replayed", #FIRED == before + 1, "delta=" .. (#FIRED - before))
	local last = FIRED[#FIRED]
	check("replay used recorded args", last and last.inst == buyRemote and last.args[1] == 5)

	-- edited args through the footer
	local win = pg.__kids[1].__kids[1]
	local argsBox, fireBtn, loopBtn, stopBtn
	for _, k in ipairs(win:GetDescendants()) do
		if k.ClassName == "TextBox" and k.__props.PlaceholderText and string.find(tostring(k.__props.PlaceholderText), "arguments") then argsBox = k end
		if k.ClassName == "TextButton" then
			local tx = k.__props.Text
			if tx == "▶  FIRE" then fireBtn = k elseif tx == "∞  LOOP" then loopBtn = k
			elseif tx == "■  STOP ALL" then stopBtn = k end
		end
	end
	check("found args box", argsBox ~= nil)
	check("found fire button", fireBtn ~= nil)

	if argsBox and fireBtn then
		local edit = findButton(body, "✎")
		if edit then rawget(edit.__sigs, "MouseButton1Click"):Fire() end
		argsBox.__props.Text = '7, "shield"'
		step(2)
		local n0 = #FIRED
		rawget(fireBtn.__sigs, "MouseButton1Click"):Fire()
		step(2)
		check("edited args fired", #FIRED == n0 + 1, "delta=" .. (#FIRED - n0))
		local l2 = FIRED[#FIRED]
		check("edited args parsed", l2 and l2.args[1] == 7 and l2.args[2] == "shield", l2 and tostring(l2.args[1]))
	end

	-- instance argument roundtrip (serialise -> editor text -> parse -> fire)
	instRemote:FireServer(player, "keep")
	step(12)
	local instRow
	for _, kid in ipairs(body:GetChildren()) do
		for _, d in ipairs(kid:GetDescendants()) do
			if d.ClassName == "TextLabel" and tostring(d.__props.Text):find("InstArgEvent", 1, true) then instRow = kid end
		end
	end
	check("instance-arg row present", instRow ~= nil)
	if instRow and argsBox and fireBtn then
		rawget(findButton(instRow, "✎").__sigs, "MouseButton1Click"):Fire()
		step(2)
		check("preview encoded instance", tostring(argsBox.__props.Text):find("__tf_p", 1, true) ~= nil, argsBox.__props.Text)
		local n0b = #FIRED
		rawget(fireBtn.__sigs, "MouseButton1Click"):Fire()
		step(2)
		local l3 = FIRED[#FIRED]
		check("instance arg resolved back", l3 and l3.args[1] == player and #FIRED == n0b + 1)
	end

	-- loop
	if loopBtn then
		local intervalBox, countBox
		for _, k in ipairs(win:GetDescendants()) do
			if k.ClassName == "TextBox" then
				if k.__props.Text == "0.2" then intervalBox = k elseif k.__props.Text == "10" then countBox = k end
			end
		end
		if countBox then countBox.Text = "3" end
		local n1 = #FIRED
		rawget(loopBtn.__sigs, "MouseButton1Click"):Fire()
		step(40)
		check("loop fired repeatedly", #FIRED >= n1 + 3, "delta=" .. (#FIRED - n1))
		for _, l in ipairs(st.log) do print("LOG3 " .. l) end
		if stopBtn then rawget(stopBtn.__sigs, "MouseButton1Click"):Fire(); step(2) end
		local loops = 0 for _ in pairs(T.state.loops) do loops = loops + 1 end
		check("stop all cleared loops", loops == 0, "loops=" .. loops)
	end

	-- scan
	local nsc = T.scan()
	check("scan found remotes", nsc >= 3, "found=" .. nsc)
	step(4)

	-- save / load roundtrip
	check("save wrote file", pcall(function() return G.TriggerFinder end) ~= nil)
	local saved = #st.order
	local okSave = true
	do
		local sv
		for _, k in ipairs(win:GetDescendants()) do if k.ClassName == "TextButton" and k.__props.Text == "SAVE" then sv = k end end
		if sv then rawget(sv.__sigs, "MouseButton1Click"):Fire() end
	end
	check("save file exists", FS["TriggerFinder_12345.json"] ~= nil)
	local cl
	for _, k in ipairs(win:GetDescendants()) do if k.ClassName == "TextButton" and k.__props.Text == "CLEAR" then cl = k end end
	if cl then rawget(cl.__sigs, "MouseButton1Click"):Fire(); step(2) end
	check("clear emptied", #st.order == 0, "entries=" .. #st.order)
	local ld
	for _, k in ipairs(win:GetDescendants()) do if k.ClassName == "TextButton" and k.__props.Text == "LOAD" then ld = k end end
	if ld then rawget(ld.__sigs, "MouseButton1Click"):Fire(); step(2) end
	check("load restored entries", #st.order == saved, "entries=" .. #st.order .. " expected=" .. saved)

	-- capture toggle
	local cap
	for _, k in ipairs(win:GetDescendants()) do
		if k.ClassName == "TextButton" and k.__props.Text and string.find(tostring(k.__props.Text), "CAPTURE") then cap = k end
	end
	if cap then
		rawget(cap.__sigs, "MouseButton1Click"):Fire()
		local n2 = #st.order
		junkRemote:FireServer("x")
		step(4)
		check("paused capture records nothing", #st.order == n2, "entries=" .. #st.order)
	end


	-- re-enable capture (the previous test paused it)
	local capBtn
	for _, k in ipairs(win:GetDescendants()) do
		if k.ClassName == "TextButton" and tostring(k.__props.Text):find("CAPTURE", 1, true) then capBtn = k end
	end
	if capBtn then rawget(capBtn.__sigs, "MouseButton1Click"):Fire(); step(2) end
	print("DBG spy=" .. tostring(st.spyOn))

	-- long argument must survive capture -> editor -> parse -> fire intact
	local longStr = string.rep("x", 200)
	buyRemote:FireServer(longStr, { a = 1, nested = { deep = { deeper = { deepest = 1 } } } })
	step(12)
	local longRow
	for _, kid in ipairs(body:GetChildren()) do
		for _, d in ipairs(kid:GetDescendants()) do
			if d.ClassName == "TextLabel" and tostring(d.__props.Text):find("BuyItem", 1, true) then longRow = kid end
		end
	end
	if longRow and argsBox and fireBtn then
		rawget(findButton(longRow, "✎").__sigs, "MouseButton1Click"):Fire()
		step(2)
		local boxed = argsBox.__props.Text
		check("no ellipsis in edited text", not tostring(boxed):find("…", 1, true), boxed)
		local n4 = #FIRED
		rawget(fireBtn.__sigs, "MouseButton1Click"):Fire()
		step(2)
		local l4 = FIRED[#FIRED]
		check("long string replay intact", l4 and l4.args[1] == longStr and #FIRED == n4 + 1,
			l4 and (tostring(l4.args[1]):len() .. " bytes"))
		check("nested table replay intact", l4 and type(l4.args[2]) == "table" and l4.args[2].nested ~= nil)
	end

	-- cyclic table must still be parseable
	local cyc = {}; cyc.self = cyc
	buyRemote:FireServer(cyc)
	step(12)
	local cycRow
	print("DBG rows=" .. #body:GetChildren() .. " order=" .. #st.order)
	for _, kid in ipairs(body:GetChildren()) do
		for _, d in ipairs(kid:GetDescendants()) do
			if d.ClassName == "TextLabel" and tostring(d.__props.Text):find("BuyItem", 1, true) then cycRow = kid end
		end
	end
	print("DBG cycRow=" .. tostring(cycRow and cycRow.ClassName) .. " kids=" .. tostring(cycRow and #cycRow:GetDescendants()))
	if cycRow and argsBox and fireBtn then
		local eb = findButton(cycRow, "✎")
		print("DBG editBtn=" .. tostring(eb))
		rawget(eb.__sigs, "MouseButton1Click"):Fire()
		step(2)
		local n5 = #FIRED
		rawget(fireBtn.__sigs, "MouseButton1Click"):Fire()
		step(2)
		check("cycle preview fires", #FIRED == n5 + 1, "delta=" .. (#FIRED - n5))
	end

	-- an intentionally empty box must fire zero arguments
	local rowFrames = {}
	for _, k in ipairs(body:GetChildren()) do if k.ClassName == "Frame" then table.insert(rowFrames, k) end end
	if argsBox and fireBtn and rowFrames[1] then
		rawget(findButton(rowFrames[1], "✎").__sigs, "MouseButton1Click"):Fire()
		step(2)
		print("DBG conns=" .. tostring(argsBox.__sigs["p:Text"] and #argsBox.__sigs["p:Text"].fns))
		argsBox.Text = ""
		print("DBG dirtyAfterSet=" .. tostring(st.argsDirty) .. " sigs=" .. tostring(argsBox.__sigs["p:Text"] and #argsBox.__sigs["p:Text"].fns))
		step(2)
		local n6 = #FIRED
		rawget(fireBtn.__sigs, "MouseButton1Click"):Fire()
		step(2)
		local l6 = FIRED[#FIRED]
		check("empty box fires no args", #FIRED == n6 + 1 and l6 and l6.args.n == 0,
			"delta=" .. (#FIRED - n6) .. " n=" .. tostring(l6 and l6.args.n) .. " dirty=" .. tostring(st.argsDirty)
			.. " box=" .. tostring(argsBox.__props.Text))
		for _, l in ipairs(st.log) do if tostring(l):find("bad args", 1, true) then print("LOG4 " .. l) end end
	end

	-- the tool must not record its own fires
	local spyKey = buyRemote:GetFullName()
	local spyRow = st.pinned[spyKey]
	local beforeCount = spyRow and spyRow.count
	local beforePreview = spyRow and spyRow.preview
	local rowBtn = findButton(rowFrames[1], "▶")
	for _ = 1, 4 do rawget(rowBtn.__sigs, "MouseButton1Click"):Fire() end
	step(3)
	local after = st.pinned[spyKey]
	check("own fires not counted", after and after.count == beforeCount,
		tostring(beforeCount) .. "->" .. tostring(after and after.count))

	-- RemoteFunction that throws must report failure
	local throwing = make("RemoteFunction", {}) throwing.Name = "Boom" throwing.Parent = shop
	rawset(throwing, "throw", true)
	local okThr, errThr = T.fire(throwing, { 1 })
	check("RemoteFunction failure reported", okThr == false, tostring(errThr))

	-- names containing a dot must resolve
	local _, got = pcall(function() return G.__tf_p("ReplicatedStorage.Shop.Buy.Item") end)
	check("dotted name resolves", got == dottedPart, tostring(got))

	-- remote function path
	local n3 = #FIRED
	T.fire(buyFunc, { 9 })
	step(4)
	check("RemoteFunction invoke fired", #FIRED == n3 + 1, "delta=" .. (#FIRED - n3))

	-- unresolved instance
	local okf, ferr = T.fire(make("RemoteEvent", {}), { 1 })
	check("fire on parentless remote does not throw", okf ~= nil, ferr)

	T.destroy()
	step(2)
	check("destroy removed gui", pg.__kids[1] == nil)
	check("hook restored on destroy", getmetatable(game).__namecall == ORIG_NAMECALL)
	local alive = pcall(function() return shop:FindFirstChild("BuyItem") end)
	check("namecalls still work after destroy", alive)
end

print(("checks=%d failures=%d"):format(checks, fails))
if fails > 0 then print("RESULT: FAIL") else print("RESULT: PASS") end
'''

tail_nohook = r'''
end)
if not ok then print("LOAD ERROR:", err) end
-- ============ no-hook mode assertions ============
local fails, checks = 0, 0
local function check(name, cond, extra)
	checks = checks + 1
	if not cond then fails = fails + 1 print("FAIL  " .. name .. (extra and ("  -> " .. tostring(extra)) or "")) end
end
local G, T = GENV, GENV.TriggerFinder
check("script booted", ok, err)
check("no boot error", G.__tf_err == nil, G.__tf_err)
check("gui still built", pg.__kids[1] ~= nil and pg.__kids[1].Name == "TriggerFinder")
if T then
	step(3)
	local n = T.scan()
	step(3)
	check("scan works without hooks", n >= 3, "found=" .. n)
	local win = pg.__kids[1].__kids[1]
	local remotesTab
	for _, k in ipairs(win:GetDescendants()) do
		if k.ClassName == "TextButton" and tostring(k.__props.Text):find("REMOTES", 1, true) then remotesTab = k end
	end
	check("remotes tab present", remotesTab ~= nil)
	if remotesTab then rawget(remotesTab.__sigs, "MouseButton1Click"):Fire(); step(4) end
	local body
	for _, k in ipairs(win:GetDescendants()) do if k.ClassName == "ScrollingFrame" then body = k break end end
	step(6)
	local rowFire
	for _, k in ipairs(body and body:GetDescendants() or {}) do
		if k.ClassName == "TextButton" and k.__props.Text == "▶" then rowFire = k break end
	end
	check("browse rows render", rowFire ~= nil)
	if rowFire then
		local before = #FIRED
		rawget(rowFire.__sigs, "MouseButton1Click"):Fire()
		step(2)
		check("manual fire from browse tab", #FIRED == before + 1, "delta=" .. (#FIRED - before))
	end
	T.destroy()
	step(2)
	check("destroy ok", pg.__kids[1] == nil)
end
print(("checks=%d failures=%d"):format(checks, fails))
if fails > 0 then print("RESULT: FAIL") else print("RESULT: PASS") end
'''
tail = tail_nohook if os.environ.get('TFMODE') == 'none' else tail
bundle = (stub + body + tail).replace("@@MODE@@", os.environ.get("TFMODE", "full"))
path = os.path.join(TMP, "tf_harness.luau")
io.open(path, "w", encoding="utf-8").write(bundle)
exe = os.path.join(TMP, "luaubin", "luau.exe")
r = subprocess.run([exe, path.replace("\\", "/")], capture_output=True, text=True, timeout=180)
out = (r.stdout or "") + (r.stderr or "")
print(out[-6000:])
sys.exit(0 if "RESULT: PASS" in out else 1)
