-- Tests for undo after erasing. Like dogear_spec, this loads the real main.lua
-- with KOReader modules stubbed out.

package.path = "pencil.koplugin/?.lua;" .. package.path

local function permissive()
    return setmetatable({}, {
        __index = function() return permissive() end,
        __call = function() return permissive() end,
    })
end

local function loadPencil()
    local stubbed = {
        "ffi/blitbuffer", "ui/widget/container/centercontainer", "datastorage",
        "device", "dispatcher", "docsettings", "ui/widget/container/framecontainer", "ui/geometry",
        "ui/gesturerange", "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
        "ui/widget/verticalgroup", "ui/widget/verticalspan", "ui/size",
        "ui/widget/infomessage", "ui/widget/container/widgetcontainer",
        "libs/libkoreader-lfs", "ui/time", "ffi/util", "ui/uimanager",
    }
    for _, name in ipairs(stubbed) do package.loaded[name] = permissive() end
    package.loaded["ui/widget/container/inputcontainer"] = { extend = function(_, class) return class end }
    package.loaded["logger"] = {
        dbg = function() end, info = function() end, warn = function() end, err = function() end,
    }
    package.loaded["gettext"] = setmetatable({}, { __call = function(_, s) return s end })
    package.loaded["main"] = nil
    return dofile("pencil.koplugin/main.lua")
end

local Pencil = loadPencil()

local function makePencil()
    local pencil = setmetatable({ ui = {}, strokes = {}, undo_stack = {}, page_strokes = {} }, { __index = Pencil })
    for _, name in ipairs({ "assignStrokeToGroup", "scheduleDeferredWork", "scheduleDelayedRefresh",
            "accumulateRefreshBbox", "rebuildAnnotationGroups", "flushDirtyGroups", "refreshDogear",
            "saveStrokes", "flushRawInk", "repaintErased" }) do
        pencil[name] = function() end
    end
    function pencil:getCurrentPage() return 1 end
    function pencil:isOverlayActive() return false end
    return pencil
end

local function write(pencil, name, x)
    pencil.current_stroke = { name = name, page = 1, tool = "pen", width = 3, points = { { x = x, y = 10 }, { x = x + 1, y = 10 } } }
    pencil:endRawStroke()
end

local function ink(pencil)
    local names = {}
    for _, stroke in ipairs(pencil.strokes) do names[#names + 1] = stroke.name end
    table.sort(names)
    return table.concat(names, " ")
end

describe("undo", function()
    it("removes the last written stroke after an erased one came back", function()
        local pencil = makePencil()
        pencil.tool_settings = { eraser = { width = 20 } }
        write(pencil, "A", 100)
        write(pencil, "B", 500)
        pencil:commitErase(pencil:eraseAtPoint(100, 10, 1))
        assert.equals("B", ink(pencil))

        pencil:undoLastStroke()
        assert.equals("A B", ink(pencil))
        pencil:undoLastStroke()
        assert.equals("A", ink(pencil))
        pencil:undoLastStroke()
        assert.equals("", ink(pencil))
    end)
end)
