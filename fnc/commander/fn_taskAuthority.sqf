// =====================================================================
// TASK / RETASK AUTHORITY - the ONE decision script for "may this group
// be given a task / may it be taken off the task it holds".
//
// Every task-giver asks MISSION_CORE_fnc_groupFree instead of inventing
// its own ORDER / HUNT_KEY / QUAD_MARKER busy-test, so two scripts can no
// longer disagree about whether a squad is available.
//
// THE THREE LAYERS (foot family)
//   1. DECIDE  - this file. fn_assignFootTask gives ONE task to a group that
//      has just become available (defend > hunt > SAD/quadrant by arrival
//      parity) and stamps the lock. This is the only "what task" decision.
//   2. DOMAIN RULES - one script per domain owns that domain's detail and
//      calls an action: fn_commitToBattle (defend gate/queue/cap),
//      fn_quadrantRules (quadrant staging/release/repoint). They decide HOW
//      their kind of task is run; they never claim a task themselves.
//   3. ACTION  - fn_sendCounterAttack, fn_quadrantEngage (/issueQuadrantSAD),
//      fn_localHuntSweep, fn_issueSadDuty. They only lay waypoints / move the
//      squad and never call back up to claim.
//
// THE RULES
//   1. Some groups are never retaskable: dead, AA crews, static guards and
//      squads still riding their transport truck.
//   2. A squad queued for a quadrant release is not free - it already has
//      its next task waiting.
//   3. A squad holding an AUTHORITY DUTY (hunt / quad / sad / defend) is
//      locked for retaskTimeoutMinutes from the moment it was claimed.
//      At expiry: an enemy still within retaskEnemyNearRadius of the group
//      means it is in contact - the 10-minute clock RESTARTS and it keeps
//      fighting. With nobody that close the squad becomes free.
//   4. A squad with no authority duty is free only when it is genuinely
//      idle ("" / "patrol" / "defend"). Anything else - an attack march,
//      a staged assault, the player's hunt - is owned by whoever issued it.
//
// CLAIMING stamps MISSION_CORE_TASK_KEY + MISSION_CORE_TASK_UNTIL and
// nothing else: the caller still sets MISSION_CORE_ORDER itself, so this
// never fights a task-giver over what the squad is doing.
//
// RELEASING is done by MISSION_CORE_fnc_taskAuthorityLoop below, not by
// the owner loops. The owner loops only notice that the key is gone and
// stop issuing waypoints, which is what keeps there being exactly ONE
// place that frees a group.
// =====================================================================

// An enemy within retaskEnemyNearRadius of the group's leader - the "is it
// still in contact" test that decides whether an expired task restarts or
// releases. Land/sea/air vehicles count, so a squad facing an APC is not
// freed out from under its own fight.
MISSION_CORE_fnc_enemyVeryNear = {
    params ["_grp", ["_radius", -1]];
    if (isNull _grp) exitWith { false };
    private _ldr = leader _grp;
    if (isNull _ldr) exitWith { false };
    if (_radius <= 0) then { _radius = ["retaskEnemyNearRadius", 100] call MISSION_CORE_fnc_tune; };
    private _side = side _ldr;
    private _near = false;
    {
        if (!isNull _x && { alive _x } && { side _x getFriend _side < 0.6 }) exitWith { _near = true };
    } forEach (_ldr nearEntities [["Man", "LandVehicle", "Air", "Ship"], _radius]);
    _near
};

// Does this group hold an authority duty lock that has not expired yet?
MISSION_CORE_fnc_hasLiveTaskLock = {
    params ["_grp"];
    ((_grp getVariable ["MISSION_CORE_TASK_KEY", ""]) != "") &&
    { time < (_grp getVariable ["MISSION_CORE_TASK_UNTIL", 0]) }
};

// The marker this group is fighting at: TASK_MARKER > QUAD_MARKER > DEFEND_MARKER >
// DISPATCH_MARKER > nearest cached marker to ATTACK_TARGET (within 500m).
MISSION_CORE_fnc_taskTargetMarker = {
    params ["_grp"];
    private _m = _grp getVariable ["MISSION_CORE_TASK_MARKER", ""];
    if (_m == "") then { _m = _grp getVariable ["MISSION_CORE_QUAD_MARKER", ""]; };
    if (_m == "") then { _m = _grp getVariable ["MISSION_CORE_DEFEND_MARKER", ""]; };
    if (_m == "") then { _m = _grp getVariable ["MISSION_CORE_DISPATCH_MARKER", ""]; };
    if (_m == "" && { !isNil "MISSION_CORE_fnc_getLocByPos" }) then {
        private _at = _grp getVariable ["MISSION_CORE_ATTACK_TARGET", []];
        if (_at isEqualType [] && { count _at >= 2 }) then {
            private _row = [_at] call MISSION_CORE_fnc_getLocByPos;
            if (count _row > 0 && { ((_row select 1) distance2D _at) < 500 }) then { _m = _row select 0; };
        };
    };
    _m
};

// Clear the per-duty flags that belonged to a task lock which is being released or superseded.
// DEFEND_MARKER is kept when moving off a defend task because the defend tally reads it.
MISSION_CORE_fnc_clearDutyVars = {
    params ["_grp", ["_oldKind", ""]];
    _grp setVariable ["MISSION_CORE_QUAD_MARKER", ""];
    _grp setVariable ["MISSION_CORE_QUAD_Q", -1];
    _grp setVariable ["MISSION_CORE_QUAD_TIME", 0];
    _grp setVariable ["MISSION_CORE_HUNT_KEY", ""];
    // The local-hunt registry counts squads by HUNT_LOCAL, so leaving it set would hold a
    // localHuntMaxPerMarker slot forever and quietly starve the marker of hunts.
    _grp setVariable ["MISSION_CORE_HUNT_LOCAL", false];
    _grp setVariable ["MISSION_CORE_HUNT_SOURCE", ""];
    _grp setVariable ["MISSION_CORE_HUNT_TARGET", objNull];
    _grp setVariable ["MISSION_CORE_ARRIVAL_DONE", false];
    if (_oldKind != "defend") then { _grp setVariable ["MISSION_CORE_DEFEND_MARKER", ""]; };
};

// Busy test for pickers that select by ORDER instead of calling groupFree: a squad owned by a
// rolling abstract leg, or holding a live authority duty lock, must not be re-tasked/bypassed.
MISSION_CORE_fnc_groupBusy = {
    params ["_grp"];
    if (isNull _grp) exitWith { true };
    if ((_grp getVariable ["MISSION_CORE_LEG_MARCHING", -1]) >= 0) exitWith { true };
    [_grp] call MISSION_CORE_fnc_hasLiveTaskLock
};

// LAYER 1 - may this group hold a task AT ALL? Only the hard, non-negotiable
// exclusions live here: a dead squad, a fixed emplacement, a gun battery, a
// squad still riding its truck, a squad already reserved for a quadrant release.
// Selection code (pickClosestFree etc.) must use groupFree, which is this AND
// the "is it genuinely idle / has its lock expired" test.
MISSION_CORE_fnc_groupRetaskable = {
    params ["_grp"];
    if (isNull _grp) exitWith { false };
    if ({ !isNull _x && { alive _x } } count units _grp == 0) exitWith { false };
    // BLU DEFEND-displaced squads keep their saved order/route and are restored by that path;
    // no other task-giver may pick them up or release them while they defend.
    if (!((_grp getVariable ["MISSION_CORE_DEFEND_SAVE", []]) isEqualTo [])) exitWith { false };
    if (_grp getVariable ["MISSION_CORE_AA_DEFENSE", false]) exitWith { false };
    if (_grp getVariable ["MISSION_CORE_AA_TANK", false]) exitWith { false };
    if (_grp getVariable ["MISSION_CORE_STATIC_GUARD", false]) exitWith { false };
    // Emplaced defensive assets (tower MGs, static weapons, defense vehicles, compositions) are
    // immobile or dedicated to their own position. sendCounterAttack would hand them waypoints they
    // cannot execute while reporting success, so they are never candidates for any task.
    if (_grp getVariable ["MISSION_CORE_DEFENSE_GROUP", false]) exitWith { false };
    if (_grp getVariable ["MISSION_CORE_STATIC_DEFENSE", false]) exitWith { false };
    // A gun battery holds its target marker for as long as the artillery control says so; it is
    // never a foot/armor duty and must not be put on a patrol or a hunt by the authority.
    if (_grp getVariable ["MISSION_CORE_ARTILLERY", false]) exitWith { false };
    private _ldr = leader _grp;
    if (isNull _ldr) exitWith { false };
    // A leader manning a fixed weapon cannot move to a new task.
    if (vehicle _ldr isKindOf "StaticWeapon") exitWith { false };
    // Still aboard its transport: the truck is the thing being driven, not the squad.
    if ((vehicle _ldr getVariable ["MISSION_CORE_TRUCK_ORIGIN", []]) isNotEqualTo []) exitWith { false };
    // Parked out of the world as an abstract leg mid-march: it already has its next task (materialise
    // then re-dispatch). Releasing or re-picking it here would churn a squad that is not on the map.
    if (_grp getVariable ["MISSION_CORE_ABSTRACT_CLAIMED", false]) exitWith { false };
    // Owned by a ROLLING abstract leg until its handoff (see fn_abstractLeg): the leg's arrival
    // script is its next task. Free-group pickers must not steal it mid-leg.
    if ((_grp getVariable ["MISSION_CORE_LEG_MARCHING", -1]) >= 0) exitWith { false };
    // Embarked in a boat transit, same as riding a truck: it is in transit, not available.
    if (_grp getVariable ["MISSION_CORE_BOAT_TRANSIT", false]) exitWith { false };
    // Queued for a quadrant release - its next task is already reserved.
    if ([_grp] call MISSION_CORE_fnc_isQuadrantStaged) exitWith { false };
    true
};

// LAYER 2 - is this group FREE TO BE GIVEN A NEW TASK RIGHT NOW?
// Returns a value from every branch - no exitWith inside a nested block,
// because exitWith in SQF leaves only the innermost code block and would
// drop the function's return value on the floor.
MISSION_CORE_fnc_groupFree = {
    params ["_grp"];
    if (!([_grp] call MISSION_CORE_fnc_groupRetaskable)) exitWith { false };
    private _ok = false;
    private _key = _grp getVariable ["MISSION_CORE_TASK_KEY", ""];
    if (_key != "") then {
        private _until = _grp getVariable ["MISSION_CORE_TASK_UNTIL", 0];
        if (time >= _until) then {
            if ([_grp] call MISSION_CORE_fnc_enemyVeryNear) then {
                // In contact at the deadline: keep the task and restart the clock. Silent on
                // purpose - this fires every sweep for as long as the fight lasts.
                private _mins = ["retaskTimeoutMinutes", 10] call MISSION_CORE_fnc_tune;
                _grp setVariable ["MISSION_CORE_TASK_UNTIL", time + (_mins * 60)];
                _ok = false;
            } else {
                _ok = true;
            };
        } else {
            _ok = false;
        };
    } else {
        _ok = (_grp getVariable ["MISSION_CORE_ORDER", ""]) in ["", "patrol", "defend"];
    };
    _ok
};

// Stamp the 10-minute retask lock for one task. Idempotent: re-claiming the
// SAME key never extends the clock, so a quadrant repoint (re-eval) or a
// repeated SAD issue cannot push a squad's deadline out forever. A different
// key - a genuinely new task - always starts a fresh clock.
MISSION_CORE_fnc_claimTask = {
    params ["_grp", "_task", "_marker"];
    if (isNull _grp) exitWith { false };
    if (_task == "" || { _marker == "" }) exitWith { false };
    private _key = _task + "_" + _marker;
    private _claimed = false;
    if ((_grp getVariable ["MISSION_CORE_TASK_KEY", ""]) != _key) then {
        private _mins = ["retaskTimeoutMinutes", 10] call MISSION_CORE_fnc_tune;
        private _oldKind = _grp getVariable ["MISSION_CORE_TASK_KIND", ""];
        // A new key supersedes whatever duty the squad held: clear the old duty's flags first so
        // they cannot linger and be read by another subsystem.
        [_grp, _oldKind] call MISSION_CORE_fnc_clearDutyVars;
        _grp setVariable ["MISSION_CORE_TASK_KEY", _key];
        _grp setVariable ["MISSION_CORE_TASK_KIND", _task];
        _grp setVariable ["MISSION_CORE_TASK_MARKER", _marker];
        _grp setVariable ["MISSION_CORE_TASK_UNTIL", time + (_mins * 60)];
        _claimed = true;
        diag_log format ["TASK: %1 claimed %2 on %3 (lock %4min)", groupId _grp, _task, _marker, _mins];
    };
    _claimed
};

// Give the group back. Duty squads (hunt / quadrant / SAD / defend) are returned
// to a patrol; a squad that was merely claimed while marching keeps its waypoints
// and carries on, only now free to be picked up by a new task. Either way the
// arrival latch is re-armed so the next dispatch gets fresh arrival tasking.
// _patrol = false lets the authority clear the lock WITHOUT laying patrol
// waypoints first, so it can immediately hand the freed squad to a defend task
// (the "queued defend outranks an expired hunt/SAD" path).
MISSION_CORE_fnc_releaseTask = {
    params ["_grp", ["_reason", "timeout"], ["_patrol", true]];
    if (isNull _grp) exitWith {};
    private _key = _grp getVariable ["MISSION_CORE_TASK_KEY", ""];
    if (_key == "") exitWith {};
    private _kind = _grp getVariable ["MISSION_CORE_TASK_KIND", ""];
    // Snapshot the target marker BEFORE the duty vars are cleared - the restartPatrol gate for
    // leg-spawned squads needs to know which marker this squad was fighting at.
    private _tgtMkr = [_grp] call MISSION_CORE_fnc_taskTargetMarker;
    _grp setVariable ["MISSION_CORE_TASK_KEY", ""];
    _grp setVariable ["MISSION_CORE_TASK_UNTIL", 0];
    _grp setVariable ["MISSION_CORE_TASK_KIND", ""];
    _grp setVariable ["MISSION_CORE_TASK_MARKER", ""];
    [_grp, _kind] call MISSION_CORE_fnc_clearDutyVars;
    // Clearing the defender stamp returns the squad to the free pool: it no longer counts against
    // any marker's defend cap and no longer blocks a fresh defend dispatch.
    _grp setVariable ["MISSION_CORE_DEFEND_MARKER", ""];
    _grp setVariable ["MISSION_CORE_ORDER", ""];
    // "defend" is in this list for a reason: if it were omitted a released defender
    // would keep DISPATCH_MARKER with its TASK_KIND already wiped to "", and the defend
    // gate would read that as a reinforcement permanently parked on the marker.
    if (_kind in ["hunt", "quad", "sad", "defend"]) then {
        _grp setVariable ["MISSION_CORE_DISPATCH_MARKER", ""];
        // Patrol restart refuses engage+hunt+staged groups, so everything the
        // squad was holding has already been cleared above.
        if (_patrol) then { [_grp, _tgtMkr] call MISSION_CORE_fnc_restartPatrol; };
    };
    diag_log format ["TASK: %1 released %2 (%3) - free for retasking", groupId _grp, _key, _reason];
};

// Closest free group to a point. Replaces selectRandom / first-match pickers so
// the nearest available squad always gets the job.
MISSION_CORE_fnc_pickClosestFree = {
    params ["_pool", "_pos"];
    if (isNil "_pool") exitWith { grpNull };
    if ((count _pool) == 0) exitWith { grpNull };
    private _free = _pool select { [_x] call MISSION_CORE_fnc_groupFree };
    if ((count _free) == 0) exitWith { grpNull };
    _free = [_free, [], { (leader _x) distance2D _pos }, "ASCEND"] call BIS_fnc_sortBy;
    _free select 0
};

// ---------------------------------------------------------------------
// DEFEND RULES
// A defender is only ever sent to a marker that is genuinely alone and
// genuinely being entered: enemies physically inside it, nobody alive in
// its garrison, and nobody else (reinforcement / neighbour dispatch)
// already parked on it. The authority keeps its own tally of defenders it
// sent, so those are never mistaken for a blocking dispatch.
// ---------------------------------------------------------------------

// Resolve a cached marker row to [pos, size]. Falls back cleanly when the
// marker is unknown so callers never have to nil-guard twice.
MISSION_CORE_fnc_markerPosSize = {
    params ["_markerName", ["_fallbackPos", [0, 0, 0]]];
    private _loc = [];
    if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
        private _i = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _markerName };
        if (_i >= 0) then { _loc = MISSION_CORE_CACHED_POSITIONS select _i; };
    };
    private _pos = if (count _loc > 1) then { _loc select 1 } else { _fallbackPos };
    private _size = if (count _loc > 8 && { ((_loc select 8) isEqualType []) && { count (_loc select 8) > 0 } }) then { _loc select 8 } else { [200, 200, 0] };
    [_pos, _size]
};

// How many groups the authority has already sent to this marker ON A DEFEND task.
// A defender that has ARRIVED and handed off to a local hunt/SAD/quad still counts:
// MISSION_CORE_DEFEND_MARKER is stamped at dispatch and survives the handoff, so the
// cap does not suddenly shrink (and re-send) just because the squad changed its ORDER.
MISSION_CORE_fnc_defendTally = {
    params ["_markerName"];
    private _n = 0;
    {
        if (!isNull _x &&
            { (_x getVariable ["MISSION_CORE_DISPATCH_MARKER", ""]) == _markerName } &&
            { ((_x getVariable ["MISSION_CORE_TASK_KIND", ""]) == "defend") ||
              { (_x getVariable ["MISSION_CORE_DEFEND_MARKER", ""]) == _markerName } } &&
            { { alive _x } count units _x > 0 }) then { _n = _n + 1; };
    } forEach allGroups;
    _n
};

// Has a reinforcement / neighbour dispatch / garrison group ALREADY been sent
// here? Defend senders are excluded - they are counted by defendTally instead,
// otherwise the first defender would block every defender after it. A defender
// that has already arrived and converted to a local duty is still a DEFEND
// SENDER (MISSION_CORE_DEFEND_MARKER), so it must stay excluded here too.
MISSION_CORE_fnc_markerHasDispatch = {
    params ["_markerName", ["_ignoreGrp", grpNull]];
    private _hit = false;
    {
        if (_x == _ignoreGrp) then { continue; };
        if (!isNull _x &&
            { (_x getVariable ["MISSION_CORE_DISPATCH_MARKER", ""]) == _markerName } &&
            { (_x getVariable ["MISSION_CORE_TASK_KIND", ""]) != "defend" } &&
            { (_x getVariable ["MISSION_CORE_DEFEND_MARKER", ""]) != _markerName } &&
            { { alive _x } count units _x > 0 }) exitWith { _hit = true; };
    } forEach allGroups;
    _hit
};

// Is a hostile physically inside the marker's real shape (scale 1 = the true
// footprint, not the 2x defend-gate ring)? Only players and assault-classified
// groups are considered, so a stray idle patrol never counts as "in need".
MISSION_CORE_fnc_markerEnemyInside = {
    params ["_markerName", "_ownerSide", ["_foes", []]];
    private _geom = [_markerName] call MISSION_CORE_fnc_getMarkerGeometry;
    private _pool = if (count _foes == 0) then { allUnits } else { _foes };
    private _hit = false;
    {
        if (alive _x &&
            { side _x getFriend _ownerSide < 0.6 } &&
            { [getPosATL _x, _geom, 1] call MISSION_CORE_fnc_pointInGeometry }) exitWith { _hit = true; };
    } forEach _pool;
    _hit
};

// Pick the marker this group should defend right now, or "" when nothing needs
// help. Nearest marker in need wins, so the closest free squad is sent.
MISSION_CORE_fnc_pickDefendTarget = {
    params ["_grp"];
    if (isNull _grp) exitWith { "" };
    private _ldr = leader _grp;
    if (isNull _ldr) exitWith { "" };
    private _side = side _ldr;
    if (isNil "MISSION_CORE_CONTESTED") exitWith { "" };
    if (isNil "MISSION_CORE_CACHED_POSITIONS") exitWith { "" };
    private _names = keys MISSION_CORE_CONTESTED;
    if (count _names == 0) exitWith { "" };
    // PERMANENT OWN-ZONE RULE: a squad whose own marker is contested defends ITS OWN fight - it is
    // never sent to a different contested marker, or it would vacate the zone it belongs to.
    private _ownOrigin = _grp getVariable ["MISSION_CORE_ORIGIN_MARKER", ""];
    private _ownContested = (_ownOrigin != "") && { _ownOrigin in _names };
    // The hostiles that can put a marker "in need": players plus every
    // assault-classified group's live units.
    private _foes = [];
    { if (alive _x) then { _foes pushBack _x }; } forEach allPlayers;
    {
        if (!isNull _x && { [_x] call MISSION_CORE_fnc_isAssaultClassified }) then {
            { if (alive _x) then { _foes pushBack _x }; } forEach units _x;
        };
    } forEach allGroups;
    private _gPos = getPos _ldr;
    private _best = "";
    private _bestD = 1e10;
    {
        private _m = _x;
        // 0) own-zone: if this squad's home is contested, only its home is a legal defend target.
        if (_ownContested && { _m != _ownOrigin }) then { continue; };
        // 1) nobody alive in the garrison.
        if (([_m, _side] call MISSION_CORE_fnc_countMarkerGarrison) > 0) then { continue; };
        // 2) enemies physically inside it.
        if (!([_m, _side, _foes] call MISSION_CORE_fnc_markerEnemyInside)) then { continue; };
        // 3) nobody else already dispatched there.
        if ([_m, _grp] call MISSION_CORE_fnc_markerHasDispatch) then { continue; };
        // 4) garrison slots still open.
        private _baseline = 0;
        if (!isNil "MISSION_CORE_GARRISON_BASELINE") then { _baseline = MISSION_CORE_GARRISON_BASELINE getOrDefault [_m, 0]; };
        _baseline = _baseline max 1;
        if (([_m] call MISSION_CORE_fnc_defendTally) >= _baseline) then { continue; };
        // 5) nearest to this group.
        private _i = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _m };
        if (_i < 0) then { continue; };
        private _d = _gPos distance2D ((MISSION_CORE_CACHED_POSITIONS select _i) select 1);
        if (_d < _bestD) then { _bestD = _d; _best = _m; };
    } forEach _names;
    _best
};

// Stamp a defend task and call the march executor. This is the ONLY place a
// defend task is issued; the group keeps its home ORIGIN_MARKER (never re-rooted
// to the target), so it is never registered as garrison anywhere and comes back
// to the free pool when its 10-minute lock expires.
MISSION_CORE_fnc_dispatchDefend = {
    params ["_grp", "_markerName"];
    if (isNull _grp || { _markerName == "" }) exitWith { false };
    private _ldr = leader _grp;
    if (isNull _ldr) exitWith { false };
    [_grp, "defend", _markerName] call MISSION_CORE_fnc_claimTask;
    private _ps = [_markerName, getPos _ldr] call MISSION_CORE_fnc_markerPosSize;
    _grp setVariable ["MISSION_CORE_DISPATCH_MARKER", _markerName];
    // Survives the arrival handoff: this flag is what keeps the group counted against the
    // marker's defend cap even after it converts to a local hunt / SAD / quadrant sweep.
    _grp setVariable ["MISSION_CORE_DEFEND_MARKER", _markerName];
    private _sent = [_grp, _ps select 0, _ps select 1] call MISSION_CORE_fnc_sendCounterAttack;
    if (!_sent) then {
        // The executor refused (non-combat-effective home, could not abstract a long haul, or the
        // group was already quadrant-committed). Do NOT leave a defend lock on a squad that never
        // moved: it would hold the marker's only defend slot for 10 minutes.
        [_grp, "defend-refused", false] call MISSION_CORE_fnc_releaseTask;
        diag_log format ["TASK: %1 defend dispatch to %2 refused by executor - lock released", groupId _grp, _markerName];
        false
    } else {
        diag_log format ["TASK: %1 dispatched to defend %2", groupId _grp, _markerName];
        true
    };
};

// THE ONE TASK DECISION for a foot-family group that has just become available.
// Order: defend (queued demand) > local hunt > arrival-parity SAD / quadrant.
// It stamps the lock itself, then calls the matching executor - executors never
// claim. Returns true when a task was issued.
MISSION_CORE_fnc_assignFootTask = {
    params ["_grp", ["_markerName", ""]];
    if (isNull _grp) exitWith { false };
    if (!([_grp] call MISSION_CORE_fnc_groupRetaskable)) exitWith { false };
    // ONE TASK PER GROUP. A squad already holding a NON-DEFEND lock is never re-decided here.
    // A squad arriving ON a defend task is the exception: it has reached the marker it was sent
    // to defend and now hands off to a local duty there (hunt / SAD / quadrant). Without this it
    // would be refused for the rest of its 10 minutes and just sit on the marker.
    private _curKey = _grp getVariable ["MISSION_CORE_TASK_KEY", ""];
    private _curKind = _grp getVariable ["MISSION_CORE_TASK_KIND", ""];
    if (_curKey != "" && { _curKind != "defend" }) exitWith { false };
    private _ldr = leader _grp;
    if (isNull _ldr) exitWith { false };
    if (_markerName == "") exitWith { false };
    _grp setVariable ["MISSION_CORE_ARRIVAL_DONE", true];
    // 1) DEFEND outranks every local duty. A queued defend demand is served first - but a squad
    // that is ALREADY defending must not re-select and re-dispatch itself, or it would bounce
    // between the defend order and its arrival duty forever. Use a flag, not a nested exitWith:
    // in SQF exitWith leaves only the innermost block and would drop this function's return value.
    private _handled = false;
    if (_curKind != "defend") then {
        private _def = [_grp] call MISSION_CORE_fnc_pickDefendTarget;
        if (_def != "") then {
            // If the executor refuses (non-combat marker / cannot abstract), fall through to the
            // local duty rather than leaving the squad idle holding nothing.
            _handled = [_grp, _def] call MISSION_CORE_fnc_dispatchDefend;
        };
    };
    if (_handled) exitWith { true };
    // Resolve the marker we actually arrived at.
    private _ps = [_markerName, getPos _ldr] call MISSION_CORE_fnc_markerPosSize;
    private _pos = _ps select 0;
    private _size = _ps select 1;
    private _tgt = [_ldr, 900] call MISSION_CORE_fnc_nearestVisibleTarget;
    // ARMOR (tank / APC): SAD ONLY - never a hunt, never a quadrant sweep.
    private _veh = vehicle _ldr;
    private _armor = (_veh != _ldr) && { (_veh isKindOf "Tank") || { _veh isKindOf "Wheeled_APC" } || { _veh isKindOf "Tracked_APC" } || { _veh isKindOf "APC" } };
    if (_armor) exitWith {
        [_grp, "sad", _markerName] call MISSION_CORE_fnc_claimTask;
        [_grp, _markerName, _pos, _tgt] call MISSION_CORE_fnc_issueSadDuty;
        true
    };
    // FOOT: local hunt when a slot is free and there is something visible to chase.
    private _cap = ["localHuntMaxPerMarker", 2] call MISSION_CORE_fnc_tune;
    private _live = [_markerName] call MISSION_CORE_fnc_localHuntLive;
    if ((count _live < _cap) && { !isNull _tgt }) exitWith {
        [_grp, "hunt", _markerName] call MISSION_CORE_fnc_claimTask;
        [_grp, _markerName, _pos, _size, _tgt] spawn MISSION_CORE_fnc_localHuntSweep;
        true
    };
    // QUADRANT SHARE (scare dial): the authority used to hand out quads on a fixed arrival
    // parity (every 2nd group -> SAD, every 2nd -> quad). Now the SHARE of arriving groups that
    // get a QUAD instead of a SAD scales LINEARLY with the marker's net scare score: a calm
    // marker keeps most arrivals on SAD, a hard-pressed one sweeps quadrants with (almost) every
    // arrival. A per-marker fractional accumulator spreads the share evenly without random
    // streaks. With the dial off this is exactly the old _n % 2 parity.
    private _doQuad = false;
    private _dial = -1;
    if ((["scareDialEnabled", 0] call MISSION_CORE_fnc_tune) > 0) then {
        // Cache the assessment per marker for a few seconds - arrivals often come in bursts.
        if (isNil "MISSION_CORE_SCARE_CACHE") then { MISSION_CORE_SCARE_CACHE = createHashMap; };
        private _row = MISSION_CORE_SCARE_CACHE getOrDefault [_markerName, []];
        if (((count _row) < 2) || { time >= (_row select 1) }) then {
            private _loc = [];
            if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
                private _li = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _markerName };
                if (_li >= 0) then { _loc = MISSION_CORE_CACHED_POSITIONS select _li; };
            };
            private _d = -1;
            if (count _loc > 2) then {
                private _a = [_loc, side _ldr] call MISSION_CORE_fnc_markerCombatAssessment;
                if (count _a > 3) then { _d = _a select 3; };
            };
            _row = [_d, time + 10];
            MISSION_CORE_SCARE_CACHE set [_markerName, _row];
        };
        _dial = _row select 0;
    };
    if (_dial >= 0) then {
        private _sMin = ["scareQuadShareMin", 0.25] call MISSION_CORE_fnc_tune;
        private _sMax = ["scareQuadShareMax", 1.0] call MISSION_CORE_fnc_tune;
        private _share = linearConversion [0, 1, _dial, _sMin, _sMax, true];
        _share = (_share max 0) min 1;
        if (isNil "MISSION_CORE_QUAD_SHARE_ACC") then { MISSION_CORE_QUAD_SHARE_ACC = createHashMap; };
        private _acc = (MISSION_CORE_QUAD_SHARE_ACC getOrDefault [_markerName, 0]) + _share;
        _doQuad = _acc >= 1;
        if (_doQuad) then { _acc = _acc - 1; };
        MISSION_CORE_QUAD_SHARE_ACC set [_markerName, _acc];
        private _tag = if (_doQuad) then { "QUAD" } else { "SAD" };
        diag_log format ["TASK: QUAD SHARE %1 dial=%2 share=%3 -> %4", _markerName, _dial, _share, _tag];
    } else {
        // Parity split by arrival order: even arrival -> SAD, odd -> quadrant sweep.
        if (isNil "MISSION_CORE_ARRIVAL_PARITY") then { MISSION_CORE_ARRIVAL_PARITY = createHashMap; };
        private _n = MISSION_CORE_ARRIVAL_PARITY getOrDefault [_markerName, 0];
        MISSION_CORE_ARRIVAL_PARITY set [_markerName, _n + 1];
        _doQuad = (_n % 2 == 1);
    };
    // PERMANENT RULE shared with fn_quadrantRules: outposts and light infrastructure never get a
    // quadrant sweep (and the quadrant loop will never stage/release one there - a claimed quad
    // would just be a dead lock until timeout). Fall through to SAD instead.
    if (_doQuad) then {
        private _ql = [];
        if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
            private _qi = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _markerName };
            if (_qi >= 0) then { _ql = MISSION_CORE_CACHED_POSITIONS select _qi; };
        };
        if ((count _ql > 2) && { !([_ql] call MISSION_CORE_fnc_markerAllowsQuad) }) then {
            _doQuad = false;
            diag_log format ["TASK: %1 QUAD refused - outpost/light-infrastructure marker, falling back to SAD", _markerName];
        };
    };
    if (_doQuad) then {
        // Hand to the quadrant loop: ORDER "" makes it stageable; footArrival keeps it
        // patrolling aware until a release slot opens.
        [_grp, "quad", _markerName] call MISSION_CORE_fnc_claimTask;
        _grp setVariable ["MISSION_CORE_ORDER", ""];
        [_grp, _pos, side _ldr] call MISSION_CORE_fnc_footArrival;
    } else {
        [_grp, "sad", _markerName] call MISSION_CORE_fnc_claimTask;
        [_grp, _markerName, _pos, _tgt] call MISSION_CORE_fnc_issueSadDuty;
    };
    true
};

// THE RELEASER. One loop owns every expiry: renew the lock while the squad is
// in contact, release it when it is not. Owner loops (hunt / quadrant / SAD)
// only watch for their key disappearing and stop driving the squad.
MISSION_CORE_fnc_taskAuthorityLoop = {
    if (!isNil "MISSION_CORE_TASK_AUTH_RUNNING") exitWith {};
    MISSION_CORE_TASK_AUTH_RUNNING = true;
    diag_log "AI COMMANDER: task authority loop started";
    private _mins = ["retaskTimeoutMinutes", 10] call MISSION_CORE_fnc_tune;
    while { true } do {
        sleep (8 + random 4);
        {
            private _grp = _x;
            if (isNull _grp) then { continue };
            if ((_grp getVariable ["MISSION_CORE_TASK_KEY", ""]) == "") then { continue };
            // BLU DEFEND displacement freezes the squad's saved authority state; its own restore
            // path releases the quad lock and writes the saved lock back.
            if (!((_grp getVariable ["MISSION_CORE_DEFEND_SAVE", []]) isEqualTo [])) then { continue };
            private _until = _grp getVariable ["MISSION_CORE_TASK_UNTIL", 0];
            if (time < _until) then { continue };
            // Ordinary duties keep the existing 100m leader-contact rule (enemyVeryNear). A
            // LEG-SPAWNED squad's release sends it all the way home to its provider, so it only
            // starts that walk when no enemy is still near its target marker.
            private _enemyNearTarget = false;
            if ((_grp getVariable ["MISSION_CORE_LEG_SPAWNED", false]) && { !isNull (leader _grp) }) then {
                private _tgtMkr = [_grp] call MISSION_CORE_fnc_taskTargetMarker;
                if (_tgtMkr != "") then {
                    _enemyNearTarget = [_tgtMkr, side (leader _grp)] call MISSION_CORE_fnc_markerEnemyNear;
                };
            };
            if (([_grp] call MISSION_CORE_fnc_enemyVeryNear) || { _enemyNearTarget }) then {
                // Renew silently: this repeats every sweep for the whole fight.
                _grp setVariable ["MISSION_CORE_TASK_UNTIL", time + (_mins * 60)];
            } else {
                // The lock has expired and nobody is close. A QUEUED DEFEND OUTRANKS the
                // squad's old duty: clear the lock without laying patrol waypoints, then
                // hand it straight to the defend demand. Otherwise normal release.
                private _def = [_grp] call MISSION_CORE_fnc_pickDefendTarget;
                if (_def != "") then {
                    [_grp, "timeout", false] call MISSION_CORE_fnc_releaseTask;
                    if (!([_grp, _def] call MISSION_CORE_fnc_dispatchDefend)) then {
                        // The executor refused the defend march - put the freed squad back on its
                        // patrol instead of leaving it standing with no waypoints.
                        [_grp, _def] call MISSION_CORE_fnc_restartPatrol;
                    };
                } else {
                    [_grp, "timeout"] call MISSION_CORE_fnc_releaseTask;
                };
            };
        } forEach allGroups;
    };
};
