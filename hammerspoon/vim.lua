local M = {}

local VALID_ROLES = { AXTextField = true, AXTextArea = true, AXComboBox = true, AXSearchField = true }
local ZERO_WIDTH_SPACE = "\226\128\139"  -- UTF-8 encoding of U+200B (used by Google Docs as a stub)

local lastSearch = nil  -- { char, forward, inclusive } from last f/F/t/T

local function isWord(c)  return c:match("[%w_]") ~= nil end
local function isSpace(c) return c:match("[ \t\n]") ~= nil end

local function getElement()
    local el = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
    if not el then return nil end
    local role = el:attributeValue("AXRole") or ""
    if not VALID_ROLES[role] then return nil end
    local value = el:attributeValue("AXValue")
    local range = el:attributeValue("AXSelectedTextRange")
    if not value or not range then return nil end
    if value:find(ZERO_WIDTH_SPACE, 1, true) then return nil end
    return el, value, range
end

local function findLineEnd(value, pos)
    local nl = value:find("\n", pos + 1, true)
    return nl and (nl - 1) or #value
end

local function findLineStart(value, pos)
    for i = pos, 1, -1 do
        if value:sub(i, i) == "\n" then return i end
    end
    return 0
end

local function findFirstNonWS(value, lineStart)
    local line = value:sub(lineStart + 1)
    local offset = line:find("[^ \t\n]")
    if offset then return lineStart + offset - 1 end
    return lineStart
end

-- pos is 0-indexed throughout; Lua strings are 1-indexed (pos+1 = current char)

local function findNextWordStart(value, pos)
    local len = #value
    local i = pos + 1  -- 1-indexed current char
    if i > len then return pos end
    local c = value:sub(i, i)
    if isWord(c) then
        while i <= len and isWord(value:sub(i, i)) do i = i + 1 end
    elseif not isSpace(c) then
        while i <= len and not isWord(value:sub(i, i)) and not isSpace(value:sub(i, i)) do i = i + 1 end
    end
    while i <= len and isSpace(value:sub(i, i)) do i = i + 1 end
    return math.min(i - 1, len)
end

local function findWordEnd(value, pos)
    local len = #value
    local i = pos + 2  -- 1-indexed: start from char after cursor
    if i > len then return pos end
    while i <= len and isSpace(value:sub(i, i)) do i = i + 1 end
    if i > len then return len - 1 end
    local c = value:sub(i, i)
    if isWord(c) then
        while i < len and isWord(value:sub(i + 1, i + 1)) do i = i + 1 end
    elseif not isSpace(c) then
        while i < len and not isWord(value:sub(i + 1, i + 1)) and not isSpace(value:sub(i + 1, i + 1)) do
            i = i + 1
        end
    end
    return i - 1
end

local function findPrevWordStart(value, pos)
    local i = pos  -- 1-indexed char just before cursor
    if i <= 0 then return 0 end
    while i >= 1 and isSpace(value:sub(i, i)) do i = i - 1 end
    if i <= 0 then return 0 end
    local c = value:sub(i, i)
    if isWord(c) then
        while i > 1 and isWord(value:sub(i - 1, i - 1)) do i = i - 1 end
    else
        while i > 1 and not isWord(value:sub(i - 1, i - 1)) and not isSpace(value:sub(i - 1, i - 1)) do
            i = i - 1
        end
    end
    return i - 1
end

local function findWordBounds(value, pos)
    local len = #value
    local curChar = value:sub(pos + 1, pos + 1)
    local classify
    if isWord(curChar) then classify = isWord
    elseif isSpace(curChar) then classify = isSpace
    else return pos, pos + 1
    end
    local wStart = pos
    while wStart > 0 and classify(value:sub(wStart, wStart)) do wStart = wStart - 1 end
    if not classify(value:sub(wStart + 1, wStart + 1)) then wStart = wStart + 1 end
    local wEnd = pos + 1
    while wEnd <= len and classify(value:sub(wEnd + 1, wEnd + 1)) do wEnd = wEnd + 1 end
    return wStart, wEnd
end

-- Returns 0-indexed target position, or nil if char not found on the line.
local function doSearch(value, pos, char, forward, inclusive)
    local lineStart = findLineStart(value, pos)
    if lineStart > 0 then lineStart = lineStart + 1 end
    local lineEnd = findLineEnd(value, pos)
    if forward then
        for i = pos + 2, lineEnd + 1 do
            if value:sub(i, i) == char then
                return inclusive and (i - 1) or (i - 2)
            end
        end
    else
        for i = pos, lineStart + 1, -1 do
            if value:sub(i, i) == char then
                return inclusive and (i - 1) or i
            end
        end
    end
    return nil
end

-- ── cursor movement ──────────────────────────────────────────────────────────

function M.caret()
    local el, value, range = getElement()
    if not el then hs.eventtap.keyStroke({"cmd"}, "left"); return end
    local lineStartNewline = findLineStart(value, range.location)
    local lineStart = lineStartNewline == 0 and 0 or lineStartNewline
    el:setAttributeValue("AXSelectedTextRange", {location=findFirstNonWS(value, lineStart), length=0})
end

function M.shiftI() M.caret() end

function M.w()
    local el, value, range = getElement()
    if not el then hs.eventtap.keyStroke({"alt"}, "right"); return end
    el:setAttributeValue("AXSelectedTextRange", {location=findNextWordStart(value, range.location), length=0})
end

function M.e()
    local el, value, range = getElement()
    if not el then hs.eventtap.keyStroke({"alt"}, "right"); return end
    el:setAttributeValue("AXSelectedTextRange", {location=findWordEnd(value, range.location), length=0})
end

function M.b()
    local el, value, range = getElement()
    if not el then hs.eventtap.keyStroke({"alt"}, "left"); return end
    el:setAttributeValue("AXSelectedTextRange", {location=findPrevWordStart(value, range.location), length=0})
end

-- ── helpers for operators ────────────────────────────────────────────────────

local function selectWordFallback()
    hs.eventtap.keyStroke({"alt"}, "left")
    hs.eventtap.keyStroke({"alt", "shift"}, "right")
end

local function axSelect(el, loc, len)
    el:setAttributeValue("AXSelectedTextRange", {location=loc, length=len})
end

-- ── delete operators ─────────────────────────────────────────────────────────

function M.dw()
    local el, value, range = getElement()
    if not el then
        hs.eventtap.keyStroke({"alt", "shift"}, "right"); hs.eventtap.keyStroke({}, "delete"); return
    end
    local pos = range.location
    axSelect(el, pos, findNextWordStart(value, pos) - pos)
    hs.eventtap.keyStroke({}, "delete")
end

function M.de()
    local el, value, range = getElement()
    if not el then
        hs.eventtap.keyStroke({"alt", "shift"}, "right"); hs.eventtap.keyStroke({}, "delete"); return
    end
    local pos = range.location
    local wEnd = findWordEnd(value, pos)
    axSelect(el, pos, wEnd - pos + 1)
    hs.eventtap.keyStroke({}, "delete")
end

function M.db()
    local el, value, range = getElement()
    if not el then
        hs.eventtap.keyStroke({"alt", "shift"}, "left"); hs.eventtap.keyStroke({}, "delete"); return
    end
    local pos = range.location
    local prev = findPrevWordStart(value, pos)
    axSelect(el, prev, pos - prev)
    hs.eventtap.keyStroke({}, "delete")
end

-- ── yank operators ───────────────────────────────────────────────────────────

function M.yw()
    local el, value, range = getElement()
    if not el then
        hs.eventtap.keyStroke({"alt", "shift"}, "right")
        hs.eventtap.keyStroke({"cmd"}, "c")
        hs.eventtap.keyStroke({"alt"}, "left"); return
    end
    local pos = range.location
    hs.pasteboard.setContents(value:sub(pos + 1, findNextWordStart(value, pos)))
end

function M.ye()
    local el, value, range = getElement()
    if not el then
        hs.eventtap.keyStroke({"alt", "shift"}, "right")
        hs.eventtap.keyStroke({"cmd"}, "c")
        hs.eventtap.keyStroke({"alt"}, "left"); return
    end
    local pos = range.location
    hs.pasteboard.setContents(value:sub(pos + 1, findWordEnd(value, pos) + 1))
end

function M.yb()
    local el, value, range = getElement()
    if not el then
        hs.eventtap.keyStroke({"alt", "shift"}, "left")
        hs.eventtap.keyStroke({"cmd"}, "c")
        hs.eventtap.keyStroke({"alt"}, "right"); return
    end
    local pos = range.location
    local prev = findPrevWordStart(value, pos)
    hs.pasteboard.setContents(value:sub(prev + 1, pos))
end

-- ── change operators (vim_mode=0 handled by Karabiner) ──────────────────────

function M.cw() M.dw() end
function M.ce() M.de() end
function M.cb() M.db() end

-- ── inner-word operators ─────────────────────────────────────────────────────

function M.diw()
    local el, value, range = getElement()
    if not el then selectWordFallback(); hs.eventtap.keyStroke({}, "delete"); return end
    local wStart, wEnd = findWordBounds(value, range.location)
    axSelect(el, wStart, wEnd - wStart)
    hs.eventtap.keyStroke({}, "delete")
end

function M.yiw()
    local el, value, range = getElement()
    if not el then
        selectWordFallback(); hs.eventtap.keyStroke({"cmd"}, "c")
        hs.eventtap.keyStroke({"alt"}, "left"); return
    end
    local wStart, wEnd = findWordBounds(value, range.location)
    hs.pasteboard.setContents(value:sub(wStart + 1, wEnd))
end

function M.ciw() M.diw() end

function M.viw()
    local el, value, range = getElement()
    if not el then selectWordFallback(); return end
    local wStart, wEnd = findWordBounds(value, range.location)
    axSelect(el, wStart, wEnd - wStart)
end

-- ── character search ─────────────────────────────────────────────────────────

function M.charSearch(char, forward, inclusive)
    local el, value, range = getElement()
    if not el then return end
    local target = doSearch(value, range.location, char, forward, inclusive)
    if target then
        el:setAttributeValue("AXSelectedTextRange", {location=target, length=0})
    end
    lastSearch = { char=char, forward=forward, inclusive=inclusive }
end

function M.repeatSearch(sameDir)
    if not lastSearch then return end
    local el, value, range = getElement()
    if not el then return end
    local forward
    if sameDir then forward = lastSearch.forward else forward = not lastSearch.forward end
    local target = doSearch(value, range.location, lastSearch.char, forward, lastSearch.inclusive)
    if target then
        el:setAttributeValue("AXSelectedTextRange", {location=target, length=0})
    end
end

return M
