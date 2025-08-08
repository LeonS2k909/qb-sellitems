Config = {}

-- Model for the ground prop (purely visual marker for the sale)
Config.DropModel = `prop_cs_package_01`

-- Default placement distance when first spawning a listing
Config.PlaceDistance = 1.5

-- 3D text draw distance for price/label
Config.DrawDistance = 25.0

-- qb-target radius for the listing
Config.TargetRadius = 1.0

-- Payment behavior: try bank if cash is not enough
Config.UseBankFallback = true

-- Sanity
Config.MinPrice = 1
Config.MinAmount = 1
