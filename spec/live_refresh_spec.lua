-- Tests for live-ink refresh batching, colored pen fast refresh + delayed UI
-- settle, post-refresh pacing across lifts, and cancelling the hold timer.

package.path = "pencil.koplugin/?.lua;" .. package.path

local function permissive()
    local stub = {}
    return setmetatable(stub, {
        __index = function() return permissive() end,
        __call = function() return permissive() end,
    })
end

local fake_now_ms = 0
local color_screen = true
local refreshes = {}
local scheduled = {}
local next_ticks = {}
local set_dirty_calls = {}

local function loadPencil()
    local stubbed = {
        "ffi/blitbuffer", "ui/widget/container/centercontainer", "datastorage",
        "dispatcher", "docsettings", "ui/widget/container/framecontainer",
        "ui/gesturerange", "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
        "ui/widget/verticalgroup", "ui/widget/verticalspan", "ui/size",
        "ui/widget/infomessage", "ui/widget/container/widgetcontainer",
        "libs/libkoreader-lfs", "ffi/util",
    }
    for _, name in ipairs(stubbed) do
        package.loaded[name] = permissive()
    end
    package.loaded["ui/geometry"] = {
        new = function(_, t) return t end,
    }
    package.loaded["ui/time"] = {
        now = function() return fake_now_ms end,
        to_ms = function(v) return v end,
    }
    package.loaded["ui/uimanager"] = {
        nextTick = function(_, fn)
            table.insert(next_ticks, fn)
        end,
        scheduleIn = function(_, delay, fn)
            table.insert(scheduled, { delay = delay, fn = fn })
        end,
        unschedule = function(_, fn)
            for i = #next_ticks, 1, -1 do
                if next_ticks[i] == fn then table.remove(next_ticks, i) end
            end
            for i = #scheduled, 1, -1 do
                if scheduled[i].fn == fn then table.remove(scheduled, i) end
            end
        end,
        setDirty = function(_, widget, mode, region)
            table.insert(set_dirty_calls, { widget = widget, mode = mode, region = region })
        end,
    }
    package.loaded["ui/widget/container/inputcontainer"] = {
        extend = function(_, class) return class end,
    }
    package.loaded["logger"] = {
        dbg = function() end, info = function() end,
        warn = function() end, err = function() end,
    }
    package.loaded["gettext"] = setmetatable({}, { __call = function(_, s) return s end })
    package.loaded["device"] = {
        isTouchDevice = function() return true end,
        hasColorScreen = function() return color_screen end,
        screen = {
            getRotationMode = function() return 0 end,
            getWidth = function() return 1264 end,
            getHeight = function() return 1680 end,
            night_mode = false,
            bb = {
                paintRectRGB32 = function() end,
                multiplyRectRGB = function() end,
            },
            refreshFast = function(_, x, y, w, h)
                table.insert(refreshes, { mode = "fast", x = x, y = y, w = w, h = h })
            end,
            refreshUI = function(_, x, y, w, h)
                -- Simulate a slow 20ms blocking refreshUI on e-ink
                fake_now_ms = fake_now_ms + 20
                table.insert(refreshes, { mode = "ui", x = x, y = y, w = w, h = h })
            end,
        },
    }
    package.loaded["main"] = nil
    return dofile("pencil.koplugin/main.lua")
end

local Pencil = loadPencil()

local function makePencil(color_name, tool)
    local p = setmetatable({
        current_tool = tool or "pen",
        strokes = {},
        page_strokes = {},
        annotation_groups = {},
        undo_stack = {},
        view = { name = "view" },
        tool_settings = {
            pen = { width = 3, color = 1, color_name = color_name or "Black", alpha = 255 },
            highlighter = { width = 20, color = 2, alpha = 128 },
            eraser = { width = 20 },
        },
    }, { __index = Pencil })
    function p:isEnabled() return true end
    function p:isOverlayActive() return false end
    function p:transformCoordinates(x, y) return x, y end
    function p:getCurrentPage() return 1 end
    function p:assignStrokeToGroup() end
    function p:scheduleDeferredWork() end
    return p
end

describe("live ink refresh pacing and colored strokes", function()
    before_each(function()
        fake_now_ms = 100
        color_screen = true
        refreshes = {}
        scheduled = {}
        next_ticks = {}
        set_dirty_calls = {}
    end)

    it("uses fast refresh live for saturated colors on color screens and settles with ui", function()
        local p = makePencil("Red", "pen")
        p:startRawStroke()
        p:addRawPoint(100, 100)
        p:addRawPoint(120, 105)
        -- Both samples in the same batch coalesce into a single nextTick flush
        assert.equals(0, #refreshes)
        assert.equals(1, #next_ticks)
        table.remove(next_ticks, 1)()
        assert.equals(1, #refreshes)
        assert.equals("fast", refreshes[1].mode)

        p:endRawStroke()
        assert.equals(1, #scheduled)
        -- Delayed settle fires with "ui" mode for the colored stroke
        scheduled[1].fn()
        assert.equals(1, #set_dirty_calls)
        assert.equals("ui", set_dirty_calls[1].mode)
    end)

    it("keeps ui refresh on monochrome screens and for light swatches", function()
        color_screen = false
        local p_bw = makePencil("Red", "pen")
        p_bw:startRawStroke()
        p_bw:addRawPoint(100, 100)
        table.remove(next_ticks, 1)()
        assert.equals("ui", refreshes[1].mode)

        color_screen = true
        for _, swatch in ipairs({ "Yellow", "Olive", "Cyan", "Gray" }) do
            refreshes = {}
            fake_now_ms = fake_now_ms + 100
            local p_light = makePencil(swatch, "pen")
            p_light:startRawStroke()
            p_light:addRawPoint(100, 100)
            table.remove(next_ticks, 1)()
            assert.equals("ui", refreshes[1].mode)
        end
    end)

    it("keeps fast delayed refresh for black pen strokes and flushes dots after lift", function()
        local p = makePencil("Black", "pen")
        p:startRawStroke()
        p:addRawPoint(100, 100)
        p:endRawStroke()
        -- Dot stays queued for nextTick and still flushes after current_stroke is cleared
        assert.equals(0, #refreshes)
        assert.equals(1, #next_ticks)
        table.remove(next_ticks, 1)()
        assert.equals(1, #refreshes)
        assert.equals("fast", refreshes[1].mode)

        scheduled[1].fn()
        assert.equals(1, #set_dirty_calls)
        assert.equals("fast", set_dirty_calls[1].mode)
    end)

    it("paces Gray UI refreshes across move, lift, and a following dot in the same batch", function()
        local p = makePencil("Gray", "pen")
        p:startRawStroke()
        p:addRawPoint(100, 100)
        -- First flush runs slow 20ms refreshUI; fake_now_ms advances 100 -> 120
        table.remove(next_ticks, 1)()
        assert.equals(1, #refreshes)
        assert.equals("ui", refreshes[1].mode)
        assert.equals(120, p.last_refresh_time)

        -- Move, lift, and start+lift a dot 2ms later in the same batch:
        -- must NOT trigger a synchronous refreshUI or a back-to-back nextTick
        fake_now_ms = 122
        p:addRawPoint(110, 100)
        p:endRawStroke()
        p:startRawStroke()
        p:addRawPoint(140, 100)
        p:endRawStroke()
        assert.equals(1, #refreshes)
        assert.equals(0, #next_ticks)

        -- Pending scheduled flush covers both the tail of stroke 1 and the dot
        local flush_entry
        for _, s in ipairs(scheduled) do
            if s.delay < 0.1 then flush_entry = s end
        end
        assert.is_not_nil(flush_entry)
        assert.is_near(0.014, flush_entry.delay, 0.001)
        flush_entry.fn()
        assert.equals(2, #refreshes)
        assert.equals("ui", refreshes[2].mode)
        assert.is_true(refreshes[2].w >= 40)
    end)

    it("cancels the hold timer immediately when the pen moves past tolerance", function()
        local p = makePencil("Black", "pen")
        p.experimental_color_picker = true
        p:handleStylusSlot(nil, { id = 1, x = 100, y = 100, tool = 1 })
        assert.is_not_nil(p.color_picker_check_pending)
        assert.equals(1, #scheduled)

        -- Move > 15px: timer must be unscheduled immediately
        p:handleStylusSlot(nil, { id = 1, x = 130, y = 100, tool = 1 })
        assert.is_nil(p.color_picker_check_pending)
        assert.equals(0, #scheduled)
    end)
end)
