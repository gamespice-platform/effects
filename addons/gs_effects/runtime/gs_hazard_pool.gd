class_name GSHazardPool
extends RefCounted

## Ground hazards the server simulates and announces once: puddles of acid, goo or oil that hurt whoever stands in them.
## Damage leaves through [member damage_sink]; who stands where comes from [member occupants].
## Clients hear each puddle once ([signal added], [signal ended]); nothing is sent per tick.

## A puddle appeared; the same arguments a game puts on the wire.
signal added(id: int, kind: StringName, at: Vector3, radius: float, seconds: float)
signal ended(id: int)
## Damage is owed to [param victim]; mirrors [member damage_sink] for listeners.
signal damaged(victim: Variant, amount: float, owner: int, kind: StringName)

## Callable(at: Vector3, radius: float, reach: float) -> Array of victims.
var occupants: Callable = Callable()
## Callable(victim, amount: float, owner: int, kind: StringName).
var damage_sink: Callable = Callable()
## Callable(victim) -> stable key (default: the victim itself).
var victim_key: Callable = Callable()
## Callable() -> int, so ids share a counter with a game's other hazards; empty uses an own counter.
var id_source: Callable = Callable()

## id -> {kind, at, radius, until, since, amount, owner, profile, grow, paid}
var areas: Dictionary = {}


var _next_id: int = 1
var _stood: Dictionary = {}
var _slow: Dictionary = {}
# Both, as gs-sim takes them; it edits them in place.
var _held: Array = [_stood, _slow]
var _native: Object = null
var _trails: Dictionary = {}


## Lays a puddle. [param amount] below 0 uses [member GSHazardProfile.dps] as the full rate; otherwise the full rate
## is amount times [member GSHazardProfile.amount_mult]. Evicts the oldest puddle of the owner or kind first when a cap is full.
func add(profile: GSHazardProfile, at: Vector3, now: float, owner: int = 0, amount: float = -1.0,
		radius: float = -1.0, seconds: float = -1.0) -> int:
	_enforce_caps(profile, owner)
	var id := id_source.call() as int if id_source.is_valid() else _take_id()  # perf-lint: allow dynamic_call game-supplied hook
	var r := radius if radius > 0.0 else profile.radius
	var s := seconds if seconds > 0.0 else profile.seconds
	areas[id] = {"kind": profile.kind, "at": at, "radius": r, "until": now + s, "since": now,
		"amount": amount if amount >= 0.0 else profile.dps / maxf(profile.amount_mult, 0.0001), "owner": owner,
		"profile": profile}
	added.emit(id, profile.kind, at, r, s)
	return id


## Removes a puddle early.
func remove(id: int) -> void:
	if areas.erase(id):
		ended.emit(id)


## Puddles of [param kind] now (every kind when empty).
func count(kind: StringName = &"", owner: int = -1) -> int:
	var n := 0
	for a: Dictionary in areas.values():
		if (kind == &"" or a["kind"] == kind) and (owner < 0 or int(a["owner"]) == owner):
			n += 1
	return n


## The puddle's radius at [param now]: it spreads rather than appearing whole.
func radius_at(id: int, now: float) -> float:
	if not areas.has(id):
		return 0.0
	var a: Dictionary = areas[id]
	var p: GSHazardProfile = a["profile"]
	if p.grow_seconds <= 0.0:
		return float(a["radius"])
	return float(a["radius"]) * clampf((now - float(a["since"])) / p.grow_seconds, p.start_fraction, 1.0)


## 1 until [member GSHazardProfile.fade_seconds] before the end, then falling to 0.
func alpha_of(id: int, now: float) -> float:
	if not areas.has(id):
		return 0.0
	var a: Dictionary = areas[id]
	var fade := (a["profile"] as GSHazardProfile).fade_seconds
	if fade <= 0.0:
		return 1.0
	return clampf((float(a["until"]) - now) / fade, 0.0, 1.0)


## The movement multiplier for [param key] (what [member victim_key] returns) from puddles stood in at the last tick; 1 when none.
func slow_of(key: Variant) -> float:
	return float(_slow.get(key, 1.0))


func tick(now: float, delta: float) -> void:
	if areas.is_empty() and _stood.is_empty():
		return
	if _native == null:
		_native = GSEffectsNative.make(&"GSSimHazardPool")
		if _native == null:
			return
	var said: Array = _native.tick(areas, _held, now, delta, occupants, victim_key)  # perf-lint: allow dynamic_call (gs-sim is asked by name; one call a tick)
	for i in range(0, said.size(), 5):
		var id: int = said[i]
		if said[i + 2] < 0.0:
			ended.emit(id)  # perf-lint: allow emit_in_loop one event per expired puddle
		# A handler (a death ending the round) may have removed the puddle since.
		elif areas.has(id):
			_deliver(said[i + 1], said[i + 2], said[i + 3], said[i + 4])


## Drops a puddle behind a moving [param owner] at [param pos] when it has gone [member GSHazardProfile.trail_spacing]
## since the last one and [member GSHazardProfile.trail_interval] has passed. Returns the id, or 0 when none dropped.
func trail(profile: GSHazardProfile, owner: int, pos: Vector3, now: float) -> int:
	var t: Variant = _trails.get(owner)

	if t == null:
		_trails[owner] = {"pos": pos, "time": now}  # perf-lint: allow alloc once per trail owner
	else:
		var td: Dictionary = t
		var moved: float = (td["pos"] as Vector3).distance_to(pos)
		if moved < profile.trail_spacing or now - float(td["time"]) < profile.trail_interval:
			return 0
		td["pos"] = pos
		td["time"] = now
	return add(profile, pos, now, owner, -1.0, profile.trail_radius, profile.trail_seconds)


## Forgets an owner's trail (it died or teleported), so the next step drops at once.
func end_trail(owner: int) -> void:
	_trails.erase(owner)


func clear() -> void:
	for id: int in areas.keys():
		ended.emit(id)
	areas.clear()
	_stood.clear()
	_slow.clear()
	_trails.clear()


func describe() -> Dictionary:
	return {"areas": areas.size(), "trails": _trails.size()}


func _deliver(victim: Variant, amount: float, owner: int, kind: StringName) -> void:
	if damage_sink.is_valid():
		damage_sink.call(victim, amount, owner, kind)  # perf-lint: allow dynamic_call game-supplied hook
	damaged.emit(victim, amount, owner, kind)


func _enforce_caps(profile: GSHazardProfile, owner: int) -> void:
	if profile.max_per_owner > 0:
		while count(profile.kind, owner) >= profile.max_per_owner:
			remove(_oldest(profile.kind, owner))
	if profile.global_cap > 0:
		while count(profile.kind) >= profile.global_cap:
			remove(_oldest(profile.kind, -1))


func _oldest(kind: StringName, owner: int) -> int:
	var best := -1
	for id: int in areas:
		var a: Dictionary = areas[id]
		if a["kind"] == kind and (owner < 0 or int(a["owner"]) == owner):
			if best < 0 or float(a["since"]) < float((areas[best] as Dictionary)["since"]):
				best = id
	return best


func _take_id() -> int:
	_next_id += 1
	return _next_id - 1
