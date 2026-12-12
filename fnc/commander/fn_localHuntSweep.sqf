// LOCAL HUNT - the arrival duty for a FOOT squad that reached a contested marker with a visible
// enemy present. Rules (permanent):
//   - NEVER a vehicle. The squad walks; if it somehow arrived mounted it dismounts at once.
//   - Bounded search around the contested marker (no 10-point extrapolated chain - that is the
//     strategic player-hunt's sweep).
//   - At most localHuntMaxPerMarker local hunts per marker (enforced by the caller).
//   - Runs until the task authority releases the claim (retaskTimeoutMinutes, renewed whenever an
//     enemy is inside retaskEnemyNearRadius), which is the same rule every other duty follows.
// Real re-sightings publish shared intel and repoint quadrant sweeps onto the fresh position, exactly
// like the strategic hunt.

// Registry of live local hunts fielded for one marker. Pruned on read.
if (isNil "MISSION_CORE_LOCAL_HUNTS") then { MISSION_CORE_LOCAL_HUNTS = createHashMap; };
MISSION_CORE_fnc_localHuntLive = {
    params ["_marker"];
    if (isNil "MISSION_CORE_LOCAL_HUNTS") then { MISSION_CORE_LOCAL_HUNTS = createHashMap; };
    private _list = MISSION_CORE_LOCAL_HUNTS getOrDefault [_marker, []];
    private _live = [];
    {
        private _g = _x;
        if (!isNull _g && { (_g getVariable ["MISSION_CORE_HUNT_LOCAL", false]) }) then {
            private _alive = 0;
            { if (!isNull _x && { alive _x }) then { _alive = _alive + 1; }; } forEach (units _g);
            if (_alive > 0) then { _live pushBack _g; };
        };
    } forEach _list;
    if (count _live > 0) then { MISSION_CORE_LOCAL_HUNTS set [_marker, _live]; } else { MISSION_CORE_LOCAL_HUNTS deleteAt _marker; };
    _live
};

MISSION_CORE_fnc_localHuntSweep = {
    params ["_grp", "_markerName", "_pos", ["_size", [200, 200, 0]], ["_target", objNull]];
    if (isNull _grp || { _markerName == "" }) exitWith {};
    private _ldr = leader _grp;
    if (isNull _ldr) exitWith {};
    // Register + stamp ownership BEFORE anything can re-task it.
    private _list = [_markerName] call MISSION_CORE_fnc_localHuntLive;
    if !(_grp in _list) then { _list pushBack _grp; };
    MISSION_CORE_LOCAL_HUNTS set [_markerName, _list];
    _grp setVariable ["MISSION_CORE_ORDER", "hunt"];
    _grp setVariable ["MISSION_CORE_HUNT_LOCAL", true];
    _grp setVariable ["MISSION_CORE_HUNT_KEY", "local_" + _markerName];
    _grp setVariable ["MISSION_CORE_HUNT_SOURCE", _markerName];
    _grp setVariable ["MISSION_CORE_HUNT_TARGET", _target];
    _grp setVariable ["MISSION_CORE_IDLE", false];
    _grp setVariable ["MISSION_CORE_PATROLLING", false];
    _grp setVariable ["MISSION_CORE_DISPATCH_MARKER", _markerName];
    // The task authority owns the clock now: this hunt runs until it releases us, renewing the
    // lock whenever we are in contact and freeing the squad once nobody is within
    // retaskEnemyNearRadius. localHuntMinutes is only the FIRST lock, identical to every task.
    // The authority has ALREADY claimed this hunt before calling us; this is the action.
    private _key = "hunt_" + _markerName;
    // NEVER a vehicle: dismount if mounted.
    private _veh = vehicle _ldr;
    if (_veh != _ldr) then {
        _veh lock false;
        { if (vehicle _x == _veh) then { unassignVehicle _x; _x leaveVehicle _veh; [_x] orderGetIn false; } } forEach (crew _veh);
        sleep 0.5;
        _veh lockCargo true;
    };
    _grp setCombatMode "RED";
    _grp setBehaviour "AWARE";
    _grp setSpeedMode "NORMAL";
    _grp setFormation "WEDGE";
    (leader _grp) addEventHandler ["Killed", { _this call MISSION_CORE_fnc_huntLeaderTorch; }];
    private _radius = ["localHuntRadius", 250] call MISSION_CORE_fnc_tune;
    private _pkey = if (!isNull _target && { isPlayer _target }) then { str _target } else { "" };
    diag_log format ["AI COMMANDER: LOCALHUNT %1 deployed from %2 (radius %3m, %4min lock)", groupId _grp, _markerName, round _radius, ["retaskTimeoutMinutes", 10] call MISSION_CORE_fnc_tune];

    // Exits as soon as the authority releases us (TASK_KEY cleared) or re-tasks us (TASK_KEY
    // changed) - this loop never frees the squad itself.
    while { (_grp getVariable ["MISSION_CORE_TASK_KEY", ""]) == _key
         && { !isNull _grp }
         && { { !isNull _x && { alive _x } } count units _grp > 0 } } do {
        // Clear any houses in the search area so a hiding player is not walked past.
        [_grp, getPos (leader _grp)] call MISSION_CORE_fnc_huntClearBuildings;
        // Bounded zig-zag around the marker (the sector the fight is in).
        [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
        for "_i" from 1 to 4 do {
            private _ang = random 360;
            private _out = (0.4 + random 0.6) * _radius;
            private _wpPos = [(_pos select 0) + _out * cos _ang, (_pos select 1) + _out * sin _ang, 0];
            _wpPos = [_wpPos, _pos] call MISSION_CORE_fnc_safeWaypointPos;
            private _wp = _grp addWaypoint [_wpPos, 30];
            _wp setWaypointType "MOVE";
            _wp setWaypointSpeed "NORMAL";
            _wp setWaypointBehaviour "AWARE";
        };
        private _cyc = _grp addWaypoint [_pos, 0];
        _cyc setWaypointType "CYCLE";
        _cyc setWaypointSpeed "NORMAL";
        _cyc setWaypointBehaviour "AWARE";
        private _wps = waypoints _grp;
        if (count _wps > 0) then { _grp setCurrentWaypoint (_wps select 0); };

        // Watch this leg for a REAL sighting.
        private _legEnd = time + 20;
        while { time < _legEnd
             && { (_grp getVariable ["MISSION_CORE_TASK_KEY", ""]) == _key }
             && { !isNull _grp }
             && { { !isNull _x && { alive _x } } count units _grp > 0 } } do {
            sleep 3;
            private _ldrS = leader _grp;
            if (isNull _ldrS) exitWith {};
            private _seen = [_ldrS, 600] call MISSION_CORE_fnc_nearestVisibleTarget;
            if (!isNull _seen) then {
                // Re-sight: publish fresh intel, repoint quadrant sweeps onto the real position.
                if (isNil "MISSION_CORE_HUNT_INTEL") then { MISSION_CORE_HUNT_INTEL = createHashMap; };
                if (_pkey == "" && { isPlayer _seen }) then { _pkey = str _seen; };
                if (_pkey != "") then {
                    MISSION_CORE_HUNT_INTEL set [_pkey, [getPos _seen, 0, time]];
                    if (isNil "MISSION_CORE_PLAYER_LKP") then { MISSION_CORE_PLAYER_LKP = createHashMap; };
                    MISSION_CORE_PLAYER_LKP set [_pkey, [getPos _seen, 0, time]];
                };
                if (isPlayer _seen) then { [_seen, getPos _seen] call MISSION_CORE_fnc_updateQuadrantsForPlayer; };
                // Engage on foot: SAD the exact position it can see.
                _grp setVariable ["MISSION_CORE_ORDER", "sad"];
                [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
                private _wpS = _grp addWaypoint [getPos _seen, 40];
                _wpS setWaypointType "SAD";
                _wpS setWaypointSpeed "FULL";
                _wpS setWaypointBehaviour "COMBAT";
                _grp setCurrentWaypoint _wpS;
                _grp setBehaviour "COMBAT";
                _grp setCombatMode "RED";
                sleep 15;
                // Resume the bounded search - but only while we still hold the hunt. The authority
                // may have released us during the sleep, and stamping "hunt" back on after its
                // patrol restart would strand the squad on an order nobody owns.
                if ((_grp getVariable ["MISSION_CORE_TASK_KEY", ""]) == _key) then {
                    _grp setVariable ["MISSION_CORE_ORDER", "hunt"];
                };
            };
        };
    };

    // The loop exits when the authority releases us (key cleared), when it re-tasks us (key
    // changed), or when the squad is wiped. If we still hold our own key, something local ended
    // it - hand the squad back through the ONE releaser instead of writing ownership vars here.
    if (!isNull _grp
        && { { !isNull _x && { alive _x } } count units _grp > 0 }
        && { (_grp getVariable ["MISSION_CORE_TASK_KEY", ""]) == _key }) then {
        [_grp, "hunt ended"] call MISSION_CORE_fnc_releaseTask;
    };
    [_markerName] call MISSION_CORE_fnc_localHuntLive;
    diag_log format ["AI COMMANDER: LOCALHUNT %1 ended for %2", groupId _grp, _markerName];
};
