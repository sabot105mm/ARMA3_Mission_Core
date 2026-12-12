
// DEFEND RULES - the LOGIC script for "which marker needs defenders, and may one go now".
//
// The task authority (fn_taskAuthority.sqf) owns the act of giving a task. This file owns only the
// DEFEND RULES. A marker is defended only when it is genuinely alone and genuinely being entered:
//   1. enemies physically inside its real shape,
//   2. nobody alive in its garrison (countMarkerGarrison == 0),
//   3. nobody else already dispatched there (reinforcement / neighbour / garrison),
//   4. garrison slots still open (GARRISON_BASELINE minus defenders the authority already sent).
// It then picks the closest FREE group and calls the march EXECUTOR (sendCounterAttack) through
// fn_dispatchDefend. It draws no waypoint itself.
//
// Called once per contested marker per commander tick from fn_aiCommanderLoop. One group is sent
// per call; later ticks fill the remaining slots. While no group is free the marker simply waits -
// when a group's retaskTimeoutMinutes lock expires, fn_taskAuthorityLoop hands it straight to the
// queued defend demand (fn_pickDefendTarget), which is the queue.
MISSION_CORE_fnc_commitToBattle = {
    params ["_side", "_targetPos", "_targetSize", ["_radius", 4000]];
    if (isNil "MISSION_CORE_CACHED_POSITIONS") exitWith { 0 };
    // Resolve the marker we were pointed at (the loop passes its cached position).
    private _mkrName = "";
    private _mi = MISSION_CORE_CACHED_POSITIONS findIf { ((_x select 1) distance2D _targetPos) < 60 };
    if (_mi >= 0) then { _mkrName = (MISSION_CORE_CACHED_POSITIONS select _mi) select 0; };
    if (_mkrName == "") exitWith { 0 };

    // RULE 1 - enemies physically inside it. Players + assault-classified groups only, so a
    // stray idle patrol walking past never marks a marker "in need".
    private _foes = [];
    { if (alive _x) then { _foes pushBack _x }; } forEach allPlayers;
    {
        if (!isNull _x && { [_x] call MISSION_CORE_fnc_isAssaultClassified }) then {
            { if (alive _x) then { _foes pushBack _x }; } forEach units _x;
        };
    } forEach allGroups;
    if (!([_mkrName, _side, _foes] call MISSION_CORE_fnc_markerEnemyInside)) exitWith { 0 };

    // RULE 2 - nobody alive in its garrison.
    if (([_mkrName, _side] call MISSION_CORE_fnc_countMarkerGarrison) > 0) exitWith { 0 };

    // RULE 3 - nobody else already dispatched there (defend senders are counted separately,
    // so the first defender never blocks the next).
    if ([_mkrName] call MISSION_CORE_fnc_markerHasDispatch) exitWith { 0 };

    // RULE 4 - garrison slots still open.
    private _baseline = 0;
    if (!isNil "MISSION_CORE_GARRISON_BASELINE") then { _baseline = MISSION_CORE_GARRISON_BASELINE getOrDefault [_mkrName, 0]; };
    _baseline = _baseline max 1;
    if (([_mkrName] call MISSION_CORE_fnc_defendTally) >= _baseline) exitWith { 0 };

    // Pick the closest FREE group of the side that passes the snatch filter.
    private _sideVar = "MISSION_CORE_REDFOR";
    if (_side == WEST) then { _sideVar = "MISSION_CORE_BLUFOR"; };
    private _contestedKeys = if (isNil "MISSION_CORE_CONTESTED") then { [] } else { keys MISSION_CORE_CONTESTED };
    private _pool = [];
    {
        if (isNull _x) then { continue; };
        if (!(_x getVariable [_sideVar, false])) then { continue; };
        private _ldr = leader _x;
        if (isNull _ldr) then { continue; };
        if ((_ldr distance2D _targetPos) > _radius) then { continue; };
        if (!([_x] call MISSION_CORE_fnc_groupFree)) then { continue; };
        // A squad the player-hunt director committed stays on its hunt - never yank it mid-sweep.
        if ((_x getVariable ["MISSION_CORE_HUNT_KEY", ""]) != "") then { continue; };
        // A squad already released onto a quadrant sweep owns its own waypoints.
        if ((_x getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_x getVariable ["MISSION_CORE_QUAD_MARKER", ""]) != "" }) then { continue; };
        // PERMANENT OWN-ZONE RULE: a squad whose own marker is contested defends its own fight,
        // never another contested zone.
        private _origin = _x getVariable ["MISSION_CORE_ORIGIN_MARKER", ""];
        if (_origin != "" && { _origin != _mkrName } && { _origin in _contestedKeys }) then { continue; };
        // HOME GARRISON: an order-"defend" squad stays on its own marker unless that marker is the
        // one under attack. Standing patrols (order "") are what the defend chain sends.
        if ((_x getVariable ["MISSION_CORE_ORDER", ""]) == "defend" && { _origin != _mkrName }) then { continue; };
        if (!([_x, _mkrName, _targetPos] call MISSION_CORE_fnc_canSnatchGroup)) then { continue; };
        // Never spend a squad whose own home marker forbids it leaving (Factory / Powerplant /
        // Solar / Depot): sendCounterAttack would refuse the march anyway, so picking it would
        // just burn a defend slot.
        if ([_x] call MISSION_CORE_fnc_groupIsNonCombatEffective) then { continue; };
        _pool pushBack _x;
    } forEach allGroups;
    private _grp = [_pool, _targetPos] call MISSION_CORE_fnc_pickClosestFree;
    if (isNull _grp) exitWith { 0 };

    if (!([_grp, _mkrName] call MISSION_CORE_fnc_dispatchDefend)) exitWith { 0 };
    1
};
