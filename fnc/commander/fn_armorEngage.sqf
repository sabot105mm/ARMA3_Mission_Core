// =====================================================================
// ARMOR ACTION - the ACTION tier of the armor tasking domain.
//
// fn_armorCommanderLoop (the LOGIC) decides WHICH armour group does WHAT
// (defend home / counter-attack / attack / patrol) and hands the decision
// here. These helpers only lay waypoints and set ORDER / behaviour - they
// never choose a task and never claim one.
//
// Tanks / APC are SAD-ONLY: there is deliberately no hunt and no quadrant
// sweep helper here. Every offensive order is a single SAD to one point.
// =====================================================================

// Issue an attack-move SAD order to one armour group: stamp ORDER, drop old
// waypoints, SAD to _pos, go hot. Used by the defend-home, counter-attack and
// attack branches - all three differed only in ORDER string and target, so a
// single action serves all three.
MISSION_CORE_fnc_armorIssueSAD = {
    params ["_grp", "_order", "_pos"];
    if (isNull _grp || { count _pos < 2 }) exitWith {};
    _grp setVariable ["MISSION_CORE_ORDER", _order];
    _grp setVariable ["MISSION_CORE_IDLE", false];
    _grp setVariable ["MISSION_CORE_PATROLLING", false];
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    private _wp = _grp addWaypoint [_pos, 50];
    _wp setWaypointType "SAD";
    _wp setWaypointSpeed "FULL";
    _wp setWaypointBehaviour "COMBAT";
    _grp setCurrentWaypoint _wp;
    _grp setCombatMode "RED";
};

// Patrol ring around the OUTER edge of the group's own marker: four MOVE legs on
// a 0.85 half-extent ring plus a CYCLE, at LIMITED/SAFE so idle tanks keep mobile
// without chasing. Stamps the armour cooldown so the loop does not re-issue it
// every tick.
MISSION_CORE_fnc_armorIssuePatrol = {
    params ["_grp", "_homePos", "_oMkr", "_side"];
    if (isNull _grp || { count _homePos < 2 }) exitWith {};
    private _pMA = 200;
    private _pMB = 200;
    private _pDir = 0;
    if (_oMkr != "" && { !(isNil "MISSION_CORE_CACHED_POSITIONS") }) then {
        private _ploc = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _oMkr };
        if (_ploc >= 0) then {
            private _sz = (MISSION_CORE_CACHED_POSITIONS select _ploc) select 8;
            if (_sz isEqualType []) then {
                _pMA = (_sz select 0) max 100;
                _pMB = if (count _sz > 1) then { (_sz select 1) max 100 } else { _pMA };
                _pDir = if (count _sz > 2) then { _sz select 2 } else { 0 };
            };
        };
    };
    // Ring around the outer edge (0.85 of the half-extents), CYCLE to loop.
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    for "_pi" from 0 to 3 do {
        private _pang = 45 + (_pi * 90);
        private _pox = 0.85 * _pMA * cos _pang;
        private _poy = 0.85 * _pMB * sin _pang;
        private _prx = _pox * cos _pDir - _poy * sin _pDir;
        private _pry = _pox * sin _pDir + _poy * cos _pDir;
        private _ppos = [(_homePos select 0) + _prx, (_homePos select 1) + _pry, 0];
        private _pwp = _grp addWaypoint [_ppos, 0];
        _pwp setWaypointType "MOVE";
        _pwp setWaypointSpeed "LIMITED";
        _pwp setWaypointBehaviour "SAFE";
    };
    private _cwp = _grp addWaypoint [_homePos, 0];
    _cwp setWaypointType "CYCLE";
    _cwp setWaypointSpeed "LIMITED";
    _cwp setWaypointBehaviour "SAFE";
    _grp setCurrentWaypoint [_grp, 0];
    _grp setVariable ["MISSION_CORE_ORDER", "patrol"];
    _grp setVariable ["MISSION_CORE_PATROLLING", true];
    _grp setVariable ["MISSION_CORE_ARMOR_COOLDOWN", time + 300 + random 300];
    diag_log format ["AI ARMOR: %1 %2 patrolling outer edge of %3", _side, groupId _grp, if (_oMkr == "") then { "home" } else { _oMkr }];
};

// MECH IMMOBILE DISMOUNT (action): an APC that can no longer move stays behind
// and its riders split into their OWN foot group so the foot leader keeps
// fighting, while the APC + crew hold in place. No-ops unless the group is a
// "mech" slot with a live, immobile APC still carrying riders. Runs at most once
// per hull (MISSION_CORE_MECH_IMMOBILE_DISMOUNTED).
MISSION_CORE_fnc_armorMechDismount = {
    params ["_grp"];
    if (isNull _grp) exitWith {};
    if ((_grp getVariable ["MISSION_CORE_ARMOR_SLOT", ""]) != "mech") exitWith {};
    private _apc = objNull;
    {
        private _v = vehicle _x;
        if (_v != _x && { (_v isKindOf "APC" || _v isKindOf "Wheeled_APC" || _v isKindOf "Tracked_APC") && { (_v getVariable ["MISSION_CORE_MECH_IMMOBILE_DISMOUNTED", false]) == false } }) exitWith { _apc = _v; };
    } forEach units _grp;
    if (isNull _apc) exitWith {};
    // Riders = cargo infantry (in the APC but not driving/gunning/commanding).
    private _crewSet = [driver _apc, gunner _apc, commander _apc] select { !isNull _x };
    private _riders = units _grp select {
        if (vehicle _x != _apc || { !alive _x }) exitWith { false };
        private _u = _x;
        _crewSet findIf { _x == _u } < 0
    };
    if (!(count _riders > 0 && { !canMove _apc })) exitWith {};
    _apc setVariable ["MISSION_CORE_MECH_IMMOBILE_DISMOUNTED", true];
    // ORDERED dismount, not an abandonment: the loop deliberately KEEPS the crew
    // aboard a hull it cannot move, so the get-out handler must not read the split
    // as "crew left, resolve the vehicle" and relocate/reboard or write it off.
    _apc setVariable ["MISSION_CORE_GETOUT_SUPPRESS", true];
    private _side = side _grp;
    private _newGrp = createGroup _side;
    _riders joinSilent _newGrp;
    {
        private _v = _grp getVariable [_x, nil];
        if (!isNil "_v") then { _newGrp setVariable [_x, _v]; };
    } forEach ["MISSION_CORE_BLUFOR", "MISSION_CORE_REDFOR", "MISSION_CORE_ORIGIN_MARKER", "MISSION_CORE_MARKER_CENTER", "MISSION_CORE_IMPORTANCE", "MISSION_CORE_ORDER", "MISSION_CORE_ATTACK_TARGET"];
    // Foot leader owns the new squad - clear persistent vars that would make the
    // armor loop re-claim it as a riding APC group.
    _newGrp setVariable ["MISSION_CORE_ARMOR_SLOT", ""];
    _newGrp setVariable ["MISSION_CORE_IDLE", false];
    _newGrp setVariable ["MISSION_CORE_PATROLLING", false];
    leader _newGrp setVariable ["MISSION_CORE_PATROLLING", false];
    _newGrp setBehaviour "AWARE";
    _newGrp setCombatMode "RED";
    _newGrp setSpeedMode "FULL";
    if (isNil "MISSION_CORE_SPAWNED_GROUPS") then { MISSION_CORE_SPAWNED_GROUPS = []; };
    MISSION_CORE_SPAWNED_GROUPS pushBack _newGrp;
    // Continue the march: SAD the same target the APC was driving toward, so the
    // dismounted squad still rolls onto the objective on foot.
    private _driveTarget = _grp getVariable ["MISSION_CORE_ATTACK_TARGET", [0, 0, 0]];
    if (count _driveTarget < 2) then {
        private _cw = currentWaypoint _grp;
        if (_cw >= 0) then { _driveTarget = waypointPosition [_grp, _cw]; };
    };
    [_newGrp] call MISSION_CORE_fnc_clearGroupWaypoints;
    if (count _driveTarget >= 2) then {
        private _wp = _newGrp addWaypoint [_driveTarget, 60];
        _wp setWaypointType "SAD";
        _wp setWaypointSpeed "FULL";
        _wp setWaypointBehaviour "AWARE";
        _newGrp setCurrentWaypoint _wp;
    };
    // The APC group now sits without riders - clear its march orders so it holds
    // behind instead of trying to drive a broken hull against the target.
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    _grp setVariable ["MISSION_CORE_ORDER", "defend"];
    diag_log format ["AI ARMOR: %1 mech APC immobilised mid-march -> %2 riders dismounted to own foot group", groupId _grp, count _riders];
};
