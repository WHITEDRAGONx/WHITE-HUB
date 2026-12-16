-- Manual-only Merchant selling.
-- No executor introspection, callback mutation, prompt firing or synthetic clicks.
function Inventory:SellAll(_manualRequest, _onlyNames)
    return false, "Script-driven selling is disabled; use the in-game Merchant manually"
end
