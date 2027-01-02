-- Tests for ColorPickerWidget close refresh in light and dark modes.

package.path = "pencil.koplugin/?.lua;" .. package.path

local function permissive()
    local stub = {}
    return setmetatable(stub, {
        __index = function() return permissive() end,
        __call = function() return permissive() end,
    })
end

local set_dirty_calls = {}
local screen_stub

local function loadPencil()
    local stubbed = {
        "ffi/blitbuffer", "ui/widget/container/centercontainer", "datastorage",
        "dispatcher", "docsettings", "ui/gesturerange",
        "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
        "ui/widget/verticalgroup", "ui/widget/verticalspan",
        "ui/widget/infomessage", "ui/widget/container/widgetcontainer",
        "libs/libkoreader-lfs", "ffi/util", "ui/time",
    }
    for _, name in ipairs(stubbed) do
        package.loaded[name] = permissive()
    end
    package.loaded["ui/size"] = {
        border = { window = 2, thick = 2, thin = 1 },
    }
    package.loaded["ui/geometry"] = {
        new = function(_, t) return t or {} end,
    }
    package.loaded["ui/widget/container/framecontainer"] = {
        new = function(_, o)
            o = o or {}
            o.getSize = function() return { w = 400, h = 100 } end
            o.paintTo = function() end
            return o
        end,
    }
    package.loaded["ui/widget/container/inputcontainer"] = {
        new = function(_, o) return o or {} end,
        extend = function(_, class)
            class.new = function(cls, o)
                o = o or {}
                setmetatable(o, { __index = cls })
                if o.init then o:init() end
                return o
            end
            return class
        end,
    }
    package.loaded["ui/uimanager"] = {
        show = function() end,
        close = function(_, widget)
            if widget and widget.onCloseWidget then
                widget:onCloseWidget()
            end
        end,
        setDirty = function(_, widget, mode, region)
            table.insert(set_dirty_calls, { widget = widget, mode = mode, region = region })
        end,
    }
    package.loaded["logger"] = {
        dbg = function() end, info = function() end,
        warn = function() end, err = function() end,
    }
    package.loaded["gettext"] = setmetatable({}, { __call = function(_, s) return s end })
    screen_stub = {
        getRotationMode = function() return 0 end,
        getWidth = function() return 1264 end,
        getHeight = function() return 1680 end,
        scaleBySize = function(_, v) return v end,
        night_mode = false,
        bb = {},
    }
    package.loaded["device"] = {
        isTouchDevice = function() return true end,
        hasColorScreen = function() return true end,
        screen = screen_stub,
    }
    package.loaded["main"] = nil
    return dofile("pencil.koplugin/main.lua")
end

local Pencil = loadPencil()

local function makePencil()
    return setmetatable({
        current_tool = "pen",
        experimental_color_picker = true,
        experimental_pen_width = true,
        available_colors = {
            { name = "Black", color = { invert = function(c) return c end } },
            { name = "Blue", color = { invert = function(c) return c end } },
        },
        available_widths = {
            { name = "w3", width = 3 },
        },
        tool_settings = {
            pen = { width = 3, color = 1, color_name = "Black", alpha = 255 },
        },
        view = { name = "view" },
    }, { __index = Pencil })
end

describe("ColorPickerWidget close refresh", function()
    before_each(function()
        set_dirty_calls = {}
        screen_stub.night_mode = false
    end)

    it("uses scoped flashui without a full-screen refresh in dark mode", function()
        screen_stub.night_mode = true
        local p = makePencil()
        p:showColorPicker(500, 600)
        local picker = p.color_picker_widget
        assert.is_not_nil(picker)
        set_dirty_calls = {}

        picker.close_callback()

        assert.equals(1, #set_dirty_calls)
        assert.is_nil(set_dirty_calls[1].widget)
        assert.equals("flashui", set_dirty_calls[1].mode)
        assert.equals(picker.dimen, set_dirty_calls[1].region)
    end)

    it("keeps scoped ui refresh without a full-screen refresh in light mode", function()
        screen_stub.night_mode = false
        local p = makePencil()
        p:showColorPicker(500, 600)
        local picker = p.color_picker_widget
        set_dirty_calls = {}

        picker.close_callback()

        assert.equals(1, #set_dirty_calls)
        assert.is_nil(set_dirty_calls[1].widget)
        assert.equals("ui", set_dirty_calls[1].mode)
        assert.equals(picker.dimen, set_dirty_calls[1].region)
    end)
end)
