// =====================================================================
// BLU DEFEND - temporary displacement of BLUFOR defenders to a threatened
// WEST marker, spread SAD points around the marker, arrival hand-off to
// the quadrant sweep, and restoration of the squad's previous order/route.
//
// The pull itself stays a TEMPORARY reaction: while a hostile assault group
// is inside the 2x-scaled marker shape (fn_defendGate), nearby BLUFOR foot
// squads drop what they are doing and SAD their own spread point around the
// marker. Before overriding a squad we snapshot its previous order, route,
// group state and authority lock in MISSION_CORE_DEFEND_SAVE. Once the gate
// has been clear for bluDefendClearGrace seconds the squad gets its old
// order/route back verbatim. A new order given by the player/another system
// takes over and discards the snapshot.
//
// Outposts and light infrastructure still NEVER get quadrant sweeps
// (fn_markerAllowsQuad); arrived defenders there simply hold their spread
// SAD until the gate clears and their route is restored.
// =====================================================================

// Ring radius along a marker's real shape at a world bearing.
MISSION_CORE_fnc_markerShapeRadius = {
    params ["_geom", "_angle"];
    private _a = (_geom select 1) max 1;
    private _b = (_geom select 2) max 1;
    private _dir = _geom select 3;
    private _shape = _geom select 4;
    private _local = _angle - _dir;
    if (_shape == "RECTANGLE") then {
        private _cx = cos _local;
        private _cy = sin _local;
        private _tx = if (abs _cx > 0.0001) then { _a / (abs _cx) } else { 1e9 };
        private _ty = if (abs _cy > 0.0001) then { _b / (abs _cy) } else { 1e9 };
        (_tx min _ty) max 1
    } else {
        ([_a, _b, _angle, _dir] call MISSION_CORE_fnc_ellipseRadius) max 1
    }
};

// One of 16 fixed fan slots around the marker. Slot 0 faces the threat
// (anchor bearing), then alternates both directions in 45 degree steps on the
// inner ring; slots 8..15 are the outer ring between them. Slots are stable
// (assigned once, nearest free slot to the joining squad), so squads never
// reshuffle or cross the marker when another squad joins/leaves.
MISSION_CORE_fnc_bluDefendSlotPos = {
    params ["_markerName", "_bearing", "_slot"];
    private _geom = [_markerName] call MISSION_CORE_fnc_getMarkerGeometry;
    private _center = _geom select 0;
    private _offs = [0, -45, 45, -90, 90, -135, 135, 180, 22.5, -22.5, 67.5, -67.5, 112.5, -112.5, 157.5, -157.5];
    private _idx = _slot mod 16;
    private _outer = _slot >= 8;
    private _ang = _bearing + (_offs select _idx);
    private _shapeR = [_geom, _ang] call MISSION_CORE_fnc_markerShapeRadius;
    private _innerRatio = ["bluDefendInnerRatio", 0.68] call MISSION_CORE_fnc_tune;
    private _outerRatio = ["bluDefendOuterRatio", 0.92] call MISSION_CORE_fnc_tune;
    private _minR = ["bluDefendMinRadius", 70] call MISSION_CORE_fnc_tune;
    private _rad = if (_outer) then {
        ((_shapeR * _outerRatio) max (_minR * 1.4))
    } else {
        ((_shapeR * _innerRatio) max _minR)
    };
    private _p = _center getPos [_rad, _ang];
    [_p, _center] call MISSION_CORE_fnc_safeWaypointPos
};

// Drop every trace of a BLU DEFEND displacement from a squad (registry slot is
// cleared by the caller). Removes pending quadrant backlog rows for it and, if
// another order already took over a squad that was handed to a quadrant sweep,
// clears ONLY the quadrant lock so the new order keeps its WAY rather than
// inheriting a stale quad task. ORDER is never touched here.
MISSION_CORE_fnc_bluDefendClear = {
    params ["_grp", ["_markerName", ""]];
    if (!isNull _grp) then {
        if ((_grp getVariable ["MISSION_CORE_TASK_KIND", ""]) == "quad") then {
            _grp setVariable ["MISSION_CORE_TASK_KEY", ""];
            _grp setVariable ["MISSION_CORE_TASK_UNTIL", 0];
            _grp setVariable ["MISSION_CORE_TASK_KIND", ""];
            _grp setVariable ["MISSION_CORE_TASK_MARKER", ""];
            [_grp, "quad"] call MISSION_CORE_fnc_clearDutyVars;
        };
        _grp setVariable ["MISSION_CORE_DEFEND_SAVE", nil];
        _grp setVariable ["MISSION_CORE_BLU_DEFEND_MARKER", nil];
        _grp setVariable ["MISSION_CORE_DEFEND_SAD_POS", nil];
        _grp setVariable ["MISSION_CORE_DEFEND_SLOT", nil];
    };
    if (!isNil "MISSION_CORE_QUAD_BACKLOG" && { _markerName != "" }) then {
        MISSION_CORE_QUAD_BACKLOG = MISSION_CORE_QUAD_BACKLOG select {
            !(((_x select 0) == _markerName) && { (_x select 1) == _grp })
        };
    };
};

// Snapshot everything the displacement may mutate. Returns true when a fresh
// snapshot was stored; NEVER overwrites an existing one.
MISSION_CORE_fnc_bluDefendSnapshot = {
    params ["_grp", "_markerName"];
    if (isNull _grp) exitWith { false };
    if (!((_grp getVariable ["MISSION_CORE_DEFEND_SAVE", []]) isEqualTo [])) exitWith { false };
    private _ldr = leader _grp;
    private _wps = [];
    {
        _wps pushBack [
            waypointPosition _x,
            waypointType _x,
            waypointCombatMode _x,
            waypointSpeed _x,
            waypointBehaviour _x,
            waypointFormation _x,
            waypointCompletionRadius _x,
            waypointScript _x,
            waypointStatements _x,
            waypointTimeout _x
        ];
    } forEach (waypoints _grp);
    private _save = createHashMap;
    _save set ["marker", _markerName];
    _save set ["savedAt", time];
    _save set ["order", _grp getVariable ["MISSION_CORE_ORDER", ""]];
    _save set ["attackTarget", _grp getVariable ["MISSION_CORE_ATTACK_TARGET", []]];
    _save set ["assaultGroup", _grp getVariable ["MISSION_CORE_ASSAULT_GROUP", false]];
    _save set ["dispatchMarker", _grp getVariable ["MISSION_CORE_DISPATCH_MARKER", ""]];
    _save set ["defendMarker", _grp getVariable ["MISSION_CORE_DEFEND_MARKER", ""]];
    _save set ["idle", _grp getVariable ["MISSION_CORE_IDLE", false]];
    _save set ["patrolling", _grp getVariable ["MISSION_CORE_PATROLLING", false]];
    _save set ["leaderPatrolling", if (isNull _ldr) then { false } else { _ldr getVariable ["MISSION_CORE_PATROLLING", false] }];
    _save set ["formation", formation _grp];
    _save set ["speedMode", speedMode _grp];
    // behaviour getter expects a unit (Object); the group-level setter still restores it.
    // All five group behaviours are preserved verbatim, including "STEALTH".
    _save set ["behaviour", if (isNull _ldr) then { "AWARE" } else { behaviour _ldr }];
    // Group-entity behaviour is separate from the units' behaviour: setBehaviour only sets the
    // units, while setCombatBehaviour sets the Group entity itself. Snapshot both.
    _save set ["combatBehaviour", combatBehaviour _grp];
    _save set ["combatMode", combatMode _grp];
    _save set ["curWp", currentWaypoint _grp];
    _save set ["wps", _wps];
    // Authority lock + duty flags, restored verbatim on return.
    _save set ["taskKey", _grp getVariable ["MISSION_CORE_TASK_KEY", ""]];
    _save set ["taskUntil", _grp getVariable ["MISSION_CORE_TASK_UNTIL", 0]];
    _save set ["taskKind", _grp getVariable ["MISSION_CORE_TASK_KIND", ""]];
    _save set ["taskMarker", _grp getVariable ["MISSION_CORE_TASK_MARKER", ""]];
    _save set ["huntKey", _grp getVariable ["MISSION_CORE_HUNT_KEY", ""]];
    _save set ["huntLocal", _grp getVariable ["MISSION_CORE_HUNT_LOCAL", false]];
    _save set ["huntSource", _grp getVariable ["MISSION_CORE_HUNT_SOURCE", ""]];
    _save set ["huntTarget", _grp getVariable ["MISSION_CORE_HUNT_TARGET", objNull]];
    _save set ["quadMarker", _grp getVariable ["MISSION_CORE_QUAD_MARKER", ""]];
    _save set ["quadQ", _grp getVariable ["MISSION_CORE_QUAD_Q", -1]];
    _save set ["quadTime", _grp getVariable ["MISSION_CORE_QUAD_TIME", 0]];
    _save set ["quadArrived", _grp getVariable ["MISSION_CORE_QUAD_ARRIVED", false]];
    _save set ["arrivalDone", _grp getVariable ["MISSION_CORE_ARRIVAL_DONE", false]];
    _grp setVariable ["MISSION_CORE_DEFEND_SAVE", _save];
    true
};

// Apply the temporary defendSpawn order: GETOUT (soft transport) then SAD at
// the squad's own spread point.
MISSION_CORE_fnc_bluDefendApply = {
    params ["_grp", "_sadPos", ["_mountedSoft", false]];
    _grp setVariable ["MISSION_CORE_ORDER", "defendSpawn"];
    _grp setVariable ["MISSION_CORE_IDLE", false];
    _grp setVariable ["MISSION_CORE_PATROLLING", false];
    if (!isNull (leader _grp)) then { leader _grp setVariable ["MISSION_CORE_PATROLLING", false]; };
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    if (_mountedSoft) then {
        private _wpU = _grp addWaypoint [_sadPos, 100];
        _wpU setWaypointType "GETOUT";
        _wpU setWaypointSpeed "FULL";
        _wpU setWaypointBehaviour "AWARE";
    };
    private _wp = _grp addWaypoint [_sadPos, 50];
    _wp setWaypointType "SAD";
    _wp setWaypointSpeed "FULL";
    _wp setWaypointBehaviour "COMBAT";
    _grp setCurrentWaypoint _wp;
    _grp setCombatMode "RED";
};

// Restore a squad's saved order/route/state. Returns true when restored, false
// when skipped (dead/discarded). Only acts while the squad is still in a
// defense-managed state (defendSpawn, or engage on the saved marker via quad).
MISSION_CORE_fnc_bluDefendRestore = {
    params ["_grp", "_markerName"];
    if (isNull _grp) exitWith { false };
    if (({ alive _x } count units _grp) == 0) exitWith {
        [_grp, _markerName] call MISSION_CORE_fnc_bluDefendClear;
        false
    };
    private _save = _grp getVariable ["MISSION_CORE_DEFEND_SAVE", []];
    if (_save isEqualTo []) exitWith {
        [_grp, _markerName] call MISSION_CORE_fnc_bluDefendClear;
        false
    };
    private _ord = _grp getVariable ["MISSION_CORE_ORDER", ""];
    private _ours = (_ord == "defendSpawn") || {
        (_ord == "engage") && { (_grp getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _markerName }
    };
    if (!_ours) exitWith {
        diag_log format ["AI COMMANDER: BLU DEFEND %1 restore skipped - current order '%2' took over", groupId _grp, _ord];
        [_grp, _markerName] call MISSION_CORE_fnc_bluDefendClear;
        false
    };
    // Release only a quadrant lock this defense produced; the saved authority
    // lock is written back below.
    if ((_grp getVariable ["MISSION_CORE_TASK_KIND", ""]) == "quad") then {
        [_grp, "blu-defend-restore", false] call MISSION_CORE_fnc_releaseTask;
    };
    // Rebuild the saved waypoint route exactly.
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    {
        _x params [
            "_pos", "_type", "_roe", "_spd", "_beh", "_form",
            "_comp", "_script", "_statements", "_timeout"
        ];
        private _wp = _grp addWaypoint [_pos, _comp];
        _wp setWaypointType _type;
        if (_roe != "") then { _wp setWaypointCombatMode _roe; };
        if (_spd != "") then { _wp setWaypointSpeed _spd; };
        if (_beh != "") then { _wp setWaypointBehaviour _beh; };
        if (_form != "") then { _wp setWaypointFormation _form; };
        _wp setWaypointCompletionRadius _comp;
        if (_script != "") then { _wp setWaypointScript _script; };
        if ((_statements isEqualType []) && { count _statements >= 2 }) then { _wp setWaypointStatements _statements; };
        if ((_timeout isEqualType []) && { count _timeout == 3 } && { ((_timeout select 0) + (_timeout select 1) + (_timeout select 2)) > 0 }) then { _wp setWaypointTimeout _timeout; };
    } forEach (_save getOrDefault ["wps", []]);
    private _wpsNow = waypoints _grp;
    if (count _wpsNow > 0) then {
        private _cur = _save getOrDefault ["curWp", 0];
        if (_cur < 0 || { _cur >= count _wpsNow }) then { _cur = 0; };
        _grp setCurrentWaypoint (_wpsNow select _cur);
    };
    // Restore group state (the route's own formation/behaviour/combat/speed).
    private _form = _save getOrDefault ["formation", "WEDGE"];
    if (_form != "") then { _grp setFormation _form; };
    _grp setSpeedMode (_save getOrDefault ["speedMode", "NORMAL"]);
    // Preserve STEALTH along with the other four group behaviours accepted by setBehaviour.
    private _savedBeh = _save getOrDefault ["behaviour", "AWARE"];
    if !(_savedBeh in ["CARELESS", "SAFE", "AWARE", "COMBAT", "STEALTH"]) then { _savedBeh = "AWARE"; };
    _grp setBehaviour _savedBeh;
    // Restore the Group entity's own combat behaviour as well (setBehaviour above only covered
    // the units). Valid values include STEALTH; skip on unavailable/ERROR.
    private _savedCBeh = _save getOrDefault ["combatBehaviour", ""];
    if (_savedCBeh in ["CARELESS", "SAFE", "AWARE", "COMBAT", "STEALTH"]) then { _grp setCombatBehaviour _savedCBeh; };
    _grp setCombatMode (_save getOrDefault ["combatMode", "YELLOW"]);
    _grp setVariable ["MISSION_CORE_IDLE", _save getOrDefault ["idle", false]];
    _grp setVariable ["MISSION_CORE_PATROLLING", _save getOrDefault ["patrolling", false]];
    if (!isNull (leader _grp)) then {
        leader _grp setVariable ["MISSION_CORE_PATROLLING", _save getOrDefault ["leaderPatrolling", false]];
    };
    _grp setVariable ["MISSION_CORE_ORDER", _save getOrDefault ["order", ""]];
    _grp setVariable ["MISSION_CORE_ATTACK_TARGET", _save getOrDefault ["attackTarget", []]];
    _grp setVariable ["MISSION_CORE_ASSAULT_GROUP", _save getOrDefault ["assaultGroup", false]];
    _grp setVariable ["MISSION_CORE_DISPATCH_MARKER", _save getOrDefault ["dispatchMarker", ""]];
    _grp setVariable ["MISSION_CORE_DEFEND_MARKER", _save getOrDefault ["defendMarker", ""]];
    // Authority lock + duty flags. A lock that was still running when the squad was pulled gets
    // the displacement time added back, so the defense detour does not silently burn its clock.
    private _savedUntil = _save getOrDefault ["taskUntil", 0];
    if (((_save getOrDefault ["taskKey", ""]) != "") && { _savedUntil > 0 }) then {
        _savedUntil = _savedUntil + ((time - (_save getOrDefault ["savedAt", time])) max 0);
    };
    _grp setVariable ["MISSION_CORE_TASK_KEY", _save getOrDefault ["taskKey", ""]];
    _grp setVariable ["MISSION_CORE_TASK_UNTIL", _savedUntil];
    _grp setVariable ["MISSION_CORE_TASK_KIND", _save getOrDefault ["taskKind", ""]];
    _grp setVariable ["MISSION_CORE_TASK_MARKER", _save getOrDefault ["taskMarker", ""]];
    _grp setVariable ["MISSION_CORE_HUNT_KEY", _save getOrDefault ["huntKey", ""]];
    _grp setVariable ["MISSION_CORE_HUNT_LOCAL", _save getOrDefault ["huntLocal", false]];
    _grp setVariable ["MISSION_CORE_HUNT_SOURCE", _save getOrDefault ["huntSource", ""]];
    _grp setVariable ["MISSION_CORE_HUNT_TARGET", _save getOrDefault ["huntTarget", objNull]];
    _grp setVariable ["MISSION_CORE_QUAD_MARKER", _save getOrDefault ["quadMarker", ""]];
    _grp setVariable ["MISSION_CORE_QUAD_Q", _save getOrDefault ["quadQ", -1]];
    _grp setVariable ["MISSION_CORE_QUAD_TIME", _save getOrDefault ["quadTime", 0]];
    _grp setVariable ["MISSION_CORE_QUAD_ARRIVED", _save getOrDefault ["quadArrived", false]];
    _grp setVariable ["MISSION_CORE_ARRIVAL_DONE", _save getOrDefault ["arrivalDone", false]];
    [_grp, _markerName] call MISSION_CORE_fnc_bluDefendClear;
    diag_log format ["AI COMMANDER: BLU DEFEND ended - %1 restored order '%2' on %3 (%4 wps)", groupId _grp, _save getOrDefault ["order", ""], _markerName, count _wpsNow];
    true
};

// Free registry slots whose squad is dead, no longer defense-managed, or was
// taken over by another order (discarding that squad's snapshot). Returns reg.
MISSION_CORE_fnc_bluDefendPrune = {
    params ["_markerName"];
    if (isNil "MISSION_CORE_BLU_DEFEND") exitWith { createHashMap };
    private _reg = MISSION_CORE_BLU_DEFEND getOrDefault [_markerName, createHashMap];
    private _slots = _reg getOrDefault ["slots", []];
    if (count _slots > 0) then {
        for "_i" from 0 to ((count _slots) - 1) do {
            private _g = _slots select _i;
            if (isNull _g) then { continue; };
            private _save = _g getVariable ["MISSION_CORE_DEFEND_SAVE", []];
            private _ord = _g getVariable ["MISSION_CORE_ORDER", ""];
            private _aliveG = ({ alive _x } count units _g) > 0;
            private _defOrder = (_ord == "defendSpawn") || {
                (_ord == "engage") && { (_g getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _markerName }
            };
            if (!_aliveG || { _save isEqualTo [] } || { !_defOrder }) then {
                if (!(_save isEqualTo [])) then {
                    if (_aliveG) then {
                        diag_log format ["AI COMMANDER: BLU DEFEND %1 no longer defending %2 (order=%3) - saved order/route discarded", groupId _g, _markerName, _ord];
                    };
                    [_g, _markerName] call MISSION_CORE_fnc_bluDefendClear;
                };
                _slots set [_i, grpNull];
            };
        };
        _reg set ["slots", _slots];
    };
    _reg
};

// Threat units: living members of hostile assault-classified groups inside
// the 2x marker shape. Used for the fan bearing and as quadrant targets.
MISSION_CORE_fnc_bluDefendThreatUnits = {
    params ["_markerName", ["_groupsPool", []]];
    private _geom = [_markerName] call MISSION_CORE_fnc_getMarkerGeometry;
    private _pool = if (count _groupsPool == 0) then { allGroups } else { _groupsPool };
    private _out = [];
    {
        private _grp = _x;
        if (isNull _grp) then { continue; };
        if (count units _grp == 0) then { continue; };
        if (side _grp getFriend WEST >= 0.6) then { continue; };
        if !([_grp] call MISSION_CORE_fnc_isAssaultClassified) then { continue; };
        {
            if (alive _x && { [getPos _x, _geom, 2] call MISSION_CORE_fnc_pointInGeometry }) then { _out pushBack _x; };
        } forEach (units _grp);
    } forEach _pool;
    _out
};

// Pull BLUFOR defenders into defendSpawn with spread SAD points and store the
// snapshot. Called for a WEST marker while its defend gate is true. Threat
// bearing is locked when the marker's defense starts, so the ring does not
// rotate every tick as the attacker moves.
MISSION_CORE_fnc_bluDefendPull = {
    params ["_markerName", "_locPos", "_importance", "_threatUnits", "_candidateDefenders"];
    if (isNil "MISSION_CORE_BLU_DEFEND") then { MISSION_CORE_BLU_DEFEND = createHashMap; };
    private _reg = MISSION_CORE_BLU_DEFEND getOrDefault [_markerName, createHashMap];
    // Prune dead/taken-over slots from the previous tick before assigning.
    [_markerName] call MISSION_CORE_fnc_bluDefendPrune;
    _reg = MISSION_CORE_BLU_DEFEND getOrDefault [_markerName, _reg];
    if ((_reg getOrDefault ["slots", []]) isEqualTo []) then {
        private _empty = [];
        for "_i" from 0 to 15 do { _empty pushBack grpNull; };
        _reg set ["slots", _empty];
    };
    _reg set ["clearSince", -1];
    // If no squad is left holding a slot (wiped / all taken over), re-anchor the ring to the
    // current threat direction when the next defenders arrive.
    private _hasHeld = ((_reg getOrDefault ["slots", []]) findIf { !isNull _x }) >= 0;
    if (!_hasHeld) then { _reg set ["hasBearing", false]; };
    if (!(_reg getOrDefault ["hasBearing", false])) then {
        private _threatPos = _locPos;
        if (count _threatUnits > 0) then {
            private _sx = 0;
            private _sy = 0;
            {
                private _p = getPos _x;
                _sx = _sx + (_p select 0);
                _sy = _sy + (_p select 1);
            } forEach _threatUnits;
            _threatPos = [_sx / (count _threatUnits), _sy / (count _threatUnits), 0];
        };
        private _bearing = if ((_locPos distance2D _threatPos) > 1) then { _locPos getDir _threatPos } else { 0 };
        _reg set ["bearing", _bearing];
        _reg set ["hasBearing", true];
    };
    MISSION_CORE_BLU_DEFEND set [_markerName, _reg];
    private _bearing = _reg getOrDefault ["bearing", 0];
    private _slots = _reg getOrDefault ["slots", []];
    // Candidates that already carry a displacement belong to this or another
    // marker's defense - only fresh squads get a slot here.
    private _fresh = (_candidateDefenders select {
        (_x getVariable ["MISSION_CORE_DEFEND_SAVE", []]) isEqualTo []
    }) select {
        (_x getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == ""
    };
    if (count _fresh == 0) exitWith {};
    _fresh = [_fresh, [], { (leader _x) distance2D _locPos }, "ASCEND"] call BIS_fnc_sortBy;
    // Pre-compute free-slot positions once.
    private _free = [];
    for "_i" from 0 to ((count _slots) - 1) do {
        if (isNull (_slots select _i)) then {
            _free pushBack [_i, [_markerName, _bearing, _i] call MISSION_CORE_fnc_bluDefendSlotPos];
        };
    };
    {
        if (count _free == 0) then { continue; };
        private _g = _x;
        private _ldr = leader _g;
        if (isNull _ldr || { !(alive _ldr) }) then { continue; };
        private _units = units _g select { alive _x };
        if (count _units == 0) then { continue; };
        // Foot only, or a soft (no mounted gun) transport that can dismount at
        // the SAD. Mounted armour/hard transport keeps its current task and is
        // left alone rather than being stranded on foot after restore.
        private _okMove = true;
        private _mountedSoft = false;
        private _v = vehicle _ldr;
        if (_v == _ldr) then {
            if (_units findIf { vehicle _x != _x } != -1) then { _okMove = false; };
        } else {
            if (([_v] call MISSION_CORE_fnc_isSoftTransport) &&
                 { !([_v] call MISSION_CORE_fnc_hasMountedGun) } &&
                 { _units findIf { vehicle _x != _v } == -1 }) then {
                _mountedSoft = true;
            } else {
                _okMove = false;
            };
        };
        if (!_okMove) then { continue; };
        // Nearest free slot to where this squad currently is.
        private _bestIdx = -1;
        private _bestSlot = -1;
        private _bestPos = [];
        private _bestD = 1e10;
        {
            private _d = (leader _g) distance2D (_x select 1);
            if (_d < _bestD) then { _bestD = _d; _bestIdx = _forEachIndex; _bestSlot = _x select 0; _bestPos = _x select 1; };
        } forEach _free;
        if (_bestSlot < 0) then { continue; };
        if !([_g, _markerName] call MISSION_CORE_fnc_bluDefendSnapshot) then { continue; };
        _g setVariable ["MISSION_CORE_BLU_DEFEND_MARKER", _markerName];
        _g setVariable ["MISSION_CORE_DEFEND_SAD_POS", _bestPos];
        _g setVariable ["MISSION_CORE_DEFEND_SLOT", _bestSlot];
        [_g, _bestPos, _mountedSoft] call MISSION_CORE_fnc_bluDefendApply;
        _slots set [_bestSlot, _g];
        _free deleteAt _bestIdx;
        diag_log format ["AI COMMANDER: BLU DEFEND %1 pulled %2 to defend (slot=%3 SAD=%4 bearing=%5) - previous order '%6' saved", _markerName, groupId _g, _bestSlot, _bestPos, round _bearing, (_g getVariable ["MISSION_CORE_DEFEND_SAVE", createHashMap]) getOrDefault ["order", "?"]];
    } forEach _fresh;
    _reg set ["slots", _slots];
};

// Defenders eligible for the quadrant sweep on this marker: arrived foot
// defendSpawn squads (at their own spread SAD point) and squads already
// sweeping this marker's quadrants.
MISSION_CORE_fnc_bluDefendQuadDefenders = {
    params ["_markerName"];
    private _out = [];
    if (isNil "MISSION_CORE_BLU_DEFEND") exitWith { _out };
    private _reg = MISSION_CORE_BLU_DEFEND getOrDefault [_markerName, createHashMap];
    private _slots = _reg getOrDefault ["slots", []];
    private _arr = ["bluDefendArrivalRadius", 65] call MISSION_CORE_fnc_tune;
    {
        if (isNull _x) then { continue; };
        if (({ alive _x } count units _x) == 0) then { continue; };
        private _ord = _x getVariable ["MISSION_CORE_ORDER", ""];
        if ((_ord == "engage") && { (_x getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _markerName }) then {
            _out pushBack _x;
        } else {
            if ((_ord == "defendSpawn") && { (_x getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == _markerName }) then {
                private _sad = _x getVariable ["MISSION_CORE_DEFEND_SAD_POS", []];
                private _ldr = leader _x;
                if (!isNull _ldr && { (vehicle _ldr) == _ldr } && { count _sad >= 2 } && { ((getPosATL _ldr) distance2D _sad) <= _arr }) then {
                    _out pushBack _x;
                };
            };
        };
    } forEach _slots;
    _out
};

// Per-tick sweep AFTER the marker loop: prunes taken-over squads, tracks the
// clear grace, and restores saved orders/routes when a saved marker's gate has
// been false for bluDefendClearGrace seconds (also when the marker is gone or
// no longer WEST, since it is then absent/false in _gateMap).
MISSION_CORE_fnc_bluDefendSweep = {
    params ["_gateMap"];
    if (isNil "MISSION_CORE_BLU_DEFEND") exitWith {};
    if (count MISSION_CORE_BLU_DEFEND == 0) exitWith {};
    private _grace = ["bluDefendClearGrace", 30] call MISSION_CORE_fnc_tune;
    private _done = [];
    private _keys = keys MISSION_CORE_BLU_DEFEND;
    {
        private _m = _x;
        private _reg = [_m] call MISSION_CORE_fnc_bluDefendPrune;
        private _gate = _gateMap getOrDefault [_m, false];
        if (_gate) then {
            _reg set ["clearSince", -1];
        } else {
            private _cs = _reg getOrDefault ["clearSince", -1];
            if (_cs < 0) then {
                _reg set ["clearSince", time];
            } else {
                if ((time - _cs) >= _grace) then {
                    private _slots = _reg getOrDefault ["slots", []];
                    private _restored = 0;
                    {
                        if (isNull _x) then { continue; };
                        if ([_x, _m] call MISSION_CORE_fnc_bluDefendRestore) then { _restored = _restored + 1; };
                    } forEach _slots;
                    // Safety net for any saved squad that references this marker
                    // but is not in its slot array (should not happen).
                    if (!isNil "MISSION_CORE_SPAWNED_GROUPS") then {
                        {
                            if (isNull _x) then { continue; };
                            if ((_x getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == _m) then {
                                if ([_x, _m] call MISSION_CORE_fnc_bluDefendRestore) then { _restored = _restored + 1; };
                            };
                        } forEach MISSION_CORE_SPAWNED_GROUPS;
                    };
                    _done pushBack _m;
                    if (_restored > 0) then {
                        diag_log format ["AI COMMANDER: BLU DEFEND %1 cleared for %2s - restored %3 squad(s)", _m, round _grace, _restored];
                    };
                };
            };
        };
    } forEach _keys;
    { MISSION_CORE_BLU_DEFEND deleteAt _x; } forEach _done;
};
