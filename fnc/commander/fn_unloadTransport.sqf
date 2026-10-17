// fn_unloadTransport.sqf
// THE ONE troop-transport dismount. Every transport unload path funnels here so a truck can never
// be unloaded twice - the arrival poller and the UNLOAD/GETOUT waypoint script firing against the
// same hull used to eject the same men twice - and so the stop-first, eject, relock and combat
// re-enable happen in exactly one place.
//
// MISSION_CORE_fnc_unloadTransport = { params ["_veh", ["_keep", []]]; ... } -> Script Handle
//
//   _keep : units that must STAY seated. The truck's DRIVER for the counter-attack / assault-wave /
//           player-hunt transports (he keeps the truck and drives it away); EMPTY for the recruit
//           path, where the whole squad - driver included - dismounts.
//
// IDEMPOTENT. A second call while a dismount is still running returns the SAME handle instead of
// starting another. Callers that must wait for the dismount to finish use
//   private _h = [_veh, _keep] call MISSION_CORE_fnc_unloadTransport;
//   waitUntil { sleep 1; scriptDone _h };
MISSION_CORE_fnc_unloadTransport = {
    params ["_veh", ["_keep", []]];
    if (isNull _veh) exitWith { scriptNull };
    if (!alive _veh) exitWith { scriptNull };
    private _run = _veh getVariable ["MISSION_CORE_UNLOAD_RUN", scriptNull];
    if (!isNull _run && { !(scriptDone _run) }) exitWith { _run };
    private _h = [_veh, _keep] spawn {
        params ["_veh", "_keep"];
        if (isNull _veh) exitWith {};
        // An ORDERED dismount is never an abandonment. When the driver is KEPT (he drives the truck
        // on) the get-out handler must not read the cargo stepping down as a stranded hull, so the
        // truck is suppressed for its remaining life - exactly what fn_splitAfterDismount always
        // did. When the driver is NOT kept there is nothing to protect: the whole squad disembarks
        // and the existing get-out transport handling resolves the (now empty) truck as before.
        if (count _keep > 0) then { _veh setVariable ["MISSION_CORE_GETOUT_SUPPRESS", true]; };
        [_veh] call MISSION_CORE_fnc_stopForDismount;
        if (isNull _veh || { !(alive _veh) }) exitWith {};
        _veh lock false;
        private _crew = crew _veh;
        {
            if (isNull _x) then { continue; };
            if (_x in _keep) then { continue; };
            if (vehicle _x != _veh) then { continue; };
            unassignVehicle _x;
            _x leaveVehicle _veh;
            [_x] orderGetIn false;
            _x action ["getOut", _veh];
        } forEach _crew;
        // Give the engine a beat to finish the getOut animation before relocking cargo.
        sleep 0.6;
        // The driver must be OUT unless explicitly kept. doGetOut ignores the lock state and is
        // retried, because the AI otherwise re-seats itself before the next waypoint takes over.
        private _drv = driver _veh;
        if (!isNull _drv && { !(_drv in _keep) }) then {
            private _retry = 0;
            while { !isNull _drv && { vehicle _drv == _veh } && _retry < 25 } do {
                unassignVehicle _drv;
                _drv leaveVehicle _veh;
                [_drv] orderGetIn false;
                doGetOut _drv;
                moveOut _drv;
                sleep 0.4;
                _drv = driver _veh;
                _retry = _retry + 1;
            };
        };
        if (alive _veh) then { _veh lockCargo true; };
        // Everyone now on foot gets AUTOCOMBAT back and attack ROE.
        private _footGroups = [];
        {
            if (!isNull _x && { vehicle _x == _x }) then {
                _x enableAI "AUTOCOMBAT";
                private _g = group _x;
                if (!(_g in _footGroups)) then { _footGroups pushBack _g; };
            };
        } forEach _crew;
        {
            _x setCombatMode "RED";
            _x setBehaviour "AWARE";
        } forEach _footGroups;
        diag_log format ["DYNOPS TRANSPORT UNLOAD: %1 dismounted via fn_unloadTransport (kept %2 seated)", typeOf _veh, count _keep];
    };
    _veh setVariable ["MISSION_CORE_UNLOAD_RUN", _h];
    _h
};
