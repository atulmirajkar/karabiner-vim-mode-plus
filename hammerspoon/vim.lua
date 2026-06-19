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

-- Returns (start, end) — 0-indexed inclusive — of the inner content between the
-- nearest enclosing delimiter pair around pos.
-- For quotes (open==close): simple backward/forward scan.
-- For bracket pairs: depth-tracking so nesting is handled correctly.
local function findInnerDelimiter(value, pos, open, close)
    local len = #value
    -- pos is 0-indexed; 1-indexed cursor char is pos+1

    local openPos1, closePos1  -- 1-indexed positions of the delimiter chars

    if open == close then
        -- Search backward from cursor (inclusive) for the opening quote
        for i = pos + 1, 1, -1 do
            if value:sub(i, i) == open then openPos1 = i; break end
        end
        if not openPos1 then return nil end
        -- Search forward from just after opening quote for the closing quote
        for i = openPos1 + 1, len do
            if value:sub(i, i) == close then closePos1 = i; break end
        end
    else
        -- Search backward with depth tracking for opening bracket
        local depth = 0
        for i = pos + 1, 1, -1 do
            local c = value:sub(i, i)
            if c == close then
                depth = depth + 1
            elseif c == open then
                if depth == 0 then openPos1 = i; break
                else depth = depth - 1 end
            end
        end
        if not openPos1 then return nil end
        -- Search forward with depth tracking for closing bracket
        depth = 0
        for i = openPos1 + 1, len do
            local c = value:sub(i, i)
            if c == open then
                depth = depth + 1
            elseif c == close then
                if depth == 0 then closePos1 = i; break
                else depth = depth - 1 end
            end
        end
    end

    if not openPos1 or not closePos1 then return nil end
    if openPos1 + 1 > closePos1 - 1 then return nil end  -- empty content

    -- Inner content (0-indexed): openPos1 is 1-indexed open delimiter,
    -- so inner start = openPos1 (0-indexed), inner end = closePos1-2 (0-indexed)
    return openPos1, closePos1 - 2
end

-- op: 'd'=delete, 'y'=yank, 'c'=change (vim_mode=0 by Karabiner), 'v'=visual select
function M.innerDelim(op, open, close)
    local el, value, range = getElement()
    if not el then return end
    local s, e = findInnerDelimiter(value, range.location, open, close)
    if not s then return end
    if op == 'y' then
        hs.pasteboard.setContents(value:sub(s + 1, e + 1))
    else
        el:setAttributeValue("AXSelectedTextRange", {location=s, length=e - s + 1})
        if op == 'd' or op == 'c' then hs.eventtap.keyStroke({}, "delete") end
        -- op == 'v': just select, visual_mode stays active via Karabiner state
    end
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

-- ── operator + t{char} ──────────────────────────────────────────────────────

-- op: 'd'=delete, 'y'=yank, 'c'=change (vim_mode=0 by Karabiner), 'v'=visual select
function M.operatorToChar(op, char)
    local el, value, range = getElement()
    if not el then return end
    local pos = range.location
    local target = doSearch(value, pos, char, true, false)  -- t-motion: exclusive, forward
    if not target then return end
    if op == 'y' then
        hs.pasteboard.setContents(value:sub(pos + 1, target + 1))
    else
        el:setAttributeValue("AXSelectedTextRange", {location=pos, length=target - pos + 1})
        if op == 'd' or op == 'c' then hs.eventtap.keyStroke({}, "delete") end
        -- op == 'v': just select
    end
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
