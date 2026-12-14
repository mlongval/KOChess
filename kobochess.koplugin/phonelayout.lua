--[[--
The landscape layout for the PinePhone: the board at the left, as large as
the height allows, and everything else in a column at its right, with the
buttons at the bottom of that column in rows of three, sized for a finger.

Only the phone gets it. The Kobo keeps its portrait layout (and is turned
upright if it was landscape); the test below is what tells the two apart.

@module kobochess.phonelayout
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local Size = require("ui/size")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local Screen = Device.screen

local PhoneLayout = {}

local PER_ROW = 3

function PhoneLayout.phoneLandscape()
    return Device:isSDL() and Screen:getWidth() > Screen:getHeight()
end

--- The sizes everything else is worked out from.
-- The board is a square of the screen height, but never more than the left
-- half; the column at its right gets the rest.
function PhoneLayout.metrics(screen_w, screen_h)
    local board_size = math.min(screen_h, math.floor(screen_w / 2))
    board_size = math.max(64, math.floor(board_size / 8) * 8)
    local margin = Size.padding.large
    return {
        board_size = board_size,
        side_x = board_size,                    -- where the column starts
        side_w = screen_w - board_size,
        margin = margin,
        inner_w = screen_w - board_size - 2 * margin,
        gap = Size.padding.default,
    }
end

--- How tall a button may be: an equal share of `avail_h` for each row,
-- no more than a fifth of the screen (beyond that it is only white space).
function PhoneLayout.buttonHeight(count, avail_h, screen_h, gap)
    local rows = math.ceil(count / PER_ROW)
    local h = math.floor((avail_h - gap * (rows - 1)) / rows)
    h = math.min(h, math.floor(screen_h / 5))
    -- A Button is drawn a little taller than the height it is given (its
    -- frame); ask for that much less, so that the rows really fit.
    local probe = Button:new{ text = "X", width = 100, height = h }
    local extra = probe:getSize().h - h
    probe:free()
    return math.max(1, h - extra)
end

--- The buttons, three to a row. A last row that is not full shares the
-- whole width among the buttons it has. Each button is also put in
-- `buttons` under its spec's id, as the one-row layout does.
function PhoneLayout.buttonGrid(specs, width, height, gap, buttons, show_parent)
    local grid = VerticalGroup:new{ align = "center" }
    for first = 1, #specs, PER_ROW do
        local last = math.min(first + PER_ROW - 1, #specs)
        local count = last - first + 1
        local w = math.floor((width - gap * (count - 1)) / count)
        local row = HorizontalGroup:new{ align = "center" }
        for i = first, last do
            local spec = specs[i]
            -- no `radius`: see the note in chesswidget.lua's buildButtonRow
            local button = Button:new{
                text = spec.text,
                width = w,
                height = height,
                callback = spec.callback,
                hold_callback = spec.hold_callback,
                show_parent = show_parent,
            }
            buttons[spec.id] = button
            table.insert(row, button)
            if i < last then table.insert(row, HorizontalSpan:new{ width = gap }) end
        end
        if first > 1 then table.insert(grid, VerticalSpan:new{ width = gap }) end
        table.insert(grid, row)
    end
    return grid
end

local function heightOf(widgets)
    local h = 0
    for _, w in ipairs(widgets) do h = h + w:getSize().h end
    return h
end

--- The whole screen: `board_view` at the left, and at the right a column
-- with `top` (a list of widgets) at its top and `bottom` at its bottom.
function PhoneLayout.frame(screen_w, screen_h, m, board_view, top, bottom)
    local column = VerticalGroup:new{ align = "center" }
    for _, w in ipairs(top) do table.insert(column, w) end
    local slack = screen_h - heightOf(top) - heightOf(bottom)
    if slack > 0 then table.insert(column, VerticalSpan:new{ width = slack }) end
    for _, w in ipairs(bottom) do table.insert(column, w) end

    return FrameContainer:new{
        width = screen_w,
        height = screen_h,
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        HorizontalGroup:new{
            align = "top",
            CenterContainer:new{
                dimen = Geom:new{ w = m.side_x, h = screen_h },
                board_view,
            },
            column,
        },
    }
end

return PhoneLayout
