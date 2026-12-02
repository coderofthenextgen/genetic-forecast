--[[
	Genetic Forecast — loader for [Spider Power] SuperNations

	Run this one line in any executor:

		loadstring(game:HttpGet("https://raw.githubusercontent.com/coderofthenextgen/genetic-forecast/main/loader.lua"))()

	The loader checks that you are actually in the right game before it does
	anything, pulls the newest build, and starts it. Nothing is written to disk
	and nothing is sent anywhere.
]]

local REPO = "coderofthenextgen/genetic-forecast"
local BRANCH = "main"

local SCRIPT_PATH = "GeneticForecast.lua"
local WINDUI_PATH = "vendor/WindUI.lua"

local UNIVERSE_ID = 10658258369
local ROOT_PLACE_ID = 84083912576274
local GAME_NAME = "[Spider Power] SuperNations"
local NAME_MATCH = "SuperNations"

local function log(message)
	warn("[Genetic Forecast] " .. tostring(message))
end

local function rawUrl(path)
	return ("https://raw.githubusercontent.com/%s/%s/%s"):format(REPO, BRANCH, path)
end

local function cacheBusted(url)
	return url .. "?v=" .. tostring(os.time())
end

local function fetch(url)
	local ok, body = pcall(function()
		return game:HttpGet(url)
	end)
	if ok and type(body) == "string" and #body > 0 then
		return body
	end
	local httpError = ok and "empty response" or tostring(body)

	local okService, bodyService = pcall(function()
		return game:GetService("HttpService"):GetAsync(url)
	end)
	if okService and type(bodyService) == "string" and #bodyService > 0 then
		return bodyService
	end
	local serviceError = okService and "empty response" or tostring(bodyService)

	return nil, httpError .. " / " .. serviceError
end

local function nameMatches()
	local placeId = tonumber(game.PlaceId) or 0
	if placeId <= 0 then
		return false
	end
	local ok, info = pcall(function()
		return game:GetService("MarketplaceService"):GetProductInfo(placeId)
	end)
	if not ok or type(info) ~= "table" then
		return false
	end
	return tostring(info.Name or ""):find(NAME_MATCH, 1, true) ~= nil
end

local function isTargetGame()
	local placeId = tonumber(game.PlaceId) or 0
	local universeId = tonumber(game.GameId) or 0

	if placeId == ROOT_PLACE_ID or universeId == UNIVERSE_ID then
		return true
	end
	return nameMatches()
end

if not isTargetGame() then
	log(("this HUD only runs in %s. You are in place %s."):format(GAME_NAME, tostring(game.PlaceId)))
	return
end

local env = (getgenv and getgenv()) or _G
env.GeneticForecastLoader = {
	repo = REPO,
	branch = BRANCH,
	universeId = UNIVERSE_ID,
	rootPlaceId = ROOT_PLACE_ID,
	loadedAt = os.time(),
}

if type(env.GeneticForecastWindUI) ~= "string" then
	local windui = fetch(cacheBusted(rawUrl(WINDUI_PATH)))
	if windui then
		env.GeneticForecastWindUI = windui
	end
end

local source, fetchError = fetch(cacheBusted(rawUrl(SCRIPT_PATH)))
if not source then
	log("could not download the build (" .. tostring(fetchError) .. "). Check your connection or the executor's HTTP permission.")
	return
end

local chunk, compileError = loadstring(source)
if not chunk then
	log("the downloaded build does not compile: " .. tostring(compileError))
	return
end

local ok, runtimeError = pcall(chunk)
if not ok then
	log("the build failed while starting: " .. tostring(runtimeError))
end
