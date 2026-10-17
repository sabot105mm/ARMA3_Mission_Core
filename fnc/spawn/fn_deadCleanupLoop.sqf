// ============================================================================
// SPAWNED-DEAD CLEANUP SWEEPER
// ----------------------------------------------------------------------------
// The kill registry (fn_init.sqf EntityKilled handler) pushes every mission-
// spawned object that DIES into MISSION_CORE_SPAWNED_DEAD. This loop periodically
// deletes exactly that list - corpses and wrecks alike - and clears it, so the
// map never accumulates dead litter without ever scanning `allDead` on a hot path.
//
// It is the cheap replacement for the old fn_purgeDeadBodies `allDead` sweep that
// ran on EVERY vehicle spawn. fn_purgeDeadBodies still exists (called from
// fn_liftSpawn) but now just opportunistically drains this same tagged list, so a
// fresh vehicle can never materialise over a just-killed wreck.
//
// Only truly-dead objects are reaped: `alive` is true for a living OR unconscious
// unit, so a downed-but-revivable soldier is left alone. An empty group left by a
// deleted unit is removed too. Runs server-side only (spawned in fn_init.sqf).
// ============================================================================
MISSION_CORE_fnc_deadCleanupLoop = {
    diag_log "DEAD CLEANUP: sweeper started";
    if (isNil "MISSION_CORE_SPAWNED_DEAD") then { MISSION_CORE_SPAWNED_DEAD = []; };
    while { true } do {
        sleep (["deadCleanupTick", 60] call MISSION_CORE_fnc_tune);
        if (count MISSION_CORE_SPAWNED_DEAD > 0) then {
            // Snapshot-and-clear: take the list now so a Killed that fires while we delete
            // below lands in the fresh (next-tick) list instead of the one being iterated.
            private _list = MISSION_CORE_SPAWNED_DEAD;
            MISSION_CORE_SPAWNED_DEAD = [];
            private _n = 0;
            {
                if ((typename _x) != "OBJECT") then { continue; };
                if (isNull _x) then { continue; };
                if (alive _x && { !(_x getVariable ["MISSION_CORE_CONDEMNED", false]) }) then { continue; };
                private _grp = group _x;
                deleteVehicle _x;
                _n = _n + 1;
                if (!isNull _grp && { count units _grp == 0 }) then {
                    if (!isNil "MISSION_CORE_SPAWNED_GROUPS") then { MISSION_CORE_SPAWNED_GROUPS = MISSION_CORE_SPAWNED_GROUPS - [_grp]; };
                    deleteGroup _grp;
                };
            } forEach _list;
            if (_n > 0) then { diag_log format ["DEAD CLEANUP: reaped %1 spawned corpse(s)/wreck(s)", _n]; };
        };
    };
};
