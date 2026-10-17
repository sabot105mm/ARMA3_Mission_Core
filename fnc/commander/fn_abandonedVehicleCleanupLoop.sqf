// ============================================================================
// ABANDONED COMBAT-HULL SWEEPER
// ----------------------------------------------------------------------------
// Fills the one hole the other cleanup paths leave: a mission-spawned COMBAT hull
// (tank / APC / truck) whose crew was KILLED in its seats. No GetOut fires when a
// seat is killed rather than vacated, so fn_getOut* never runs; fn_truckCleanupLoop
// bails the moment the driver seat is empty (fn_truckCleanupLoop.sqf:27); and
// fn_orderedVehicleCleanup only touches vehicles it tagged. The result was an
// empty-but-ALIVE hull idling on the map forever.
//
// This loop finds exactly those and CONDEMNs them (fn_condemnVehicle): the hull is
// queued into the tagged kill registry and reaped by fn_deadCleanupLoop, whose
// deleteVehicle mirrors the Killed accounting a combat loss would have had.
//
// It only ever touches hulls this mission spawned (fn_isMissionSpawned), of a
// COMBAT role (fn_getOutClassify armor/transport), with NO living crew, that have
// been parked for the idle window. Everything else - depot stock, parked armour,
// garrison / recruited buys, ordered vehicles, convoy supply trucks, get-out
// resolutions, drowned hulls - is explicitly excluded.
// ============================================================================
MISSION_CORE_fnc_abandonedVehicleCleanupLoop = {
    diag_log "ABANDONED VEHICLE CLEANUP: sweeper started";
    if (isNil "MISSION_CORE_VEH_STOP_SINCE") then { MISSION_CORE_VEH_STOP_SINCE = createHashMap; };
    while { true } do {
        sleep (["abandonedVehicleTick", 30] call MISSION_CORE_fnc_tune);
        private _timeWindow = ["stuckVehicleTime", 90] call MISSION_CORE_fnc_tune;
        private _moveThreshold = ["stuckVehicleMove", 5] call MISSION_CORE_fnc_tune;
        {
            private _veh = _x;
            if (isNull _veh || { !(alive _veh) }) then { continue; };
            if !([_veh] call MISSION_CORE_fnc_isMissionSpawned) then { continue; };
            // COMBAT HULLS ONLY: armor (tank/APC) or a transport-role truck. Supply trucks,
            // statics/emplacements and untracked map traffic are never touched.
            private _role = [_veh] call MISSION_CORE_fnc_getOutClassify;
            if !(_role in ["armor", "transport"]) then { continue; };
            // Already queued for removal by another path.
            if (_veh getVariable ["MISSION_CORE_CONDEMNED", false]) then { continue; };
            // Inventory, not a combat hull: depot stock / reserve.
            if (_veh getVariable ["MISSION_CORE_TANK_STOCKED", false]) then { continue; };
            if (_veh getVariable ["MISSION_CORE_TANK_RESERVE", false]) then { continue; };
            // A deliberate eject (stand-off unload / write-off bail / rider eject) is in progress.
            if (_veh getVariable ["MISSION_CORE_GETOUT_SUPPRESS", false]) then { continue; };
            // The get-out system already resolved (or is mid-resolving) this hull.
            if (_veh getVariable ["MISSION_CORE_GETOUT_RESOLVED", false]) then { continue; };
            private _ops = _veh getVariable ["MISSION_CORE_GETOUT_OPERATORS", []];
            if (count _ops > 0) then { continue; };
            // Ordered vehicles are the ordered-cleanup sweeper's business (it REFUNDS, we would
            // BILL - never let both act on one hull).
            private _ord = _veh getVariable ["MISSION_CORE_VEH_ORDER", []];
            if (count _ord > 0) then { continue; };
            // Parked armour inventory at a depot / marker.
            if (!isNil "MISSION_CORE_TANK_PARK") then {
                private _parked = false;
                { if (_veh in _x) then { _parked = true; }; } forEach (values MISSION_CORE_TANK_PARK);
                if (_parked) then { continue; };
            };
            // Owned by the drowning recovery system.
            if (!isNil "MISSION_CORE_DROWNED_WATCH" && { _veh in MISSION_CORE_DROWNED_WATCH }) then { continue; };
            // Marker assets: a player garrison squad's or a recruited purchase's hull.
            private _grp = group _veh;
            if (!isNull _grp) then {
                if (_grp getVariable ["MISSION_CORE_GARRISON", false]) then { continue; };
                private _rv = _grp getVariable ["MISSION_CORE_RECRUIT_VEH", []];
                if (count _rv > 0) then { continue; };
            };
            private _key = str _veh;
            // A hull with any LIVING crew is not abandoned - reset its stop clock and move on.
            private _hasCrew = (crew _veh) findIf { alive _x } != -1;
            if (_hasCrew) then {
                MISSION_CORE_VEH_STOP_SINCE deleteAt _key;
                continue;
            };
            // Two-phase stop detection: record the parked position once, and only condemn when the
            // hull has stayed within the move threshold for the whole window. Any movement resets it.
            private _posNow = getPosATL _veh;
            private _entry = MISSION_CORE_VEH_STOP_SINCE getOrDefault [_key, []];
            if (count _entry < 2) then {
                MISSION_CORE_VEH_STOP_SINCE set [_key, [_posNow, time, _veh]];
                continue;
            };
            if ((_posNow distance2D (_entry select 0)) > _moveThreshold) then {
                MISSION_CORE_VEH_STOP_SINCE set [_key, [_posNow, time, _veh]];
                continue;
            };
            if ((time - (_entry select 1)) < _timeWindow) then { continue; };
            [_veh, "abandoned - empty mission hull"] call MISSION_CORE_fnc_condemnVehicle;
            MISSION_CORE_VEH_STOP_SINCE deleteAt _key;
        } forEach vehicles;
        // Drop stale entries whose tracked hull no longer exists (reaped by other paths too).
        private _toDrop = [];
        {
            private _e = MISSION_CORE_VEH_STOP_SINCE get _x;
            // Entry is [pos, since, keepAliveRef] where index 2 is the vehicle snapshot guard.
            private _ref = if (count _e > 2) then { _e select 2 } else { objNull };
            if (isNull _ref || { !(alive _ref) }) then { _toDrop pushBack _x; };
        } forEach (keys MISSION_CORE_VEH_STOP_SINCE);
        { MISSION_CORE_VEH_STOP_SINCE deleteAt _x; } forEach _toDrop;
    };
};
