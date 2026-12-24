
// =====================================================================
// MARKER OCCUPATION + RECAPTURE  (the SINGLE authority for who owns a marker)
//
// Ownership flips are decided in ONE pass by exactly two things:
//   1. RETREATED is true (the red garrison gave up) OR red cannot field a garrison here
//      (no own supply / no effective manpower capacity) - "soft" marker.
//   2. Red-vs-blue living headcount inside the marker ellipse favours the challenger by
//      ownershipFlipMargin. Ties / both-empty do nothing.
// A WEST capture starts a 10-minute occupation hold (secure/reward bookkeeping only; it is
// not a flip gate). RETREATED stays true after secure so red can retake by headcount; a red
// recapture clears RETREATED only when red can actually field a garrison (hard capture).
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
    // RETREATED is set by the caller after this call: a red recapture clears it only when red
    // can actually field a garrison (_canField); otherwise it stays true (soft/unlocked).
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

        if (isNil "MISSION_CORE_CACHED_POSITIONS" || { !(MISSION_CORE_CACHED_POSITIONS isEqualType []) }) then { MISSION_CORE_CACHED_POSITIONS = []; };
        if (isNil "MISSION_CORE_OCCUPATION") then { MISSION_CORE_OCCUPATION = createHashMap; };
        if (isNil "MISSION_CORE_RETREATED") then { MISSION_CORE_RETREATED = createHashMap; };
        if (isNil "MISSION_CORE_LOCATION_SUPPLY") then { MISSION_CORE_LOCATION_SUPPLY = createHashMap; };
        if (isNil "MISSION_CORE_COMMIT") then { MISSION_CORE_COMMIT = createHashMap; };
        if (isNil "MISSION_CORE_MANPOWER") then { MISSION_CORE_MANPOWER = createHashMap; };

        // ---- THE ONE OWNERSHIP PASS ----
        // A marker can flip only when:
        //   1. the red garrison has given up (MISSION_CORE_RETREATED) OR red cannot field a
        //      garrison here at all (no own supply / no effective manpower capacity), AND
        //   2. the red-vs-blue living headcount inside the marker ellipse favours the other side
        //      by ownershipFlipMargin.
        // No other condition gates a flip. The 10-minute hold now only controls when a WEST
        // capture is secured/rewarded - it is not a flip gate.
        {
            if (!(_x isEqualType [])) then { continue; };
            if ((count _x) < 9) then { continue; };
            private _rec = _x;
            private _locName = _rec select 0;
            if !(_locName isEqualType "") then { continue; };
            private _owner = _rec select 4;
            if ((_owner != EAST) && { _owner != WEST }) then { continue; };
            private _locPos = _rec select 1;
            private _importance = if (count _rec > 7) then { _rec select 7 } else { 1 };
            private _mSize = if (count _rec > 8) then { _rec select 8 } else { [200, 200, 0] };
            private _ma = (_mSize param [0, 200]) max 1;
            private _mb = (_mSize param [1, 200]) max 1;
            private _md = _mSize param [2, 0];

            // CAN RED FIELD A GARRISON HERE? own local manpower/supply pool + effective cap.
            private _cap = [_importance] call MISSION_CORE_fnc_markerCapacity;
            private _commit = MISSION_CORE_COMMIT getOrDefault [_locName, 0];
            private _matured = 0;
            {
                if (time >= (_x select 1)) then { _matured = _matured + (_x select 0); };
            } forEach (MISSION_CORE_MANPOWER getOrDefault [_locName, []]);
            private _effCap = (((_cap - _commit) + _matured) min _cap) max 0;
            private _localSup = MISSION_CORE_LOCATION_SUPPLY getOrDefault [_locName, 0];
            private _canField = (_localSup >= 1) && { _effCap > 0 };

            // A player-held marker is always open to a red-vs-blue retake: keep RETREATED true
            // for it (including after the 10-minute secure below).
            if (_owner == WEST && { !(MISSION_CORE_RETREATED getOrDefault [_locName, false]) }) then {
                MISSION_CORE_RETREATED set [_locName, true];
            };

            // FIRST requirement: red gave up OR cannot spawn anything here.
            private _retreated = (MISSION_CORE_RETREATED getOrDefault [_locName, false]) || { !_canField };

            private _blueWins = false;
            private _redWins = false;
            private _redW = 0;
            private _blueW = 0;
            if (_retreated) then {
                // SECOND requirement: red vs blue living weight inside the marker ellipse.
                private _inside = {
                    params ["_p"];
                    private _dx = (_p select 0) - (_locPos select 0);
                    private _dy = (_p select 1) - (_locPos select 1);
                    private _rx = _dx * cos _md - _dy * sin _md;
                    private _ry = _dx * sin _md + _dy * cos _md;
                    (_rx*_rx)/(_ma*_ma) + (_ry*_ry)/(_mb*_mb) <= 1
                };
                private _radius = ((_ma max _mb) + 50);
                {
                    if (!isNull _x && { alive _x }) then {
                        if ([getPos _x] call _inside) then {
                            if (side _x == EAST) then { _redW = _redW + 1; }
                            else { if (side _x == WEST) then { _blueW = _blueW + 1; }; };
                        };
                    };
                } forEach (_locPos nearEntities ["Man", _radius]);
                private _margin = ["ownershipFlipMargin", 0.05] call MISSION_CORE_fnc_tune;
                _blueWins = (_blueW >= ((1 + _margin) * _redW)) && { _blueW > 0 };
                _redWins = (_redW >= ((1 + _margin) * _blueW)) && { _redW > 0 };
            };

            if (_owner == EAST && { _retreated } && { _blueWins }) then {
                MISSION_CORE_RETREATED set [_locName, true];
                diag_log format ["DYNAMIC CAPTURE: %1 blue wins (%2 vs %3) - OCCUPYING", _locName, round _blueW, round _redW];
                [_locName, _locPos, _owner, _importance] call MISSION_CORE_fnc_captureMarkerForPlayers;
                continue;
            };
            if (_owner == WEST && { _retreated } && { _redWins }) then {
                diag_log format ["DYNAMIC CAPTURE: %1 red wins (%2 vs %3) - RED TAKEOVER (canField=%4)", _locName, round _redW, round _blueW, _canField];
                [_locName, EAST] call MISSION_CORE_fnc_markerFlipToOwner;
                // Hard red capture only when red can field a garrison; otherwise stay soft/unlocked.
                MISSION_CORE_RETREATED set [_locName, !_canField];
                continue;
            };

            // ---- 10-minute occupation secure (bookkeeping/reward only; no flip gate) ----
            if ((_locName in MISSION_CORE_OCCUPATION) && { _owner == WEST }) then {
                private _entry = MISSION_CORE_OCCUPATION get _locName;
                if (count _entry >= 3) then {
                    _entry params ["_occupier", "_prevOwner", "_occupiedAt"];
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
                        // RETREATED is deliberately KEPT TRUE: a secured player marker stays open to
                        // red-vs-blue retake; only a red capture that can field clears it.
                        if (_spentBudget > 0) then {
                            diag_log format ["DYNAMIC CAPTURE: %1 reinforcement budget cleared (%2 men spent) - new owner, new contest", _locName, _spentBudget];
                        };
                        diag_log format ["DYNAMIC CAPTURE: %1 secured by %2 (10min hold complete)", _locName, _occupier];
                        private _renownGain = 0;
                        private _locImp = _importance;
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
                            if (!isNil "MISSION_CORE_fnc_markerSizeWeight") then { _sizeWeight = [_rec] call MISSION_CORE_fnc_markerSizeWeight; };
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
            };
        } forEach MISSION_CORE_CACHED_POSITIONS;
    };
};
