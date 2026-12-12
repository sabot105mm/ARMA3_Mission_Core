
// =====================================================================
// MARKER OCCUPATION + RECAPTURE  (the SINGLE authority for who owns a marker)
//
// Two phases, one monitor:
//   A. OCCUPATION HOLD - when a marker's garrison retreats and a player walks in,
//      ownership flips to the player side at once but the marker is OCCUPIED for 10
//      minutes: the new owner gets NO defender spawns, and if the occupier is no
//      longer guarding the marker AND an ordered enemy retake squad physically moves
//      into it, it reverts to the previous owner. Holding the full 10 minutes makes the
//      capture REAL (and only then is the previous owner's reinforcement budget/pool
//      cleared).
//   B. SETTLED RECAPTURE - a player-held marker that is NOT in the hold phase flips
//      back to the enemy by the exact same rule (unguarded + ordered retake squad
//      inside). This used to live in fn_redforRecapture; it is merged here so ONE
//      script decides ownership and nothing can fight over it.
//
// "Guarded" (the thing that BLOCKS a flip): the owner side's living men inside the ellipse at
// least matching the challenger's by ownershipFlipMargin - i.e. the side with the most men
// standing in it holds it - plus a living owner-side PLAYER inside, who blocks unconditionally.
// See MISSION_CORE_fnc_markerGuardedByOwner. Ordinary passing / other-marker AI count only as
// bodies, never as a "held" flag on their own.
// =====================================================================

// True when a marker is currently in the occupation (hold) phase
MISSION_CORE_fnc_isOccupied = {
    params ["_locName"];
    !(isNil "MISSION_CORE_OCCUPATION") && { _locName in MISSION_CORE_OCCUPATION }
};

// Flip a marker's owner in both stores + marker color
MISSION_CORE_fnc_setMarkerOwner = {
    params ["_locName", "_side"];
    private _cIdx = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _locName };
    if (_cIdx >= 0) then {
        private _centry = MISSION_CORE_CACHED_POSITIONS select _cIdx;
        _centry set [4, _side];
        MISSION_CORE_CACHED_POSITIONS set [_cIdx, _centry];
    };
    private _lIdx = MISSION_CORE_LOCATIONS findIf { (_x select 0) == _locName };
    if (_lIdx >= 0) then {
        private _entry = MISSION_CORE_LOCATIONS select _lIdx;
        _entry set [5, _side];
        MISSION_CORE_LOCATIONS set [_lIdx, _entry];
        private _mkr = _entry select 0;
        _mkr setMarkerColor (if (_side == WEST) then { "ColorBLUFOR" } else { "ColorOPFOR" });
    };
};

// ---- SHARED GUARD/RETAKE/FLIP HELPERS (used by BOTH the hold phase and the settled recapture) ----

// WHO IS HOLDING THE MARKER? The ONE test both sections below ask.
//
//   guarded  <=>  enemyMen < (1 + ownershipFlipMargin) * ownerMen
//
// i.e. the owner keeps the marker on a tie or any majority of its own, and loses it only when the
// other side outnumbers it inside the ellipse by the margin (5% by default). Both sides are
// counted the same way and from the same place: living men physically inside the ellipse.
//
// This REPLACED the old registry test (living owner-side PLAYER OR an ACTIVE released assault
// squad OR this marker's own garrison AI - any ONE man inside counting as "held"). That said
// "guarded" the moment a single defender was standing there, so a marker the other side actually
// held while outnumbering him never changed - and fn_neighborCounterAttack's give-up branch then
// flipped ownership on nothing at all, flipping it straight back on the next pass. That cycle is
// what produced the repeated "occupied by WEST" lines. One headcount, one margin, one place.
//
// A living PLAYER of the owner side inside the ellipse remains an ABSOLUTE block: players hold a
// point by standing in it, no headcount required.
//
// This only answers "who is standing here". Whether ownership actually CHANGES is still gated by
// MISSION_CORE_fnc_markerEnemyRetook (an ORDERED retake squad must be inside) in both sections,
// so a stray patrol walking through never flips a marker.
//
// `_inside` is the caller's ellipse test (it already has the marker geometry in hand), so the
// nearEntities sweep here only needs a radius big enough to cover the whole ellipse.
MISSION_CORE_fnc_markerGuardedByOwner = {
    params ["_locName", "_locPos", "_side", "_inside"];
    // ABSOLUTE BLOCK: a living player of the owner side inside the ellipse.
    private _playerHolding = false;
    {
        if (alive _x && { side _x == _side } && { [getPos _x] call _inside }) exitWith { _playerHolding = true; };
    } forEach allPlayers;
    if (_playerHolding) exitWith { true };

    private _shape = [_locName] call MISSION_CORE_fnc_getMarkerShape;
    private _radius = ((_shape select 1) max (_shape select 2)) + 50;
    private _foe = if (_side == WEST) then { EAST } else { WEST };
    private _ownerMen = 0;
    private _enemyMen = 0;
    {
        if (!isNull _x && { alive _x } && { [getPos _x] call _inside }) then {
            if (side _x == _side) then { _ownerMen = _ownerMen + 1; };
            if (side _x == _foe) then { _enemyMen = _enemyMen + 1; };
        };
    } forEach (_locPos nearEntities ["Man", _radius]);
    private _margin = ["ownershipFlipMargin", 0.05] call MISSION_CORE_fnc_tune;
    private _guarded = (_enemyMen < ((1 + _margin) * _ownerMen));
    _guarded
};

// has an ORDERED retake squad of _retakeSide physically entered the marker? Only a group dispatched
// specifically to retake THIS marker (order counterattack/attack aimed at the marker center within
// the neighbor range) counts - ordinary enemy patrols/garrison do NOT trigger a flip.
MISSION_CORE_fnc_markerEnemyRetook = {
    params ["_locPos", "_retakeSide", "_inside"];
    private _retook = false;
    private _range = ["neighborRange", 4000] call MISSION_CORE_fnc_tune;
    {
        if (_retook) exitWith {};
        if (side _x != _retakeSide) then { continue; };
        if !((_x getVariable ["MISSION_CORE_ORDER", ""]) in ["counterattack", "attack"]) then { continue; };
        private _at = _x getVariable ["MISSION_CORE_ATTACK_TARGET", [0, 0, 0]];
        if ((count _at) < 2) then { continue; };
        if (_at distance2D _locPos > _range) then { continue; };
        if ({ alive _x && { [getPos _x] call _inside } } count units _x > 0) then { _retook = true; };
    } forEach allGroups;
    _retook
};

// Flip a marker to _newOwner and clear the capture/occupation bookkeeping. Shared by both the
// hold-phase revert and the settled recapture so the two can never drift. The marker flips back
// with ZERO manpower: it fields no garrisons until its supply network delivers manpower again.
MISSION_CORE_fnc_markerFlipToOwner = {
    params ["_locName", "_newOwner"];
    [_locName, _newOwner] call MISSION_CORE_fnc_setMarkerOwner;
    if (isNil "MISSION_CORE_OCCUPATION") then { MISSION_CORE_OCCUPATION = createHashMap; };
    MISSION_CORE_OCCUPATION deleteAt _locName;
    if (isNil "MISSION_CORE_SPAWNED_LOCATIONS") then { MISSION_CORE_SPAWNED_LOCATIONS = createHashMap; };
    MISSION_CORE_SPAWNED_LOCATIONS set [_locName, false];
    if (isNil "MISSION_CORE_MANPOWER") then { MISSION_CORE_MANPOWER = createHashMap; };
    if (isNil "MISSION_CORE_COMMIT") then { MISSION_CORE_COMMIT = createHashMap; };
    MISSION_CORE_MANPOWER set [_locName, []];
    MISSION_CORE_COMMIT set [_locName, 0];
    if (isNil "MISSION_CORE_MANPOWER_CUTOFF") then { MISSION_CORE_MANPOWER_CUTOFF = createHashMap; };
    MISSION_CORE_MANPOWER_CUTOFF deleteAt _locName;
    // The RETREATED latch records that the marker's PREVIOUS garrison broke and ran. It is keyed on
    // the marker, not on the owner, and nothing else ever clears it - so the restored owner would
    // find a marker that can never field men again (fn_replenishLoop only replenishes while
    // !_retreated, fn_reevalSpawnerSlots drops the slot as "retreated"), the marker stayed empty,
    // and the enemy re-captured it by walking in. Ownership changed hands here, so the new owner
    // gets a clean slate.
    if (isNil "MISSION_CORE_RETREATED") then { MISSION_CORE_RETREATED = createHashMap; };
    MISSION_CORE_RETREATED deleteAt _locName;
    diag_log format ["DYNAMIC CAPTURE: %1 flipped to %2 (men inside flipped, 0 manpower)", _locName, _newOwner];
    ["DynOps_MarkerLost",
        ["MARKER LOST", format ["%1 was retaken by the enemy.", _locName]]
    ] remoteExec ["BIS_fnc_showNotification", 0];
};

// The single monitor: occupation hold (Section A) + recapture of settled player-held markers
// (Section B). Runs continuously so it can watch settled markers even with no active hold.
MISSION_CORE_fnc_occupationMonitor = {
    if (!isNil "MISSION_CORE_OCCUPATION_MONITOR_RUNNING" && { MISSION_CORE_OCCUPATION_MONITOR_RUNNING }) exitWith {};
    MISSION_CORE_OCCUPATION_MONITOR_RUNNING = true;
    if (isNil "MISSION_CORE_OCCUPATION") then { MISSION_CORE_OCCUPATION = createHashMap; };
    if (isNil "MISSION_CORE_CACHED_POSITIONS") then { MISSION_CORE_CACHED_POSITIONS = []; };
    diag_log "AI COMMANDER: recapture monitor started";
    while { true } do {
        sleep (8 + random 4);

        // Player sides are refreshed every tick (players join/leave mid-session).
        private _playerSides = (allPlayers select { alive _x }) apply { side _x };
        if (count _playerSides == 0) then { _playerSides = [WEST]; };
        if (isNil "MISSION_CORE_CACHED_POSITIONS" || { !(MISSION_CORE_CACHED_POSITIONS isEqualType []) }) then { MISSION_CORE_CACHED_POSITIONS = []; };

        // ---- SECTION A: occupation hold phase ----
        if (isNil "MISSION_CORE_OCCUPATION") then { MISSION_CORE_OCCUPATION = createHashMap; };
        {
            private _locName = _x;
            private _entry = MISSION_CORE_OCCUPATION get _locName;
            _entry params ["_occupier", "_prevOwner", "_occupiedAt"];
            private _lIdx = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _locName };
            if (_lIdx < 0) then { MISSION_CORE_OCCUPATION deleteAt _locName; continue; };
            private _locEntry = MISSION_CORE_CACHED_POSITIONS select _lIdx;
            private _locPos = _locEntry select 1;
            private _mSize = if (count _locEntry > 8) then { _locEntry select 8 } else { [200, 200, 0] };
            private _ma = (_mSize select 0) max 1;
            private _mb = (_mSize select 1) max 1;
            private _md = if (count _mSize > 2) then { _mSize select 2 } else { 0 };
            private _inside = {
                params ["_p"];
                private _dx = (_p select 0) - (_locPos select 0);
                private _dy = (_p select 1) - (_locPos select 1);
                private _rx = _dx * cos _md - _dy * sin _md;
                private _ry = _dx * sin _md + _dy * cos _md;
                (_rx*_rx)/(_ma*_ma) + (_ry*_ry)/(_mb*_mb) <= 1
            };
            // Does the OCCUPIER still hold the marker? Headcount inside the ellipse against
            // ownershipFlipMargin, with a living occupier-side player inside blocking unconditionally.
            private _occupierPresent = [_locName, _locPos, _occupier, _inside] call MISSION_CORE_fnc_markerGuardedByOwner;
            // Flip-back trigger: an enemy retake squad physically inside the ellipse.
            private _enemyRetook = false;
            if (!_occupierPresent) then {
                _enemyRetook = [_locPos, _prevOwner, _inside] call MISSION_CORE_fnc_markerEnemyRetook;
            };
            if (!_occupierPresent && { _enemyRetook }) then {
                // Occupier gone + a retake squad physically back in - revert to the previous owner.
                [_locName, _prevOwner] call MISSION_CORE_fnc_markerFlipToOwner;
            } else {
                if (time - _occupiedAt >= (["captureHoldSeconds", 600] call MISSION_CORE_fnc_tune)) then {
                    // Held for 10 minutes - the occupier becomes the rightful owner. The capture is
                    // now REAL, so clear the previous owner's reinforcement budget/pool/exhaustion
                    // latch (this used to fire the instant a marker was occupied, cutting the retake
                    // off before its pool ran out).
                    MISSION_CORE_OCCUPATION deleteAt _locName;
                    if (isNil "MISSION_CORE_SPAWNED_LOCATIONS") then { MISSION_CORE_SPAWNED_LOCATIONS = createHashMap; };
                    MISSION_CORE_SPAWNED_LOCATIONS set [_locName, false];
                    if (isNil "MISSION_CORE_REINF_SENT") then { MISSION_CORE_REINF_SENT = createHashMap; };
                    if (isNil "MISSION_CORE_REINF_EXHAUSTED") then { MISSION_CORE_REINF_EXHAUSTED = createHashMap; };
                    private _spentBudget = MISSION_CORE_REINF_SENT getOrDefault [_locName, 0];
                    MISSION_CORE_REINF_SENT deleteAt _locName;
                    MISSION_CORE_REINF_EXHAUSTED deleteAt _locName;
                    if (!isNil "MISSION_CORE_REINF_POOL") then { MISSION_CORE_REINF_POOL deleteAt _locName; };
                    // The old owner's retreat latch dies with the old ownership, or the marker this
                    // capture just made REAL could never field a garrison for its new owner and
                    // would be re-captured on sight (see markerFlipToOwner).
                    if (isNil "MISSION_CORE_RETREATED") then { MISSION_CORE_RETREATED = createHashMap; };
                    MISSION_CORE_RETREATED deleteAt _locName;
                    if (_spentBudget > 0) then {
                        diag_log format ["DYNAMIC CAPTURE: %1 reinforcement budget cleared (%2 men spent) - new owner, new contest", _locName, _spentBudget];
                    };
                    diag_log format ["DYNAMIC CAPTURE: %1 secured by %2 (10min hold complete)", _locName, _occupier];
                    private _renownGain = 0;
                    // Marker importance - computed once at loop scope so the manpower/renown reward
                    // AND the aggression gain below both read the same (non-NaN) value.
                    private _locImp = 3;
                    private _impIdx = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _locName };
                    if (_impIdx >= 0) then { _locImp = (MISSION_CORE_CACHED_POSITIONS select _impIdx) select 7; };
                    if (_occupier == WEST) then {
                        if (isNil "MISSION_CORE_DEFENSE_POINTS") then { MISSION_CORE_DEFENSE_POINTS = createHashMap; };
                        private _reward = getNumber (missionConfigFile >> "DEFENSE_BUILD_POINTS_CAPTURE_REWARD");
                        {
                            if (side _x == WEST) then {
                                private _uid = getPlayerUID _x;
                                if (_uid != "") then {
                                    MISSION_CORE_DEFENSE_POINTS set [_uid, (MISSION_CORE_DEFENSE_POINTS getOrDefault [_uid, MISSION_CORE_DEFENSE_POINTS_DEFAULT]) + _reward];
                                };
                            };
                        } forEach allPlayers;
                        publicVariable "MISSION_CORE_DEFENSE_POINTS";
                        // Manpower bonus: importance * captureMult
                        [_locImp] call MISSION_CORE_fnc_awardCaptureManpower;
                        // Renown bonus: importance * captureMult (scales with marker size/type)
                        _renownGain = _locImp * (["renownCaptureMult", 3] call MISSION_CORE_fnc_tune);
                        [_renownGain] call MISSION_CORE_fnc_awardRenown;
                    };
                    // A player-secured marker infuriates the enemy: aggression rises with the
                    // marker's importance AND its footprint (bigger bases hurt more).
                    if (_occupier == WEST) then {
                        private _sizeWeight = 0;
                        if (!isNil "MISSION_CORE_fnc_markerSizeWeight") then { _sizeWeight = [_locEntry] call MISSION_CORE_fnc_markerSizeWeight; };
                        private _aggGain = (_locImp * (["aggressionCaptureImp", 6] call MISSION_CORE_fnc_tune))
                                        + (_sizeWeight * (["aggressionCaptureSize", 8] call MISSION_CORE_fnc_tune));
                        [_aggGain] call MISSION_CORE_fnc_aggressionAdd;
                        diag_log format ["AGGRESSION: marker %1 secured by players +%2 (imp=%3 sizeW=%4)", _locName, round _aggGain, _locImp, _sizeWeight];
                    };
                    ["DynOps_MarkerCaptured",
                        ["MARKER CAPTURED", format ["%1 has been secured!%2", _locName, if (_renownGain > 0) then { format [" (+%1 renown)", _renownGain] } else { "" }]]
                    ] remoteExec ["BIS_fnc_showNotification", 0];
                };
            };
        } forEach (keys MISSION_CORE_OCCUPATION);

        // ---- SECTION B: recapture of a SETTLED player-held marker ----
        // A player-held marker that is NOT in the hold phase flips back to the enemy once it is no
        // longer guarded (no player, no active assault squad, no OWN garrison AI inside) AND an
        // ordered enemy retake squad is physically inside. Exactly the hold-phase revert rule.
        {
            if (!(_x isEqualType [])) then { continue; };
            if ((count _x) < 9) then { continue; };
            private _rec = _x;
            private _locName = _rec select 0;
            if !(_locName isEqualType "") then { continue; };
            private _owner = _rec select 4;
            if (!(_owner in _playerSides)) then { continue; };
            if (_locName in MISSION_CORE_OCCUPATION) then { continue; };
            private _locPos = _rec select 1;
            private _mSize = _rec select 8;
            private _ma = (_mSize param [0, 200]) max 1;
            private _mb = (_mSize param [1, 200]) max 1;
            private _md = _mSize param [2, 0];
            private _inside = {
                params ["_p"];
                private _dx = (_p select 0) - (_locPos select 0);
                private _dy = (_p select 1) - (_locPos select 1);
                private _rx = _dx * cos _md - _dy * sin _md;
                private _ry = _dx * sin _md + _dy * cos _md;
                (_rx*_rx)/(_ma*_ma) + (_ry*_ry)/(_mb*_mb) <= 1
            };
            if ([_locName, _locPos, _owner, _inside] call MISSION_CORE_fnc_markerGuardedByOwner) then { continue; };
            private _enemySide = if (_owner == WEST) then { EAST } else { WEST };
            if (!([_locPos, _enemySide, _inside] call MISSION_CORE_fnc_markerEnemyRetook)) then { continue; };
            [_locName, _enemySide] call MISSION_CORE_fnc_markerFlipToOwner;
        } forEach MISSION_CORE_CACHED_POSITIONS;
    };
};
