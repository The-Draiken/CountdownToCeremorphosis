Ext.Require("Ceremorphosis_Shared.lua")
Ext.Require("Ceremorphosis_Client.lua")

Ext.Events.StatsLoaded:Subscribe(function()
    -- We patch the partial ceremorphosis passive to have an extra description that includes the changes to Ceremorphosis
    Ext.Stats.Get("TAD_PartialCeremorph").ExtraDescription = "h41a3b3756c6041f3883fcb29159b399cgea8"

end,{Once = true})