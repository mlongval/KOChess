--[[--
The menus (ButtonDialog) of the board screens must fit on the screen, so
their last button can be tapped. Same harness as phone_layout.lua:

    test/run-koreader.sh ../KoboChess/test/phone_menus.lua            # 1440x720: the PinePhone
    test/run-koreader.sh ../KoboChess/test/phone_menus.lua 1404x1872  # the Elipsa
    grep "chess-menu" $KOTERM_SHOTS/koreader.log
--]]--
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local logger = require("logger")

local fails, chess = 0, nil
local function log(...) logger.info("chess-menu:", ...) end

-- open one menu, measure the dialog on top, close it
local function measure(name, open)
    local before = #UIManager._window_stack
    open()
    local top = UIManager._window_stack[#UIManager._window_stack]
    if #UIManager._window_stack == before or not top then
        fails = fails + 1; log("FAIL", name, "no dialog"); return
    end
    local w = top.widget
    w:paintTo(Screen.bb, 0, 0)
    local d = w.movable and w.movable.dimen or w.dimen
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local ok = d and d.y >= 0 and d.y + d.h <= sh and d.x >= 0 and d.x + d.w <= sw
    -- every button inside the screen
    local nb, out = 0, 0
    if w.buttontable then
        for _, row in ipairs(w.buttontable.buttons_layout or {}) do
            for _, b in ipairs(row) do
                nb = nb + 1
                local bd = b.dimen
                if not bd or bd.y < 0 or bd.y + bd.h > sh then out = out + 1 end
            end
        end
    end
    if out > 0 then ok = false end
    if not ok then fails = fails + 1 end
    log(ok and "PASS" or "FAIL", name, "dialog",
        d and ("x=%d y=%d w=%d h=%d"):format(d.x, d.y, d.w, d.h) or "?",
        "screen", sw, sh, "buttons", nb, "off-screen", out)
    UIManager:close(w)
end

return {
    { wait = 2, lua = function()
        local ui = require("apps/reader/readerui").instance or require("apps/filemanager/filemanager").instance
        ui.kobochess:openChess()
        chess = ui.kobochess.chess_widget
        chess.explain = function(_, _, fn) return fn() end
    end },
    { wait = 1, lua = function()
        measure("Game", function() chess:onGameMenu() end)
        measure("Train", function() chess:onTrainMenu() end)
        measure("Options", function() chess:onOptionsMenu() end)
        measure("New game", function() chess:onNewGame() end)
    end },
    { wait = 0.5, lua = function()
        -- every first-use explanation: the box, OK included, inside the screen
        local HelpDialog = require("chesshelpdialog")
        local keys = {}
        for k in pairs(require("chesshelptext")) do keys[#keys + 1] = k end
        table.sort(keys)
        local sh, worst, wk = Screen:getHeight(), 0, nil
        for _, k in ipairs(keys) do
            local h = require("chesshelptext")[k]
            local d = HelpDialog:new{ title = h.title, text = h.text }
            local fh = d.frame:getSize().h
            if fh > worst then worst, wk = fh, k end
            if fh > sh then fails = fails + 1; log("FAIL", "help", k, "h", fh, "screen", sh) end
            d:free()
        end
        log("help boxes", #keys, "tallest", wk, worst, "screen", sh)
    end },
    { wait = 0.5, lua = function()
        chess:onClose()
        log("failures", fails)
    end },
}
