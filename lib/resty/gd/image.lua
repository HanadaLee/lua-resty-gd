-- Copyright (C) Hanada
-- Copyright (C) by Kwanhur Huang


local modulename = "gdImage"
local _M = { _NAME = modulename }
local mt = { __index = _M }

local ffi = require('ffi')
local ffi_new = ffi.new
local ffi_cast = ffi.cast
local uintptr_t = ffi.typeof("uintptr_t")
local bit = require('bit')
local libgd = require('resty.gd.libgd')
local base = require('resty.gd.base')
local util = require('resty.gd.util')

local is_int = util.is_int
local is_image_ptr = util.is_image_ptr
local ffi_gc = ffi.gc
local ffi_string = ffi.string
local ffi_istype = ffi.istype
local bit_band = bit.band
local bit_rshift = bit.rshift

local setmetatable = setmetatable
local tonumber = tonumber
local tostring = tostring
local type = type
local open = io.open
local byte = string.byte
local pcall = pcall
local pairs = pairs

local borrowed_count = {}
local pending_destroy = {}
local live_states = {}
local destroy_image

local function pointer_address(im)
    return tostring(ffi_cast(uintptr_t, im))
end


local function gd_ptr_to_string(blob, size)
    if blob == nil then
        return nil, "encode failed"
    end

    if size[0] <= 0 then
        libgd.gdFree(blob)
        return nil, "encode failed: empty output"
    end

    local ok, str = pcall(ffi_string, blob, size[0])
    libgd.gdFree(blob)
    if not ok then
        return nil, str
    end
    return str
end


local function gd_char_ptr_to_string(ptr)
    if ptr == nil then
        return nil
    end

    local ok, str = pcall(ffi_string, ptr)
    libgd.gdFree(ptr)
    if not ok then
        return nil
    end
    return str
end


local function write_file(fname, data, mode)
    local f, err = open(fname, mode or 'wb')
    if not f then
        return false, err
    end

    local ok, write_err = f:write(data)
    local close_ok, close_err = f:close()
    if not ok then
        return false, write_err
    end
    if not close_ok then
        return false, close_err
    end
    return true
end


local function color_from_truecolor(color, shift, mask)
    return tonumber(bit_band(bit_rshift(color, shift), mask))
end


local function palette_color(self, color, channel)
    local colors_total = tonumber(self.im.colorsTotal)
    if not is_int(color, 0, colors_total - 1) then
        return nil, "color out of palette range"
    end
    if channel == "red" then
        return tonumber(self.im.red[color])
    end
    if channel == "green" then
        return tonumber(self.im.green[color])
    end
    if channel == "blue" then
        return tonumber(self.im.blue[color])
    end
    return tonumber(self.im.alpha[color])
end


local function color_component(self, color, channel, shift, mask)
    color = tonumber(color)
    if not is_int(color, 0) then
        return nil, "color must be a number not less than 0"
    end

    if tonumber(self.im.trueColor) ~= base.GD_ZERO then
        return color_from_truecolor(color, shift, mask)
    end

    return palette_color(self, color, channel)
end


local function gd_bool(value)
    if value == nil or value == false then
        return 0
    end

    local n = tonumber(value)
    if n then
        return n ~= 0 and 1 or 0
    end

    return 1
end


_M.new = function(self, image)
    if not is_image_ptr(image) then
        return nil, "create failed"
    end

    local addr = pointer_address(image)
    local state = {
        raw = ffi_cast("gdImagePtr", image),
        alive = true,
    }
    live_states[addr] = state
    local im = ffi_gc(image, function(ptr)
        ptr.brush = nil
        ptr.tile = nil
        state.alive = false
        state.raw = nil
        live_states[addr] = nil
        destroy_image(ptr)
    end)

    return setmetatable({
        im = im,
        _owned = true,
        _borrow_state = state,
    }, mt)
end


_M.wrap = function(self, image)
    if not is_image_ptr(image) then
        return nil, "wrap failed"
    end

    return setmetatable({
        im = image,
        _owned = false,
        _borrow_state = live_states[pointer_address(image)],
    }, mt)
end


_M.free = function(self, str)
    if str ~= nil and str ~= false then
        libgd.gdFree(str)
        return true
    end
    return false, "str was nil"
end


_M.createPaletteFromTrueColor = function(self, dither, colors)
    colors = tonumber(colors)
    if not is_int(colors, 1, base.gdMaxColors) then
        return nil, "colors must be a number greater than zero and not greater than 256"
    end

    if dither then
        dither = 1
    else
        dither = 0
    end
    local image = self.im
    image = libgd.gdImageCreatePaletteFromTrueColor(image, dither, colors)
    if image == nil then
        return nil, "create failed"
    end
    return self:new(image)
end


_M.paletteToTrueColor = function(self)
    return libgd.gdImagePaletteToTrueColor(self.im) ~= base.GD_ZERO
end


_M.neuQuant = function(self, max_color, sample_factor)
    max_color = tonumber(max_color)
    if not is_int(max_color, 1, base.gdMaxColors) then
        return nil, "max_color must be an integer between 1 and 256"
    end
    sample_factor = tonumber(sample_factor) or 10
    if not is_int(sample_factor, 1, 10) then
        return nil, "sample_factor must be between 1 and 10"
    end
    local im = libgd.gdImageNeuQuant(self.im, max_color, sample_factor)
    if im == nil then
        return nil, "neuQuant failed"
    end
    return self:new(im)
end


_M.trueColorToPaletteSetMethod = function(self, method, speed)
    method = tonumber(method)
    speed = tonumber(speed) or 0
    if not method then
        return false, "method must be a number"
    end
    return libgd.gdImageTrueColorToPaletteSetMethod(self.im, method, speed) ~= base.GD_ZERO
end


_M.trueColorToPaletteSetQuality = function(self, min_quality, max_quality)
    min_quality = tonumber(min_quality)
    max_quality = tonumber(max_quality)
    if not min_quality or not max_quality then
        return false, "min_quality and max_quality must be numbers"
    end
    libgd.gdImageTrueColorToPaletteSetQuality(self.im, min_quality, max_quality)
    return true
end


_M.trueColorToPalette = function(self, dither, colors)
    colors = tonumber(colors)
    if not is_int(colors, 1, base.gdMaxColors) then
        return false, "colors must be a number greater than 0 and not greater than 256"
    end

    if dither then
        dither = 1
    else
        dither = 0
    end
    return base.GD_OK == libgd.gdImageTrueColorToPalette(self.im, dither, colors)
end


_M.jpeg = function(self, fname, quality)
    quality = tonumber(quality)
    if not quality or quality < 0 or quality > 100 then
        return false, "quality must be a number between 0 and 100"
    end

    local data, err = self:jpegStr(quality)
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.jpegStr = function(self, quality)
    quality = tonumber(quality)
    if not quality or quality < 0 or quality > 100 then
        return nil, "quality must be a number between 0 and 100"
    end

    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageJpegPtr(self.im, size, quality)
    return gd_ptr_to_string(blob, size)
end


_M.png = function(self, fname)
    local data, err = self:pngStr()
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.pngStr = function(self)
    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImagePngPtr(self.im, size)
    return gd_ptr_to_string(blob, size)
end


_M.pngEx = function(self, fname, compression_level)
    local level = tonumber(compression_level)
    if not level or level < 0 or level > 9 then
        return false, "level must be a number between 0 and 9"
    end

    local data, err = self:pngStrEx(level)
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.pngStrEx = function(self, compression_level)
    local level = tonumber(compression_level)
    if not level or level < 0 or level > 9 then
        return nil, "level must be a number between 0 and 9"
    end

    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImagePngPtrEx(self.im, size, level)
    return gd_ptr_to_string(blob, size)
end


_M.gif = function(self, fname)
    local data, err = self:gifStr()
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.gifStr = function(self)
    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageGifPtr(self.im, size)
    return gd_ptr_to_string(blob, size)
end


_M.gd = function(self, fname)
    local data, err = self:gdStr()
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.gdStr = function(self)
    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageGdPtr(self.im, size)
    return gd_ptr_to_string(blob, size)
end


_M.gd2 = function(self, fname, chunk_size, format)
    chunk_size = tonumber(chunk_size)
    if not chunk_size or chunk_size < 0 then
        return false, "chunk size must be a number greater than 0"
    end

    format = tonumber(format)
    if not format or (format ~= base.GD2_FMT_RAW and format ~= base.GD2_FMT_COMPRESSED) then
        return false, "format must be gd.GD2_FMT_RAW or gd.GD2_FMT_COMPRESSED"
    end
    local data, err = self:gd2Str(chunk_size, format)
    if not data then
        return false, err
    end

    return write_file(fname, data)
end


_M.gd2Str = function(self, chunk_size, format)
    chunk_size = tonumber(chunk_size)
    if not chunk_size or chunk_size < 0 then
        return nil, "chunk size must be a number greater than 0"
    end

    format = tonumber(format)
    if not format or (format ~= base.GD2_FMT_RAW and format ~= base.GD2_FMT_COMPRESSED) then
        return nil, "format must be gd.GD2_FMT_RAW or gd.GD2_FMT_COMPRESSED"
    end

    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageGd2Ptr(self.im, chunk_size, format, size)
    return gd_ptr_to_string(blob, size)
end


_M.wbmp = function(self, foreground, fname)
    foreground = tonumber(foreground)
    if not foreground then
        return false, "foreground must be a number"
    end

    local data, err = self:wbmpStr(foreground)
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.wbmpStr = function(self, foreground)
    foreground = tonumber(foreground)
    if not foreground then
        return nil, "foreground must be a number"
    end

    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageWBMPPtr(self.im, size, foreground)
    return gd_ptr_to_string(blob, size)
end


_M.webp = function(self, fname)
    local data, err = self:webpStr()
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.webpStr = function(self)
    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageWebpPtr(self.im, size)
    return gd_ptr_to_string(blob, size)
end


_M.webpEx = function(self, quantization, fname)
    quantization = tonumber(quantization)
    if not quantization then
        return false, "quantization must be a number"
    end

    local data, err = self:webpExStr(quantization)
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.webpExStr = function(self, quantization)
    quantization = tonumber(quantization)
    if not quantization then
        return nil, "quantization must be a number"
    end

    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageWebpPtrEx(self.im, size, quantization)
    return gd_ptr_to_string(blob, size)
end


_M.tiff = function(self, fname)
    local data, err = self:tiffStr()
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.tiffStr = function(self)
    local size = ffi_new("int[1]", 0)
    local blob = libgd.gdImageTiffPtr(self.im, size)
    return gd_ptr_to_string(blob, size)
end


_M.colorAllocate = function(self, red, green, blue)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end

    local ret = libgd.gdImageColorAllocate(self.im, red, green, blue)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorAllocateAlpha = function(self, red, green, blue, alpha)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    alpha = tonumber(alpha)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end
    if not is_int(alpha, 0) then
        return nil, "alpha must be a number not less than 0"
    end

    local ret = libgd.gdImageColorAllocateAlpha(self.im, red, green, blue, alpha)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorClosest = function(self, red, green, blue)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end

    local ret = libgd.gdImageColorClosest(self.im, red, green, blue)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorClosestAlpha = function(self, red, green, blue, alpha)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    alpha = tonumber(alpha)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end
    if not is_int(alpha, 0) then
        return nil, "alpha must be a number not less than 0"
    end

    local ret = libgd.gdImageColorClosestAlpha(self.im, red, green, blue, alpha)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorClosestHWB = function(self, red, green, blue)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end

    local ret = libgd.gdImageColorClosestHWB(self.im, red, green, blue)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorExact = function(self, red, green, blue)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end

    local ret = libgd.gdImageColorExact(self.im, red, green, blue)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorExactAlpha = function(self, red, green, blue, alpha)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    alpha = tonumber(alpha)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end
    if not is_int(alpha, 0) then
        return nil, "alpha must be a number not less than 0"
    end

    local ret = libgd.gdImageColorExactAlpha(self.im, red, green, blue, alpha)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorResolve = function(self, red, green, blue)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end

    local ret = libgd.gdImageColorResolve(self.im, red, green, blue)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorResolveAlpha = function(self, red, green, blue, alpha)
    red, green, blue = tonumber(red), tonumber(green), tonumber(blue)
    alpha = tonumber(alpha)
    if not red or not green or not blue then
        return nil, "red green blue must be a number"
    end
    if not is_int(red, 0) or not is_int(green, 0) or not is_int(blue, 0) then
        return nil, "red green blue must be a number not less than 0"
    end
    if not is_int(alpha, 0) then
        return nil, "alpha must be a number not less than 0"
    end

    local ret = libgd.gdImageColorResolveAlpha(self.im, red, green, blue, alpha)
    if ret >= base.GD_ZERO then
        return ret
    else
        return nil
    end
end


_M.colorsTotal = function(self)
    return tonumber(self.im.colorsTotal)
end


_M.red = function(self, color)
    return color_component(self, color, "red", 16, 0xff)
end


_M.blue = function(self, color)
    return color_component(self, color, "blue", 0, 0xff)
end


_M.green = function(self, color)
    return color_component(self, color, "green", 8, 0xff)
end


_M.alpha = function(self, color)
    return color_component(self, color, "alpha", 24, 0x7f)
end


_M.getTransparent = function(self)
    local ret = tonumber(self.im.transparent)
    if ret ~= base.GD_ERR then
        return ret
    else
        return nil
    end
end


_M.colorTransparent = function(self, color)
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end

    libgd.gdImageColorTransparent(self.im, color)
    return true
end


_M.colorDeallocate = function(self, color)
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end

    libgd.gdImageColorDeallocate(self.im, color)
    return true
end


_M.boundsSafe = function(self, x, y)
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    return libgd.gdImageBoundsSafe(self.im, x, y) ~= base.GD_ZERO
end


_M.getPixel = function(self, x, y)
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    return libgd.gdImageGetPixel(self.im, x, y)
end


_M.getTrueColorPixel = function(self, x, y)
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return nil, "x y must be a number not less than 0"
    end
    return libgd.gdImageGetTrueColorPixel(self.im, x, y)
end


_M.setPixel = function(self, x, y, color)
    x, y = tonumber(x), tonumber(y)
    color = tonumber(color)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end

    if not is_int(color, -2147483648) then
        return false, "color must be a signed 32-bit integer"
    end

    libgd.gdImageSetPixel(self.im, x, y, color)
    return true
end


_M.sizeX = function(self)
    return tonumber(self.im.sx)
end


_M.sizeY = function(self)
    return tonumber(self.im.sy)
end


_M.sizeXY = function(self)
    return self:sizeX(), self:sizeY()
end


_M.getClip = function(self)
    local x1, y1 = util.get_int_ptr_0(), util.get_int_ptr_0()
    local x2, y2 = util.get_int_ptr_0(), util.get_int_ptr_0()
    libgd.gdImageGetClip(self.im, x1, y1, x2, y2)
    return tonumber(x1[0]), tonumber(y1[0]), tonumber(x2[0]), tonumber(y2[0])
end


_M.setClip = function(self, x1, y1, x2, y2)
    x1, y1 = tonumber(x1), tonumber(y1)
    x2, y2 = tonumber(x2), tonumber(y2)
    if not x1 or not y1 or not x2 or not y2 then
        return false, "x1 y1 x2 y2 must be a number"
    end

    libgd.gdImageSetClip(self.im, x1, y1, x2, y2)
    return true
end


_M.line = function(self, x1, y1, x2, y2, color)
    x1, y1 = tonumber(x1), tonumber(y1)
    x2, y2 = tonumber(x2), tonumber(y2)
    color = tonumber(color)
    if not x1 or not y1 or not x2 or not y2 or not color then
        return false, "x1 y1 x2 y2 color must be a number"
    end

    libgd.gdImageLine(self.im, x1, y1, x2, y2, color)
    return true
end


_M.setResolution = function(self, res_x, res_y)
    res_x, res_y = tonumber(res_x), tonumber(res_y)
    if not res_x or not res_y or res_x <= 0 or res_y <= 0 then
        return false, "res_x and res_y must be positive numbers"
    end
    libgd.gdImageSetResolution(self.im, res_x, res_y)
    return true
end


_M.dashedLine = function(self, x1, y1, x2, y2, color)
    x1, y1 = tonumber(x1), tonumber(y1)
    x2, y2 = tonumber(x2), tonumber(y2)
    color = tonumber(color)
    if not x1 or not y1 or not x2 or not y2 or not color then
        return false, "x1 y1 x2 y2 color must be a number"
    end
    libgd.gdImageDashedLine(self.im, x1, y1, x2, y2, color)
    return true
end


_M.rectangle = function(self, x1, y1, x2, y2, color)
    x1, y1 = tonumber(x1), tonumber(y1)
    x2, y2 = tonumber(x2), tonumber(y2)
    color = tonumber(color)
    if not x1 or not y1 or not x2 or not y2 or not color then
        return false, "x1 y1 x2 y2 color must be a number"
    end

    libgd.gdImageRectangle(self.im, x1, y1, x2, y2, color)
    return true
end


_M.filledRectangle = function(self, x1, y1, x2, y2, color)
    x1, y1 = tonumber(x1), tonumber(y1)
    x2, y2 = tonumber(x2), tonumber(y2)
    color = tonumber(color)
    if not x1 or not y1 or not x2 or not y2 or not color then
        return false, "x1 y1 x2 y2 color must be a number"
    end

    libgd.gdImageFilledRectangle(self.im, x1, y1, x2, y2, color)
    return true
end


_M.polygon = function(self, points, color)
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end

    if not points or type(points) ~= 'table' or #points <= 0 then
        return false, "points must be specified table not empty"
    end

    local plist, err = util.get_point_list(points)
    if not plist then
        return false, err
    end

    libgd.gdImagePolygon(self.im, plist, #points, color)
    plist = nil
    return true
end


_M.filledPolygon = function(self, points, color)
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end

    if not points or type(points) ~= 'table' or #points <= 0 then
        return false, "points must be specified table not empty"
    end

    local plist, err = util.get_point_list(points)
    if not plist then
        return false, err
    end

    libgd.gdImageFilledPolygon(self.im, plist, #points, color)
    plist = nil
    return true
end


_M.openPolygon = function(self, points, color)
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end

    if not points or type(points) ~= 'table' or #points <= 0 then
        return false, "points must be specified table not empty"
    end

    local plist, err = util.get_point_list(points)
    if not plist then
        return false, err
    end

    libgd.gdImageOpenPolygon(self.im, plist, #points, color)
    plist = nil
    return true
end


_M.arc = function(self, cx, cy, w, h, s, e, color)
    cx, cy = tonumber(cx), tonumber(cy)
    w, h = tonumber(w), tonumber(h)
    s, e = tonumber(s), tonumber(e)
    color = tonumber(color)
    if not cx or not cy or not w or not h or not s or not e or not color then
        return false, "cx cy w h s e color must be a number"
    end
    libgd.gdImageArc(self.im, cx, cy, w, h, s, e, color)
    return true
end


_M.filledArc = function(self, cx, cy, w, h, s, e, color, style)
    cx, cy = tonumber(cx), tonumber(cy)
    w, h = tonumber(w), tonumber(h)
    s, e = tonumber(s), tonumber(e)
    color = tonumber(color)
    style = tonumber(style)
    if not cx or not cy or not w or not h or not s or not e or not color or not style then
        return false, "cx cy w h s e color style must be a number"
    end
    libgd.gdImageFilledArc(self.im, cx, cy, w, h, s, e, color, style)
    return true
end


_M.filledEllipse = function(self, cx, cy, w, h, color)
    cx, cy = tonumber(cx), tonumber(cy)
    w, h = tonumber(w), tonumber(h)
    color = tonumber(color)
    if not cx or not cy or not w or not h or not color then
        return false, "cx cy w h color must be a number"
    end
    libgd.gdImageFilledEllipse(self.im, cx, cy, w, h, color)
    return true
end


_M.fill = function(self, x, y, color)
    x, y = tonumber(x), tonumber(y)
    color = tonumber(color)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end

    libgd.gdImageFill(self.im, x, y, color)
    return true
end


_M.ellipse = function(self, cx, cy, w, h, color)
    cx, cy = tonumber(cx), tonumber(cy)
    w, h = tonumber(w), tonumber(h)
    color = tonumber(color)
    if not cx or not cy or not w or not h or not color then
        return false, "cx cy w h color must be a number"
    end
    libgd.gdImageEllipse(self.im, cx, cy, w, h, color)
    return true
end


_M.fillToBorder = function(self, x, y, border, color)
    x, y = tonumber(x), tonumber(y)
    color = tonumber(color)
    border = tonumber(border)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    if not is_int(border, 0) or not is_int(color, 0) then
        return false, "boarder color must be a number not less than 0"
    end
    libgd.gdImageFillToBorder(self.im, x, y, border, color)
    return true
end


_M.setAntiAliased = function(self, color)
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end
    libgd.gdImageSetAntiAliased(self.im, color)
    return true
end


_M.setAntiAliasedDontBlend = function(self, color, dont_blend)
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end
    local db = 0
    if dont_blend then db = 1 end
    libgd.gdImageSetAntiAliasedDontBlend(self.im, color, db)
    return true
end


-- libgd borrows these pointers. Track aliases by address so cdata identity
-- differences cannot release a still-referenced image, and guard each slot
-- with ffi.gc so GC without explicit destroy() also releases references.
local function release_borrowed_addr(addr)
    local count = borrowed_count[addr]
    if not count then
        return
    end
    count = count - 1
    if count == 0 then
        borrowed_count[addr] = nil
        local pending = pending_destroy[addr]
        if pending ~= nil then
            pending_destroy[addr] = nil
            libgd.gdImageDestroy(pending)
        end
    else
        borrowed_count[addr] = count
    end
end

destroy_image = function(im)
    local addr = pointer_address(im)
    if borrowed_count[addr] then
        pending_destroy[addr] = ffi_cast("gdImagePtr", im)
    else
        libgd.gdImageDestroy(im)
    end
end

local function release_borrowed_slot(slot, clear_target)
    if not slot.active then
        return
    end
    slot.active = false

    if clear_target and slot.target ~= nil and slot.target.alive
        and slot.target.raw ~= nil
    then
        local current = slot.target.raw[slot.field]
        if current ~= nil and pointer_address(current) == slot.addr then
            slot.target.raw[slot.field] = nil
        end
    end

    release_borrowed_addr(slot.addr)
end

local function retain_borrowed(target, field, im)
    local addr = pointer_address(im)
    borrowed_count[addr] = (borrowed_count[addr] or 0) + 1
    local slot = {
        active = true,
        addr = addr,
        field = field,
        target = target,
    }
    local guard = ffi_new("char[1]")
    ffi_gc(guard, function()
        release_borrowed_slot(slot, true)
    end)
    return {
        guard = guard,
        slot = slot,
    }
end

local function release_slot(self, field, guard_field, target, target_field)
    local old = self[field]
    local slot = self[guard_field]
    self[field] = nil
    self[guard_field] = nil

    if old ~= nil and target ~= nil then
        local current = target[target_field]
        if current ~= nil and pointer_address(current) == pointer_address(old) then
            target[target_field] = nil
        end
    end

    if slot ~= nil then
        ffi_gc(slot.guard, nil)
        release_borrowed_slot(slot.slot, false)
    end
end

local function replace_borrowed(self, field, guard_field, im, target_field)
    local old = self[field]
    if old ~= nil and pointer_address(old) == pointer_address(im) then
        self[field] = im
        return
    end
    local target = self._owned == false and self._borrow_state or nil
    local slot = retain_borrowed(target, target_field, im)
    local old_guard = self[guard_field]
    self[field] = im
    self[guard_field] = slot
    if old_guard ~= nil then
        ffi_gc(old_guard.guard, nil)
        release_borrowed_slot(old_guard.slot, false)
    end
end

_M.setBrush = function(self, brush)
    if not is_image_ptr(brush) then
        return false, "brush must be cdata<gdImagePtr>"
    end

    libgd.gdImageSetBrush(self.im, brush)
    replace_borrowed(self, "_brush", "_brush_guard", brush, "brush")
    return true
end


_M.colorReplace = function(self, src, dst)
    src = tonumber(src)
    dst = tonumber(dst)
    if not src or not dst then
        return false, "src and dst must be numbers"
    end
    return libgd.gdImageColorReplace(self.im, src, dst)
end


_M.colorReplaceThreshold = function(self, src, dst, threshold)
    src = tonumber(src)
    dst = tonumber(dst)
    threshold = tonumber(threshold) or 0.0
    if not src or not dst then
        return false, "src and dst must be numbers"
    end
    return libgd.gdImageColorReplaceThreshold(self.im, src, dst, threshold)
end


_M.setTile = function(self, tile)
    if not is_image_ptr(tile) then
        return false, "tile must be cdata<gdImagePtr>"
    end

    libgd.gdImageSetTile(self.im, tile)
    replace_borrowed(self, "_tile", "_tile_guard", tile, "tile")
    return true
end


_M.setStyle = function(self, styles)
    if not styles or type(styles) ~= 'table' or #styles == 0 then
        return false, "styles must be a table"
    end

    local slist, err = util.get_style_list(styles)
    if not slist then
        return false, err
    end
    libgd.gdImageSetStyle(self.im, slist, #styles)
    return true
end


_M.setThickness = function(self, thickness)
    thickness = tonumber(thickness)
    if not thickness then
        return false, "thickness must be a number"
    end
    libgd.gdImageSetThickness(self.im, thickness)
    return true
end


_M.alphaBlending = function(self, blending)
    blending = tonumber(blending)
    if not blending then
        return false, "blending must be a number"
    end
    libgd.gdImageAlphaBlending(self.im, blending)
    return true
end


_M.saveAlpha = function(self, save_or_not)
    local save = gd_bool(save_or_not)
    libgd.gdImageSaveAlpha(self.im, save)
end


_M.interlace = function(self)
    return tonumber(self.im.interlace)
end
_M.getInterlaced = _M.interlace


_M.setInterlaced = function(self, interlace_arg)
    libgd.gdImageInterlace(self.im, gd_bool(interlace_arg))
    return true
end
_M.setInterlace = _M.setInterlaced


_M.string = function(self, font, x, y, s, color)
    if font == nil or not ffi_istype("gdFontPtr", font) then
        return false, "font must be specified as cdata<gdFontPtr>"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end
    if not s or type(s) ~= 'string' then
        return false, "s must be a string"
    end

    libgd.gdImageString(self.im, font, x, y, util.get_uchar_ptr(s), color)
    return true
end


_M.stringUp = function(self, font, x, y, s, color)
    if font == nil or not ffi_istype("gdFontPtr", font) then
        return false, "font must be specified as cdata<gdFontPtr>"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end
    if not s or type(s) ~= 'string' then
        return false, "s must be a string"
    end

    libgd.gdImageStringUp(self.im, font, x, y, util.get_uchar_ptr(s), color)
    return true
end


_M.char = function(self, font, x, y, c, color)
    if font == nil or not ffi_istype("gdFontPtr", font) then
        return false, "font must be specified as cdata<gdFontPtr>"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    c = tonumber(c)
    color = tonumber(color)
    if not is_int(c, -2147483648) or not is_int(color, 0) then
        return false, "c and color must be numbers"
    end
    libgd.gdImageChar(self.im, font, x, y, c, color)
    return true
end


_M.charUp = function(self, font, x, y, c, color)
    if font == nil or not ffi_istype("gdFontPtr", font) then
        return false, "font must be specified as cdata<gdFontPtr>"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    c = tonumber(c)
    color = tonumber(color)
    if not is_int(c, -2147483648) or not is_int(color, 0) then
        return false, "c and color must be numbers"
    end
    libgd.gdImageCharUp(self.im, font, x, y, c, color)
    return true
end


_M.squareToCircle = function(self, radius)
    radius = tonumber(radius)
    if not radius then
        return false, "radius must be a number"
    end
    libgd.gdImageSquareToCircle(self.im, radius)
    return true
end


_M.string16 = function(self, font, x, y, s, color)
    if font == nil or not ffi_istype("gdFontPtr", font) then
        return false, "font must be specified as cdata<gdFontPtr>"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end
    if not s or type(s) ~= 'string' then
        return false, "s must be a string"
    end
    local n = #s
    local buf = ffi_new("unsigned short[?]", n + 1)
    for i = 1, n do
        buf[i - 1] = byte(s, i)
    end
    buf[n] = 0
    libgd.gdImageString16(self.im, font, x, y, buf, color)
    return true
end


_M.stringUp16 = function(self, font, x, y, s, color)
    if font == nil or not ffi_istype("gdFontPtr", font) then
        return false, "font must be specified as cdata<gdFontPtr>"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end
    if not s or type(s) ~= 'string' then
        return false, "s must be a string"
    end
    local n = #s
    local buf = ffi_new("unsigned short[?]", n + 1)
    for i = 1, n do
        buf[i - 1] = byte(s, i)
    end
    buf[n] = 0
    libgd.gdImageStringUp16(self.im, font, x, y, buf, color)
    return true
end


_M.sharpen = function(self, pct)
    pct = tonumber(pct)
    if not pct then
        return false, "pct must be a number"
    end
    libgd.gdImageSharpen(self.im, pct)
    return true
end


_M.stringFT = function(self, foreground, font, size, ang, x, y, str)
    foreground = tonumber(foreground)
    if not foreground then
        return nil, "foreground must be a number"
    end
    if not font or type(font) ~= 'string' then
        return nil, "font must be a string"
    end
    size = tonumber(size)
    if not size then
        return nil, "size must be a number"
    end
    ang = tonumber(ang)
    if not ang then
        return nil, "ang must be a number"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    if not str or type(str) ~= 'string' then
        return nil, "str must be a string"
    end

    local brect = util.get_int_ptr_list(8)
    local err = libgd.gdImageStringFT(self.im, brect, foreground, font, size, ang, x, y, str)
    if err == nil then
        return brect[0], brect[1], brect[2], brect[3], brect[4], brect[5], brect[6], brect[7]
    end
    return nil, ffi_string(err)
end


_M.clone = function(self)
    local im = libgd.gdImageClone(self.im)
    if im == nil then
        return nil, "clone failed"
    end
    return self:new(im)
end


_M.pixelate = function(self, block_size, mode)
    block_size = tonumber(block_size)
    mode = tonumber(mode) or 0  -- 0=UPPERLEFT, 1=AVERAGE
    if not block_size or block_size < 1 then
        return false, "block_size must be >= 1"
    end
    return libgd.gdImagePixelate(self.im, block_size, mode) ~= base.GD_ZERO
end


_M.scatter = function(self, sub, plus)
    sub = tonumber(sub)
    plus = tonumber(plus)
    if not sub or not plus then
        return false, "sub and plus must be numbers"
    end
    return libgd.gdImageScatter(self.im, sub, plus) ~= base.GD_ZERO
end


_M.scatterColor = function(self, sub, plus, colors)
    sub = tonumber(sub)
    plus = tonumber(plus)
    if not sub or not plus then
        return false, "sub and plus must be numbers"
    end
    if not colors or type(colors) ~= 'table' then
        return false, "colors must be a table"
    end
    local clist, err = util.get_style_list(colors)
    if not clist then
        return false, err
    end
    return libgd.gdImageScatterColor(self.im, sub, plus, clist, #colors) ~= base.GD_ZERO
end


_M.smooth = function(self, weight)
    weight = tonumber(weight)
    if not weight then
        return false, "weight must be a number"
    end
    return libgd.gdImageSmooth(self.im, weight) ~= base.GD_ZERO
end


_M.meanRemoval = function(self)
    return libgd.gdImageMeanRemoval(self.im) ~= base.GD_ZERO
end


_M.emboss = function(self)
    return libgd.gdImageEmboss(self.im) ~= base.GD_ZERO
end


_M.gaussianBlur = function(self)
    return libgd.gdImageGaussianBlur(self.im) ~= base.GD_ZERO
end


_M.edgeDetectQuick = function(self)
    return libgd.gdImageEdgeDetectQuick(self.im) ~= base.GD_ZERO
end


_M.selectiveBlur = function(self)
    return libgd.gdImageSelectiveBlur(self.im) ~= base.GD_ZERO
end


_M.convolution = function(self, filter, filter_div, offset)
    if not filter or type(filter) ~= 'table' or #filter ~= 3 then
        return false, "filter must be a 3x3 table"
    end
    filter_div = tonumber(filter_div) or 1.0
    offset = tonumber(offset) or 0.0
    local fm = ffi_new("float[3][3]")
    for i = 1, 3 do
        local row = filter[i]
        if type(row) ~= 'table' or #row ~= 3 then
            return false, "each filter row must have 3 elements"
        end
        for j = 1, 3 do
            fm[i-1][j-1] = tonumber(row[j]) or 0
        end
    end
    return libgd.gdImageConvolution(self.im, fm, filter_div, offset) ~= base.GD_ZERO
end


_M.stringFTEx = function(self, foreground, font, size, ang, x, y, str, extr)
    foreground = tonumber(foreground)
    if not foreground then
        return nil, "foreground must be a number"
    end
    if not font or type(font) ~= 'string' then
        return nil, "font must be a string"
    end
    size = tonumber(size)
    if not size then
        return nil, "size must be a number"
    end
    ang = tonumber(ang)
    if not ang then
        return nil, "ang must be a number"
    end
    x, y = tonumber(x), tonumber(y)
    if not is_int(x, 0) or not is_int(y, 0) then
        return false, "x y must be a number not less than 0"
    end
    if not str or type(str) ~= 'string' then
        return nil, "str must be a string"
    end
    if not extr or type(extr) ~= 'table' then
        return nil, "extr must be a table"
    end
    local ex = util.get_font_type_extract_ptr(extr)

    local brect = util.get_int_ptr_list(8)
    local err = libgd.gdImageStringFTEx(self.im, brect, foreground, font, size, ang, x, y, str, ex)
    if err == nil then
        local has_xshow = bit_band(ex.flags, base.gdFTEX_XSHOW) ~= 0
        local has_fontpath = bit_band(ex.flags, base.gdFTEX_RETURNFONTPATHNAME) ~= 0
        local xshow = has_xshow and gd_char_ptr_to_string(ex.xshow) or nil
        local fontpath = has_fontpath and gd_char_ptr_to_string(ex.fontpath) or nil

        if has_xshow and has_fontpath then
            return brect[0], brect[1], brect[2], brect[3], brect[4], brect[5], brect[6], brect[7], xshow, fontpath
        end
        if has_xshow then
            return brect[0], brect[1], brect[2], brect[3], brect[4], brect[5], brect[6], brect[7], xshow
        end
        if has_fontpath then
            return brect[0], brect[1], brect[2], brect[3], brect[4], brect[5], brect[6], brect[7], nil, fontpath
        end
        return brect[0], brect[1], brect[2], brect[3], brect[4], brect[5], brect[6], brect[7]
    end
    return nil, ffi_string(err)
end


_M.stringFTCircle = function(self, x, y, radius, textRadius,
fillPortion, fontname, points, top, bottom, color)
    x, y = tonumber(x), tonumber(y)
    if not x or not y then
        return false, "x y must be a number"
    end
    radius, textRadius = tonumber(radius), tonumber(textRadius)
    if not radius or not textRadius then
        return false, "radius textRadius must be a number"
    end
    fillPortion = tonumber(fillPortion)
    if not fillPortion then
        return nil, "fillPortion must be a number"
    end
    if not fontname or type(fontname) ~= 'string' then
        return nil, "fontname must be a string"
    end
    points = tonumber(points)
    if not points then
        return nil, "points must be a number"
    end
    if not top or type(top) ~= 'string' then
        return nil, "top must be a string"
    end
    if not bottom or type(bottom) ~= 'string' then
        return nil, "bottom must be a string"
    end
    color = tonumber(color)
    if not is_int(color, 0) then
        return false, "color must be a number not less than 0"
    end
    local err = libgd.gdImageStringFTCircle(self.im, x, y, radius, textRadius,
        fillPortion, fontname, points, top, bottom, color)
    if err == nil then
        return true
    end
    return false, ffi_string(err)
end


_M.gifAnimBegin = function(self, fname, globalCM, loops)
    loops = tonumber(loops)
    if not loops then
        return false, "loops must be a number"
    end
    local data, err = self:gifAnimBeginStr(globalCM, loops)
    if not data then
        return false, err
    end
    return write_file(fname, data)
end


_M.gifAnimAdd = function(self, fname, localCM, leftOfs, topOfs, delay,
disposal, previm)
    leftOfs, topOfs = tonumber(leftOfs), tonumber(topOfs)
    if not leftOfs or not topOfs then
        return false, "leftOfs topOfs must be a number"
    end
    delay = tonumber(delay)
    if not delay then
        return false, "delay must be a number"
    end
    disposal = tonumber(disposal)
    if not disposal then
        return false, "disposal must be a number"
    end

    local data, err = self:gifAnimAddStr(localCM, leftOfs, topOfs, delay,
        disposal, previm)
    if not data then
        return false, err
    end
    return write_file(fname, data, 'ab')
end


_M.gifAnimEnd = function(self, fname)
    local data, err = _M.gifAnimEndStr()
    if not data then
        return false, err
    end
    return write_file(fname, data, 'ab')
end


_M.gifAnimEndStr = function()
    local size = util.get_int_ptr_0()
    local blob = libgd.gdImageGifAnimEndPtr(size)
    return gd_ptr_to_string(blob, size)
end


_M.gifAnimBeginStr = function(self, globalCM, loops)
    local global = gd_bool(globalCM)
    loops = tonumber(loops)
    if not loops then
        return nil, "loops must be a number"
    end
    local size = util.get_int_ptr_0()
    local blob = libgd.gdImageGifAnimBeginPtr(self.im, size, global, loops)
    return gd_ptr_to_string(blob, size)
end


_M.gifAnimAddStr = function(self, localCM, leftOfs, topOfs, delay,
disposal, previm)
    local localcm = gd_bool(localCM)
    leftOfs, topOfs = tonumber(leftOfs), tonumber(topOfs)
    if not leftOfs or not topOfs then
        return false, "leftOfs topOfs must be a number"
    end
    delay = tonumber(delay)
    if not delay then
        return false, "delay must be a number"
    end
    disposal = tonumber(disposal)
    if not disposal then
        return false, "disposal must be a number"
    end
    local size = util.get_int_ptr_0()
    local blob = libgd.gdImageGifAnimAddPtr(self.im, size, localcm, leftOfs, topOfs, delay,
        disposal, previm)
    return gd_ptr_to_string(blob, size)
end


-- Check at call time so a method saved before destroy is also guarded.
local function checked(method)
    return function(self, ...)
        if type(self) ~= "table" or self.im == nil then
            return nil, "image has been destroyed"
        end
        return method(self, ...)
    end
end


for name, method in pairs(_M) do
    if type(method) == "function" and name ~= "new" and name ~= "wrap"
        and name ~= "free" and name ~= "gifAnimEndStr"
    then
        _M[name] = checked(method)
    end
end


_M.destroy = function(self)
    if type(self) ~= "table" or self.im == nil then
        return false
    end

    local im = self.im
    local state = self._borrow_state
    local target = (state == nil or state.alive) and im or nil
    release_slot(self, "_brush", "_brush_guard", target, "brush")
    release_slot(self, "_tile", "_tile_guard", target, "tile")
    self.im = nil
    if self._owned ~= false then
        if state ~= nil then
            state.alive = false
            state.raw = nil
        end
        live_states[pointer_address(im)] = nil
        ffi_gc(im, nil)
        destroy_image(im)
    end
    return true
end


return _M
