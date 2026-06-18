#!/bin/bash
set -e

mkdir -p ~/.hammerspoon
cp hammerspoon/init.lua ~/.hammerspoon/init.lua
cp hammerspoon/vim.lua  ~/.hammerspoon/vim.lua
echo "Copied to ~/.hammerspoon"
echo "Reload Hammerspoon: Cmd+Shift+R (or restart it)"
