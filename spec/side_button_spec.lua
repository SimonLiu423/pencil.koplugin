--[[--
Integration tests for the stylus side button, run against the real main.lua.
KOReader modules are replaced with permissive stubs so the plugin can be
loaded outside the reader; only UIManager:show is recorded.
Run with: busted spec/side_button_spec.lua
--]]--

package.path = package.path .. ";pencil.koplugin/?.lua"

-- A stub that accepts any field access or call and returns another stub.
local function make_stub()
    local stub = {}
    return setmetatable(stub, {
        __index = function() return make_stub() end,
        __call = function() return make_stub() end,
    })
end

local shown = {}

-- Tool confirmations are KOReader notifications, loaded when first shown.
package.loaded["ui/widget/notification"] = {
    SOURCE_DISPATCHER = 0x0020,
    SOURCE_ALWAYS_SHOW = 0x8000,
    notify = function(_, text) table.insert(shown, { text = text }) end,
}

local stubs = {
    ["ui/widget/container/inputcontainer"] = {
        extend = function(_, o) return setmetatable(o or {}, { __index = make_stub() }) end,
    },
    ["ui/uimanager"] = setmetatable({
        show = function(_, widget) table.insert(shown, widget) end,
    }, { __index = function() return function() end end }),
    ["ui/widget/infomessage"] = {
        new = function(_, o) return o end,
    },
    ["gettext"] = function(s) return s end,
    ["ffi/util"] = {
        template = function(s, ...)
            local args = { ... }
            return (s:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
        end,
    },
    ["logger"] = setmetatable({}, { __index = function() return function() end end }),
    ["ui/geometry"] = {
        new = function(_, o) return o end,
    },
    ["device"] = setmetatable({
        input = { gesture_detector = { PAN_THRESHOLD = 66 } },
    }, { __index = function() return make_stub() end }),
}

-- package.loaders in Lua 5.1 (CI), package.searchers in newer Lua.
local loaders = package.loaders or package.searchers

local function load_pencil()
    table.insert(loaders, 2, function(name)
        if name == "lib/geometry" then return nil end
        return function() return stubs[name] or make_stub() end
    end)
    local Pencil = dofile("pencil.koplugin/main.lua")
    table.remove(loaders, 2)
    return Pencil
end

local Pencil = load_pencil()

local TOOL_TYPE_PEN = 1
local TOOL_TYPE_HIGHLIGHTER = 3

local function new_pencil(opts)
    local p = setmetatable({
        current_tool = "pen",
        experimental_text_highlight = opts.text_highlight,
        swap_eraser_and_highlighter = false,
        input_debug_mode = false,
        eraser_button_active = false,
        highlighting = false,
        undo_stack = {},
    }, { __index = Pencil })
    p.isEnabled = function() return true end
    p.isOverlayActive = function() return false end
    p.saveSettings = function() end
    p.startTextHighlight = function(self) self.highlighting = true end
    p.extendTextHighlight = function() end
    p.finishTextHighlight = function(self) self.highlighting = false end
    return p
end

-- Side button held while the pen drags across text, then released.
local function side_button_highlight(p)
    p:onStylusButtonPress()
    p:handleStylusSlot(nil, { id = 1, x = 10, y = 10, tool = TOOL_TYPE_HIGHLIGHTER })
    p:handleStylusSlot(nil, { id = 1, x = 50, y = 10, tool = TOOL_TYPE_HIGHLIGHTER })
    p:handleStylusSlot(nil, { id = -1, tool = TOOL_TYPE_HIGHLIGHTER })
    p:onStylusButtonRelease()
end

describe("stylus side button (real main.lua)", function()
    before_each(function()
        for i = #shown, 1, -1 do shown[i] = nil end
    end)

    it("text highlight does not switch the tool to eraser", function()
        local p = new_pencil({ text_highlight = true })
        side_button_highlight(p)
        assert.are.equal("pen", p.current_tool)
    end)

    it("text highlight does not show a tool toast", function()
        local p = new_pencil({ text_highlight = true })
        side_button_highlight(p)
        assert.are.equal(0, #shown)
    end)

    it("releasing the button mid-drag does not toggle the tool", function()
        local p = new_pencil({ text_highlight = true })
        p:onStylusButtonPress()
        p:handleStylusSlot(nil, { id = 1, x = 10, y = 10, tool = TOOL_TYPE_HIGHLIGHTER })
        p:onStylusButtonRelease()
        p:handleStylusSlot(nil, { id = 1, x = 50, y = 10, tool = TOOL_TYPE_PEN })
        p:handleStylusSlot(nil, { id = -1, tool = TOOL_TYPE_PEN })
        assert.are.equal("pen", p.current_tool)
        assert.is_false(p.highlighting)
    end)

    it("a button press that arrives after the pen's first sample does not toggle the tool", function()
        local p = new_pencil({ text_highlight = true })
        p:handleStylusSlot(nil, { id = 1, x = 10, y = 10, tool = TOOL_TYPE_HIGHLIGHTER })
        p:onStylusButtonPress()
        p:onStylusButtonRelease()
        assert.are.equal("pen", p.current_tool)
    end)

    it("quick press without drawing still toggles pen and eraser", function()
        local p = new_pencil({ text_highlight = true })
        p:onStylusButtonPress()
        p:onStylusButtonRelease()
        assert.are.equal("eraser", p.current_tool)
        assert.are.equal(1, #shown)
        p:onStylusButtonPress()
        p:onStylusButtonRelease()
        assert.are.equal("pen", p.current_tool)
    end)
end)

-- A pen on a reader whose ReaderHighlight records the gestures it gets.
local function new_selecting_pencil(opts)
    local calls = {}
    local p = new_pencil({ text_highlight = true })
    p.startTextHighlight, p.extendTextHighlight, p.finishTextHighlight = nil, nil, nil
    p.transformCoordinates = function(_, x, y) return x, y end
    p.menu_open = false
    p.isOverlayActive = function(self) return self.menu_open end
    p.ui = { highlight = {
        onHold = function(self, _, ges)
            table.insert(calls, { "hold", ges.pos.x, ges.pos.y })
            self.hold_pos = not opts.nothing_there and ges.pos or nil
        end,
        onHoldPan = function(_, _, ges) table.insert(calls, { "pan", ges.pos.x, ges.pos.y }) end,
        onHoldRelease = function()
            table.insert(calls, { "release" })
            p.menu_open = true
        end,
    } }
    return p, calls
end

local function touch(p, x, y, tool)
    return p:handleStylusSlot(nil, { id = 1, x = x, y = y, tool = tool or TOOL_TYPE_HIGHLIGHTER })
end
local function lift(p, tool)
    return p:handleStylusSlot(nil, { id = -1, tool = tool or TOOL_TYPE_HIGHLIGHTER })
end

describe("selecting text with the side button (real main.lua)", function()
    it("is a hold, drag and release to KOReader", function()
        local p, calls = new_selecting_pencil({})
        p:onStylusButtonPress()
        touch(p, 10, 20)
        touch(p, 300, 20)
        touch(p, 300, 20)  -- at rest: a repeated pan could restart the long-hold timer
        touch(p, 50, 20)   -- back to a word close to the first
        lift(p)
        assert.are.same({ { "hold", 10, 20 }, { "pan", 300, 20 }, { "pan", 50, 20 }, { "release" } }, calls)
    end)

    it("doesn't turn a word into a drag when the pen trembles", function()
        local p, calls = new_selecting_pencil({})
        touch(p, 10, 20)
        touch(p, 40, 50)
        lift(p)
        assert.are.same({ { "hold", 10, 20 }, { "release" } }, calls)
    end)

    it("ends when the lift comes in as the eraser's", function()
        local p, calls = new_selecting_pencil({})
        touch(p, 10, 20)
        lift(p, 2)
        assert.are.equal("release", calls[2][1])
        assert.is_false(p.eraser_button_active)
    end)

    it("keeps the contact, without ink, when there was nothing to select", function()
        local p, calls = new_selecting_pencil({ nothing_there = true })
        touch(p, 10, 20)
        assert.is_true(touch(p, 20, 20, TOOL_TYPE_PEN))  -- button released first
        assert.is_true(lift(p, TOOL_TYPE_PEN))
        assert.are.same({ { "hold", 10, 20 } }, calls)
        assert.is_nil(rawget(p, "current_stroke"))
    end)

    it("doesn't leave the button down when it's released under the menu", function()
        local p = new_selecting_pencil({})
        p:onStylusButtonPress()
        touch(p, 10, 20)
        lift(p)
        p:onStylusButtonRelease()
        assert.is_false(p.side_button_down)
        assert.are.equal("pen", p.current_tool)
    end)
end)
