
-- Death Ball Loader
-- Game ID: 5166944221

local DEATH_BALL_ID = 5166944221

if game.GameId ~= DEATH_BALL_ID then
    warn("[Death Ball] Unsupported game. No script was loaded.")
    return
end

print("[Death Ball] Game ID matched. Loading remote script...")

local ran, runtimeError = pcall(function()
    loadstring(game:HttpGet("https://api.goha.dev/loader"))()
end)

if not ran then
    warn("[Death Ball] Remote loader failed:")
    warn(tostring(runtimeError))
end
