--[[
	Genetic Forecast — a WindUI HUD for [Spider Power] SuperNations

	Everything here comes from the game's own data:
	  • ReplicatedStorage.GeneticsCatalog  (odds, traits, powers, genome)
	  • ReplicatedStorage.ShopCatalog      (real prices and ProductIds)
	  • ReplicatedStorage.GetGeneticProfile (server-truth profile RemoteFunction)
	  • ReplicatedStorage.GeneticProfileChanged (live profile pushes)

	F2 opens and closes the window. Drag the window by its top bar.
	Drag the Growth tab slider to scrub your projected height through every year.

	Two actions are deliberately behind a confirmation dialog, because they
	spend something real: a gene reroll, and a Roblox purchase prompt.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MarketplaceService = game:GetService("MarketplaceService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
	task.wait(0.25)
	LocalPlayer = Players.LocalPlayer
end

local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- data ----------------------------------------------------------------------

local function waitChild(parent, name, timeout)
	local found = parent:FindFirstChild(name)
	if found then
		return found
	end
	local ok, result = pcall(function()
		return parent:WaitForChild(name, timeout or 10)
	end)
	if ok then
		return result
	end
	return nil
end

local function safeRequire(instance)
	if not instance then
		return {}
	end
	local ok, module = pcall(require, instance)
	if ok and type(module) == "table" then
		return module
	end
	return {}
end

local Catalog = safeRequire(waitChild(ReplicatedStorage, "GeneticsCatalog", 15))
local ShopCatalog = safeRequire(waitChild(ReplicatedStorage, "ShopCatalog", 15))
local GetGeneticProfile = waitChild(ReplicatedStorage, "GetGeneticProfile", 15)
local GeneticProfileChanged = waitChild(ReplicatedStorage, "GeneticProfileChanged", 15)
local ShopUseReroll = ReplicatedStorage:FindFirstChild("ShopUseReroll")

local function num(value, fallback)
	local parsed = tonumber(value)
	if parsed == nil then
		return fallback
	end
	return parsed
end

local ADULT_AGE = num(Catalog.AdultAge, 18)
local SECONDS_PER_YEAR = num(Catalog.SecondsPerYear, 60)
local UNLOCK_MIN = num(Catalog.PowersUnlockAgeMin, 15)
local UNLOCK_MAX = num(Catalog.PowersUnlockAgeMax, 25)
local TEEN_AGE = num(Catalog.TeenPowersAge, 15)
local TEEN_FACTOR = num(Catalog.TeenPowerFactor, 0.2)
local BABY_CM = num(Catalog.BabyHeightCm, 80)
local MAX_SLOTS = num(Catalog.MaxPowerSlots, 2)
local MIN_ADULT = num(Catalog.MinAdultHeightCm, 152.4)
local MAX_ADULT = num(Catalog.MaxAdultHeightCm, 228.6)
local LATE_EXTRA = num(Catalog.HeightTraits and Catalog.HeightTraits.LateBloomer and Catalog.HeightTraits.LateBloomer.ExtraYears, 3)
local STAGES = Catalog.GrowthStageThresholds or {}
local TIERS = Catalog.StrengthDistributionTiers or Catalog.StrengthTiers or Catalog.Tiers or {}
local POWER_TRAITS = Catalog.PowerTraits or {}
local HEIGHT_TRAITS = Catalog.HeightTraits or {}
local STABILITY = Catalog.Stability or {}

-- ui library ----------------------------------------------------------------

-- WindUI builds its window against a remote icon module. When that fetch is
-- blocked or rate limited the module is nil and `m.SetIconsType` throws, which
-- kills the whole script before a single frame exists. Swap that one statement
-- for a guarded version that falls back to a local blank-icon module.
local WINDUI_ICON_NEEDLE = "m=loadstring(\ngame.HttpGet and game:HttpGet(l)or h:GetAsync(l)\n)()"

local WINDUI_ICON_PATCH = [[m=(function()
local loaded,module=pcall(function()return loadstring(game.HttpGet and game:HttpGet(l)or h:GetAsync(l))()end)
if loaded and type(module)=="table"and module.SetIconsType then return module end
local M={IconsType="lucide",Icons={lucide={Icons={},Spritesheets={}}},New=nil,IconThemeTag=nil}
function M.SetIconsType(kind)M.IconsType=kind end
function M.Init(New,tag)M.New=New M.IconThemeTag=tag end
function M.AddIcons()end
local function Blank(name,kind)
return{"rbxassetid://0",{ImageRectSize=Vector2.new(0,0),ImageRectPosition=Vector2.new(0,0)}}
end
M.Icon=Blank
M.GetIcon=Blank
M.Icon2=Blank
function M.Image(config)
local frame=Instance.new("ImageLabel")
frame.Name="ImageLabel"
frame.BackgroundTransparency=1
frame.Size=(config and config.Size)or UDim2.new(0,24,0,24)
frame.Image=""
return{IconFrame=frame}
end
return M
end)()]]

local function hardenWindUI(source)
	if type(source) ~= "string" then
		return source
	end
	local startIndex, endIndex = source:find(WINDUI_ICON_NEEDLE, 1, true)
	if not startIndex then
		return source
	end
	return source:sub(1, startIndex - 1) .. WINDUI_ICON_PATCH .. source:sub(endIndex + 1)
end

local WINDUI_PATHS = {
	"WindUI.lua",
	"autoexec/WindUI.lua",
	"GeneticForecast/WindUI.lua",
	"workspace/WindUI.lua",
	"../autoexec/WindUI.lua",
	"../WindUI.lua",
}

local function loadWindUI()
	local attempts = {}

	local function attempt(label, loader)
		local ok, result = pcall(function()
			local source = hardenWindUI(loader())
			if type(source) ~= "string" or #source == 0 then
				error("empty source")
			end
			local chunk, compileError = loadstring(source)
			if not chunk then
				error(compileError or "loadstring returned nil")
			end
			return chunk()
		end)
		if ok and type(result) == "table" and result.CreateWindow then
			return result
		end
		attempts[#attempts + 1] = label .. ": " .. (ok and "no CreateWindow" or tostring(result))
		return nil
	end

	local shared = getgenv and getgenv().GeneticForecastWindUI
	if type(shared) == "string" then
		local module = attempt("getgenv", function()
			return shared
		end)
		if module then
			return module, attempts
		end
	end

	for _, path in ipairs(WINDUI_PATHS) do
		local module = attempt(path, function()
			return readfile(path)
		end)
		if module then
			return module, attempts
		end
	end

	local urls = {
		"https://raw.githubusercontent.com/coderofthenextgen/genetic-forecast/main/vendor/WindUI.lua",
		"https://github.com/Footagesus/WindUI/releases/download/1.6.65/main.lua",
		"https://github.com/Footagesus/WindUI/releases/latest/download/main.lua",
	}
	for _, url in ipairs(urls) do
		local module = attempt(url, function()
			return game:HttpGet(url)
		end)
		if module then
			return module, attempts
		end
	end

	return nil, attempts
end

-- diagnostics ---------------------------------------------------------------

local function guiRoot()
	local ok, hui = pcall(function()
		return gethui and gethui()
	end)
	if ok and hui then
		return hui
	end
	return PlayerGui
end

local function showFatal(where, message)
	pcall(function()
		local root = guiRoot()
		local old = root:FindFirstChild("GeneticForecastError")
		if old then
			old:Destroy()
		end
		local gui = Instance.new("ScreenGui")
		gui.Name = "GeneticForecastError"
		gui.ResetOnSpawn = false
		gui.IgnoreGuiInset = true
		gui.DisplayOrder = 1000
		local frame = Instance.new("Frame")
		frame.Size = UDim2.fromOffset(560, 240)
		frame.Position = UDim2.fromOffset(24, 96)
		frame.BackgroundColor3 = Color3.fromRGB(20, 24, 32)
		frame.BorderSizePixel = 0
		frame.Parent = gui
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 10)
		corner.Parent = frame
		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(1, -24, 1, -24)
		label.Position = UDim2.fromOffset(12, 12)
		label.BackgroundTransparency = 1
		label.TextColor3 = Color3.fromRGB(255, 140, 140)
		label.Font = Enum.Font.Code
		label.TextSize = 13
		label.TextWrapped = true
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.TextYAlignment = Enum.TextYAlignment.Top
		label.Text = string.format("Genetic Forecast — %s\n\n%s", tostring(where), tostring(message))
		label.Parent = frame
		gui.Parent = root
	end)
end

local function cleanupStaleGuis()
	local known = {
		WindUI = true,
		["WindUI/Notifications"] = true,
		["WindUI/Dropdowns"] = true,
		["WindUI/Tooltips"] = true,
		GeneticForecastError = true,
	}
	for _, root in ipairs({ guiRoot(), PlayerGui }) do
		local ok, children = pcall(function()
			return root:GetChildren()
		end)
		if ok and type(children) == "table" then
			for _, child in ipairs(children) do
				local ours = known[child.Name] == true
				if not ours then
					local okAttr, flag = pcall(function()
						return child:GetAttribute("GeneticForecastOwner")
					end)
					ours = okAttr and flag == true
				end
				if ours then
					pcall(function()
						child:Destroy()
					end)
				end
			end
		end
	end
end

local function main()
	cleanupStaleGuis()

	local WindUI, attempts = loadWindUI()

	if not WindUI then
		local detail = table.concat(attempts or {}, "\n")
		if detail == "" then
			detail = "no loader ran"
		end
		showFatal("startup", "WindUI failed to load. Put WindUI.lua in the executor folder, or allow HttpGet.\n\nTried:\n" .. detail)
		return
	end

	for _, key in ipairs({ "ScreenGui", "NotificationGui", "DropdownGui", "TooltipGui" }) do
		local gui = WindUI[key]
		if typeof(gui) == "Instance" then
			pcall(function()
				gui:SetAttribute("GeneticForecastOwner", true)
			end)
		end
	end

-- formatting ----------------------------------------------------------------

local function joinLines(parts)
	local out = {}
	for _, value in ipairs(parts) do
		if value ~= nil and value ~= "" then
			out[#out + 1] = value
		end
	end
	return table.concat(out, "\n")
end

local function ftin(cm)
	if type(Catalog.CmToFeetInches) == "function" then
		local ok, feet, inches = pcall(Catalog.CmToFeetInches, cm)
		if ok and tonumber(feet) and tonumber(inches) then
			return tonumber(feet), tonumber(inches)
		end
	end
	local total = math.floor(math.max(num(cm, 0), 0) / 2.54 + 0.5)
	return total // 12, total % 12
end

local function fmtHeight(cm)
	cm = tonumber(cm)
	if not cm or cm <= 0 then
		return "unknown"
	end
	local feet, inches = ftin(cm)
	return string.format("%d' %d\" (%d cm)", feet, inches, math.floor(cm + 0.5))
end

local function fmtNumber(value)
	local parsed = tonumber(value)
	if parsed == nil then
		return "—"
	end
	local text = string.format("%d", math.floor(parsed + 0.5))
	repeat
		local replaced
		text, replaced = text:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
	until replaced == 0
	return text
end

local function fmtDuration(seconds)
	seconds = math.max(num(seconds, 0), 0)
	if seconds < 60 then
		return string.format("%ds", math.floor(seconds + 0.5))
	elseif seconds < 3600 then
		return string.format("%dm %ds", math.floor(seconds / 60), math.floor(seconds % 60))
	elseif seconds < 86400 then
		return string.format("%.1fh", seconds / 3600)
	end
	return string.format("%.1fd", seconds / 86400)
end

local function pct(value)
	local parsed = tonumber(value)
	if parsed == nil then
		return "—"
	end
	return string.format("%g%%", parsed * 100)
end

local function stageFor(age)
	if age < 1 then
		return "Baby"
	elseif age < num(STAGES.YoungChildMaxAge, 5) then
		return "Young Child"
	elseif age < num(STAGES.ChildMaxAge, 12) then
		return "Child"
	elseif age < num(STAGES.TeenMaxAge, 15) then
		return "Teen"
	elseif age < num(STAGES.NearAdultMaxAge, 17) then
		return "Near Adult"
	elseif age < ADULT_AGE then
		return "Almost Adult"
	end
	return "Adult"
end

local function toDisplay(raw)
	if type(Catalog.ToDisplay) == "function" then
		local ok, value = pcall(Catalog.ToDisplay, raw)
		if ok and tonumber(value) then
			return tonumber(value)
		end
	end
	return num(raw, 0)
end

local function tierInfo(display)
	local previous = 0
	for _, tier in ipairs(TIERS) do
		local maximum = num(tier.Maximum, math.huge)
		if display < maximum then
			return { Name = tostring(tier.Name or "Unknown"), Minimum = previous, Maximum = maximum }
		end
		previous = maximum
	end
	return { Name = "Godlike", Minimum = previous, Maximum = math.max(previous, display) }
end

local function powerDefinition(key)
	if key == nil or key == "" then
		return nil
	end
	return Catalog.Powers and Catalog.Powers[tostring(key)] or nil
end

local function powerName(key)
	local definition = powerDefinition(key)
	if definition and definition.DisplayName then
		return tostring(definition.DisplayName)
	end
	return tostring(key)
end

local function mutationText(key)
	local labels = {
		Initial = "original gene",
		Normal = "inherited",
		Minor = "minor mutation",
		Major = "major mutation",
		Rare = "rare mutation",
		Extreme = "extreme mutation",
		Mutation = "strength mutation",
		Manual = "developer set",
		PowerMutation2 = "rare x2 (not passed on)",
		PowerMutation3 = "rare x3 (not passed on)",
		Differentiation = "differentiation (50% pass-on)",
		Awakened = "awakened dormant gene",
		Throwback = "throwback",
		Evolved = "EVOLVED +50%",
		Breakdown = "breakdown -30%",
	}
	return labels[tostring(key)] or tostring(key)
end

local function traitList(profile)
	local traits = {}
	if profile.Gigantism then
		traits[#traits + 1] = "GIGANTISM"
	end
	if profile.Dwarfism then
		traits[#traits + 1] = "DWARFISM"
	end
	if profile.LateBloomer then
		traits[#traits + 1] = string.format("LATE BLOOMER (+%d years)", LATE_EXTRA)
	end
	if profile.Albino then
		traits[#traits + 1] = "ALBINO"
	elseif profile.AlbinoCarrier then
		traits[#traits + 1] = "ALBINO CARRIER"
	end
	if profile.HeightTrend == "Tall" then
		traits[#traits + 1] = "TALL FAMILY"
	elseif profile.HeightTrend == "Short" then
		traits[#traits + 1] = "SHORT FAMILY"
	end
	if profile.Prodigy then
		traits[#traits + 1] = "PRODIGY"
	end
	if profile.Unstable then
		traits[#traits + 1] = "UNSTABLE"
	end
	if profile.Weakened then
		traits[#traits + 1] = "WEAKENED"
	end
	if profile.Drained then
		traits[#traits + 1] = "DRAINED"
	end
	return traits
end

local function growthEndAge(profile)
	if profile and profile.LateBloomer then
		return ADULT_AGE + LATE_EXTRA
	end
	return ADULT_AGE
end

local function heightAt(age, profile)
	local currentAge = num(profile.Age, 0)
	local currentCm = num(profile.CurrentHeightCm, BABY_CM)
	local adultCm = num(profile.AdultHeightCm, currentCm)
	local endAge = growthEndAge(profile)
	age = math.clamp(age, 0, endAge)
	if age <= 0 then
		return BABY_CM
	end
	if age >= endAge then
		return adultCm
	end
	if currentAge < 0.1 then
		return BABY_CM + (adultCm - BABY_CM) * (age / endAge)
	end
	if age <= currentAge then
		return BABY_CM + (currentCm - BABY_CM) * (age / currentAge)
	end
	if currentAge >= endAge - 0.001 then
		return adultCm
	end
	return currentCm + (adultCm - currentCm) * ((age - currentAge) / (endAge - currentAge))
end

local function heightSpeed(cm)
	local character = LocalPlayer.Character
	if character then
		local value = character:GetAttribute("HeightSpeedMultiplier")
		if num(value) then
			return num(value)
		end
	end
	if type(Catalog.GetHeightSpeedMultiplier) == "function" then
		local ok, value = pcall(Catalog.GetHeightSpeedMultiplier, cm)
		if ok and num(value) then
			return num(value)
		end
	end
	return nil
end

local function dump(value, depth)
	depth = depth or 0
	if depth > 5 then
		return "..."
	end
	local kind = typeof(value)
	if kind == "table" then
		local keys = {}
		for key in pairs(value) do
			keys[#keys + 1] = tostring(key)
		end
		table.sort(keys)
		local pieces = {}
		for _, key in ipairs(keys) do
			local ok, item = pcall(function()
				return value[key]
			end)
			if ok then
				pieces[#pieces + 1] = key .. "=" .. dump(item, depth + 1)
			end
		end
		return "{" .. table.concat(pieces, ", ") .. "}"
	elseif kind == "string" then
		return string.format("%q", value)
	elseif kind == "number" or kind == "boolean" then
		return tostring(value)
	end
	return tostring(value)
end

local function attribute(name)
	local ok, value = pcall(function()
		return LocalPlayer:GetAttribute(name)
	end)
	if ok then
		return value
	end
	return nil
end

-- window --------------------------------------------------------------------

local Window = WindUI:CreateWindow({
	Title = "Genetic Forecast",
	Icon = "dna",
	Author = "SuperNations",
	Folder = "GeneticForecast",
	Size = UDim2.fromOffset(700, 540),
	ToggleKey = Enum.KeyCode.F2,
	Transparent = true,
	Resizable = true,
})

if not Window then
	showFatal("startup", "WindUI created its folder but returned no window. Another WindUI window is probably still open — rejoin the server, then run this again.")
	return
end

local overviewTab = Window:Tab({ Title = "Overview", Icon = "layout-dashboard" })
local growthTab = Window:Tab({ Title = "Growth", Icon = "trending-up" })
local powersTab = Window:Tab({ Title = "Powers", Icon = "zap" })
local acquireTab = Window:Tab({ Title = "Get Powers", Icon = "sparkles" })
local genesTab = Window:Tab({ Title = "Genes", Icon = "dna" })
local profileTab = Window:Tab({ Title = "Profile", Icon = "file-json" })

local refs = {}
local profile = nil
local selectedAge = 0
local confirmActions = true
local autoOpen = true
local poolQuery = ""
local poolRarity = "All"
local rawQuery = ""
local refresh
local renderScrub
local renderPoolList
local renderRaw
local requestReroll
local requestPurchase
local keybindElement

local function setDesc(key, text)
	local element = refs[key]
	if element and type(element.SetDesc) == "function" then
		pcall(function()
			element:SetDesc(text)
		end)
	end
end

local function setProgress(key, value, minimum, maximum)
	local bar = refs[key]
	if not bar then
		return
	end
	pcall(function()
		if minimum and maximum and type(bar.SetRange) == "function" then
			bar:SetRange(minimum, maximum)
		end
		if type(bar.Set) == "function" then
			bar:Set(value)
		end
	end)
end

local function notify(title, content)
	pcall(function()
		WindUI:Notify({
			Title = title,
			Content = content,
			Duration = 6,
			Icon = "info",
		})
	end)
end

-- overview ------------------------------------------------------------------

overviewTab:Section({
	Title = "You, right now",
	Desc = "Straight from the server's genetic profile",
	Icon = "user",
})

refs.identity = overviewTab:Paragraph({ Title = "Profile", Desc = "Reading…" })

refs.growthBar = overviewTab:ProgressBar({
	Title = "Growth to adult height",
	Desc = "How far through your growth you already are",
	Value = { Min = 0, Max = 100, Default = 0 },
	DisplayMode = "Percent",
	Width = 210,
})

refs.heightBar = overviewTab:ProgressBar({
	Title = "Adult height in the game's range",
	Desc = string.format("Range %s to %s", fmtHeight(MIN_ADULT), fmtHeight(MAX_ADULT)),
	Value = { Min = MIN_ADULT, Max = MAX_ADULT, Default = MIN_ADULT },
	DisplayMode = "Value",
	Width = 210,
	Format = function(value)
		return string.format("%.0f cm", value)
	end,
})

refs.traits = overviewTab:Paragraph({ Title = "Traits", Desc = "" })

overviewTab:Space({})

overviewTab:Section({
	Title = "What happens next",
	Desc = "Live countdown, refreshed every second",
	Icon = "clock",
})

refs.countdown = overviewTab:Paragraph({ Title = "Countdown", Desc = "" })
refs.futureHints = overviewTab:Paragraph({ Title = "Future power", Desc = "" })

-- growth --------------------------------------------------------------------

growthTab:Section({
	Title = "Scrub through the years",
	Desc = "Drag to project your height at any age",
	Icon = "trending-up",
})

local scrubSlider = growthTab:Slider({
	Title = "Age",
	Desc = "Birth to fully grown",
	Value = { Min = 0, Max = ADULT_AGE, Default = 0 },
	Step = 0.1,
	Callback = function(value)
		selectedAge = value
		renderScrub()
	end,
})

refs.scrubOut = growthTab:Paragraph({ Title = "At the age you picked", Desc = "" })

local chartElement = growthTab:Code({
	Title = "Height by year (cm)",
	Code = "",
	CodeSize = 13,
	Height = UDim.new(0, 300),
})

growthTab:Divider()

local jumpRow = growthTab:HStack({})

jumpRow:Button({
	Title = "Jump to my age",
	Icon = "locate",
	Callback = function()
		if not profile then
			return
		end
		local endAge = growthEndAge(profile)
		selectedAge = math.clamp(num(profile.Age, 0), 0, endAge)
		pcall(function()
			scrubSlider:Set(selectedAge)
		end)
		renderScrub()
	end,
})

jumpRow:Button({
	Title = "Jump to adulthood",
	Icon = "flag",
	Callback = function()
		if not profile then
			return
		end
		selectedAge = growthEndAge(profile)
		pcall(function()
			scrubSlider:Set(selectedAge)
		end)
		renderScrub()
	end,
})

growthTab:Section({ Title = "Milestones", Desc = "Your projected height at each stage", Icon = "flag" })
refs.milestones = growthTab:Paragraph({ Title = "By year", Desc = "" })

growthTab:Section({
	Title = "Height what-if",
	Desc = "Catalog multipliers applied to your current adult height",
	Icon = "flask-conical",
})
refs.whatIf = growthTab:Paragraph({ Title = "If you rerolled", Desc = "" })

growthTab:Section({ Title = "How this is calculated", Icon = "info" })
growthTab:Paragraph({
	Desc = "The server stores your current height and your adult height. Growth is linear from 80 cm at age 0 to your adult height at 18 (21 with Late Bloomer). The chart is anchored on your real current height, so it stays correct as you age.",
})

-- powers --------------------------------------------------------------------

powersTab:Section({ Title = "Your slots", Desc = "What the server has rolled for you", Icon = "swords" })
refs.slots = powersTab:Paragraph({ Title = "Power slots", Desc = "" })

refs.slot1Bar = powersTab:ProgressBar({
	Title = "Slot 1 strength",
	Desc = "How far through your tier",
	Value = { Min = 0, Max = 8, Default = 0 },
	DisplayMode = "Value",
	Width = 210,
	Format = function(value)
		return string.format("%.2fx", value)
	end,
})

refs.slot2Bar = powersTab:ProgressBar({
	Title = "Slot 2 strength",
	Desc = "How far through your tier",
	Value = { Min = 0, Max = 8, Default = 0 },
	DisplayMode = "Value",
	Width = 210,
	Format = function(value)
		return string.format("%.2fx", value)
	end,
})

powersTab:Section({ Title = "How powers are rolled", Desc = "Fixed weights, no luck stat", Icon = "dice-5" })
refs.odds = powersTab:Paragraph({ Title = "Odds", Desc = "" })

powersTab:Section({ Title = "Every power in the game", Desc = "Filter and compare", Icon = "library" })

powersTab:Input({
	Title = "Search",
	Desc = "Filter the catalog below",
	Placeholder = "Type a power name…",
	Value = "",
	Width = 210,
	Callback = function(value)
		poolQuery = tostring(value or "")
		renderPoolList()
	end,
})

local rarityValues = { "All" }
do
	local seen = {}
	for _, definition in pairs(Catalog.Powers or {}) do
		local rarity = definition.Rarity and tostring(definition.Rarity) or "Common"
		if not seen[rarity] then
			seen[rarity] = true
			rarityValues[#rarityValues + 1] = rarity
		end
	end
	table.sort(rarityValues, function(left, right)
		if left == "All" then
			return true
		elseif right == "All" then
			return false
		end
		return left < right
	end)
end

local poolEntries = {}
do
	local keys = {}
	for key in pairs(Catalog.Powers or {}) do
		keys[#keys + 1] = tostring(key)
	end
	table.sort(keys)

	for _, key in ipairs(keys) do
		local definition = Catalog.Powers[key]
		local rarity = tostring(definition.Rarity or "Common")
		local tags = {}
		if definition.Enabled == true then
			tags[#tags + 1] = "available"
		else
			tags[#tags + 1] = "disabled"
		end
		if definition.AdminOnly then
			tags[#tags + 1] = "admin only"
		end
		if definition.Inheritable == false then
			tags[#tags + 1] = "not inherited"
		end
		local name = tostring(definition.DisplayName or key)
		poolEntries[#poolEntries + 1] = {
			name = name,
			rarity = rarity,
			search = (name .. " " .. rarity .. " " .. table.concat(tags, " ")):lower(),
			line = string.format("%-16s %-10s %s", name, rarity, table.concat(tags, ", ")),
		}
	end
end

powersTab:Dropdown({
	Title = "Rarity",
	Desc = "Show one rarity only",
	Values = rarityValues,
	Value = "All",
	Callback = function(value)
		poolRarity = tostring(value or "All")
		renderPoolList()
	end,
})

refs.pool = powersTab:Paragraph({ Title = "Catalog", Desc = "" })

powersTab:Section({ Title = "Modifiers", Desc = "What changes a power after it rolls", Icon = "sliders-horizontal" })
refs.powerMods = powersTab:Paragraph({ Title = "Traits and mutations", Desc = "" })

powersTab:Section({ Title = "Synergy pairs", Desc = "Two powers that boost each other", Icon = "link" })
refs.synergy = powersTab:Paragraph({ Title = "Pairs", Desc = "" })

-- get powers ----------------------------------------------------------------

acquireTab:Section({
	Title = "Every real route to more power",
	Desc = "All of them, in the order they cost you",
	Icon = "sparkles",
})
refs.routes = acquireTab:Paragraph({ Title = "Routes", Desc = "" })

acquireTab:Section({ Title = "Rerolls", Desc = "The only way to reroll your own genetics", Icon = "refresh-cw" })
refs.rerollStatus = acquireTab:Paragraph({ Title = "Your rerolls", Desc = "" })

acquireTab:Button({
	Title = "Use one gene reroll",
	Desc = "Fires the game's own ShopUseReroll remote",
	Icon = "refresh-cw",
	Callback = function()
		requestReroll()
	end,
})

acquireTab:Section({ Title = "Shop", Desc = "Real Robux purchases, confirmed by Roblox", Icon = "shopping-cart" })

local purchaseEntries = {}
local purchaseLabels = {}
local selectedPurchase = nil

local function effectText(item)
	local bits = {}
	if item.GeneRerolls then
		bits[#bits + 1] = string.format("%d gene rerolls", item.GeneRerolls)
	end
	if item.SkipToAge then
		bits[#bits + 1] = string.format("jump to age %d", item.SkipToAge)
	end
	if item.BundleSkipToAge then
		bits[#bits + 1] = string.format("skip to age %d", item.BundleSkipToAge)
	end
	if item.AgeBonus then
		bits[#bits + 1] = string.format("+%d years", item.AgeBonus)
	end
	if item.AgeSpeed then
		bits[#bits + 1] = string.format("%dx growth speed", item.AgeSpeed)
	end
	if item.GrantArachnid then
		bits[#bits + 1] = "grants Arachnid"
	end
	if item.GrantSunManipulation then
		bits[#bits + 1] = "grants Sun Manipulation"
	end
	if item.GrantRealityBending then
		bits[#bits + 1] = "grants Reality Bending"
	end
	if item.GrantSymbiote then
		bits[#bits + 1] = "grants Symbiote"
	end
	if item.Tools then
		bits[#bits + 1] = "tools: " .. table.concat(item.Tools, ", ")
	end
	if item.Grants then
		bits[#bits + 1] = "armour: " .. table.concat(item.Grants, ", ")
	end
	if item.Badge then
		bits[#bits + 1] = table.concat(item.Badge, " • ")
	end
	return table.concat(bits, " • ")
end

local function addPurchase(label, entry)
	if purchaseEntries[label] then
		return
	end
	purchaseLabels[#purchaseLabels + 1] = label
	purchaseEntries[label] = entry
end

for _, item in ipairs(ShopCatalog.SingleLife or {}) do
	if num(item.ProductId, 0) > 0 then
		addPurchase(string.format("%s — %s R$", item.Name or item.Id, fmtNumber(item.Price)), { item = item, gamepass = false })
	end
end

for _, item in ipairs(ShopCatalog.Gamepasses or {}) do
	if num(item.GamePassId, 0) > 0 then
		addPurchase(string.format("%s — %s R$ (gamepass)", item.Name or item.Id, fmtNumber(item.Price)), { item = item, gamepass = true })
	elseif num(item.ProductId, 0) > 0 then
		addPurchase(string.format("%s — %s R$", item.Name or item.Id, fmtNumber(item.Price)), { item = item, gamepass = false })
	end
end

selectedPurchase = purchaseLabels[1]

acquireTab:Dropdown({
	Title = "Shop item",
	Desc = "Pick something to buy",
	Values = #purchaseLabels > 0 and purchaseLabels or { "No purchasable items" },
	Value = selectedPurchase,
	SearchBarEnabled = #purchaseLabels > 8,
	Callback = function(value)
		selectedPurchase = value
	end,
})

acquireTab:Button({
	Title = "Open the purchase prompt",
	Desc = "Roblox shows its own confirmation window",
	Icon = "shopping-cart",
	Callback = function()
		requestPurchase()
	end,
})

refs.shop = acquireTab:Paragraph({ Title = "Shop catalog", Desc = "" })

acquireTab:Section({ Title = "About luck", Desc = "There is no luck stat in this game", Icon = "info" })
acquireTab:Paragraph({
	Desc = "The full genetics catalog has no luck multiplier. Rarity comes from fixed weights. The only levers that change what you get are: rerolls, age (powers awaken between 15 and 25), inheritance from parents, Prodigy, dormant genes, throwback, synergy, and genome instability. All of them are listed above.",
})

-- genes ---------------------------------------------------------------------

genesTab:Section({ Title = "Genome", Desc = "Two copies of each gene; recessive ones need both", Icon = "dna" })
refs.genome = genesTab:Paragraph({ Title = "Genes", Desc = "" })

refs.instabilityBar = genesTab:ProgressBar({
	Title = "Genome instability",
	Desc = string.format("At %d your children can evolve or break down", num(STABILITY.Threshold, 50)),
	Value = { Min = 0, Max = num(STABILITY.Threshold, 50), Default = 0 },
	DisplayMode = "Fraction",
	Width = 210,
})

genesTab:Section({ Title = "Epigenetic marks", Desc = "Passed to your children", Icon = "sparkles" })
refs.marks = genesTab:Paragraph({ Title = "Marks", Desc = "" })

genesTab:Section({ Title = "What your children inherit", Icon = "baby" })
refs.inherit = genesTab:Paragraph({ Title = "Inheritance", Desc = "" })

genesTab:Section({ Title = "Height and appearance genes", Icon = "ruler" })
refs.heightGenes = genesTab:Paragraph({ Title = "Height genes", Desc = "" })

genesTab:Section({ Title = "Everything else the server sends", Desc = "Fields this HUD does not interpret yet", Icon = "list" })
refs.extraGenes = genesTab:Paragraph({ Title = "Other fields", Desc = "" })

-- profile -------------------------------------------------------------------

profileTab:Section({ Title = "Raw profile", Desc = "Every field the server sends, one per line", Icon = "file-json" })

profileTab:Input({
	Title = "Search",
	Desc = "Filter the lines below",
	Placeholder = "Type a field name…",
	Value = "",
	Width = 210,
	Callback = function(value)
		rawQuery = tostring(value or "")
		if profile then
			renderRaw(profile)
		end
	end,
})

refs.raw = profileTab:Paragraph({ Title = "Fields", Desc = "" })
refs.status = profileTab:Paragraph({ Title = "Status", Desc = "Starting…" })

local actionRow = profileTab:HStack({})

actionRow:Button({
	Title = "Refresh now",
	Icon = "refresh-cw",
	Callback = function()
		refresh()
	end,
})

actionRow:Button({
	Title = "Copy JSON",
	Icon = "clipboard",
	Callback = function()
		if not profile then
			return
		end
		local ok, encoded = pcall(function()
			return HttpService:JSONEncode(profile)
		end)
		if not ok then
			notify("Copy failed", tostring(encoded))
			return
		end
		local copied = pcall(function()
			setclipboard(encoded)
		end)
		notify(copied and "Copied" or "Copy failed", copied and "The full profile is on your clipboard." or "setclipboard is unavailable.")
	end,
})

profileTab:Section({ Title = "Appearance", Desc = "WindUI theme and accent", Icon = "palette" })

local themeNames = {}
for name in pairs(WindUI.Themes or {}) do
	themeNames[#themeNames + 1] = tostring(name)
end
table.sort(themeNames)

local function currentThemeName()
	local ok, name = pcall(function()
		return WindUI:GetCurrentTheme()
	end)
	if ok and type(name) == "string" then
		return name
	end
	return themeNames[1]
end

local function applyTheme(name)
	if not (WindUI.Themes and WindUI.Themes[name]) then
		return false
	end
	local ok = pcall(function()
		WindUI:SetTheme(name)
	end)
	return ok
end

profileTab:Dropdown({
	Title = "Theme",
	Desc = "Colours for the whole window",
	Values = #themeNames > 0 and themeNames or { "Dark" },
	Value = currentThemeName(),
	SearchBarEnabled = #themeNames > 8,
	Callback = function(value)
		if applyTheme(value) then
			notify("Theme changed", tostring(value))
		end
	end,
})

local baseAccent = Color3.fromHex("#0091FF")
local themeBackup = {}

local function applyAccent(colour)
	local name = currentThemeName()
	local original = WindUI.Themes and WindUI.Themes[name]
	if not original then
		return false
	end
	if not themeBackup[name] then
		themeBackup[name] = original
	end
	local copy = {}
	for key, value in pairs(original) do
		copy[key] = value
	end
	copy.Primary = colour
	copy.Icon = colour
	copy.Button = colour
	copy.Checkbox = colour
	local ok = pcall(function()
		WindUI:AddTheme(copy)
		WindUI:SetTheme(name)
	end)
	return ok
end

profileTab:Colorpicker({
	Title = "Accent colour",
	Desc = "Buttons, icons and highlights",
	Default = baseAccent,
	Callback = function(colour)
		if not applyAccent(colour) then
			notify("Accent", "This WindUI build could not apply that colour.")
		end
	end,
})

local function resetAccent()
	local name = currentThemeName()
	local original = themeBackup[name]
	if not original then
		return
	end
	pcall(function()
		WindUI:AddTheme(original)
		WindUI:SetTheme(name)
	end)
end

profileTab:Button({
	Title = "Reset accent to the theme default",
	Icon = "rotate-ccw",
	Callback = resetAccent,
})

profileTab:Section({ Title = "Window", Desc = "Make it yours", Icon = "settings" })

profileTab:Slider({
	Title = "UI scale",
	Desc = "Shrink or grow the whole window",
	Value = { Min = 0.8, Max = 1.4, Default = 1 },
	Step = 0.05,
	Callback = function(value)
		pcall(function()
			Window:SetUIScale(value)
		end)
	end,
})

profileTab:Toggle({
	Title = "Transparent window",
	Desc = "Faint panel background",
	Value = true,
	Callback = function(state)
		pcall(function()
			Window:ToggleTransparency(state)
		end)
	end,
})

profileTab:Button({
	Title = "Centre the window",
	Icon = "crosshair",
	Callback = function()
		pcall(function()
			Window:SetToTheCenter()
		end)
	end,
})

local function applyKeybind(name)
	local code = Enum.KeyCode[tostring(name)]
	if not code then
		return false
	end
	local ok = pcall(function()
		Window:SetToggleKey(code)
	end)
	return ok
end

keybindElement = profileTab:Keybind({
	Title = "Open / close key",
	Desc = "Click the key, press a new one, and it applies immediately",
	Value = Enum.KeyCode.F2,
	Callback = function(key)
		applyKeybind(key)
	end,
})

profileTab:Toggle({
	Title = "Open on spawn",
	Desc = "Show this window every time you respawn",
	Value = true,
	Callback = function(state)
		autoOpen = state
	end,
})

profileTab:Toggle({
	Title = "Confirm before spending",
	Desc = "Ask first before a reroll or a purchase",
	Value = true,
	Callback = function(state)
		confirmActions = state
	end,
})

profileTab:Section({ Title = "About", Desc = "Where this data comes from", Icon = "info" })
profileTab:Paragraph({
	Desc = string.format("Read-only against the game: GeneticsCatalog, ShopCatalog and the GetGeneticProfile remote. Place %s. Nothing here is invented — anything the catalog does not expose is shown as unknown.", tostring(game.PlaceId)),
})

-- actions -------------------------------------------------------------------

local function performReroll()
	local rerolls = num(attribute("GeneRerolls"), 0)
	if rerolls <= 0 then
		notify("No rerolls", "Buy a Gene Reroll in the shop first.")
		return
	end
	if not ShopUseReroll or not ShopUseReroll:IsA("RemoteEvent") then
		notify("Unavailable", "The ShopUseReroll remote is not present.")
		return
	end
	ShopUseReroll:FireServer()
	notify("Reroll sent", string.format("You had %d reroll(s). Re-reading your genes…", rerolls))
	task.delay(1.5, function()
		refresh()
	end)
end

requestReroll = function()
	if not confirmActions then
		performReroll()
		return
	end
	pcall(function()
		Window:Dialog({
			Title = "Spend a gene reroll?",
			Content = string.format("You have %d reroll(s). This rerolls your powers, strength and height, and it can lose a good roll.", num(attribute("GeneRerolls"), 0)),
			Icon = "refresh-cw",
			Buttons = {
				{ Title = "Cancel", Variant = "Secondary" },
				{ Title = "Reroll", Variant = "Primary", Callback = performReroll },
			},
		})
	end)
end

local function performPurchase(entry)
	local ok, err = pcall(function()
		if entry.gamepass then
			MarketplaceService:PromptGamePassPurchase(LocalPlayer, entry.item.GamePassId)
		else
			MarketplaceService:PromptProductPurchase(LocalPlayer, entry.item.ProductId)
		end
	end)
	if not ok then
		notify("Prompt failed", tostring(err))
	end
end

requestPurchase = function()
	local entry = selectedPurchase and purchaseEntries[selectedPurchase]
	if not entry then
		notify("Nothing selected", "Choose an item from the dropdown.")
		return
	end
	if not confirmActions then
		performPurchase(entry)
		return
	end
	pcall(function()
		Window:Dialog({
			Title = tostring(entry.item.Name or entry.item.Id),
			Content = string.format("%s R$.\n\n%s", fmtNumber(entry.item.Price), effectText(entry.item) ~= "" and effectText(entry.item) or "No listed effect."),
			Icon = "shopping-cart",
			Buttons = {
				{ Title = "Cancel", Variant = "Secondary" },
				{
					Title = "Buy",
					Variant = "Primary",
					Callback = function()
						performPurchase(entry)
					end,
				},
			},
		})
	end)
end

-- chart ---------------------------------------------------------------------

local function buildChart(target, selected)
	local endAge = growthEndAge(target)
	local columns = math.floor(endAge + 0.5) + 1
	local currentAge = num(target.Age, 0)
	local currentCm = num(target.CurrentHeightCm, BABY_CM)
	local adultCm = num(target.AdultHeightCm, currentCm)
	local maxCm = math.max(adultCm, currentCm, BABY_CM) * 1.03
	local minCm = BABY_CM * 0.97
	local rows = 13
	local lines = {}

	for row = rows, 1, -1 do
		local threshold = minCm + (maxCm - minCm) * (row - 0.5) / rows
		local cells = {}
		for age = 0, columns - 1 do
			local height = heightAt(age, target)
			local cell = "  "
			if height >= threshold then
				if math.abs(age - selected) < 0.5 then
					cell = "▓▓"
				elseif math.abs(age - currentAge) < 0.5 then
					cell = "▒▒"
				else
					cell = "██"
				end
			end
			cells[#cells + 1] = cell
		end
		local label = "     "
		if row == rows then
			label = string.format("%4d ", math.floor(maxCm + 0.5))
		elseif row == 1 then
			label = string.format("%4d ", math.floor(minCm + 0.5))
		end
		lines[#lines + 1] = label .. table.concat(cells)
	end

	local axis = {}
	for age = 0, columns - 1 do
		if age % 3 == 0 or age == columns - 1 then
			axis[#axis + 1] = string.format("%2d", age)
		else
			axis[#axis + 1] = "  "
		end
	end
	lines[#lines + 1] = "     " .. table.concat(axis)
	lines[#lines + 1] = ""
	lines[#lines + 1] = string.format("▓ age %.1f = %.0f cm   ▒ you now (%.1f)   █ growth", selected, heightAt(selected, target), currentAge)
	return table.concat(lines, "\n")
end

-- renderers -----------------------------------------------------------------

local function renderOverview(target)
	local age = num(target.Age, 0)
	local currentCm = num(target.CurrentHeightCm, 0)
	local adultCm = num(target.AdultHeightCm, currentCm)
	local growth = math.clamp(num(target.GrowthProgress, 0), 0, 1)
	local endAge = growthEndAge(target)
	local rerolls = num(attribute("GeneRerolls"), 0)

	refs.identity:SetDesc(joinLines({
		string.format("NAME      %s", tostring(target.PlayerName or LocalPlayer.Name)),
		string.format("SEX       %s", tostring(target.Sex or "unknown")),
		string.format("AGE       %.2f   (%s)", age, tostring(target.GrowthStage or stageFor(age))),
		string.format("HEIGHT    %s", fmtHeight(currentCm)),
		string.format("ADULT     %s   at age %d", fmtHeight(adultCm), math.floor(endAge + 0.5)),
		string.format("CIV       %s", tostring(target.Civilization or "none")),
		attribute("Job") and string.format("JOB       %s", tostring(attribute("Job"))) or nil,
		attribute("Credits") and string.format("CREDITS   %s", fmtNumber(attribute("Credits"))) or nil,
		string.format("REROLLS   %d", rerolls),
	}))

	setProgress("growthBar", growth * 100, 0, 100)
	setProgress("heightBar", adultCm, MIN_ADULT, MAX_ADULT)

	local traits = traitList(target)
	refs.traits:SetDesc(#traits > 0 and table.concat(traits, "\n") or "No height or appearance traits.")
end

local function renderCountdown(target)
	local age = num(target.Age, 0)
	local endAge = growthEndAge(target)
	local lines = {}

	if age < TEEN_AGE then
		local years = TEEN_AGE - age
		lines[#lines + 1] = string.format("Teen powers in %.1f years (%s).", years, fmtDuration(years * SECONDS_PER_YEAR))
	elseif age < UNLOCK_MIN then
		local soon = UNLOCK_MIN - age
		local late = UNLOCK_MAX - age
		lines[#lines + 1] = string.format("Powers awaken in %.1f to %.1f years (%s to %s).", soon, late, fmtDuration(soon * SECONDS_PER_YEAR), fmtDuration(late * SECONDS_PER_YEAR))
	elseif age <= UNLOCK_MAX then
		lines[#lines + 1] = string.format("You are inside the awakening window right now (%.1f to %.1f).", UNLOCK_MIN, UNLOCK_MAX)
	else
		lines[#lines + 1] = "You are past the awakening window. If no power has shown up, respawn."
	end

	if age < endAge then
		local years = endAge - age
		lines[#lines + 1] = string.format("Adult height in %.1f years (%s).", years, fmtDuration(years * SECONDS_PER_YEAR))
	else
		lines[#lines + 1] = "You are fully grown."
	end

	local speed = heightSpeed(num(target.CurrentHeightCm, 0))
	if speed then
		lines[#lines + 1] = string.format("Height speed %.3fx.", speed)
	end

	refs.countdown:SetDesc(table.concat(lines, "\n"))
end

local function renderFutureHints(target)
	local known = { PowerSlot1 = true, PowerSlot2 = true, DormantPower = true }
	local hints = {}
	local keys = {}
	for key in pairs(target) do
		keys[#keys + 1] = tostring(key)
	end
	table.sort(keys)

	for _, key in ipairs(keys) do
		local lower = key:lower()
		local interesting = lower:find("power", 1, true) or lower:find("next", 1, true) or lower:find("pending", 1, true)
		if interesting and not known[key] then
			local value = target[key]
			local kind = typeof(value)
			if kind == "string" and value ~= "" then
				hints[#hints + 1] = string.format("%s = %s", key, value)
			elseif kind == "number" or kind == "boolean" then
				hints[#hints + 1] = string.format("%s = %s", key, tostring(value))
			elseif kind == "table" then
				hints[#hints + 1] = string.format("%s = %s", key, dump(value))
			end
		end
	end

	if #hints == 0 then
		refs.futureHints:SetDesc("The server does not send your next power early — it is rolled at awakening. The Powers tab lists the exact odds it will use, and the Genes tab shows anything that could change them.")
	else
		refs.futureHints:SetDesc(table.concat(hints, "\n"))
	end
end

local function renderMilestones(target)
	local endAge = growthEndAge(target)
	local lines = {}
	for _, milestone in ipairs({ 1, 5, 10, 12, 15, 17, 18, 21 }) do
		if milestone <= endAge then
			lines[#lines + 1] = string.format("%2dy   %s   %s", milestone, fmtHeight(heightAt(milestone, target)), stageFor(milestone))
		end
	end
	refs.milestones:SetDesc(table.concat(lines, "\n"))
end

local function renderWhatIf(target)
	local adult = num(target.AdultHeightCm, 0)
	if adult <= 0 then
		refs.whatIf:SetDesc("No adult height yet.")
		return
	end
	local lines = { string.format("YOUR ADULT HEIGHT   %s", fmtHeight(adult)) }

	local gigantism = HEIGHT_TRAITS.Gigantism
	if gigantism then
		local cap = num(gigantism.MaxCm, 304.8)
		local low = math.min(adult * num(gigantism.MinBoost, 1.12), cap)
		local high = math.min(adult * num(gigantism.MaxBoost, 1.3334), cap)
		lines[#lines + 1] = string.format("WITH GIGANTISM      %s to %s", fmtHeight(low), fmtHeight(high))
	end

	local dwarfism = HEIGHT_TRAITS.Dwarfism
	if dwarfism then
		lines[#lines + 1] = string.format("DWARFISM FLOOR      %s", fmtHeight(num(dwarfism.MinCm, 137.16)))
	end

	local late = HEIGHT_TRAITS.LateBloomer
	if late then
		local boosted = adult * num(late.Boost, 1.04)
		lines[#lines + 1] = string.format("WITH LATE BLOOMER   %s, grown over %d years", fmtHeight(boosted), math.floor(ADULT_AGE + LATE_EXTRA + 0.5))
	end

	lines[#lines + 1] = ""
	lines[#lines + 1] = "These are the catalog's own multipliers applied to your adult height. They show what a reroll could give you, not what you have."
	refs.whatIf:SetDesc(table.concat(lines, "\n"))
end

renderScrub = function()
	if not profile then
		return
	end
	local currentAge = num(profile.Age, 0)
	local currentCm = num(profile.CurrentHeightCm, BABY_CM)
	local adultCm = num(profile.AdultHeightCm, currentCm)
	local endAge = growthEndAge(profile)
	local height = heightAt(selectedAge, profile)
	local progress = endAge > 0 and (selectedAge / endAge) or 0

	local lines = {
		string.format("AGE %.1f   (%s)", selectedAge, stageFor(selectedAge)),
		string.format("HEIGHT %s", fmtHeight(height)),
		string.format("THAT IS %d%% of the way to your adult height", math.floor(progress * 100 + 0.5)),
		string.format("VS NOW %+.0f cm   (you are at age %.1f)", height - currentCm, currentAge),
		string.format("VS ADULT %+.0f cm   (adult %s)", height - adultCm, fmtHeight(adultCm)),
	}

	if selectedAge >= UNLOCK_MIN and selectedAge <= UNLOCK_MAX then
		lines[#lines + 1] = "POWERS awaken somewhere in this age range."
	end
	if selectedAge >= TEEN_AGE and currentAge < TEEN_AGE then
		lines[#lines + 1] = string.format("TEEN POWERS start at age %d (%d%% strength).", TEEN_AGE, math.floor(TEEN_FACTOR * 100 + 0.5))
	end

	refs.scrubOut:SetDesc(table.concat(lines, "\n"))
	if chartElement and type(chartElement.SetCode) == "function" then
		pcall(function()
			chartElement:SetCode(buildChart(profile, selectedAge))
		end)
	end
end

local function slotBar(key, slot)
	if type(slot) ~= "table" or slot.Power == nil then
		setProgress(key, 0, 0, 8)
		return
	end
	local display = toDisplay(num(slot.GeneticStrength, 0))
	local info = tierInfo(display)
	setProgress(key, display, info.Minimum, info.Maximum)
end

local function powerCard(index, slot)
	local head = string.format("SLOT %d", index)
	if type(slot) ~= "table" or slot.Power == nil then
		return string.format("%s   empty — awakens between age %d and %d", head, UNLOCK_MIN, UNLOCK_MAX)
	end

	local definition = powerDefinition(slot.Power)
	local display = toDisplay(num(slot.GeneticStrength, 0))
	local info = tierInfo(display)
	local lines = {
		string.format("%s   %s   [%s]", head, powerName(slot.Power), tostring(definition and definition.Rarity or "Common")),
		string.format("         strength %.2fx   %s tier   %s", display, info.Name, mutationText(slot.Mutation)),
	}

	local extra = {}
	local heritage = num(slot.Heritage, 1)
	if heritage > 1 then
		local per = num(POWER_TRAITS.Bloodline and POWER_TRAITS.Bloodline.BonusPerGeneration, 0.04)
		local cap = num(POWER_TRAITS.Bloodline and POWER_TRAITS.Bloodline.MaxBonus, 0.6)
		local bonus = math.min(cap, (heritage - 1) * per)
		extra[#extra + 1] = string.format("bloodline gen %d (+%d%%)", heritage, math.floor(bonus * 100 + 0.5))
	end
	if slot.PureBlood == true then
		extra[#extra + 1] = "pure bloodline (+10%)"
	end
	if slot.Evolved == true then
		extra[#extra + 1] = "evolved (+50%)"
	end
	if slot.Synergy ~= nil then
		extra[#extra + 1] = "synergy: " .. tostring(slot.Synergy)
	end
	if slot.Unstable == true then
		extra[#extra + 1] = "unstable"
	end
	if slot.Weakened == true then
		extra[#extra + 1] = "weakened"
	end
	if slot.Drained == true then
		extra[#extra + 1] = "drained"
	end
	if #extra > 0 then
		lines[#lines + 1] = "         " .. table.concat(extra, " • ")
	end
	if definition and definition.Description then
		lines[#lines + 1] = "         " .. tostring(definition.Description)
	end
	return table.concat(lines, "\n")
end

local function renderSlots(target)
	local cards = {}
	for index = 1, MAX_SLOTS do
		cards[#cards + 1] = powerCard(index, target["PowerSlot" .. index])
	end

	local unlocked = (type(target.PowerSlot1) == "table" and target.PowerSlot1.Power ~= nil)
		or (type(target.PowerSlot2) == "table" and target.PowerSlot2.Power ~= nil)
	local teen = attribute("TeenPowers") == true
	local age = num(target.Age, 0)

	if unlocked then
		cards[#cards + 1] = "Powers are ACTIVE."
	elseif teen then
		cards[#cards + 1] = string.format("Teen powers are active at %d%% strength until your real awakening.", math.floor(TEEN_FACTOR * 100 + 0.5))
	else
		cards[#cards + 1] = string.format("Not awakened yet — the server rolls your power between age %d and %d (in %.0f to %.0f years).", UNLOCK_MIN, UNLOCK_MAX, math.max(UNLOCK_MIN - age, 0), math.max(UNLOCK_MAX - age, 0))
	end

	if target.DormantPower ~= nil and target.DormantPower ~= "" then
		cards[#cards + 1] = "DORMANT GENE: " .. powerName(target.DormantPower) .. " — it can awaken in your children."
	end

	refs.slots:SetDesc(table.concat(cards, "\n\n"))
	slotBar("slot1Bar", target.PowerSlot1)
	slotBar("slot2Bar", target.PowerSlot2)
end

local function renderOdds()
	local weights = Catalog.PowerCountWeights or {}
	local one = num(weights[1], 0)
	local two = num(weights[2], 0)
	local total = one + two
	if total <= 0 then
		total = 100
	end

	local lines = {
		"HOW MANY POWERS",
		string.format("  1 power    %s", pct(one / total)),
		string.format("  2 powers   %s", pct(two / total)),
		"",
		"SPECIAL ROLLS (in addition to the pool)",
	}

	if Catalog.ArachnidReleaseChance then
		lines[#lines + 1] = string.format("  Arachnid            %s", pct(Catalog.ArachnidReleaseChance))
	end
	if Catalog.RealityBending and Catalog.RealityBending.Chance then
		lines[#lines + 1] = string.format("  Reality Bending     %s  (always with Fly strength %s)", pct(Catalog.RealityBending.Chance), tostring(Catalog.RealityBending.CompanionStrength or 3))
	end
	if Catalog.SunManipulationNatural and Catalog.SunManipulationNatural.Chance then
		lines[#lines + 1] = string.format("  Sun Manipulation    %s", pct(Catalog.SunManipulationNatural.Chance))
	end
	if Catalog.FlyChance then
		lines[#lines + 1] = string.format("  Fly                 %s  (also a normal pool power)", pct(Catalog.FlyChance))
	end

	refs.odds:SetDesc(table.concat(lines, "\n"))
end

local function poolMatches(entry)
	if poolRarity ~= "All" and entry.rarity ~= poolRarity then
		return false
	end
	if poolQuery ~= "" and not entry.search:find(poolQuery:lower(), 1, true) then
		return false
	end
	return true
end

renderPoolList = function()
	local lines = {}
	local shown = 0
	for _, entry in ipairs(poolEntries) do
		if poolMatches(entry) then
			lines[#lines + 1] = entry.line
			shown = shown + 1
		end
	end
	if shown == 0 then
		refs.pool:SetDesc("Nothing matches that filter.")
		return
	end
	lines[#lines + 1] = ""
	lines[#lines + 1] = string.format("%d of %d powers shown", shown, #poolEntries)
	refs.pool:SetDesc(table.concat(lines, "\n"))
end

local function renderModifiers()
	local prodigy = POWER_TRAITS.Prodigy or {}
	local synergy = POWER_TRAITS.Synergy or {}
	local throwback = POWER_TRAITS.Throwback or {}
	local dormant = POWER_TRAITS.Dormant or {}
	local bloodline = POWER_TRAITS.Bloodline or {}
	local pure = POWER_TRAITS.PureBloodline or {}
	local mutation = Catalog.StrengthMutation or {}
	local inherit = Catalog.ParentPowerOdds or {}

	refs.powerMods:SetDesc(joinLines({
		string.format("PRODIGY       %s — powers %d years early, +%d%% strength", pct(prodigy.Chance), num(prodigy.YearsEarly, 3), math.floor(num(prodigy.Bonus, 0.2) * 100 + 0.5)),
		string.format("SYNERGY       %s — +%d%% when two listed powers pair", pct(synergy.Chance), math.floor(num(synergy.Bonus, 0.15) * 100 + 0.5)),
		string.format("THROWBACK     %s — a grandparent's power skips a generation", pct(throwback.Chance)),
		string.format("DORMANT       %s carried, %s awaken in a child", pct(dormant.CarryChance), pct(dormant.AwakenChance)),
		string.format("BLOODLINE     +%d%% strength per generation, max +%d%%", math.floor(num(bloodline.BonusPerGeneration, 0.04) * 100 + 0.5), math.floor(num(bloodline.MaxBonus, 0.6) * 100 + 0.5)),
		string.format("PURE BLOOD    %d clean generations → +%d%%", num(pure.Generations, 5), math.floor(num(pure.Bonus, 0.1) * 100 + 0.5)),
		string.format("STR MUTATION  %s → %sx to %sx strength", pct(mutation.Chance), tostring(mutation.Minimum or "?"), tostring(mutation.Maximum or "?")),
		string.format("INHERIT       %s inherit a parent power, %s get an extra power", pct(inherit.InheritChance), pct(inherit.ExtraPowerChance)),
	}))
end

local function renderSynergy()
	local pairsList = {}
	for _, pair in ipairs(POWER_TRAITS.Synergy and POWER_TRAITS.Synergy.Pairs or {}) do
		pairsList[#pairsList + 1] = string.format("%s + %s → %s", tostring(pair[1]), tostring(pair[2]), tostring(pair[3]))
	end
	refs.synergy:SetDesc(#pairsList > 0 and table.concat(pairsList, "\n") or "The catalog lists no synergy pairs.")
end

local function renderRoutes()
	refs.routes:SetDesc(table.concat({
		"1. WAIT FOR AWAKENING",
		string.format("   Powers unlock on their own between age %d and %d. Age up by playing; teen powers at %d give %d%% strength early.", UNLOCK_MIN, UNLOCK_MAX, TEEN_AGE, math.floor(TEEN_FACTOR * 100 + 0.5)),
		"",
		"2. REROLL YOUR GENES",
		string.format("   Gene Rerolls reroll powers, body strength and height. The shop sells %s rerolls for 75 R$ and %s for 99 R$. This is the only way to reroll your own genetics, and it can lose a good roll.", "5", "15"),
		"",
		"3. INHERIT FROM YOUR PARENTS",
		string.format("   %s chance to inherit a parent's power, %s chance of an extra power. Bloodline adds +4%% strength per generation (max +60%%).", pct(Catalog.ParentPowerOdds and Catalog.ParentPowerOdds.InheritChance), pct(Catalog.ParentPowerOdds and Catalog.ParentPowerOdds.ExtraPowerChance)),
		"",
		"4. PRODIGY",
		string.format("   %s chance. Powers arrive %d years early with +%d%% strength.", pct(POWER_TRAITS.Prodigy and POWER_TRAITS.Prodigy.Chance), num(POWER_TRAITS.Prodigy and POWER_TRAITS.Prodigy.YearsEarly, 3), math.floor(num(POWER_TRAITS.Prodigy and POWER_TRAITS.Prodigy.Bonus, 0.2) * 100 + 0.5)),
		"",
		"5. DORMANT GENES",
		string.format("   %s of children carry a dormant power, and %s of those awaken it.", pct(POWER_TRAITS.Dormant and POWER_TRAITS.Dormant.CarryChance), pct(POWER_TRAITS.Dormant and POWER_TRAITS.Dormant.AwakenChance)),
		"",
		"6. THROWBACK",
		string.format("   %s chance a grandparent's power skips a generation and lands on you.", pct(POWER_TRAITS.Throwback and POWER_TRAITS.Throwback.Chance)),
		"",
		"7. SYNERGY",
		string.format("   %s of second powers pair with the first for +%d%% strength and a named combo.", pct(POWER_TRAITS.Synergy and POWER_TRAITS.Synergy.Chance), math.floor(num(POWER_TRAITS.Synergy and POWER_TRAITS.Synergy.Bonus, 0.15) * 100 + 0.5)),
		"",
		"8. SPECIAL NATURAL ROLLS",
		string.format("   Arachnid %s, Reality Bending %s, Sun Manipulation %s. These roll on top of the normal pool.", pct(Catalog.ArachnidReleaseChance), pct(Catalog.RealityBending and Catalog.RealityBending.Chance), pct(Catalog.SunManipulationNatural and Catalog.SunManipulationNatural.Chance)),
		"",
		"9. EVOLVE THROUGH INSTABILITY",
		string.format("   At %d instability your children get a %s chance to EVOLVE (+50%% strength, passed on) and a %s chance to break down (-30%%).", num(STABILITY.Threshold, 50), pct(STABILITY.EvolveChance), pct(STABILITY.BreakdownChance)),
		"",
		"10. BUY THE POWER OUTRIGHT",
		"   Arachnid 299 R$, Sun Manipulation 399 R$, Reality Bending 399 R$, Symbiote 150 R$. These are single-life grants, so they last until you die.",
		"",
		"11. SKIP THE WAIT",
		"   Skip to Adulthood 49 R$ (age 25), Plus 10 Age 39 R$, Warlord Bundle 169 R$. All three drop you past the awakening window.",
		"",
		"12. GROW FASTER",
		"   Fast Growth gamepass 350 R$ doubles your aging speed, so the awakening window arrives in half the time.",
		"",
		"13. INHERIT A DORMANT POWER",
		"   If your profile shows a dormant gene, it is already yours to pass on — see the Genes tab.",
	}, "\n"))
end

local function renderRerollStatus(target)
	local rerolls = num(attribute("GeneRerolls"), 0)
	local lines = {
		string.format("YOU HAVE %d REROLL(S)", rerolls),
	}
	if rerolls > 0 then
		lines[#lines + 1] = "Press the button below to spend one. A confirmation dialog appears first."
	else
		lines[#lines + 1] = "The reroll button only appears in the shop when you own at least one."
	end
	if target then
		lines[#lines + 1] = ""
		lines[#lines + 1] = string.format("A reroll can change: adult height, powers, body strength, genome, traits.")
	end
	refs.rerollStatus:SetDesc(table.concat(lines, "\n"))
end

local function renderShop()
	local lines = {}
	for _, item in ipairs(ShopCatalog.SingleLife or {}) do
		local effect = effectText(item)
		lines[#lines + 1] = string.format("%s — %s R$", item.Name or item.Id, fmtNumber(item.Price))
		if effect ~= "" then
			lines[#lines + 1] = "   " .. effect
		end
	end
	for _, item in ipairs(ShopCatalog.Gamepasses or {}) do
		local effect = effectText(item)
		lines[#lines + 1] = string.format("%s — %s R$ (gamepass)", item.Name or item.Id, fmtNumber(item.Price))
		if effect ~= "" then
			lines[#lines + 1] = "   " .. effect
		end
	end
	refs.shop:SetDesc(#lines > 0 and table.concat(lines, "\n") or "The shop catalog could not be read.")
end

local function renderGenome(target)
	local lines = {}
	for _, gene in ipairs(Catalog.Genome or {}) do
		local copies = num(target.Genome and target.Genome[gene.Key], 0)
		local needed = gene.Recessive and 2 or 1
		local status
		if copies >= needed then
			status = "ACTIVE — " .. tostring(gene.Text)
		elseif copies > 0 then
			status = string.format("carrier (%d/%d, hidden)", copies, needed)
		else
			status = "absent"
		end
		lines[#lines + 1] = string.format("%s   %d/%d   %s", tostring(gene.Name), copies, needed, status)
	end
	refs.genome:SetDesc(#lines > 0 and table.concat(lines, "\n") or "The catalog lists no genome entries.")

	local instability = num(target.Instability, 0)
	setProgress("instabilityBar", instability, 0, math.max(num(STABILITY.Threshold, 50), instability))
end

local function markLines(list)
	local out = {}
	for key in pairs(list or {}) do
		local mark = Catalog.Epigenetics and Catalog.Epigenetics.Marks and Catalog.Epigenetics.Marks[key]
		if mark then
			out[#out + 1] = string.format("%s — %s", tostring(mark.Name), tostring(mark.Text))
		end
	end
	table.sort(out)
	return out
end

local function renderMarks(target)
	local lines = markLines(target.Marks)
	refs.marks:SetDesc(#lines > 0 and table.concat(lines, "\n") or "No epigenetic marks.")

	local inherited = markLines(target.LifeEvents)
	if #inherited > 0 then
		refs.inherit:SetDesc("Your children are born with:\n" .. table.concat(inherited, "\n"))
	else
		refs.inherit:SetDesc("No life-event marks to pass on.")
	end
end

local function renderHeightGenes(target)
	refs.heightGenes:SetDesc(joinLines({
		string.format("Adult height      %s", fmtHeight(target.AdultHeightCm)),
		string.format("Height now        %s", fmtHeight(target.CurrentHeightCm)),
		string.format("Height trend      %s", tostring(target.HeightTrend or "none")),
		string.format("Gigantism         %s", target.Gigantism and "YES (+20% HP)" or "no"),
		string.format("Dwarfism          %s", target.Dwarfism and "YES" or "no"),
		string.format("Late bloomer      %s", target.LateBloomer and string.format("YES (+%d growth years)", LATE_EXTRA) or "no"),
		string.format("Albino            %s", target.Albino and "YES" or (target.AlbinoCarrier and "carrier" or "no")),
		string.format("Prodigy           %s", target.Prodigy and "YES" or "no"),
	}))
end

local KNOWN_FIELDS = {
	Age = true,
	GrowthProgress = true,
	CurrentHeightCm = true,
	AdultHeightCm = true,
	GrowthStage = true,
	PlayerName = true,
	Sex = true,
	Civilization = true,
	IsLeader = true,
	PowerSlot1 = true,
	PowerSlot2 = true,
	DormantPower = true,
	Genome = true,
	Marks = true,
	LifeEvents = true,
	Instability = true,
	Gigantism = true,
	Dwarfism = true,
	LateBloomer = true,
	Albino = true,
	AlbinoCarrier = true,
	HeightTrend = true,
	Prodigy = true,
	Unstable = true,
	Weakened = true,
	Drained = true,
}

local function renderExtras(target)
	local lines = {}
	local keys = {}
	for key in pairs(target) do
		if not KNOWN_FIELDS[tostring(key)] then
			keys[#keys + 1] = tostring(key)
		end
	end
	table.sort(keys)
	for _, key in ipairs(keys) do
		lines[#lines + 1] = string.format("%s = %s", key, dump(target[key]))
	end
	refs.extraGenes:SetDesc(#lines > 0 and table.concat(lines, "\n") or "Nothing beyond the fields above.")
end

renderRaw = function(target)
	local keys = {}
	for key in pairs(target) do
		keys[#keys + 1] = tostring(key)
	end
	table.sort(keys)

	local lines = {}
	for _, key in ipairs(keys) do
		local line = string.format("%s = %s", key, dump(target[key]))
		if rawQuery == "" or line:lower():find(rawQuery:lower(), 1, true) then
			lines[#lines + 1] = line
		end
	end
	refs.raw:SetDesc(#lines > 0 and table.concat(lines, "\n") or "No fields match that filter.")
end

local function renderStatus(target)
	refs.status:SetDesc(joinLines({
		string.format("Player %s  •  %s  •  %s", tostring(target.PlayerName or LocalPlayer.Name), tostring(target.Sex or "?"), tostring(target.Civilization or "no civilization")),
		string.format("Rerolls %d  •  Job %s  •  Credits %s", num(attribute("GeneRerolls"), 0), tostring(attribute("Job") or "—"), fmtNumber(attribute("Credits"))),
		string.format("Updated %s", os.date("%H:%M:%S")),
	}))
end

local function renderAll()
	if not profile then
		return
	end
	local renderers = {
		renderOverview,
		renderCountdown,
		renderFutureHints,
		renderMilestones,
		renderWhatIf,
		renderScrub,
		renderSlots,
		renderOdds,
		renderModifiers,
		renderSynergy,
		renderRoutes,
		renderRerollStatus,
		renderShop,
		renderGenome,
		renderMarks,
		renderHeightGenes,
		renderExtras,
		renderRaw,
		renderStatus,
		renderPoolList,
	}
	for _, renderer in ipairs(renderers) do
		pcall(renderer, profile)
	end
end

-- state ---------------------------------------------------------------------

local busy = false
local firstLoad = true
local hadPowers = false
local lastGenetics = nil

local function geneticFingerprint(target)
	return table.concat({
		tostring(target.AdultHeightCm),
		tostring(type(target.PowerSlot1) == "table" and target.PowerSlot1.Power or ""),
		tostring(type(target.PowerSlot2) == "table" and target.PowerSlot2.Power or ""),
		tostring(target.Instability),
		tostring(target.DormantPower),
	}, "|")
end

local function hasPowers(target)
	return (type(target.PowerSlot1) == "table" and target.PowerSlot1.Power ~= nil)
		or (type(target.PowerSlot2) == "table" and target.PowerSlot2.Power ~= nil)
end

local function syncSlider(target, isFirst)
	local endAge = growthEndAge(target)
	local age = math.clamp(num(target.Age, 0), 0, endAge)
	if isFirst then
		selectedAge = age
	end
	pcall(function()
		scrubSlider:SetMax(endAge)
		scrubSlider:Set(selectedAge)
	end)
end

local function announceSpawn(target)
	local age = num(target.Age, 0)
	local lines = {
		string.format("%s, age %.1f (%s)", tostring(target.PlayerName or LocalPlayer.Name), age, tostring(target.GrowthStage or stageFor(age))),
		string.format("Now %s  →  adult %s", fmtHeight(target.CurrentHeightCm), fmtHeight(target.AdultHeightCm)),
	}
	local unlocked = hasPowers(target)
	if unlocked then
		local names = {}
		for index = 1, MAX_SLOTS do
			local slot = target["PowerSlot" .. index]
			if type(slot) == "table" and slot.Power ~= nil then
				names[#names + 1] = powerName(slot.Power)
			end
		end
		lines[#lines + 1] = "Powers: " .. table.concat(names, " + ")
	else
		lines[#lines + 1] = string.format("Powers awaken between age %d and %d", UNLOCK_MIN, UNLOCK_MAX)
	end
	notify("Genetic Forecast", table.concat(lines, "\n"))
end

refresh = function()
	if busy then
		return
	end
	if not GetGeneticProfile then
		setDesc("status", "The GetGeneticProfile remote is not in ReplicatedStorage yet. Rejoin the game.")
		return
	end

	busy = true
	task.delay(8, function()
		busy = false
	end)

	local ok, result = pcall(function()
		return GetGeneticProfile:InvokeServer()
	end)
	busy = false

	if not ok or type(result) ~= "table" then
		setDesc("status", "Could not read the profile. Respawning or rejoining usually fixes it.")
		return
	end

	local fingerprint = geneticFingerprint(result)
	local powersNow = hasPowers(result)

	if not firstLoad and fingerprint ~= lastGenetics then
		notify("Genes changed", string.format("Adult height is now %s.", fmtHeight(result.AdultHeightCm)))
	end
	if not firstLoad and powersNow and not hadPowers then
		notify("Powers awakened", "Your power slots just filled in. Open the Powers tab.")
	end

	profile = result
	lastGenetics = fingerprint
	hadPowers = powersNow

	syncSlider(result, firstLoad)
	firstLoad = false
	renderAll()
end

-- events --------------------------------------------------------------------

task.spawn(function()
	task.wait(1)
	refresh()
	if autoOpen then
		pcall(function()
			Window:Open()
		end)
	end
	local boundKey = keybindElement and keybindElement.Value or "F2"
	while true do
		task.wait(1)
		if profile then
			pcall(renderCountdown, profile)
		end
		if keybindElement and keybindElement.Value ~= boundKey then
			boundKey = keybindElement.Value
			if applyKeybind(boundKey) then
				notify("Toggle key", string.format("Press %s to open or close this window.", tostring(boundKey)))
			end
		end
		task.wait(9)
		refresh()
	end
end)

if GeneticProfileChanged then
	pcall(function()
		GeneticProfileChanged.OnClientEvent:Connect(function(pushed)
			if type(pushed) == "table" then
				profile = pushed
				renderAll()
			end
		end)
	end)
end

LocalPlayer.CharacterAdded:Connect(function()
	task.wait(2)
	refresh()
	if autoOpen then
		pcall(function()
			Window:Open()
		end)
	end
	if profile then
		announceSpawn(profile)
	end
end)

for _, name in ipairs({ "PowersUnlocked", "TeenPowers", "GeneRerolls" }) do
	LocalPlayer:GetAttributeChangedSignal(name):Connect(function()
		refresh()
	end)
end
end

local ok, err = xpcall(main, function(reason)
	return debug.traceback(tostring(reason), 2)
end)
if not ok then
	showFatal("runtime", err)
end
