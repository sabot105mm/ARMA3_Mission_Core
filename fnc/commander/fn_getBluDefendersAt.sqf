
MISSION_CORE_fnc_getBluDefendersAt = {
    params ["_pos", "_radius"];
    // Optional 3rd arg: a per-tick snapshot of allGroups (see fn_getDefendersAt). Scanning the
    // snapshot avoids an allGroups refetch + full-list allocation for every marker in the loop.
    private _pool = if (count _this > 2) then { _this select 2 } else { allGroups };
    _pool select {
        _x getVariable ["MISSION_CORE_BLUFOR", false] &&
        { (_x getVariable ["MISSION_CORE_ARMOR_SLOT", ""]) == "" } &&
        { !(_x getVariable ["MISSION_CORE_AA_DEFENSE", false]) } &&
        { !(_x getVariable ["MISSION_CORE_STATIC_DEFENSE", false]) } &&
        { !(_x getVariable ["MISSION_CORE_ARTILLERY", false]) } &&
        // Never re-pull a squad that is already displaced by BLU DEFEND (it keeps its own
        // saved order/route and is restored only when its marker clears) or one that is already
        // staged/committed elsewhere.
        { ((_x getVariable ["MISSION_CORE_DEFEND_SAVE", []]) isEqualTo []) } &&
        { ({ alive _x } count units _x) > 0 } &&
        // A player assault squad on ORDER "attack" IS still pullable now: BLU DEFEND keeps a
        // snapshot of its order/target/route and restores it once the marker is safe again.
        // Staged/hold squads belong to the assault/staging monitor; engage/hunt/artillery are
        // owned by their own domains and are not garrison defenders.
        { !((_x getVariable ["MISSION_CORE_ORDER", ""]) in ["staging", "hold", "engage", "hunt", "artillery"]) } &&
        { (_x getVariable ["MISSION_CORE_HUNT_KEY", ""]) == "" } &&
        { !(_x getVariable ["MISSION_CORE_HUNT_LOCAL", false]) } &&
        { (_x getVariable ["MISSION_CORE_LEG_MARCHING", -1]) < 0 } &&
        { !(_x getVariable ["MISSION_CORE_ABSTRACT_CLAIMED", false]) } &&
        { !(_x getVariable ["MISSION_CORE_QUAD_ARRIVED", false]) } &&
        { !([_x] call MISSION_CORE_fnc_isQuadrantStaged) } &&
        { (leader _x) distance _pos < _radius }
    }
};
