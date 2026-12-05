--[[
	TriggerFinder
	A remote/trigger researcher for Roblox executors.

	It watches every RemoteEvent:FireServer / RemoteFunction:InvokeServer the game
	makes (so clicking "Buy" once teaches it the exact remote + arguments), lists
	every remote in the place, and lets you re-fire any of them with the recorded
	or edited arguments — one shot, or in a loop/burst.

	Usage:
		loadstring(game:HttpGet("<raw url>"))()

	Straight replay of a captured buy is what gets you the item for free in most
	places; the id in the arguments is what you edit to buy other things.
]]

--!nocheck
local VER = "1.0"

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local UserInputService = game:GetService("UserInputService")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
	Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
	LocalPlayer = Players.LocalPlayer
end
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- executor capability probe ------------------------------------------------
local HAS = {
	hookmethod = type(hookmetamethod) == "function",
	rawmt = type(getrawmetatable) == "function" and type(setreadonly) == "function",
	namecall = type(getnamecallmethod) == "function",
	closure = type(newcclosure) == "function" and newcclosure or function(f) return f end,
	ls = type(loadstring) == "function" and loadstring or type(load) == "function" and load or nil,
	save = type(writefile) == "function" and type(readfile) == "function",
	file = type(isfile) == "function" and isfile or function() return true end,
}

local Genv = (type(getgenv) == "function" and getgenv()) or _G

-- config -------------------------------------------------------------------
local CFG = {
	theme = {
		bg = Color3.fromRGB(19, 19, 23),
		panel = Color3.fromRGB(27, 27, 33),
		row = Color3.fromRGB(32, 32, 39),
		rowHot = Color3.fromRGB(40, 40, 50),
		line = Color3.fromRGB(48, 48, 60),
		text = Color3.fromRGB(232, 232, 240),
		dim = Color3.fromRGB(140, 140, 158),
		accent = Color3.fromRGB(96, 140, 255),
		good = Color3.fromRGB(86, 200, 128),
		warn = Color3.fromRGB(240, 180, 70),
		bad = Color3.fromRGB(232, 96, 96),
	},
	savePath = "TriggerFinder_" .. tostring(game.PlaceId) .. ".json",
	keybind = Enum.KeyCode.RightShift,
	maxRows = 200,
	maxArgs = 64,
	maxRecords = 400,
}

-- keywords that usually mean "this remote hands you something" -------------
local KEYWORDS = {
	"buy", "purchase", "shop", "claim", "collect", "redeem", "gift", "reward",
	"spin", "hatch", "crate", "egg", "chest", "case", "unbox", "adopt", "upgrade",
	"craft", "coin", "cash", "gem", "daily", "bonus", "drop", "pickup", "grant",
	"give", "open", "wheel", "lucky", "free", "item", "pet", "skin", "pass",
}

-- state --------------------------------------------------------------------
local State = {
	pinned = {},
	order = {},
	discovered = {},
	log = {},
	logDirty = false,
	dirty = true,
	spyOn = true,
	onlyHot = true,
	filter = "",
	tab = "spy",
	loops = {},
	argTarget = nil,
	argsDirty = false,
	firing = false,
	records = 0,
}

local Gui, Rows, Refs, syncTabs, ListLayout

--== small helpers ===========================================================
local function log(fmt, ...)
	local msg = select("#", ...) > 0 and string.format(fmt, ...) or fmt
	table.insert(State.log, 1, string.format("[%s] %s", os.date("%H:%M:%S"), msg))
	while #State.log > 120 do
		table.remove(State.log)
	end
	State.logDirty = true
	State.dirty = true
end

local function scoreOf(name)
	local lower = string.lower(name)
	local score = 0
	for _, kw in ipairs(KEYWORDS) do
		if string.find(lower, kw, 1, true) then
			score = score + 1
		end
	end
	return score
end

local function classOf(inst)
	return inst.ClassName
end

local function shortClass(inst)
	local c = classOf(inst)
	if c == "RemoteEvent" then return "RE" end
	if c == "RemoteFunction" then return "RF" end
	if c == "UnreliableRemoteEvent" then return "URE" end
	return c
end

-- path resolution: remotes are stored by full name, never by reference ------
local function fullPath(inst)
	local ok, name = pcall(function()
		return inst:GetFullName()
	end)
	return ok and name or tostring(inst)
end

local function resolvePath(path)
	if type(path) ~= "string" then return nil end
	local head, rest = string.match(path, "^([^%.]+)%.(.*)$")
	if not head then
		return game:FindFirstChild(path)
	end
	local ok, svc = pcall(function()
		return game:GetService(head)
	end)
	if not ok or not svc then
		return game:FindFirstChild(head)
	end
	local cur = svc
	local segs = {}
	for part in string.gmatch(rest, "([^%.]+)") do
		segs[#segs + 1] = part
	end
	for i = 1, #segs do
		local found = cur:FindFirstChild(segs[i])
		if not found then
			-- this child's own name contained a dot: retry with more segments joined
			local joined = table.concat(segs, ".", i)
			found = cur:FindFirstChild(joined)
			if not found then return nil end
			cur = found
			break
		end
		cur = found
	end
	return cur
end

--== value serialisation =====================================================
-- Live arg values are kept as-is for firing; these strings are only for
-- display and for the editable args box.
local function quote(s)
	return string.format("%q", s)
end

local function ser(v, depth, seen)
	depth = depth or 0
	local t = typeof(v)
	if t == "nil" then return "nil" end
	if t == "boolean" or t == "number" then return tostring(v) end
	if t == "string" then return quote(v) end
	if t == "Instance" then return string.format("__tf_p(%q)", fullPath(v)) end
	if t == "EnumItem" then
		local ok, s = pcall(function()
			return string.format("%q,%q", tostring(v.EnumType), v.Name)
		end)
		if ok then return "__tf_e(" .. s .. ")" end
		return tostring(v)
	end
	if t == "table" then
		if depth > 4 then return "{}" end
		seen = seen or {}
		if seen[v] then return "{}" end
		seen[v] = true
		local parts = {}
		local n = 0
		for i = 1, math.min(#v, 12) do
			n = i
			parts[#parts + 1] = ser(v[i], depth + 1, seen)
		end
		for k, val in pairs(v) do
			if not (type(k) == "number" and k >= 1 and k <= n and k % 1 == 0) then
				local ks = type(k) == "string" and string.format("[%q]=", k) or "[" .. ser(k, depth + 1, seen) .. "]="
				parts[#parts + 1] = ks .. ser(val, depth + 1, seen)
			end
			if #parts > 24 then break end
		end
		seen[v] = nil
		return "{" .. table.concat(parts, ", ") .. "}"
	end
	if t == "Vector3" or t == "Vector2" or t == "CFrame" or t == "Color3" or t == "UDim2" or t == "UDim" then
		local ok, s = pcall(function()
			if t == "Vector3" then return string.format("Vector3.new(%s, %s, %s)", v.X, v.Y, v.Z) end
			if t == "Vector2" then return string.format("Vector2.new(%s, %s)", v.X, v.Y) end
			if t == "CFrame" then
				local p = v.Position
				return string.format("CFrame.new(%s, %s, %s)", p.X, p.Y, p.Z)
			end
			if t == "Color3" then return string.format("Color3.fromRGB(%d, %d, %d)", v.R * 255, v.G * 255, v.B * 255) end
			if t == "UDim2" then return string.format("UDim2.new(%s, %s, %s, %s)", v.X.Scale, v.X.Offset, v.Y.Scale, v.Y.Offset) end
			if t == "UDim" then return string.format("UDim.new(%s, %s)", v.Scale, v.Offset) end
		end)
		if ok then return s end
		return tostring(v)
	end
	local ok, s = pcall(tostring, v)
	return ok and s or "?"
end

local function serArgs(args)
	local parts = {}
	local n = args.n or #args
	for i = 1, math.min(n, CFG.maxArgs) do
		parts[i] = ser(args[i], 0)
	end
	return table.concat(parts, ", ")
end

-- environment used by the editable args box, exported through getgenv -------
Genv.__tf_p = function(path)
	local inst = resolvePath(path)
	if not inst then
		error("unresolved instance: " .. tostring(path), 0)
	end
	return inst
end
Genv.__tf_e = function(family, name)
	local ok, item = pcall(function()
		return Enum[family][name]
	end)
	return ok and item or nil
end

local function parseArgs(text)
	if not HAS.ls then
		return nil, "executor has no loadstring/load"
	end
	text = string.gsub(text or "", "^%s+", "")
	if text == "" then return {} end
	local chunk, err = HAS.ls("return " .. text)
	if not chunk then
		return nil, tostring(err)
	end
	local packed = table.pack(pcall(chunk))
	if not packed[1] then
		return nil, tostring(packed[2])
	end
	if packed.n == 2 and type(packed[2]) == "table" then
		return packed[2]
	end
	local out = { n = packed.n - 1 }
	for i = 2, packed.n do
		out[i - 1] = packed[i]
	end
	return out
end

--== capture =================================================================
local function entryFor(inst)
	local key = fullPath(inst)
	local e = State.pinned[key]
	if not e then
		e = {
			key = key,
			inst = inst,
			args = {},
			preview = "",
			count = 0,
			last = 0,
			removed = false,
		}
		State.pinned[key] = e
		table.insert(State.order, e)
		State.records = State.records + 1
		if State.records > CFG.maxRecords and #State.order > CFG.maxRecords then
			-- drop the oldest cold entry, never one that is looping
			for i = 1, #State.order do
				local cand = State.order[i]
				if not State.loops[cand.key] then
					table.remove(State.order, i)
					State.pinned[cand.key] = nil
					State.records = #State.order
					if State.argTarget == cand.key then State.argTarget = nil end
					break
				end
			end
		end
	end
	return e
end

local function record(inst, args)
	if not State.spyOn or State.firing then return end
	local e = entryFor(inst)
	e.args = args
	e.preview = serArgs(args)
	e.count = e.count + 1
	e.last = os.clock()
	e.removed = false
	State.dirty = true
end

local hookOld
local hooked = false
local ConnRender, ConnInput

local function uninstallHook()
	if not hooked then return end
	hooked = false
	local old = hookOld
	hookOld = nil
	if type(old) ~= "function" then return end
	if HAS.hookmethod then
		pcall(hookmetamethod, game, "__namecall", old)
	elseif HAS.rawmt then
		pcall(function()
			local mt = getrawmetatable(game)
			setreadonly(mt, false)
			mt.__namecall = old
			setreadonly(mt, true)
		end)
	end
end

local function installHook()
	if hooked then return true, "already installed" end
	if not HAS.namecall then
		return false, "executor has no getnamecallmethod"
	end
	local guard = false
	local function namecallHook(self, ...)
		local method = getnamecallmethod()
		if (method == "FireServer" or method == "InvokeServer") and not guard and typeof(self) == "Instance" then
			guard = true
			local ok, packed = pcall(table.pack, ...)
			if ok then
				pcall(record, self, packed.n and packed or {})
			end
			guard = false
		end
		return hookOld(self, ...)
	end

	if HAS.hookmethod then
		local ok, old = pcall(hookmetamethod, game, "__namecall", HAS.closure(namecallHook))
		if not ok then
			return false, tostring(old)
		end
		if type(old) ~= "function" then
			-- put the untouched metatable back so namecalls keep working
			pcall(hookmetamethod, game, "__namecall", old)
			return false, "hook returned no original"
		end
		hookOld = old
		hooked = true
		return true
	elseif HAS.rawmt then
		local mt = getrawmetatable(game)
		local old = mt.__namecall
		setreadonly(mt, false)
		mt.__namecall = HAS.closure(namecallHook)
		setreadonly(mt, true)
		hookOld = old
		hooked = true
		return true
	end
	return false, "executor has no hookmetamethod or getrawmetatable"
end

--== firing ==================================================================
local function snapshot(inst, args)
	-- copy so a live table cannot be mutated under us mid-burst
	local out = table.pack(table.unpack(args, 1, args.n or #args))
	return out
end

local function fire(inst, args)
	if not inst then return false, "no instance" end
	local packed = snapshot(inst, args)
	State.firing = true
	if inst:IsA("RemoteEvent") or inst:IsA("UnreliableRemoteEvent") then
		local ok, err = pcall(function()
			inst:FireServer(table.unpack(packed, 1, packed.n))
		end)
		State.firing = false
		return ok, err
	elseif inst:IsA("RemoteFunction") then
		-- called from the caller's thread already; report the real result
		local ok, err = pcall(function()
			return inst:InvokeServer(table.unpack(packed, 1, packed.n))
		end)
		State.firing = false
		return ok, err
	end
	return false, "not a remote"
end

local function stopLoop(key)
	local rec = State.loops[key]
	if not rec then return end
	State.loops[key] = nil
	rec.alive = false
	log("stopped loop on %s", key)
	State.dirty = true
end

local function startLoop(inst, args, interval, count)
	local key = fullPath(inst)
	stopLoop(key)
	local rec = { alive = true, fired = 0, total = count }
	State.loops[key] = rec
	task.spawn(function()
		while rec.alive do
			if rec.total > 0 and rec.fired >= rec.total then break end
			local ok, err = fire(inst, args)
			rec.fired = rec.fired + 1
			if not ok then
				log("loop error on %s: %s", key, tostring(err))
			end
			State.dirty = true
			task.wait(interval)
		end
		if State.loops[key] == rec then
			State.loops[key] = nil
			State.dirty = true
		end
	end)
end

local function stopAll()
	for key in pairs(State.loops) do
		local rec = State.loops[key]
		if rec then rec.alive = false end
	end
	State.loops = {}
	State.dirty = true
end

--== scanning ================================================================
local function scan()
	local found = {}
	local seen = {}
	local function walk(root)
		for _, inst in ipairs(root:GetDescendants()) do
			if (inst:IsA("RemoteEvent") or inst:IsA("RemoteFunction") or inst:IsA("UnreliableRemoteEvent"))
				and not seen[inst] then
				seen[inst] = true
				found[#found + 1] = {
					inst = inst,
					key = fullPath(inst),
					score = scoreOf(inst.Name),
				}
			end
		end
	end
	for _, svc in ipairs({ ReplicatedStorage, Workspace }) do
		local ok = pcall(walk, svc)
		if not ok then
			log("scan skipped %s", svc.Name)
		end
	end
	table.sort(found, function(a, b)
		if a.score ~= b.score then return a.score > b.score end
		return a.key < b.key
	end)
	State.discovered = found
	State.dirty = true
	log("scanned: %d remotes (%d purchase-ish)", #found, (function()
		local n = 0
		for _, f in ipairs(found) do
			if f.score > 0 then n = n + 1 end
		end
		return n
	end)())
	return #found
end

--== save / load =============================================================
local function serializeSave()
	local blob = { v = VER, place = game.PlaceId, entries = {} }
	for _, e in ipairs(State.order) do
		blob.entries[#blob.entries + 1] = {
			key = e.key,
			args = e.preview,
			count = e.count,
		}
	end
	local ok, json = pcall(function()
		return game:GetService("HttpService"):JSONEncode(blob)
	end)
	if not ok then return nil end
	return json
end

local function saveFile()
	if not HAS.save then
		log("executor has no writefile")
		return false
	end
	local json = serializeSave()
	if not json then
		log("save failed to encode")
		return false
	end
	local ok, err = pcall(writefile, CFG.savePath, json)
	if ok then
		log("saved %d triggers -> %s", #State.order, CFG.savePath)
	else
		log("save failed: %s", tostring(err))
	end
	return ok
end

local function loadFile()
	if not HAS.save then
		log("executor has no readfile")
		return false
	end
	if not HAS.file(CFG.savePath) then
		log("no save at %s", CFG.savePath)
		return false
	end
	local ok, raw = pcall(readfile, CFG.savePath)
	if not ok then
		log("load failed: %s", tostring(raw))
		return false
	end
	local okj, blob = pcall(function()
		return game:GetService("HttpService"):JSONDecode(raw)
	end)
	if not okj or type(blob) ~= "table" then
		log("save unreadable")
		return false
	end
	local n = 0
	for _, row in ipairs(blob.entries or {}) do
		local inst = resolvePath(row.key)
		local e = entryFor(inst or row.key)
		if inst then
			e.inst = inst
		end
		e.preview = row.args or ""
		e.count = tonumber(row.count) or 0
		local args = parseArgs(e.preview)
		if args then e.args = args end
		n = n + 1
	end
	State.dirty = true
	log("loaded %d triggers (missing ones stay unresolved)", n)
	return true
end

--== gui =====================================================================
local function new(class, props, parent)
	local inst = Instance.new(class)
	for k, v in pairs(props or {}) do
		inst[k] = v
	end
	if parent then inst.Parent = parent end
	return inst
end

local function corner(inst, r)
	new("UICorner", { CornerRadius = UDim.new(0, r or 6) }, inst)
end

local function pad(inst, n)
	new("UIPadding", {
		PaddingLeft = UDim.new(0, n),
		PaddingRight = UDim.new(0, n),
		PaddingTop = UDim.new(0, n),
		PaddingBottom = UDim.new(0, n),
	}, inst)
end

local function stroke(inst, color)
	new("UIStroke", { Color = color or CFG.theme.line, Thickness = 1 }, inst)
end

local function text(parent, props)
	local t = new("TextLabel", props, parent)
	t.BackgroundTransparency = props.BackgroundTransparency or 1
	t.Font = props.Font or Enum.Font.Gotham
	t.TextColor3 = props.TextColor3 or CFG.theme.text
	t.TextSize = props.TextSize or 13
	t.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
	return t
end

local function button(parent, label, color, width)
	local b = new("TextButton", {
		Size = UDim2.fromOffset(width or 26, 22),
		BackgroundColor3 = color or CFG.theme.row,
		Text = label,
		TextColor3 = CFG.theme.text,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		AutoButtonColor = false,
	}, parent)
	corner(b, 5)
	new("UIStroke", { Color = CFG.theme.line, Thickness = 1 }, b)
	return b
end

local function buildGui()
	local existing = PlayerGui:FindFirstChild("TriggerFinder")
	if existing then existing:Destroy() end

	Gui = new("ScreenGui", {
		Name = "TriggerFinder",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		IgnoreGuiInset = true,
	}, PlayerGui)

	local win = new("Frame", {
		Name = "Win",
		Size = UDim2.fromOffset(660, 470),
		Position = UDim2.new(0.5, -330, 0.5, -235),
		BackgroundColor3 = CFG.theme.bg,
		BorderSizePixel = 0,
	}, Gui)
	corner(win, 10)
	stroke(win, CFG.theme.line)
	Refs = { win = win }

	-- title bar
	local bar = new("Frame", {
		Size = UDim2.new(1, 0, 0, 34),
		BackgroundColor3 = CFG.theme.panel,
		BorderSizePixel = 0,
	}, win)
	corner(bar, 10)
	new("Frame", {
		Size = UDim2.new(1, 0, 0, 12),
		Position = UDim2.new(0, 0, 1, -12),
		BackgroundColor3 = CFG.theme.panel,
		BorderSizePixel = 0,
	}, bar)

	text(bar, {
		Size = UDim2.new(1, -180, 1, 0),
		Position = UDim2.fromOffset(14, 0),
		Text = ("Trigger Finder  v%s"):format(VER),
		Font = Enum.Font.GothamBold,
		TextSize = 14,
	})
	local status = text(bar, {
		Size = UDim2.fromOffset(150, 34),
		Position = UDim2.new(1, -190, 0, 0),
		Text = "",
		TextSize = 11,
		TextColor3 = CFG.theme.dim,
		TextXAlignment = Enum.TextXAlignment.Right,
	})
	Refs.status = status

	local close = button(bar, "✕", CFG.theme.row, 24)
	close.Position = UDim2.new(1, -32, 0, 5)
	close.MouseButton1Click:Connect(function()
		stopAll()
		Gui.Enabled = false
	end)

	-- drag
	local dragging, dragStart, winStart
	bar.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			winStart = win.Position
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local d = input.Position - dragStart
			win.Position = UDim2.new(winStart.X.Scale, winStart.X.Offset + d.X, winStart.Y.Scale, winStart.Y.Offset + d.Y)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end)

	-- toolbar
	local tools = new("Frame", {
		Size = UDim2.new(1, -20, 0, 28),
		Position = UDim2.fromOffset(10, 40),
		BackgroundTransparency = 1,
	}, win)

	local spyBtn = button(tools, "● CAPTURE ON", CFG.theme.row, 108)
	spyBtn.Position = UDim2.fromOffset(0, 3)
	spyBtn.TextColor3 = CFG.theme.good
	Refs.spy = spyBtn
	spyBtn.MouseButton1Click:Connect(function()
		State.spyOn = not State.spyOn
		spyBtn.Text = State.spyOn and "● CAPTURE ON" or "○ CAPTURE OFF"
		spyBtn.TextColor3 = State.spyOn and CFG.theme.good or CFG.theme.dim
		if not hooked then
			local ok, err = installHook()
			if not ok then log("hook failed: %s", tostring(err)) end
		end
		log(State.spyOn and "capture resumed" or "capture paused")
	end)

	local scanBtn = button(tools, "SCAN", CFG.theme.row, 54)
	scanBtn.Position = UDim2.fromOffset(112, 3)
	scanBtn.MouseButton1Click:Connect(function()
		local n = scan()
		State.tab = "all"
		syncTabs()
		log("%d remotes listed", n)
	end)

	local clearBtn = button(tools, "CLEAR", CFG.theme.row, 54)
	clearBtn.Position = UDim2.fromOffset(170, 3)
	clearBtn.MouseButton1Click:Connect(function()
		stopAll()
		State.pinned, State.order, State.records = {}, {}, 0
		State.dirty = true
		log("cleared")
	end)

	local hotBtn = button(tools, "HOT ONLY", CFG.theme.row, 74)
	hotBtn.Position = UDim2.fromOffset(228, 3)
	hotBtn.TextColor3 = CFG.theme.warn
	hotBtn.MouseButton1Click:Connect(function()
		State.onlyHot = not State.onlyHot
		hotBtn.TextColor3 = State.onlyHot and CFG.theme.warn or CFG.theme.dim
		hotBtn.Text = State.onlyHot and "HOT ONLY" or "ALL NAMES"
		State.dirty = true
	end)

	local filter = new("TextBox", {
		Size = UDim2.new(1, -320, 0, 24),
		Position = UDim2.fromOffset(308, 4),
		BackgroundColor3 = CFG.theme.panel,
		PlaceholderText = "filter…",
		PlaceholderColor3 = CFG.theme.dim,
		Text = "",
		TextColor3 = CFG.theme.text,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
		ClearTextOnFocus = false,
	}, tools)
	corner(filter, 5)
	pad(filter, 6)
	filter:GetPropertyChangedSignal("Text"):Connect(function()
		State.filter = string.lower(filter.Text)
		State.dirty = true
	end)

	-- tabs
	local tabs = new("Frame", {
		Size = UDim2.new(1, -20, 0, 24),
		Position = UDim2.fromOffset(10, 72),
		BackgroundTransparency = 1,
	}, win)
	new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6) }, tabs)
	Refs.tabs = {}
	local function addTab(id, label, width)
		local b = button(tabs, label, CFG.theme.panel, width)
		b.MouseButton1Click:Connect(function()
			State.tab = id
			State.dirty = true
			syncTabs()
		end)
		Refs.tabs[id] = { btn = b, label = label }
		return b
	end
	addTab("spy", "TRIGGERS  0", 96)
	addTab("all", "REMOTES  0", 96)
	addTab("log", "LOG", 54)

	-- body
	local body = new("ScrollingFrame", {
		Size = UDim2.new(1, -20, 1, -206),
		Position = UDim2.fromOffset(10, 100),
		BackgroundColor3 = CFG.theme.panel,
		BorderSizePixel = 0,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = CFG.theme.line,
		ScrollingDirection = Enum.ScrollingDirection.Y,
	}, win)
	corner(body, 8)
	pad(body, 6)
	ListLayout = new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, body)
	Refs.body = body

	-- args editor
	local box = new("Frame", {
		Size = UDim2.new(1, -20, 0, 44),
		Position = UDim2.new(0, 10, 1, -100),
		BackgroundColor3 = CFG.theme.panel,
		BorderSizePixel = 0,
	}, win)
	corner(box, 8)
	text(box, {
		Size = UDim2.fromOffset(90, 14),
		Position = UDim2.fromOffset(8, 3),
		Text = "ARGS",
		TextSize = 10,
		TextColor3 = CFG.theme.accent,
		Font = Enum.Font.GothamBold,
	})
	local argTarget = text(box, {
		Size = UDim2.new(1, -190, 14),
		Position = UDim2.fromOffset(48, 3),
		Text = "pick a trigger first",
		TextSize = 10,
		TextColor3 = CFG.theme.dim,
	})
	Refs.argTarget = argTarget

	local argsBox = new("TextBox", {
		Size = UDim2.new(1, -16, 0, 22),
		Position = UDim2.fromOffset(8, 17),
		BackgroundColor3 = CFG.theme.bg,
		Text = "",
		PlaceholderText = "arguments — e.g.  123  or  \"Sword\", 15",
		PlaceholderColor3 = CFG.theme.dim,
		TextColor3 = CFG.theme.text,
		Font = Enum.Font.Code,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
		ClearTextOnFocus = false,
		MultiLine = false,
	}, box)
	corner(argsBox, 5)
	pad(argsBox, 5)
	argsBox:GetPropertyChangedSignal("Text"):Connect(function()
		State.argsDirty = true
	end)
	Refs.argsBox = argsBox

	-- footer
	local foot = new("Frame", {
		Size = UDim2.new(1, -20, 0, 44),
		Position = UDim2.new(0, 10, 1, -52),
		BackgroundTransparency = 1,
	}, win)

	local fireBtn = button(foot, "▶  FIRE", CFG.theme.accent, 78)
	fireBtn.Position = UDim2.fromOffset(0, 2)
	fireBtn.TextColor3 = Color3.new(1, 1, 1)
	fireBtn.MouseButton1Click:Connect(function()
		local key = State.argTarget
		if not key then
			log("pick a trigger first")
			return
		end
		local e = State.pinned[key]
		local target = e and e.inst or resolvePath(key)
		if not target then
			log("trigger unresolved: %s", key)
			return
		end
		local args, err = parseArgs(Refs.argsBox.Text)
		if not args then
			log("bad args: %s", tostring(err))
			return
		end
		if #args == 0 and not State.argsDirty and e and #e.args > 0 then
			args = e.args
		end
		local ok, ferr = fire(target, args)
		log(ok and ("fired %s"):format(key) or ("fire failed: %s"):format(tostring(ferr)))
	end)

	local loopBtn = button(foot, "∞  LOOP", CFG.theme.row, 72)
	loopBtn.Position = UDim2.fromOffset(84, 2)
	loopBtn.MouseButton1Click:Connect(function()
		local key = State.argTarget
		if not key then
			log("pick a trigger first")
			return
		end
		local e = State.pinned[key]
		local target = e and e.inst or resolvePath(key)
		if not target then
			log("trigger unresolved: %s", key)
			return
		end
		local args, err = parseArgs(Refs.argsBox.Text)
		if not args then
			log("bad args: %s", tostring(err))
			return
		end
		if #args == 0 and not State.argsDirty and e and #e.args > 0 then
			args = e.args
		end
		local interval = tonumber(Refs.interval.Text) or 0.2
		local count = tonumber(Refs.count.Text) or 10
		startLoop(target, args, math.max(interval, 0.05), count)
		log("looping %s x%d @ %.2fs", key, count, interval)
	end)

	local stopBtn = button(foot, "■  STOP ALL", CFG.theme.row, 84)
	stopBtn.Position = UDim2.fromOffset(162, 2)
	stopBtn.TextColor3 = CFG.theme.bad
	stopBtn.MouseButton1Click:Connect(stopAll)

	local function numBox(x, w, label, value)
		text(foot, {
			Size = UDim2.fromOffset(w, 20),
			Position = UDim2.fromOffset(x, 3),
			Text = label,
			TextSize = 10,
			TextColor3 = CFG.theme.dim,
		})
		local b = new("TextBox", {
			Size = UDim2.fromOffset(52, 22),
			Position = UDim2.fromOffset(x + 24, 2),
			BackgroundColor3 = CFG.theme.panel,
			Text = value,
			TextColor3 = CFG.theme.text,
			Font = Enum.Font.Code,
			TextSize = 12,
		}, foot)
		corner(b, 5)
		return b
	end
	Refs.interval = numBox(256, 80, "every", "0.2")
	Refs.count = numBox(340, 66, "times", "10")

	local saveBtn = button(foot, "SAVE", CFG.theme.row, 52)
	saveBtn.Position = UDim2.new(1, -110, 0, 2)
	saveBtn.MouseButton1Click:Connect(saveFile)

	local loadBtn = button(foot, "LOAD", CFG.theme.row, 52)
	loadBtn.Position = UDim2.new(1, -54, 0, 2)
	loadBtn.MouseButton1Click:Connect(loadFile)

	if not HAS.hookmethod and not HAS.rawmt then
		status.Text = "no hook available"
	end
end

syncTabs = function()
	if not Refs then return end
	for id, ref in pairs(Refs.tabs) do
		ref.btn.BackgroundColor3 = id == State.tab and CFG.theme.rowHot or CFG.theme.panel
		ref.btn.TextColor3 = id == State.tab and CFG.theme.text or CFG.theme.dim
	end
	local n = 0
	for _, e in ipairs(State.order) do
		if e.count > 0 then n = n + 1 end
	end
	Refs.tabs.spy.btn.Text = ("TRIGGERS  %d"):format(n)
	Refs.tabs.all.btn.Text = ("REMOTES  %d"):format(#State.discovered)
end

--== row rendering ===========================================================
local function rowEntry(key, inst)
	local e = State.pinned[key]
	if not e and inst then
		e = entryFor(inst)
	end
	return e
end

local function makeRow(index, key, inst, args, preview, badge, hot, forever)
	local row = new("Frame", {
		Size = UDim2.new(1, -4, 0, 40),
		BackgroundColor3 = CFG.theme.row,
		LayoutOrder = index,
		BorderSizePixel = 0,
	}, Rows)
	corner(row, 6)

	local fireBtn = button(row, "▶", CFG.theme.accent, 24)
	fireBtn.Position = UDim2.fromOffset(5, 9)
	fireBtn.TextColor3 = Color3.new(1, 1, 1)
	fireBtn.MouseButton1Click:Connect(function()
		local e = rowEntry(key, inst)
		local target = (e and e.inst) or inst
		local list = (e and (e.args.n or #e.args) > 0 and e.args) or args or {}
		if not target then
			log("unresolved: %s", key)
			return
		end
		local ok, err = fire(target, list)
		if not ok then log("fire failed: %s", tostring(err)) end
	end)

	local loopBtn = button(row, "∞", CFG.theme.rowHot, 24)
	loopBtn.Position = UDim2.fromOffset(32, 9)
	loopBtn.MouseButton1Click:Connect(function()
		local e = rowEntry(key, inst)
		local target = (e and e.inst) or inst
		local list = (e and (e.args.n or #e.args) > 0 and e.args) or args or {}
		if not target then
			log("unresolved: %s", key)
			return
		end
		if State.loops[key] then
			stopLoop(key)
		else
			local interval = tonumber(Refs.interval.Text) or 0.2
			local count = tonumber(Refs.count.Text) or 10
			startLoop(target, list, math.max(interval, 0.05), count)
		end
	end)

	local editBtn = button(row, "✎", CFG.theme.rowHot, 24)
	editBtn.Position = UDim2.fromOffset(59, 9)
	editBtn.MouseButton1Click:Connect(function()
		local e = rowEntry(key, inst)
		State.argTarget = key
		State.argsDirty = false
		Refs.argTarget.Text = key
		Refs.argTarget.TextColor3 = CFG.theme.text
		Refs.argsBox.Text = e and e.preview or ""
		Refs.argsBox:CaptureFocus()
	end)

	local name = text(row, {
		Size = UDim2.new(1, -170, 0, 15),
		Position = UDim2.fromOffset(90, 5),
		Text = key,
		TextSize = 12,
		Font = Enum.Font.Code,
		TextTruncate = Enum.TextTruncate.AtEnd,
	})
	if hot then name.TextColor3 = CFG.theme.warn end

	text(row, {
		Size = UDim2.fromOffset(76, 15),
		Position = UDim2.new(1, -84, 0, 5),
		Text = badge,
		TextSize = 10,
		TextColor3 = forever and CFG.theme.good or CFG.theme.dim,
		TextXAlignment = Enum.TextXAlignment.Right,
	})

	local sub = text(row, {
		Size = UDim2.new(1, -98, 0, 15),
		Position = UDim2.fromOffset(90, 20),
		Text = preview ~= "" and preview or "(no args captured — edit to add)",
		TextSize = 11,
		TextColor3 = preview ~= "" and CFG.theme.dim or CFG.theme.line,
		Font = Enum.Font.Code,
		TextTruncate = Enum.TextTruncate.AtEnd,
	})
	sub.TextWrapped = false

	return row
end

local function render()
	if not Rows then return end
	syncTabs()
	for _, child in ipairs(Rows:GetChildren()) do
		if child:IsA("Frame") then child:Destroy() end
	end

	local filter = State.filter
	local shown = 0
	local function matches(key)
		return filter == "" or string.find(string.lower(key), filter, 1, true) ~= nil
	end

	if State.tab == "log" then
		for i, line in ipairs(State.log) do
			if shown >= CFG.maxRows then break end
			if matches(line) then
				shown = shown + 1
				local l = text(Rows, {
					Size = UDim2.new(1, -8, 0, 16),
					LayoutOrder = i,
					Text = line,
					TextSize = 11,
					Font = Enum.Font.Code,
					TextColor3 = CFG.theme.dim,
					TextTruncate = Enum.TextTruncate.AtEnd,
				})
				l.TextXAlignment = Enum.TextXAlignment.Left
			end
		end
	elseif State.tab == "all" then
		for i, d in ipairs(State.discovered) do
			if shown >= CFG.maxRows then break end
			if matches(d.key) and (not State.onlyHot or d.score > 0) then
				shown = shown + 1
				local e = State.pinned[d.key]
				makeRow(shown, d.key, d.inst, e and e.args, (e and e.preview) or "",
					("score %d"):format(d.score), d.score > 0, State.loops[d.key] ~= nil)
			end
		end
		if shown == 0 then
			text(Rows, {
				Size = UDim2.new(1, -8, 0, 20), LayoutOrder = 1,
				Text = "nothing here — press SCAN", TextSize = 12, TextColor3 = CFG.theme.dim,
			})
		end
	else
		local sorted = {}
		for _, e in ipairs(State.order) do
			sorted[#sorted + 1] = e
		end
		table.sort(sorted, function(a, b)
			if a.count ~= b.count then return a.count > b.count end
			return a.key < b.key
		end)
		for i, e in ipairs(sorted) do
			if shown >= CFG.maxRows then break end
			if matches(e.key) then
				shown = shown + 1
				local hot = scoreOf(e.inst and e.inst.Name or e.key) > 0
				makeRow(shown, e.key, e.inst, e.args, e.preview,
					("%s x%d"):format(shortClass(e.inst or e.key), e.count), hot, State.loops[e.key] ~= nil)
			end
		end
		if shown == 0 then
			text(Rows, {
				Size = UDim2.new(1, -8, 0, 34), LayoutOrder = 1, TextWrapped = true,
				Text = "click BUY / claim / open in the game once and it lands here with its exact arguments, ready to replay.",
				TextSize = 12, TextColor3 = CFG.theme.dim,
			})
		end
	end

	if ListLayout and not Rows.AutomaticCanvasSize then
		Rows.CanvasSize = UDim2.new(0, 0, 0, ListLayout.AbsoluteContentSize.Y + 12)
	end
end

--== boot ====================================================================
local function boot()
	if Genv.TriggerFinder and type(Genv.TriggerFinder.destroy) == "function" then
		pcall(Genv.TriggerFinder.destroy)
	end

	buildGui()
	Rows = Refs.body
	syncTabs()

	local ok, err = installHook()
	if ok then
		log("capture hook installed (%s)", HAS.hookmethod and "hookmetamethod" or "raw metatable")
	else
		log("capture unavailable: %s — use REMOTES tab with manual args", tostring(err))
	end

	scan()

	Refs.win.Visible = true

	local acc = 0
	ConnRender = RunService.RenderStepped:Connect(function(dt)
		acc = acc + dt
		if State.dirty and acc > 0.15 then
			acc = 0
			State.dirty = false
			render()
		end
		if Refs.status then
			local loops = 0
			for _ in pairs(State.loops) do loops = loops + 1 end
			Refs.status.Text = loops > 0 and ("%d looping"):format(loops) or State.spyOn and "watching" or "paused"
			Refs.status.TextColor3 = loops > 0 and CFG.theme.good or CFG.theme.dim
		end
	end)

	ConnInput = UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == CFG.keybind then
			Gui.Enabled = not Gui.Enabled
		end
	end)

	Genv.TriggerFinder = {
		gui = Gui,
		state = State,
		scan = scan,
		fire = fire,
		stopAll = stopAll,
		installHook = installHook,
		destroy = function()
			stopAll()
			uninstallHook()
			if ConnRender then ConnRender:Disconnect() end
			if ConnInput then ConnInput:Disconnect() end
			if Gui then Gui:Destroy() end
			Genv.TriggerFinder = nil
		end,
	}

	log("ready — %s", HAS.hookmethod and "hookmetamethod" or HAS.rawmt and "raw metatable" or "browse-only")
	if not HAS.save then
		log("no filesystem: save/load disabled")
	end
end

local ok, err = pcall(boot)
if not ok then
	Genv.__tf_err = err
	warn("[TriggerFinder] " .. tostring(err))
end
