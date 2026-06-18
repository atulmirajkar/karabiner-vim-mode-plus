local M = {}

local VALID_ROLES = { AXTextField = true, AXTextArea = true, AXComboBox = true, AXSearchField = true }
local ZERO_WIDTH_SPACE = "\226\128\139"  -- UTF-8 encoding of U+200B (used by Google Docs as a stub)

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

-- Returns 0-indexed exclusive end of the current line (position of \n, or #value).
local function findLineEnd(value, pos)
    local nl = value:find("\n", pos + 1, true)
    return nl and (nl - 1) or #value
end

-- Returns 0-indexed position of the first char after the newline that starts
-- the current line (or 0 if cursor is on the first line).
local function findLineStart(value, pos)
    for i = pos, 1, -1 do
        if value:sub(i, i) == "\n" then
            return i  -- char after \n is at i+1, but we return i so caller adds 1
        end
    end
    return 0
end

-- Returns 0-indexed position of first non-whitespace char on the line,
-- starting the search at lineStart (0-indexed).
local function findFirstNonWS(value, lineStart)
    local line = value:sub(lineStart + 1)
    local offset = line:find("[^ \t\n]")
    if offset then
        return lineStart + offset - 1
    end
    return lineStart
end

-- Returns (wordStart, wordEnd) as 0-indexed inclusive positions of the
-- "inner word" under the cursor (Vim's iw: word chars or whitespace span).
local function findWordBounds(value, pos)
    local len = #value
    -- pos is 0-indexed; Lua strings are 1-indexed
    local curChar = value:sub(pos + 1, pos + 1)

    local function isWord(c) return c:match("[%w_]") ~= nil end
    local function isSpace(c) return c:match("[ \t]") ~= nil end

    local classify
    if isWord(curChar) then
        classify = isWord
    elseif isSpace(curChar) then
        classify = isSpace
    else
        -- punctuation/other: treat as single character
        return pos, pos + 1
    end

    local wStart = pos
    while wStart > 0 and classify(value:sub(wStart, wStart)) do
        wStart = wStart - 1
    end
    if not classify(value:sub(wStart + 1, wStart + 1)) then
        wStart = wStart + 1
    end

    local wEnd = pos + 1
    while wEnd <= len and classify(value:sub(wEnd + 1, wEnd + 1)) do
        wEnd = wEnd + 1
    end

    return wStart, wEnd
end

function M.caret()
    local el, value, range = getElement()
    if not el then
        hs.eventtap.keyStroke({"cmd"}, "left")
        return
    end
    local lineStartNewline = findLineStart(value, range.location)
    local lineStart = lineStartNewline == 0 and 0 or lineStartNewline
    local target = findFirstNonWS(value, lineStart)
    el:setAttributeValue("AXSelectedTextRange", {location=target, length=0})
end

-- vim_mode=0 is handled by Karabiner in the same to[] block that fires the URL
function M.shiftI()
    M.caret()
end

-- Fallback for editors that don't expose AXValue (e.g. Google Docs canvas).
-- Uses option+left to jump to word start, then option+shift+right to select it.
local function selectWordFallback()
    hs.eventtap.keyStroke({"alt"}, "left")
    hs.eventtap.keyStroke({"alt", "shift"}, "right")
end

function M.diw()
    local el, value, range = getElement()
    if not el then
        selectWordFallback()
        hs.eventtap.keyStroke({}, "delete")
        return
    end
    local wStart, wEnd = findWordBounds(value, range.location)
    el:setAttributeValue("AXSelectedTextRange", {location=wStart, length=wEnd - wStart})
    hs.eventtap.keyStroke({}, "delete")
end

function M.yiw()
    local el, value, range = getElement()
    if not el then
        selectWordFallback()
        hs.eventtap.keyStroke({"cmd"}, "c")
        hs.eventtap.keyStroke({"alt"}, "left")  -- move back to word start
        return
    end
    local wStart, wEnd = findWordBounds(value, range.location)
    local word = value:sub(wStart + 1, wEnd)
    hs.pasteboard.setContents(word)
end

-- vim_mode=0 is handled by Karabiner in the same to[] block that fires the URL
function M.ciw()
    M.diw()
end

-- Character search on the current line.
-- Karabiner detects the full f/F/t/T + char sequence and passes char via URL params.
-- forward=true: f/t (search right); forward=false: F/T (search left)
-- inclusive=true: f/F (land on char); inclusive=false: t/T (land before/after char)
function M.charSearch(char, forward, inclusive)
    print(string.format("[vim] charSearch: char=%q forward=%s inclusive=%s", tostring(char), tostring(forward), tostring(inclusive)))

    local el, value, range = getElement()
    if not el then
        print("[vim] charSearch: no element (AX unavailable)")
        return
    end

    local pos = range.location
    local lineStart = findLineStart(value, pos)
    if lineStart > 0 then lineStart = lineStart + 1 end  -- step past the \n
    local lineEnd = findLineEnd(value, pos)

    print(string.format("[vim] charSearch: pos=%d lineStart=%d lineEnd=%d line=%q",
        pos, lineStart, lineEnd, value:sub(lineStart + 1, lineEnd)))

    local target

    if forward then
        for i = pos + 2, lineEnd + 1 do
            if value:sub(i, i) == char then
                target = inclusive and (i - 1) or (i - 2)
                break
            end
        end
    else
        for i = pos, lineStart + 1, -1 do
            if value:sub(i, i) == char then
                target = inclusive and (i - 1) or i
                break
            end
        end
    end

    print(string.format("[vim] charSearch: target=%s", tostring(target)))

    if target then
        el:setAttributeValue("AXSelectedTextRange", {location=target, length=0})
    end
end

return M
