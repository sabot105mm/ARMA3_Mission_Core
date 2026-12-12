// =====================================================================
// DEFENSE ACTION - the ACTION tier of the garrison stand-to domain.
//
// fn_defenseSpotLoop (the LOGIC) decides WHICH garrison reacts and WHEN
// (free group, hostile in/near the marker, player-or-contested gate). This
// helper only raises the group's posture: AWARE/RED, mark it non-idle, and
// keep it moving (nudge a frozen CYCLE back to its first MOVE, or issue a
// fresh alert patrol). It never SADs the marker center or claims a task.
// =====================================================================

// RAISE POSTURE (action): alert the garrison on its own ground without
// pulling it into a marker-center SAD.
MISSION_CORE_fnc_defenseRaisePosture = {
    params ["_grp", "_home", "_mag"];
            _grp setBehaviour "AWARE";
            _grp setCombatMode "RED";
            _grp setVariable ["MISSION_CORE_IDLE", false];
            private _wps = waypoints _grp;
            if (count _wps > 0) then {
                private _curIdx = (currentWaypoint _grp) min (count _wps - 1);
                if (waypointType (_wps select _curIdx) == "CYCLE") then {
                    private _nx = _wps select 0;
                    { if (waypointType _x != "CYCLE") exitWith { _nx = _x; }; } forEach _wps;
                    _grp setCurrentWaypoint _nx;
                };
            } else {
                [_grp, _home, _mag] call MISSION_CORE_fnc_issuePatrolAware;
            };
};
