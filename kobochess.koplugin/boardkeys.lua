--[[--
The board from a keyboard (the PinePhone's keyboard case; nothing on a Kobo,
which has no keys).

  arrows          move a cursor over the board (corner marks on a square).
                  On the PinePhone's keyboard the arrows are Fn with . ' [ ]:
                  here those four keys move the cursor without Fn too.
  Enter, Space    as a tap on the cursor's square: pick a piece up, put it down
  a-h, 1-8        a letter moves the cursor to that file, a digit to that rank
                  and taps: "e2" then "e4" plays e2-e4
  and, where the screen has the button (see KEYS): M Game, T Train, U Undo,
  I Hint, L Flip, R Refresh, O Options (Online, in an online game), W Draw,
  K Chat.  Esc closes, as before.

The cursor is shown from the first key on; a tap with a finger hides it again.
Menus and questions are KOReader's own: arrows and Enter work in them.

BoardKeys.install(widget) is called from the init of each screen that has a
board (`widget.board_view`, `widget:onTap`, `widget:refreshSquares`).

@module koplugin.kobochess.boardkeys
]]

local Device = require("device")
local Geom = require("ui/geometry")

local BoardKeys = {}

-- key -> id of the button in the screen's row (widget:rowSpecs())
local KEYS = { M = "game", T = "train", U = "undo", I = "hint", L = "flip", R = "refresh",
               O = { "options", "online" }, W = "draw", K = "chat" }

local FILES = { A = 0, B = 1, C = 2, D = 3, E = 4, F = 5, G = 6, H = 7 }
local STEP = { Up = { 0, -1 }, Down = { 0, 1 }, Left = { -1, 0 }, Right = { 1, 0 } }
-- the keys that carry the arrows on the PinePhone's keyboard, without Fn
STEP["."], STEP["["], STEP["'"], STEP["]"] = STEP.Up, STEP.Down, STEP.Left, STEP.Right

-- The cursor's square as column and row on the screen (0..7, from the top
-- left), whichever way round the board is; and back.
local function toScreen(view, sq)
    local file, rank = sq % 16, math.floor(sq / 16)
    if view.flipped then return 7 - file, rank end
    return file, 7 - rank
end

local function fromScreen(view, col, row)
    if view.flipped then return row * 16 + (7 - col) end
    return (7 - row) * 16 + col
end

local Methods = {}

function Methods:boardCursor()
    local view = self.board_view
    if not view.cursor then
        -- where the eye is: the piece picked up, the last move, or the e-pawn
        view.cursor = view.selected or view.last_to or fromScreen(view, view.flipped and 3 or 4, 6)
    end
    return view.cursor
end

function Methods:moveBoardCursor(sq)
    local view = self.board_view
    local old = view.cursor
    view.cursor = sq
    local changed = { sq }
    if old then changed[2] = old end
    self:refreshSquares(changed, "ui")
end

function Methods:tapBoardCursor()
    local view = self.board_view
    local rect = view:squareRect(self:boardCursor())
    if not rect then return end
    self:onTap(nil, { pos = Geom:new{ x = rect.x + math.floor(rect.w / 2), y = rect.y + math.floor(rect.h / 2) },
                      from_keys = true })
end

function Methods:onBoardKeyMove(_, key)
    local view = self.board_view
    if not view then return true end
    local step = STEP[key.key]
    if not view.cursor then                 -- the first key only shows it
        self:moveBoardCursor(self:boardCursor())
        return true
    end
    local col, row = toScreen(view, view.cursor)
    col = math.max(0, math.min(7, col + step[1]))
    row = math.max(0, math.min(7, row + step[2]))
    self:moveBoardCursor(fromScreen(view, col, row))
    return true
end

function Methods:onBoardKeyPress()
    if not self.board_view then return true end
    if not self.board_view.cursor then self:moveBoardCursor(self:boardCursor()) end
    self:tapBoardCursor()
    return true
end

function Methods:onBoardKeySquare(_, key)
    local view = self.board_view
    if not view then return true end
    local cursor = self:boardCursor()
    local file = FILES[key.key]
    if file then
        self:moveBoardCursor(math.floor(cursor / 16) * 16 + file)
    else
        self:moveBoardCursor((tonumber(key.key) - 1) * 16 + cursor % 16)
        self:tapBoardCursor()
    end
    return true
end

function Methods:onBoardKeyButton(_, key)
    if not self.rowSpecs then return true end
    local ids = KEYS[key.key]
    if type(ids) ~= "table" then ids = { ids } end
    for __, spec in ipairs(self:rowSpecs()) do
        for ___, id in ipairs(ids) do
            if spec.id == id and spec.callback then
                spec.callback()
                return true
            end
        end
    end
    return true
end

--- Give a screen with a board its keys.  Call after its key_events are set.
function BoardKeys.install(widget)
    if not Device:hasKeys() then return end
    for name, fn in pairs(Methods) do widget[name] = fn end
    local ev = widget.key_events or {}
    ev.BoardKeyMove = { { { "Up", "Down", "Left", "Right", ".", "[", "'", "]" } } }
    ev.BoardKeyPress = { { { "Press", " " } } }
    ev.BoardKeySquare = { { { "A", "B", "C", "D", "E", "F", "G", "H", "1", "2", "3", "4", "5", "6", "7", "8" } } }
    local buttons = {}
    for key in pairs(KEYS) do buttons[#buttons + 1] = key end
    ev.BoardKeyButton = { { buttons } }
    widget.key_events = ev
    -- a finger on the board: the cursor goes away
    local tap = widget.onTap
    widget.onTap = function(self, arg, ges)
        local view = self.board_view
        if view and view.cursor and not (ges and ges.from_keys) then
            local old = view.cursor
            view.cursor = nil
            self:refreshSquares({ old }, "ui")
        end
        return tap(self, arg, ges)
    end
end

return BoardKeys
