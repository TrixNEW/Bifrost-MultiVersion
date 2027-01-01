package rnd

import "github.com/sandertv/gophertunnel/minecraft/protocol"
import native "github.com/shawtymarco/go-multiversion/data/v2259"

func Entry(name string, it native.ItemEntry) protocol.ItemEntry {
	return protocol.ItemEntry{Name: name, RuntimeID: int16(it.RuntimeID), ComponentBased: it.ComponentBased, Version: it.Version, Data: it.Data}
}

func init() {
	BitsetSizes["ActorFlags"] = protocol.EntityDataFlagCount
	Ctors["protocol.ShapeData"] = []func() any{
		func() any { return &protocol.LastShape{} },
		func() any { return &protocol.ArrowShape{} },
		func() any { return &protocol.TextShape{} },
		func() any { return &protocol.BoxShape{} },
		func() any { return &protocol.LineShape{} },
		func() any { return &protocol.SphereShape{} },
		func() any { return &protocol.CylinderShape{} },
		func() any { return &protocol.PyramidShape{} },
		func() any { return &protocol.EllipsoidShape{} },
		func() any { return &protocol.ConeShape{} },
	}
	Ctors["protocol.StackRequestAction"] = []func() any{
		func() any { return &protocol.TakeStackRequestAction{} },
		func() any { return &protocol.PlaceStackRequestAction{} },
		func() any { return &protocol.SwapStackRequestAction{} },
		func() any { return &protocol.DropStackRequestAction{} },
		func() any { return &protocol.DestroyStackRequestAction{} },
		func() any { return &protocol.ConsumeStackRequestAction{} },
		func() any { return &protocol.CreateStackRequestAction{} },
		func() any { return &protocol.LabTableCombineStackRequestAction{} },
		func() any { return &protocol.BeaconPaymentStackRequestAction{} },
		func() any { return &protocol.MineBlockStackRequestAction{} },
		func() any { return &protocol.CraftRecipeStackRequestAction{} },
		func() any { return &protocol.AutoCraftRecipeStackRequestAction{} },
		func() any { return &protocol.CraftCreativeStackRequestAction{} },
		func() any { return &protocol.CraftRecipeOptionalStackRequestAction{} },
		func() any { return &protocol.CraftGrindstoneRecipeStackRequestAction{} },
		func() any { return &protocol.CraftLoomRecipeStackRequestAction{} },
		func() any { return &protocol.CraftDiscPressStackRequestAction{} },
		func() any { return &protocol.CraftNonImplementedStackRequestAction{} },
		func() any { return &protocol.CraftResultsDeprecatedStackRequestAction{} },
	}
	Ctors["protocol.Event"] = []func() any{
		func() any { return &protocol.AchievementAwardedEvent{} },
		func() any { return &protocol.EntityInteractEvent{} },
		func() any { return &protocol.PortalBuiltEvent{} },
		func() any { return &protocol.PortalUsedEvent{} },
		func() any { return &protocol.MobKilledEvent{} },
		func() any { return &protocol.CauldronUsedEvent{} },
		func() any { return &protocol.PlayerDiedEvent{} },
		func() any { return &protocol.BossKilledEvent{} },
		func() any { return &protocol.AgentCommandEvent{} },
		func() any { return &protocol.AgentCreatedEvent{} },
		func() any { return &protocol.PatternRemovedEvent{} },
		func() any { return &protocol.SlashCommandExecutedEvent{} },
		func() any { return &protocol.FishBucketedEvent{} },
		func() any { return &protocol.MobBornEvent{} },
		func() any { return &protocol.PetDiedEvent{} },
		func() any { return &protocol.CauldronInteractEvent{} },
		func() any { return &protocol.ComposterInteractEvent{} },
		func() any { return &protocol.BellUsedEvent{} },
		func() any { return &protocol.EntityDefinitionTriggerEvent{} },
		func() any { return &protocol.RaidUpdateEvent{} },
		func() any { return &protocol.MovementAnomalyEvent{} },
		func() any { return &protocol.MovementCorrectedEvent{} },
		func() any { return &protocol.ExtractHoneyEvent{} },
		func() any { return &protocol.TargetBlockHitEvent{} },
		func() any { return &protocol.PiglinBarterEvent{} },
		func() any { return &protocol.WaxedOrUnwaxedCopperEvent{} },
		func() any { return &protocol.CodeBuilderRuntimeActionEvent{} },
		func() any { return &protocol.CodeBuilderScoreboardEvent{} },
		func() any { return &protocol.StriderRiddenInLavaInOverworldEvent{} },
		func() any { return &protocol.SneakCloseToSculkSensorEvent{} },
		func() any { return &protocol.CarefulRestorationEvent{} },
		func() any { return &protocol.ItemUsedEvent{} },
	}
	Ctors["protocol.ItemDescriptor"] = []func() any{
		func() any { return &protocol.InvalidItemDescriptor{} },
		func() any { return &protocol.DefaultItemDescriptor{} },
		func() any { return &protocol.DefaultItemDescriptor{} },
		func() any { return &protocol.MoLangItemDescriptor{} },
		func() any { return &protocol.ItemTagItemDescriptor{} },
	}
}
