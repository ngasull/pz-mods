local mod = require("IconsInventory/mod")
local Cell = require("IconsInventory/Cell")
local CellPool = require("IconsInventory/CellPool")
local DragSelectionBox = require("IconsInventory/DragSelectionBox")
local GridLayout = require("IconsInventory/GridLayout")
local MultiSelect = require("IconsInventory/MultiSelect")
local Onboarding = require("IconsInventory/Onboarding")
local BetterContainers = require("IconsInventory/integration/BetterContainers")

local SMARTDRAG_PULL_DURATION = 250
local CLICKMOVE_GRACE_MS = 300
local LEAVE_MULTISELECT_GRACE_MS = 100

local function True()
    return true
end

-- Directly from ISInventoryPane
local function isSelectAllPossible(page)
    if not page then return false end
    if not page:isVisible() then return false end
    if page.isCollapsed then return false end
    if not page:isMouseOver() then return false end
    -- for _, v in pairs(page.inventoryPane.selected) do
    -- return true
    -- end
    return true
end

---@alias IconsInventory_IconsPane_CellDown { cell: IconsInventory_Cell, wasSelected: boolean, vx: number, vy: number  }
---@alias IconsInventory_IconsPane_MouseDown { x: number, y: number, ctrl: boolean, shift: boolean, dragStartTime: integer, focused?: IconsInventory_IconsPane_CellDown }

---@class IconsInventory_IconsPane: ISPanel
---@field player IsoPlayer
---@field parent ISInventoryPage
---@field native ISInventoryPane
---@field grid IconsInventory_GridLayout<IconsInventory_Cell>
---@field focusedCell? IconsInventory_Cell
---@field prevContainer? ItemContainer
---@field expanded table<string, boolean>
---@field pool IconsInventory_CellPool
---@field isMouseAllowed boolean
---@field joypadMode boolean
---@field beingSelected table<IconsInventory_Cell, boolean>
---@field mouseDown? IconsInventory_IconsPane_MouseDown
---@field dragSelectionBox? IconsInventory_DragSelectionBox
---@field multiSelect? IconsInventory_MultiSelect
---@field startHoverTime? integer
---@field overscrollTime integer
---@field smartDragPullRemaining integer
---@field modsHeaderHeight number
---@field logicalYScroll number
---@field _refreshedAt integer
---@field _selectedBeforeDrag? table<IconsInventory_Cell, true>
---@field _scrollBottom? true
---@field _cancelMouseUp? true
---@field _fakeX? number
---@field _fakeY? number
local IconsPane = ISPanel:derive("IconsInventory_IconsPane")
IconsPane.__index = IconsPane

function IconsPane._init()
    IconsPane.minXPadding = 20 * mod.getBaseScaling()
    IconsPane.yPadding = Cell.padding
end

---@param emptyPage ISInventoryPage
---@param native ISInventoryPane
function IconsPane.new(emptyPage, native)
    mod.init()
    local self = setmetatable(ISPanel:new(0, emptyPage:titleBarHeight(), 1, 1), IconsPane) ---@cast self -ISPanel

    self.player = getSpecificPlayer(emptyPage.player)
    self.parent = emptyPage
    self.native = native
    self.anchorBottom = true
    self.anchorLeft = true
    self.anchorRight = true
    self.anchorTop = true

    self.grid = GridLayout.new()
    self.expanded = {}
    self.pool = CellPool.new(self.player)
    self.isMouseAllowed = getNumActivePlayers() == 1 or self.player:getJoypadBind() < 0
    self.joypadMode = self.player:getJoypadBind() >= 0
    self.beingSelected = {}
    self.overscrollTime = 0
    self.modsHeaderHeight = 0
    self._refreshedAt = -1

    native.itemSortFunc = native.itemSortFunc or ISInventoryPane.itemSortByCatInc

    if self.isMouseAllowed then
        Onboarding.showIfShould(self.player)
    end

    return self
end

function IconsPane:createChildren()
    self:addScrollBars()
end

function IconsPane:refreshContainer()
    if self.native.inventory ~= self.prevContainer then
        self.prevContainer = self.native.inventory
        table.wipe(self.expanded)
        self:cleanMouseLeft() -- Ex.: cycle containers while dragging
    end

    self:bringToTop()
    self._dirty = true
end

function IconsPane:refresh()
    local vanillaItems = {}
    self.native.items = vanillaItems

    -- Matters on joypad after refreshes
    local prevFocused = self.focusedCell
    local prevRow, prevCol
    if prevFocused then
        prevRow, prevCol = prevFocused.layoutRow, prevFocused.layoutCol
    end

    self.pool:prepare()
    local cells = {}
    local hotbarCells ---@type IconsInventory_Cell[]?
    local equippedCells ---@type IconsInventory_Cell[]?
    for _, stack in ipairs(self.native.itemslist) do
        if #stack.items > 0 then -- Check that other mods don't get crazy with items (CleanUI)
            -- We work on a fully expanded backend
            self.native.collapsed[stack.name] = false
            table.insert(vanillaItems, stack)
            local category = self.pool:cell(stack.items[1], self, #vanillaItems, stack)

            if category:isCollapsable() then
                table.insert(cells, category)
            end

            for i = 2, #stack.items do
                local item = stack.items[i]
                table.insert(vanillaItems, item)

                if not category:isCollapsed() then
                    local cell = self.pool:cell(item, self, #vanillaItems, stack, category)

                    -- stack.inHotbar may also be flagged as equipped by mods
                    if cell:isInHotbar() then
                        if not hotbarCells then
                            hotbarCells = {}
                        end
                        table.insert(hotbarCells, cell)
                    elseif stack.equipped then
                        if not equippedCells then
                            equippedCells = {}
                        end
                        table.insert(equippedCells, cell)
                    else
                        table.insert(cells, cell)
                    end
                end
            end
        end
    end

    -- Display-only: the native backend keeps every cell, so indices and selection stay intact
    local hideEquipped = self.parent.onCharacter and mod.option.hideEquipped:getValue()

    local groups = {}
    if #cells > 0 then
        table.insert(groups, cells)
    end
    if hotbarCells and not hideEquipped then
        table.insert(groups, hotbarCells)
    end
    if equippedCells and not hideEquipped then
        table.insert(groups, equippedCells)
    end

    local maxWidth = self.width - 2 * IconsPane.minXPadding
    local gridWidth = math.floor(maxWidth / Cell.size)
    if self.player:getJoypadBind() ~= -1 then
        gridWidth = math.min(mod.option.maxJoypadColumns:getValue(), gridWidth) ---@cast gridWidth integer
    end

    self.grid:set(groups, gridWidth)
    -- Make sure it's an integer to avoid half-pixel renders
    self.grid.x = math.floor(0.49 + (self.width - self.grid.gridWidth * Cell.size) / 2)
    self.grid.y = self.modsHeaderHeight + IconsPane.yPadding

    -- If focusedCell is has not been forwarded (by Cell.new)
    if self.focusedCell == prevFocused then
        self:setFocusedCell(nil)
    end
    if not self.focusedCell and prevRow and prevCol then
        for i = prevCol, 1, -1 do
            local fallback = self.grid:getCellAt(prevRow, i)
            if fallback then
                self:setFocusedCell(fallback)
                break
            end
        end
    end
    if self.joypadMode and not self.focusedCell then
        self:setFocusedCell(self.grid:getCellAt(1, 1))
    end

    local scrollHeight = self.grid.y + IconsPane.yPadding - self.grid.groupSpace
    for g in ipairs(self.grid.cells) do
        scrollHeight = scrollHeight + self:groupHeight(g) + self.grid.groupSpace
    end

    self:setScrollHeight(scrollHeight)
    self.vscroll:setHeight(self.height)
    self:updateScrollbars()

    if self._scrollBottom then
        self:setYScroll(self:getScrollAreaHeight() - self:getScrollHeight())
        self._scrollBottom = nil
    end

    self.logicalYScroll = self:getYScroll()

    self._refreshedAt = getTimestampMs()
end

---@param focusedCell IconsInventory_Cell?
function IconsPane:setFocusedCell(focusedCell)
    self.focusedCell = focusedCell
    self.native.joyselection = focusedCell and focusedCell.index - 1 or nil
end

function IconsPane:isDragging()
    if not self.mouseDown then return false end

    if self.mouseDown.dragStartTime < 0 then
        local x, y = self:getMouseX(), self:getMouseY()
        if math.abs(x - self.mouseDown.x) + math.abs(y - self.mouseDown.y) > 6 * mod.getBaseScaling() then
            self.mouseDown.dragStartTime = getTimestampMs()
        else
            return false
        end
    end

    -- Tolerate clicking while moving (not confuse it with drag)
    local mayBeClicking = self.mouseDown.focused
        and self.mouseDown.focused.cell == self.focusedCell
        and getTimestampMs() - self.mouseDown.dragStartTime < CLICKMOVE_GRACE_MS

    return not mayBeClicking
end

function IconsPane:isDraggingItems()
    return self.mouseDown and self.native.dragging ~= nil and self.native.dragStarted
end

function IconsPane:areManyCellsSelected(amount)
    amount = amount or 2
    local count = 0
    for _, v in pairs(self.native.selected) do
        local cell = self.pool:get(v)
        if cell and (
                cell:isCategory() and cell:isCollapsable() and not cell:isCollapsed()
                or not cell:isCategory() and not cell.category:isCollapsed()
            )
        then
            count = count + 1
            if count >= amount then return true end
        end
    end
    return false
end

function IconsPane:renderBase()
    local isDragging = self:isDraggingItems()
    local yOffset = self.grid.y

    for g, group in ipairs(self.grid.cells) do
        local groupHeight = IconsPane.yPadding * 2 + Cell.size * math.ceil(#group / self.grid.gridWidth)
        yOffset = yOffset + groupHeight

        -- Make held items view stand out
        if #self.grid.cells > 1 and g == 1 and self.parent.onCharacter then
            local firstGroupCell = self.grid.cells[1][1]
            if not (firstGroupCell:isInEquippedGroup() or firstGroupCell:isInHotbar()) then
                self:drawRect(0, self.grid.y - IconsPane.yPadding, self.width, groupHeight - 1, 0.5, 0, 0, 0)
            end
        end

        for _, cell in ipairs(group) do
            if not (cell:isSelected() and isDragging) then
                cell:renderAt(cell:getPaneX(), cell:getPaneY())
            end
        end

        if #group > 0 and g < #self.grid.cells and #self.grid.cells[g + 1] > 0 then
            self:drawRect(0, yOffset - IconsPane.yPadding, self.width, 1, 0.2, 1, 1, 1)
        end
    end
end

function IconsPane:renderDragged()
    self.native.draggedItems:update()

    local draggedCells = {} ---@type IconsInventory_Cell[]
    for _, group in ipairs(self.grid.cells) do
        for _, cell in ipairs(group) do
            if cell:isSelected() then
                table.insert(draggedCells, cell)
            end
        end
    end

    local cursorOffset = -Cell.padding
    -- Deduce scroll as draw functions automatically take it into account
    local centerX = getMouseX() - self:getAbsoluteX() - self:getXScroll() + cursorOffset
    local centerY = getMouseY() - self:getAbsoluteY() - self:getYScroll() + cursorOffset
    local dragStackPad = 10
    self:suspendStencil()
    for i, cell in ipairs(draggedCells) do
        local remaining = 0
        if self.smartDragPullRemaining then
            remaining = math.max(0, (self.smartDragPullRemaining - getTimestampMs()) / SMARTDRAG_PULL_DURATION)
            remaining = remaining * remaining * remaining -- Strong easing
            if remaining == 0 then self.smartDragPullRemaining = nil end
        end

        local targetX = centerX - (i - #draggedCells / 2) * dragStackPad
        local targetY = centerY + (i - #draggedCells / 2) * dragStackPad

        local progress = 1 - remaining
        cell:renderAt(
            cell:getPaneX() * remaining + targetX * progress,
            cell:getPaneY() * remaining + targetY * progress
        )
    end
    self:resumeStencil()
end

---@return IconsInventory_Cell?, integer, integer
function IconsPane:hitTest(mx, my)
    mx = mx - self.grid.x
    my = my - self.grid.y
    if mx >= 0 and my >= 0 then
        local gridWidth = self.grid.gridWidth
        local candidateColumn = math.floor(mx / Cell.size)

        if candidateColumn < gridWidth then
            for i, group in ipairs(self.grid.cells) do
                local candidateRow = math.floor(my / Cell.size)
                local groupRowCount = math.ceil(#group / gridWidth)
                if candidateRow < groupRowCount then
                    local candidate = candidateRow * gridWidth + candidateColumn
                    if candidate < #group then
                        return group[candidate + 1], i, candidate + 1
                    else
                        return
                    end
                end
                my = my - groupRowCount * Cell.size - GridLayout.groupSpace
            end
        end
    end
end

---@param groupNumber integer
function IconsPane:groupHeight(groupNumber)
    return Cell.size * math.ceil(#self.grid.cells[groupNumber] / self.grid.gridWidth)
end

function IconsPane:setSort(itemSortFunc)
    self.native.itemSortFunc = itemSortFunc
    self.native:refreshContainer()
end

local vanilla_createMenu = ISInventoryPaneContextMenu.createMenu

local _stubContextMenu_calcXY
local function _stubContextMenu(player, isInPlayerInventory, items, _x, _y, ...)
    local x, y = _stubContextMenu_calcXY()
    return vanilla_createMenu(player, isInPlayerInventory, items, x, y, ...)
end

---@generic R
---@param calcXY fun(): number, number
---@param cb     fun(...): R
---@return R
function IconsPane.stubContextMenuXY(calcXY, cb, ...)
    _stubContextMenu_calcXY = calcXY
    ISInventoryPaneContextMenu.createMenu = _stubContextMenu
    local ok, result = pcall(cb, ...)
    ISInventoryPaneContextMenu.createMenu = vanilla_createMenu

    if ok then
        return result
    else
        error(result)
    end
end

---@param cell IconsInventory_Cell
function IconsPane:toggleExpanded(cell)
    local stackName = cell.stack.name
    self.expanded[stackName] = not self.expanded[stackName]
    self._dirty = true
end

IconsPane.sortOptions = {
    { func = ISInventoryPane.itemSortByCatInc, text = getText("IGUI_invpanel_Category") },
    {
        func = ISInventoryPane.itemSortByWeightDesc,
        text = getText("IGUI_invpanel_weight") .. " " .. getText("IGUI_invpanel_descending")
    }
}

function IconsPane:update()
    if not self.native then return end -- May happen on connecting gamepad

    -- Mouse up events can be missed (out-of-mod errors) - Properly fall back
    if self.isMouseAllowed and not self.joypadMode and not isMouseButtonDown(0) then
        self:cleanMouseLeft()
    end

    if self:isReallyVisible() then -- Avoids glitchy tooltip in game menu
        local vanilla_isReallyVisible = self.native.isReallyVisible
        self.native.isReallyVisible = True
        local ok, err = pcall(self.native.update, self.native)
        self.native.isReallyVisible = vanilla_isReallyVisible

        if not ok then error(err) end

        if self.native.toolRender then
            self.native.toolRender:setOwner(self)
        end
    end

    if isCtrlKeyDown() and isSelectAllPossible(self.parent) then
        getCore():setIsSelectingAll(true)
        if isKeyDown(Keyboard.KEY_A) then
            table.wipe(self.native.selected)
            for _, row in ipairs(self.grid.cells) do
                for _, cell in ipairs(row) do
                    if (cell:isCategory() or not cell:isCollapsable()) -- Small optimisation to skip whole category selected checks on each update tick
                        and not (cell:isInEquippedGroup() or cell:isInHotbar())
                    then
                        cell:setSelected(true)
                    end
                end
            end
        end
    else
        getCore():setIsSelectingAll(isCtrlKeyDown() and isSelectAllPossible(self:getTheOtherPage()))
    end

    if self.native.doController and self.native.toolRender and self.native.toolRender.anchorBottomLeft then
        self.native.toolRender.anchorBottomLeft.x = self:getAbsoluteX() + self.grid.x
    end

    BetterContainers.stealBetterSearch(self)
end

function IconsPane:prerender()
    if not self.native then return end -- May happen on connecting gamepad

    local containersWidth = self.parent.containerButtonPanel.width
    local y = self.y
    local controls = self.parent.controlsUI -- Mods might remove them
    -- Round target dimensions: floating point fails comparisons afterwards
    local desiredWidth = math.floor(0.49 + self.parent.width - containersWidth)
    local desiredHeight = math.floor(0.49 + 1 + self.parent.height - y
        - (controls and controls.y > y and controls.height or 0)
        - ISCollapsableWindow:resizeWidgetHeight()
    )

    if self.x ~= self.native.x then self:setX(self.native.x) end

    if self.width ~= desiredWidth then
        self:setWidth(desiredWidth)
    end
    if self.height ~= desiredHeight then
        self:setHeight(desiredHeight)
    end

    -- Vanilla (ISLootWindowContainerControls) or mods (CleanUI for appliances) may use dimensions under the hood
    self.native.width = desiredWidth
    self.native.height = desiredHeight

    if self.native.inventory:isDrawDirty() then
        self.native:refreshContainer()
    end

    if self._dirty or self._refreshedAt < mod.initAt then
        self:refresh()
        self._dirty = false
    end

    -- Render regular content

    -- See ISScrollBar.lua: they are not sure themselves
    local realVScrollWidth = self.vscroll.width - 2
    -- -2 to overlap/merge outer border
    local visibleScrollBarWidth = self:isVScrollBarVisible() and realVScrollWidth - 2 or 0
    self.vscroll:setX(self.width - realVScrollWidth)

    -- Height -1 to avoid removing controlsUI line
    self:setStencilRect(0, 0, self.width - visibleScrollBarWidth, self.height - 1)
    self:renderBase()
    if self.dragSelectionBox then self.dragSelectionBox:render() end
    self:clearStencilRect()

    if self.joypadMode then
        self:scrollContainJoypadSelection()
    end

    self:updateSmoothScrolling()
end

function IconsPane:render()
    if not self.native then return end -- May happen on connecting gamepad
    if self:isDraggingItems() then
        self:renderDragged()
    end
    self.native:updateWorldObjectHighlight()
end

function IconsPane:onMouseDown(x, y)
    if not self.isMouseAllowed then return end
    self.mouseDown = {
        x = x,
        y = y,
        ctrl = isCtrlKeyDown(),
        shift = isShiftKeyDown(),
        dragStartTime = -1,
        focused = self.focusedCell and {
            cell = self.focusedCell,
            wasSelected = self.focusedCell:isSelected(),
            vx = self.native:getMouseX(),
            vy = self.native:getMouseY(),
        },
    }

    if self.mouseDown.focused and self.mouseDown.ctrl and not self.mouseDown.shift then
        -- Init selection painting
        self.mouseDown.focused.cell:setSelected(not self.mouseDown.focused.wasSelected)
    elseif not (self.focusedCell or self.mouseDown.ctrl) then
        table.wipe(self.native.selected)
    end
end

function IconsPane:onMouseUp(x, y)
    if not self.isMouseAllowed then return end

    local wasDraggingSelection = self:isDraggingItems() and self:areManyCellsSelected()
    local handledClick = false

    if self.mouseDown and not self:isDragging() then
        handledClick = self:handleClick(self.mouseDown)
    end

    -- Handle drop from other pane
    self.native.mouseOverOption = 0
    self.native:onMouseUp(x, y)

    if self.mouseDown
        and not self.mouseDown.ctrl
        and not self.mouseDown.shift
        and not (self.multiSelect and mod.option.enableSmartDrag:getValue())
        and not handledClick
        and not wasDraggingSelection -- Do not clear aborted drags
    then
        table.wipe(self.native.selected)
    end

    self:cleanMouseLeft()
end

---@param mouseDown IconsInventory_IconsPane_MouseDown
function IconsPane:handleClick(mouseDown)
    if mouseDown.focused and mouseDown.focused.cell == self.focusedCell then
        self.native.dragging = nil

        if isShiftKeyDown() then
            self:handleQuickSend(mouseDown.focused.cell)
            return true
        elseif not isCtrlKeyDown() then
            local clickSend = mod.option.clickSend:getValue()
            local other = self:getTheOtherPage()
            if
                mouseDown.focused.cell:isCategory()
                and (clickSend == mod.option.clickSend_off or not mouseDown.focused.cell:isSelected())
            then
                self:toggleExpanded(self.focusedCell)
                return true
                -- May not be an actual good idea: interferes with click to loot
                -- elseif -- Smart mode: add to selected on click if there are already selected cells
                --     mod.option.enableSmartDrag:getValue()
                --     and not mouseDown.focused.wasSelected
                --     and self:areManyCellsSelected(1)
                -- then
                --     mouseDown.focused.cell:setSelected(true)
                --     return true
            elseif
                (clickSend == mod.option.clickSend_loot and not self.parent.onCharacter)
                or (clickSend == mod.option.clickSend_safe and not (
                    self.parent.onCharacter and other.isCollapsed
                ))
                or clickSend == mod.option.clickSend_send
            then
                self:handleQuickSend(mouseDown.focused.cell)
                other.collapseCounter = 0 -- Reset the delay before auto-closing the other window
                return true
            end
        end
    end
end

---@param cell IconsInventory_Cell
function IconsPane:handleQuickSend(cell)
    local target = self.parent.onCharacter and getPlayerLoot(self.native.player)
        or getPlayerInventory(self.native.player)
    ---@cast target - nil
    local itemsSet = {}

    if cell:isCategory() then
        for i = 2, #cell.stack.items do
            itemsSet[cell.stack.items[i]] = true
        end
    else
        itemsSet[cell.item] = true
    end

    -- Shift-Click on selection includes all of it (exclude it otherwise)
    if cell:isSelected() then
        for _, selected in pairs(self.native.selected) do
            if instanceof(selected, "InventoryItem") then
                itemsSet[selected] = true
            else
                for i = 2, #selected.items do
                    itemsSet[selected.items[i]] = true
                end
            end
        end
    end

    local items = {}
    for item in pairs(itemsSet) do
        table.insert(items, item)
    end

    self.native:transferItemsByWeight(items, target.inventory)
end

function IconsPane:onMouseMove()
    self.joypadMode = false
    self.native.mouseOverOption = 0

    if self.isMouseAllowed then
        if not self.startHoverTime then self.startHoverTime = getTimestampMs() end

        local x, y = self:getMouseX(), self:getMouseY()
        self:setFocusedCell(self:hitTest(x, y))
        if self:isDragging() then self:handleDrag(self.mouseDown) end
    end
end

function IconsPane:onMouseMoveOutside(dx, dy)
    self.joypadMode = self.player:getJoypadBind() >= 0

    if self.startHoverTime then
        self.startHoverTime = nil
        self._dirty = true
    end

    if self.isMouseAllowed then
        if not self.joypadMode then
            self:setFocusedCell(nil)
        end

        if self:isDragging() and self.mouseDown then
            self:handleDrag(self.mouseDown)
        end

        self.native:onMouseMoveOutside(dx, dy)
    end
end

---@param mouseDown IconsInventory_IconsPane_MouseDown
function IconsPane:handleDrag(mouseDown)
    -- Make linear exclusive cases (fall back) - Key modifiers have priority
    if
        mouseDown.ctrl
        and mouseDown.focused
    then
        if self.focusedCell and self.focusedCell:isSelected() ~= not mouseDown.focused.wasSelected then
            self.focusedCell:setSelected(not mouseDown.focused.wasSelected)
        end
    elseif
        mouseDown.focused
        and not mouseDown.focused.wasSelected -- Prefer dragging selected
        and (
            mouseDown.shift
            or (
                mod.option.enableSmartDrag:getValue()
                and (
                    self.focusedCell -- Prefer dragging when no focus
                    -- Tolerate leaving focus for a short time (allows ending selections after last item)
                    or (self.multiSelect and getTimestampMs() - self.multiSelect.lastFocusTime < LEAVE_MULTISELECT_GRACE_MS)
                )
            )
        )
    then
        if self:isDraggingItems() then self:cancelDragItems() end
        MultiSelect.handleDrag(self, mouseDown, mouseDown.focused)
    elseif
        mouseDown.focused
        and not self:isDraggingItems()
    then
        self:startDragItems(mouseDown.focused)
        if self.multiSelect then
            self.multiSelect:reset()
            self.smartDragPullRemaining = getTimestampMs() + SMARTDRAG_PULL_DURATION
        end
    elseif
        self.dragSelectionBox
    then
        self.dragSelectionBox:update()
    elseif
        not mouseDown.focused
        and not mouseDown.shift
    then
        self.dragSelectionBox = DragSelectionBox.new(self, mouseDown.x, mouseDown.y)
    end
end

---@param focused IconsInventory_IconsPane_CellDown
function IconsPane:startDragItems(focused)
    -- Store current selection: vanilla dragging relies on `selected`
    if not focused.wasSelected then -- If user explicitly drags selection: never store
        self._selectedBeforeDrag = {}
        for _, v in pairs(self.native.selected) do
            local cell = self.pool:get(v)
            if cell then
                self._selectedBeforeDrag[cell] = true
            end
        end
    end

    self.native.mouseOverOption = focused.cell.index
    self.native:onMouseDown(focused.vx, focused.vy)
    self.native.dragStarted = true
end

function IconsPane:cancelDragItems()
    self.smartDragPullRemaining = nil
    self.native.dragging = nil
    self.native.dragStarted = false
    self.native:onMouseUp(-1, -1)

    -- Restore previously selected *cells*
    if self._selectedBeforeDrag then
        table.wipe(self.native.selected)
        for _, group in ipairs(self.grid.cells) do
            for _, cell in ipairs(group) do
                cell:setSelected(self._selectedBeforeDrag[cell])
            end
        end
    end
end

function IconsPane:onMouseUpOutside(x, y)
    self:cleanMouseLeft()
end

function IconsPane:cleanMouseLeft()
    self.mouseDown = nil
    if self.multiSelect then
        if self:isMouseOver() then
            self.multiSelect:apply()
        else
            self.multiSelect:reset()
        end
    end
    if self.dragSelectionBox then
        self.dragSelectionBox:apply()
    end
end

function IconsPane:onRightMouseDown(x, y)
    if mod.option.enableFastRightClick:getValue() then
        return self:handleContextMenu(x, y, self.native.onRightMouseDown)
    end
end

function IconsPane:onRightMouseUp(x, y)
    if not mod.option.enableFastRightClick:getValue() then
        return self:handleContextMenu(x, y, self.native.onRightMouseUp)
    end
end

---@param x number
---@param y number
---@param nativeRightMouseCb fun()
function IconsPane:handleContextMenu(x, y, nativeRightMouseCb)
    local handled = true

    if self.focusedCell then
        self.native.mouseOverOption = self.focusedCell and self.focusedCell.index or 0
        handled = IconsPane.stubContextMenuXY(function()
            local ctxX = self:getAbsoluteX() + x
            local ctxY = self:getAbsoluteY() + y + self:getYScroll()
            return ctxX, ctxY
        end, nativeRightMouseCb, self.native, self.native:getMouseX(), self.native:getMouseY())
    else
        local context = ISContextMenu.get(
            self.native.player, self:getAbsoluteX() + x, self:getAbsoluteY() + y + self:getYScroll()
        )
        context.origin = self.parent
        context.mouseOver = 1
        setJoypadFocus(self.native.player, context)

        for _, o in ipairs(IconsPane.sortOptions) do
            local option = context:addOption(o.text, self, IconsPane.setSort, o.func)
            if self.native.itemSortFunc == o.func then
                context:setOptionChecked(option, true)
            end
        end
    end

    return handled
end

function IconsPane:onMouseDoubleClick(x, y)
    if not self.isMouseAllowed then return end

    if self.vscroll and self:isVScrollBarVisible() and self.vscroll:isMouseOver() then
        self.vscroll:onMouseDoubleClick(x - self.vscroll.x, y + self:getYScroll() - self.vscroll.y)
    elseif self.focusedCell and not self.focusedCell:isCategory() then
        self.native.previousMouseUp = self.focusedCell.index
        self.native.mouseOverOption = self.focusedCell.index
        self.native:onMouseDoubleClick(self.native:getMouseX(), self.native:getMouseY())
    end
end

function IconsPane:onMouseWheel(del)
    if not self.isMouseAllowed then return false end

    if self.parent.isCollapsed then return false end
    if self.parent:isCycleContainerKeyDown() then return false end

    -- Reminder: scroll value is negative or null in PZ UI
    local prevYScroll = self.logicalYScroll
    local yScrollLimit = math.min(0, self:getScrollAreaHeight() - self:getScrollHeight())

    self:setYScroll(prevYScroll - (del * Cell.size))

    if self.logicalYScroll ~= prevYScroll then
        -- Just reached top or bottom
        if self.logicalYScroll == 0 or self.logicalYScroll == yScrollLimit then
            self.overscrollTime = getTimeInMillis()
        end
    elseif mod.option.enableSmartScroll:getValue()
        and (del < 0 and prevYScroll == 0 or del > 0 and yScrollLimit == prevYScroll)
    then -- Top or bottom overscroll
        local time = getTimeInMillis()
        if time - self.overscrollTime > 300 then
            if del < 0 then self._scrollBottom = true end

            local prev_isCycleContainerKeyDown = self.parent.isCycleContainerKeyDown
            self.parent.isCycleContainerKeyDown = True
            pcall(self.parent.onMouseWheel, self.parent, del)
            self.parent.isCycleContainerKeyDown = prev_isCycleContainerKeyDown
        else
            self.overscrollTime = time -- Refresh it - wheel has to stop for a while
        end
    end

    return true
end

---@param y number
function IconsPane:setYScroll(y)
    local yScrollLimit = math.min(0, self:getScrollAreaHeight() - self:getScrollHeight())
    self.logicalYScroll = math.max(yScrollLimit, math.min(0, y))
end

-- Copy/Pastadapted from ISInventoryPane
function IconsPane:updateSmoothScrolling()
    local yScroll = self:getYScroll()
    local maxYScroll = self:getScrollHeight() - self:getScrollAreaHeight()
    local targetYScroll = math.min(0, math.max(-maxYScroll, self.logicalYScroll))

    local dy = targetYScroll - yScroll
    if dy == 0 or #self.native.items == 0 then return end

    local frameRateFrac = UIManager.getMillisSinceLastRender() / 33.3
    local curY
    if frameRateFrac > 1 then
        curY = yScroll + dy * math.min(1.0, math.min(1.0, frameRateFrac) * frameRateFrac)
    else
        curY = yScroll + dy * math.min(1.0, frameRateFrac)
    end
    curY = math.min(0, math.max(-maxYScroll, curY))

    if math.abs(targetYScroll - yScroll) < 0.1 then
        curY = targetYScroll
    end

    ISPanel.setYScroll(self, curY)
end

function IconsPane:scrollContainJoypadSelection()
    if self.focusedCell then
        local y = self.focusedCell:getPaneY()
        local minVisualY = IconsPane.yPadding
        local maxVisualY = self:getScrollAreaHeight() - IconsPane.yPadding - Cell.size

        if y + self.logicalYScroll < minVisualY then
            self:setYScroll(-(y - minVisualY))
        elseif y + self.logicalYScroll > maxVisualY then
            self:setYScroll(-(y - maxVisualY))
        end
    end
end

---@return IconsInventory_PageOverride
function IconsPane:getTheOtherPage()
    local page = self.parent
    return page.onCharacter and getPlayerLoot(page.player) or getPlayerInventory(page.player)
end

function IconsPane:onResize()
    ISPanel.onResize(self)
    self._dirty = true
end

return IconsPane
