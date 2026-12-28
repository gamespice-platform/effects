class_name GSEffectsNative
extends RefCounted

## The ticks of [GSEffectManager] and [GSHazardPool] are gs-sim's. There is no script tick: without gs-sim one error says
## so, and nothing expires, pulses, bleeds out or burns.

## What [code]GSSimEffects.downed[/code] says happened to an entity.
const LEAVE := 0
const MOVED := 1
const INTERRUPTED := 2
const REVIVED := 3
const DEAD := 4

static var _told := false


## A new [param cls] of gs-sim's, or null, told once.
static func make(cls: StringName) -> Object:
	if ClassDB.class_exists(cls):
		return ClassDB.instantiate(cls)
	if not _told:
		_told = true
		push_error("gs-effects needs GameSpice Sim (%s): effects, revives and hazards do not advance" % cls)
	return null
