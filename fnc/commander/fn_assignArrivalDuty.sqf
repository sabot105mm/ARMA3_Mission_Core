// Arrival duty for a committed group that just crossed a contested marker's arrival ring. One shot
// per dispatch (MISSION_CORE_ARRIVAL_DONE). Rules:
//   - ARMOR (tank/APC): SAD ONLY - seek-and-destroy the closest enemy the crew can see, else press
//     the marker centre.
//   - FOOT: at most localHuntMaxPerMarker (2) LOCAL HUNTS per marker. If a hunt slot is free AND a
//     visible enemy exists, hunt (foot, never mounted). Otherwise split SAD / quadrant by arrival
//     parity: SAD groups get ORDER "sad" (the quadrant backlog purge ignores them); the rest are
//     handed to the quadrant loop via footArrival with ORDER "" so they stay eligible.
MISSION_CORE_fnc_assignArrivalDuty = {
    params ["_grp", "_markerName"];
    if (isNull _grp || { _markerName == "" }) exitWith {};
    if (isNull (leader _grp)) exitWith {};
    if ({ !isNull _x && { alive _x } } count units _grp == 0) exitWith {};
    if (_grp getVariable ["MISSION_CORE_ARRIVAL_DONE", false]) exitWith {};
    _grp setVariable ["MISSION_CORE_ARRIVAL_DONE", true];
    // Marker position/size from the shared cache (row: [name, pos, type, ..., importance, size]).
    private _loc = [];
    if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
        private _i = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _markerName };
        if (_i >= 0) then { _loc = MISSION_CORE_CACHED_POSITIONS select _i; };
    };
    private _ldr = leader _grp;
    private _pos = if (count _loc > 1) then { _loc select 1 } else { getPos _ldr };
    private _size = if (count _loc > 8 && { ((_loc select 8) isEqualType []) && { count (_loc select 8) > 0 } }) then { _loc select 8 } else { [200, 200, 0] };
    private _side = side _ldr;
    _grp setVariable ["MISSION_CORE_DISPATCH_MARKER", _markerName];
    // ARMOR (tank / APC): SAD ONLY - never a hunt, never a quadrant sweep. The crew stays mounted.
    private _veh = vehicle _ldr;
    private _armor = (_veh != _ldr) && { (_veh isKindOf "Tank") || { _veh isKindOf "Wheeled_APC" } || { _veh isKindOf "Tracked_APC" } || { _veh isKindOf "APC" } };
    private _tgt = [_ldr, 900] call MISSION_CORE_fnc_nearestVisibleTarget;
    if (_armor) exitWith {
        [_grp, _markerName, _pos, _tgt] call MISSION_CORE_fnc_issueSadDuty;
    };
    // FOOT.
    if (isNil "MISSION_CORE_LOCAL_HUNTS") then { MISSION_CORE_LOCAL_HUNTS = createHashMap; };
    private _cap = ["localHuntMaxPerMarker", 2] call MISSION_CORE_fnc_tune;
    private _live = [_markerName] call MISSION_CORE_fnc_localHuntLive;
    if ((count _live < _cap) && { !isNull _tgt }) then {
        [_grp, _markerName, _pos, _size, _tgt] spawn MISSION_CORE_fnc_localHuntSweep;
    } else {
        // Parity split by arrival order: even arrival -> SAD, odd -> quadrant sweep.
        if (isNil "MISSION_CORE_ARRIVAL_PARITY") then { MISSION_CORE_ARRIVAL_PARITY = createHashMap; };
        private _n = MISSION_CORE_ARRIVAL_PARITY getOrDefault [_markerName, 0];
        MISSION_CORE_ARRIVAL_PARITY set [_markerName, _n + 1];
        if (_n % 2 == 0) then {
            [_grp, _markerName, _pos, _tgt] call MISSION_CORE_fnc_issueSadDuty;
        } else {
            // Hand to the quadrant loop: ORDER "" makes it stageable; footArrival claims the marker
            // and keeps it patrolling aware until a release slot opens.
            _grp setVariable ["MISSION_CORE_ORDER", ""];
            [_grp, _pos, _side] call MISSION_CORE_fnc_footArrival;
        };
    };
};
