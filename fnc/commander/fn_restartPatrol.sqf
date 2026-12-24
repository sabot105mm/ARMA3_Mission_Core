
MISSION_CORE_fnc_restartPatrol = {
    params ["_group", ["_targetMarker", ""]];
    // A BLU DEFEND-displaced squad is under temporary orders with a saved previous order/route:
    // nothing may reset it to patrol until its own restore path runs.
    if (!((_group getVariable ["MISSION_CORE_DEFEND_SAVE", []]) isEqualTo [])) exitWith {};
    // A live authority duty lock owns this squad; its own release path clears the key before
    // calling here. Never scrap a task another loop still holds.
    if ([_group] call MISSION_CORE_fnc_hasLiveTaskLock) exitWith {};
    // LEG-SPAWNED squads: restartPatrol sends them ALL THE WAY BACK to their provider marker.
    // That long walk is only allowed when no enemy is still near the target marker they were
    // fighting at. Ordinary orders keep the existing 100m enemyVeryNear rule in the task loop.
    private _deferHome = false;
    if ((_group getVariable ["MISSION_CORE_LEG_SPAWNED", false]) && { !isNull (leader _group) }) then {
        private _tm = _targetMarker;
        if (_tm == "") then { _tm = [_group] call MISSION_CORE_fnc_taskTargetMarker; };
        if ((_tm != "") && { [_tm, side (leader _group)] call MISSION_CORE_fnc_markerEnemyNear }) then {
            _deferHome = true;
            diag_log format ["PATROL: %1 home return deferred - enemy near target %2", groupId _group, _tm];
        };
    };
    if (_deferHome) exitWith {};
    // Groups on a one-way attack task never revert to their old patrol waypoints - they stay on
    // the task. Defend/engage groups are temporary combat states and may resume patrol.
    // "staging" is the staged-assault edge hold: those groups are committed to an assault.
    // "artillery" is a permanent hold - a gun battery NEVER drops its target marker and goes back
    // to patrol (its fire is driven by MISSION_CORE_ARTY_CTRL, which is keyed on the standoff
    // marker, not on waypoints). Also hard-block any group tagged MISSION_CORE_ARTILLERY, so an
    // arty group is protected even if its ORDER variable is momentarily something else.
    if ((_group getVariable ["MISSION_CORE_ORDER", ""]) in ["attack", "counterattack", "reinforce", "staging", "artillery"]) exitWith {};
    if (_group getVariable ["MISSION_CORE_ARTILLERY", false]) exitWith {};
    // Quadrant-committed groups stay on their sector sweep - never revert them to a whole-marker
    // random patrol (that scatters them across the center and the far side).
    if ((_group getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_group getVariable ["MISSION_CORE_QUAD_MARKER", ""]) != "" }) exitWith {};
    // A squad the player-hunt director committed stays on its hunt - no patrol restart mid-sweep.
    // The hunt clears the key when it retreats.
    if ((_group getVariable ["MISSION_CORE_ORDER", ""]) == "hunt" || { (_group getVariable ["MISSION_CORE_HUNT_KEY", ""]) != "" }) exitWith {};
    // A squad staged for a quadrant release is claimed - never revert it to a random patrol.
    if ([_group] call MISSION_CORE_fnc_isQuadrantStaged) exitWith {};
    // Skip BLUFOR patrols if disabled
    private _side = side _group;
    private _bluforPatrol = ["bluforPatrolMarkers", 0] call MISSION_CORE_fnc_tune;
    if (_side == WEST && _bluforPatrol == 0) exitWith {};
    private _imp = _group getVariable ["MISSION_CORE_IMPORTANCE", 1];
    private _markerCenter = _group getVariable ["MISSION_CORE_MARKER_CENTER", _group getVariable ["MISSION_CORE_SPAWN_POS", [0,0,0]]];
    // Patrol waypoints must never land at the map origin [0,0,0] or in water.
    _markerCenter = [_markerCenter, getPos (leader _group)] call MISSION_CORE_fnc_safeWaypointPos;
    private _markerSize = _group getVariable ["MISSION_CORE_MARKER_SIZE", [200, 200]];
    private _ma = _markerSize select 0;
    private _mb = _markerSize select 1;
    private _mDir = if (count _markerSize > 2) then { _markerSize select 2 } else { 0 };
    private _count = [2, 2, 3, 4, 5, 6] select _imp;
    private _isFoot = { vehicle _x == _x } count units _group == count units _group;
    private _speed = if (_isFoot) then { "LIMITED" } else { ["LIMITED", "LIMITED", "LIMITED", "LIMITED", "NORMAL", "FULL"] select _imp };
    _group setVariable ["MISSION_CORE_ORDER", ""];
    _group setCombatMode "WHITE";
    [_group] call MISSION_CORE_fnc_clearGroupWaypoints;
    if (_count > 0) then {
        for "_i" from 1 to _count do {
            private _ang = random 360;
            // Patrol INSIDE the marker only. 25% on the outer 90% ring, 25% on the 75% ring, 50%
            // deeper inside the 75% ring (never at/outside the edge).
            private _frac = (_i - 1) / (_count max 1);
            private _ratio = if (_frac < 0.25) then { 0.9 } else { if (_frac < 0.5) then { 0.75 } else { 0.15 + random 0.55 } };
            private _ox = _ratio * _ma * cos _ang;
            private _oy = _ratio * _mb * sin _ang;
            private _rx = _ox * cos _mDir - _oy * sin _mDir;
            private _ry = _ox * sin _mDir + _oy * cos _mDir;
            private _wpPos = [
                (_markerCenter select 0) + _rx,
                (_markerCenter select 1) + _ry,
                0
            ];
            _wpPos = [_wpPos, _markerCenter] call MISSION_CORE_fnc_safeWaypointPos;
            private _wp = _group addWaypoint [_wpPos, 30];
            _wp setWaypointType "MOVE";
            _wp setWaypointSpeed _speed;
            _wp setWaypointBehaviour "SAFE";
        };
        private _wp = _group addWaypoint [_markerCenter, 0];
        _wp setWaypointType "CYCLE";
        _wp setWaypointSpeed _speed;
        _wp setWaypointBehaviour "SAFE";
        private _wps = waypoints _group;
        if (count _wps > 0) then {
            private _startWp = _wps select 0;
            { if (waypointType _x != "CYCLE") exitWith { _startWp = _x; }; } forEach _wps;
            _group setCurrentWaypoint _startWp;
            if (_group getVariable ["MISSION_CORE_LEG_SPAWNED", false]) then {
                // Reached home -> despawn instead of settling into the patrol cycle here.
                _startWp setWaypointScript "fnc\commander\transport_legArrive.sqf";
                diag_log format ["LEG RETURN: %1 heading home to %2 - despawn on arrival", groupId _group, _markerCenter];
            };
        };
        leader _group setVariable ["MISSION_CORE_PATROLLING", true];
    } else {
        _group setBehaviour "SAFE";
        _group setCombatMode "GREEN";
        leader _group setVariable ["MISSION_CORE_PATROLLING", true];
    };
};
