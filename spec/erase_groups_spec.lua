-- Tests for page-scoped group updates on erase, coalesced image capture saves,
-- and skipping XPointer lookups during paintTo when rotation matches.

package.path = "pencil.koplugin/?.lua;" .. package.path

local function permissive()
    local stub = {}
    return setmetatable(stub, {
        __index = function() return permissive() end,
        __call = function() return permissive() end,
    })
end

local scheduled = {}

local function loadPencil()
    local stubbed = {
        "ffi/blitbuffer", "ui/widget/container/centercontainer", "datastorage",
        "device", "dispatcher", "docsettings", "ui/widget/container/framecontainer", "ui/geometry",
        "ui/gesturerange", "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
        "ui/widget/verticalgroup", "ui/widget/verticalspan", "ui/size",
        "ui/widget/infomessage", "ui/widget/container/widgetcontainer",
        "libs/libkoreader-lfs", "ui/time", "ffi/util",
    }
    for _, name in ipairs(stubbed) do
        package.loaded[name] = permissive()
    end
    package.loaded["ui/uimanager"] = {
        scheduleIn = function(_, delay, fn)
            table.insert(scheduled, { delay = delay, fn = fn })
        end,
        unschedule = function(_, fn)
            for i = #scheduled, 1, -1 do
                if scheduled[i].fn == fn then
                    table.remove(scheduled, i)
                end
            end
        end,
        setDirty = function() end,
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
        screen = {
            getRotationMode = function() return 0 end,
            getWidth = function() return 1264 end,
            getHeight = function() return 1680 end,
            night_mode = false,
            bb = permissive(),
        },
    }
    package.loaded["main"] = nil
    return dofile("pencil.koplugin/main.lua")
end

local Pencil = loadPencil()

local function makePencil(current_page)
    local xpointer_calls = 0
    local pencil = setmetatable({
        ui = {
            rolling = true,
            document = {
                getXPointer = function() return "/p" .. current_page end,
                getPageFromXPointer = function(_, xp)
                    xpointer_calls = xpointer_calls + 1
                    return tonumber(xp:match("(%d+)$")) or current_page
                end,
            },
        },
        strokes = {},
        page_strokes = {},
        annotation_groups = {},
        pending_image_captures = {},
        tool_settings = {
            pen = { width = 3, color = 0, color_name = "Black", alpha = 255 },
            highlighter = { width = 20, color = 0, alpha = 128 },
            eraser = { width = 20 },
        },
        saves = 0,
        purges = 0,
        get_xpointer_calls = function() return xpointer_calls end,
    }, { __index = Pencil })
    function pencil:getCurrentPage() return current_page end
    function pencil:saveStrokes() self.saves = self.saves + 1 end
    function pencil:purgeOrphanImages() self.purges = self.purges + 1 end
    function pencil:renderStroke() end
    return pencil
end

describe("page-scoped erase group updates", function()
    before_each(function()
        scheduled = {}
    end)

    it("keeps other pages' groups, images and remaps their stroke_indices on erase", function()
        local p = makePencil(1)
        p.strokes = {
            { page = 1, tool = "pen", points = { { x = 100, y = 100 } }, datetime = 10 },
            { page = 2, tool = "pen", points = { { x = 200, y = 200 } }, datetime = 20 },
            { page = 1, tool = "pen", points = { { x = 500, y = 500 } }, datetime = 30 },
            { page = 2, tool = "pen", points = { { x = 210, y = 210 } }, datetime = 21 },
        }
        p:rebuildPageIndex()
        p.annotation_groups = {
            {
                id = "pencil_p1_a", page = 1, stroke_indices = { 1 },
                bbox = { x0 = 100, y0 = 100, x1 = 100, y1 = 100 },
                datetime = 10, datetime_last = 10, tool = "pen",
            },
            {
                id = "pencil_p2", page = 2, stroke_indices = { 2, 4 },
                bbox = { x0 = 200, y0 = 200, x1 = 210, y1 = 210 },
                datetime = 20, datetime_last = 21, tool = "pen",
                image_path = "pencil_p2.jpg", image_rotation = 0,
            },
            {
                id = "pencil_p1_b", page = 1, stroke_indices = { 3 },
                bbox = { x0 = 500, y0 = 500, x1 = 500, y1 = 500 },
                datetime = 30, datetime_last = 30, tool = "pen",
            },
        }

        local deleted = p:eraseAtPoint(100, 100, 1)
        assert.equals(1, #deleted)
        assert.equals(3, #p.strokes)

        -- Page 2's group must survive untouched with remapped stroke_indices {1, 3}
        local p2
        for _, g in ipairs(p.annotation_groups) do
            if g.page == 2 then p2 = g end
        end
        assert.is_not_nil(p2)
        assert.equals("pencil_p2", p2.id)
        assert.equals("pencil_p2.jpg", p2.image_path)
        assert.same({ 1, 3 }, p2.stroke_indices)

        -- Page 2 must NOT get a scheduled image capture; only page 1's remaining group does
        assert.is_nil(p.pending_image_captures["pencil_p2"])
        assert.equals(1, #scheduled)
        -- Page 1's erased group had no image, so no orphan disk scan needed
        assert.equals(0, p.purges)
    end)

    it("coalesces image capture saves via scheduleDeferredWork and flushes on suspend", function()
        local p = makePencil(1)
        local g1 = { id = "g1", page = 1, stroke_indices = { 1 }, bbox = { x0 = 1, y0 = 1, x1 = 10, y1 = 10 } }
        local g2 = { id = "g2", page = 1, stroke_indices = { 2 }, bbox = { x0 = 20, y0 = 20, x1 = 30, y1 = 30 } }
        p.annotation_groups = { g1, g2 }
        function p:captureGroupImage(g)
            g.image_path = g.id .. ".jpg"
            self.image_data_dirty = true
            return true
        end

        p:scheduleGroupImageCapture(g1, 4)
        p:scheduleGroupImageCapture(g2, 4)
        assert.equals(2, #scheduled)

        -- Fire both capture callbacks: neither should call saveStrokes directly
        local cb1, cb2 = scheduled[1].fn, scheduled[2].fn
        cb1()
        cb2()
        assert.equals(0, p.saves)
        assert.is_not_nil(p.pending_save)

        -- Flushing deferred work saves once for both captures
        p:flushDeferredWork()
        assert.equals(1, p.saves)

        -- Suspend with both a pending ink save and pending captures saves once
        p.saves = 0
        p:scheduleDeferredWork()
        p:scheduleGroupImageCapture(g1, 4)
        p:scheduleGroupImageCapture(g2, 4)
        p:onSuspend()
        assert.equals(1, p.saves)
        assert.is_nil(p.pending_save)
        assert.is_false(p.image_data_dirty)
    end)

    it("skips getPageFromXPointer in paintTo when no group has a mismatched rotation", function()
        local p = makePencil(1)
        p.annotation_groups = {
            { id = "g1", page = 1, xpointer = "/p1", xpointer_v2 = true, image_rotation = 0, image_path = "g1.jpg" },
            { id = "g2", page = 2, xpointer = "/p2", xpointer_v2 = true, image_rotation = 0, image_path = "g2.jpg" },
        }

        p:paintTo(permissive(), 0, 0)
        assert.equals(0, p.get_xpointer_calls())
    end)
end)
