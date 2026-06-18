local vim = require("vim")

hs.urlevent.bind("vim", function(_, params)
    local cmd = params["cmd"]
    if     cmd == "caret"  then vim.caret()
    elseif cmd == "shiftI" then vim.shiftI()
    elseif cmd == "diw"    then vim.diw()
    elseif cmd == "yiw"    then vim.yiw()
    elseif cmd == "ciw"    then vim.ciw()
    elseif cmd == "f"      then vim.charSearch(params["char"], true,  true)
    elseif cmd == "F"      then vim.charSearch(params["char"], false, true)
    elseif cmd == "t"      then vim.charSearch(params["char"], true,  false)
    elseif cmd == "T"      then vim.charSearch(params["char"], false, false)
    end
end)
