
// spawnDefenses moved to fn_spawn.sqf for cross-file access

MISSION_CORE_fnc_aiAssaultLoop = {
    diag_log "AI ASSAULT: Started";
    MISSION_CORE_ASSAULT_COOLDOWN = 0;
    MISSION_CORE_ASSAULT_ACTIVE = false;
    MISSION_CORE_ASSAULT_TARGET = "";
    publicVariable "MISSION_CORE_ASSAULT_TARGET";
    while { true } do {
        sleep (25 + random 15);
        // Slow passive drift: even a passive player slowly escalates the war. When drifting
        // past the assault threshold the enemy starts pushing, and each push burns the
        // aggression back down below it (see the drain at commit below).
        if (isNil "MISSION_CORE_AGGRESSION_DRIFT_TIME") then { MISSION_CORE_AGGRESSION_DRIFT_TIME = time + (["aggressionDriftEvery", 600] call MISSION_CORE_fnc_tune); };
        if (time >= MISSION_CORE_AGGRESSION_DRIFT_TIME) then {
            MISSION_CORE_AGGRESSION_DRIFT_TIME = time + (["aggressionDriftEvery", 600] call MISSION_CORE_fnc_tune);
            [["aggressionDriftAmt", 2] call MISSION_CORE_fnc_tune] call MISSION_CORE_fnc_aggressionAdd;
        };
        // 0 below the assault threshold (enemy holds off), ramping to 1 at max aggression.
        private _aggFactor = call MISSION_CORE_fnc_aggressionFactor;
        // Slowly decay defense scores so hardened markers eventually return to the target pool
        if (time >= MISSION_CORE_DEFENSE_DECAY_TIME) then {
            MISSION_CORE_DEFENSE_DECAY_TIME = time + 1200;
            { MISSION_CORE_DEFENSE_SCORE set [_x, ((MISSION_CORE_DEFENSE_SCORE getOrDefault [_x, 0]) - 1) max 0]; } forEach (keys MISSION_CORE_DEFENSE_SCORE);
            // Confidence NEVER drifts back up: it only drains on repel so the hand-off of a
            // marker from "fresh/first attacker" down to its one all-out attack stays honest.
            // Methods once used to restore confidence are deliberately removed.
        };
        if (!MISSION_CORE_ASSAULT_ACTIVE && time >= MISSION_CORE_ASSAULT_COOLDOWN) then {
        private _redLocs = MISSION_CORE_LOCATIONS select { _x select 5 == EAST && { toLower (_x select 2) find "factory" == -1 && { !([_x] call MISSION_CORE_fnc_isLightInfrastructure) } } };
        private _bluLocs = MISSION_CORE_LOCATIONS select { _x select 5 == WEST };
        {
            private _loc = _x;
            private _locPos = (_loc select 1) select 0;
            private _locName = _loc select 0;
            private _importance = _loc select 7;

            // Confidence of this marker (5 = fresh, 0 = rock bottom). Fresh markers are HIGHLY
            // likely to attack but NOT guaranteed; every repel drains confidence and further
            // attacks drop a lot; confidence 0 fires the marker's ONE all-out attack and then
            // it is permanently exhausted (defend only).
            private _conf = MISSION_CORE_AI_CONFIDENCE getOrDefault [_locName, 5];

            private _assaultRange = 1200 + (_importance * 400);
            private _targets = _bluLocs select {
                private _tName = _x select 0;
                private _tScore = MISSION_CORE_DEFENSE_SCORE getOrDefault [_tName, 0];
                private _tPos = (_x select 1) select 0;
                // Never attack a BLUFOR marker unless a player is near it
                private _playerNear = allPlayers select { alive _x && { _x distance _tPos < 1500 } };
                // Desperation (low confidence) ignores hardened-target restrictions
                count _playerNear > 0 && { (_conf <= 2 || _tScore < 2) && { _tPos distance _locPos < _assaultRange } }
            };
            if (count _targets == 0) then {};

            private _supportRange = (["assaultSupportRange", 1500] call MISSION_CORE_fnc_tune) + (_importance * 200);
            private _friendlyNearby = _redLocs select {
                (_x select 0) != (_loc select 0) && { ((_x select 1) select 0) distance _locPos < _supportRange }
            };

            private _assaultChance = 0;
            // PERMANENT RULE: once a marker has fired its one all-out assault (confidence 0),
            // it becomes exhausted and can NEVER attack again for the entire mission - it can
            // only defend from then on.
            if (MISSION_CORE_EXHAUSTED_MARKERS getOrDefault [_locName, false]) then {
                _assaultChance = 0;
            } else {
                // PERMANENT RULE: exactly ONE contested zone per side. While a zone is locked
                // (a captured marker being retaken, or a player-engaged marker), NO other REDFOR
                // marker may launch a separate assault on an unrelated target - all effort is
                // concentrated on the zone. Only the zone marker itself may press an attack.
                private _zoneFocus = if (isNil "MISSION_CORE_ZONE_FOCUS") then { "" } else { MISSION_CORE_ZONE_FOCUS };
                if (_zoneFocus != "" && { _locName != _zoneFocus }) then {
                    _assaultChance = 0;
                } else {
                // Support quality: a marker needs friendly nearby markers to press a real attack.
                // This sets the quality of the push; willingness itself is driven by confidence.
                private _supportFactor = 0;
                switch (true) do {
                    case (_importance == 1): {
                        private _allyNearby = _friendlyNearby select { (_x select 7) >= 1 };
                        if (count _allyNearby > 0) then { _supportFactor = 1; };
                    };
                    case (_importance >= 2 && _importance <= 4): {
                        private _higherNearby = _friendlyNearby select { (_x select 7) >= _importance + 1 };
                        if (count _higherNearby >= 2) then {
                            _supportFactor = 1;
                        } else {
                            _supportFactor = 0.4;
                        };
                    };
                    case (_importance >= 5): {
                        private _lvl5Nearby = _friendlyNearby select { (_x select 7) >= 5 };
                        if (count _lvl5Nearby >= 2) then { _supportFactor = 1; };
                    };
                };
                // Confidence drives willingness. A fresh marker (confidence 5, never attacked) is
                // HIGHLY likely to attack but NOT guaranteed. Being repelled drains confidence and
                // every further attack becomes far less likely. Only when confidence bottoms out
                // at 0 does the marker commit to its ONE all-out attack before becoming exhausted.
                private _willingChance = switch (_conf) do {
                    case 5: { 0.8 };   // first attack: highly likely but not guaranteed
                    case 4: { 0.25 };  // after 1 repel - drops a lot
                    case 3: { 0.12 };  // after 2 repels
                    case 2: { 0.06 };  // after 3 repels
                    case 1: { 0.03 };  // after 4 repels - almost never attacks
                    default { 1 };     // confidence 0: the single all-out attack
                };
                // AMMO is the primary driver of aggression. Ammo-scare markers hold back:
                // <70% halves the chance, <30% goes fully defensive (no attack), 0% passive.
                // The one all-out assault still requires confidence 0 AND enough ammo to fight.
                private _ammoMult = [_locName] call MISSION_CORE_fnc_ammoAggressionMult;
                if (_ammoMult > 0) then {
                    _willingChance = _willingChance * _ammoMult;
                };
                _assaultChance = (_willingChance * (if (_conf <= 0) then { 1 } else { _supportFactor })) min 0.95;
                // Global aggression gates the launch entirely: BELOW the assault threshold no
                // marker attacks at all (enemy holds off); above it, willingness ramps up toward
                // the confidence/support/ammo ceiling. Confidence stays the intensity layer.
                if (_aggFactor <= 0) then { _assaultChance = 0; }
                else { _assaultChance = _assaultChance * (0.25 + 0.75 * _aggFactor); };
                };
            };

            if (random 1 < _assaultChance && count _targets > 0 && !MISSION_CORE_ASSAULT_ACTIVE && time >= MISSION_CORE_ASSAULT_COOLDOWN) then {
                // Value-driven target pick: score every candidate and attack the highest-value one.
                // A valuable target (Factory/HQ) trumps an easily-captured one (Outpost) - but a
                // target that keeps being defended (high defense score) sheds priority until it is
                // no longer worth the blood. Falls back to the first candidate if all tie at 0.
                private _target = _targets select 0;
                private _bestScore = -1;
                {
                    private _tScore = [_x select 0] call MISSION_CORE_fnc_getTargetPriority;
                    if (_tScore > _bestScore) then { _bestScore = _tScore; _target = _x; };
                } forEach _targets;
                private _targetPos = (_target select 1) select 0;
                private _targetArea = _target select 1;
                private _targetSize = (_targetArea select 1);
                if (count _targetArea > 2) then { _targetSize = _targetSize + [(_targetArea select 2)]; };
                private _targetName = _target select 0;

                // Repeated enemy defeats reduce the chance of hitting a hardened target,
                // but a marker that has lost a lot of confidence attacks anyway (desperation)
                private _tScore = MISSION_CORE_DEFENSE_SCORE getOrDefault [_targetName, 0];
                if (_conf > 2 && { _tScore >= 1 } && { random 1 < 0.5 }) then {
                    diag_log format ["AI ASSAULT: %1 target %2 defended %3x before - assault called off", _locName, _targetName, _tScore];
                    continue;
                };

                MISSION_CORE_ASSAULT_ACTIVE = true;
                MISSION_CORE_ASSAULT_COOLDOWN = time + (["assaultCooldown", 2400] call MISSION_CORE_fnc_tune);
                // Broadcast the marker under AI assault so the client garrison tab can flag it
                // as defensible (deploy gate: contested by a player OR under AI assault).
                MISSION_CORE_ASSAULT_TARGET = _targetName;
                publicVariable "MISSION_CORE_ASSAULT_TARGET";
                // PERMANENT RULE: a confidence-0 assault is the marker's ONE all-out attack.
                // The instant it is committed the marker is exhausted and can never attack again
                // for the whole mission - it can only defend from now on. Ensured exactly once.
                if (_conf <= 0) then {
                    MISSION_CORE_EXHAUSTED_MARKERS set [_locName, true];
                    diag_log format ["AI ASSAULT: %1 commits ALL-OUT assault on %2 - exhausted forever after", _locName, _targetName];
                };
                // AMMO: mounting a full assault wave costs ammo from the attacking marker.
                [_locName, ["ammoCostAssaultWave", 3] call MISSION_CORE_fnc_tune] call MISSION_CORE_fnc_consumeAmmo;

                // Armor support: the assault marker requests up to 4 factory-built MBTs and HOLDS
                // the attack until they arrive. Reset the delivery ledger to 0 (only tanks arriving
                // after this moment count for THIS assault), order the tanks to the marker itself,
                // then the wave scope below waits for DELIVERED to hit the request and commits the
                // delivered columns to the push. If no stock exists the waves roll in anyway after
                // the timeout.
                private _assaultTanks = ((["assaultTankBase", 2] call MISSION_CORE_fnc_tune) + floor (_importance * (["assaultTankPerImp", 0.5] call MISSION_CORE_fnc_tune))) min (["assaultTankMax", 4] call MISSION_CORE_fnc_tune);
                // Committing an assault BURNS aggression proportional to its size (tanks + source
                // importance). Repelled or not, the resolve that fuelled the push is spent: after
                // a big assault the enemy drops below the threshold and holds off again.
                private _drain = (["aggressionDrainBase", 4] call MISSION_CORE_fnc_tune)
                              + (_importance * (["aggressionDrainPerImp", 2] call MISSION_CORE_fnc_tune))
                              + (_assaultTanks * (["aggressionDrainPerTank", 3] call MISSION_CORE_fnc_tune));
                [0 - _drain] call MISSION_CORE_fnc_aggressionAdd;
                diag_log format ["AGGRESSION: %1 committed assault on %2 - spent %3 aggression (imp=%4 tanks=%5)", _locName, _targetName, round _drain, _importance, _assaultTanks];
                if (isNil "MISSION_CORE_TANK_DELIVERED") then { MISSION_CORE_TANK_DELIVERED = createHashMap; };
                if (isNil "MISSION_CORE_TANK_DELIVERED_GROUPS") then { MISSION_CORE_TANK_DELIVERED_GROUPS = createHashMap; };
                if (isNil "MISSION_CORE_TANK_REQUESTED") then { MISSION_CORE_TANK_REQUESTED = createHashMap; };
                MISSION_CORE_TANK_DELIVERED set [_locName, 0];
                MISSION_CORE_TANK_DELIVERED_GROUPS set [_locName, []];
                [EAST, _locName, _locPos, _assaultTanks, true] call MISSION_CORE_fnc_orderTank;
                MISSION_CORE_TANK_REQUESTED set [_locName, true];
                diag_log format ["AI ASSAULT: %1 requested %2 factory tanks for the push on %3", _locName, _assaultTanks, _targetName];

                // STAGED ASSAULT: committed groups hold at the source edge until the target is
                // contested, the player releases them from the recruit menu, or the auto-wait
                // expires (leaders then activate the marker themselves). Reset the staging state
                // for this assault before the join sweep stages any group.
                call MISSION_CORE_fnc_resetStagedAssault;

                // Every spawned foot patrol drops patrol and joins the assault, regardless of distance.
                // Groups way too far from the target (beyond 6000m) are despawned instead.
                private _despawnTooFar = [];
                // Live contested zones for the attacking side - used to judge whether an existing
                // one-way order is still "live" (actively defending a fought-over marker) or stale.
                // WHICH markers are contested comes ONLY from MISSION_CORE_CONTESTED (written solely by
                // fn_isMarkerContested). NAMES only - the "am I standing on a live zone" test below
                // needs positions, which it reads from MISSION_CORE_CACHED_POSITIONS, a separate var
                // answering a separate question.
                private _contestedNames = if (isNil "MISSION_CORE_CONTESTED") then { [] } else { keys MISSION_CORE_CONTESTED };
                {
                    if (!(_x getVariable ["MISSION_CORE_REDFOR", false])) then {
                        if ((leader _x) distance _locPos < 3000) then { diag_log format ["AI ASSAULT: %1 skip (not redfor)", groupId _x]; };
                    } else {
                        private _skip = "";
                        // PERMANENT RULE: a squad whose home marker sits inside the assault target's
                        // area holds that ground - it is never routed back to "attack" its own
                        // position (garrisons of an enemy town overlapping a BLUFOR target must not
                        // board trucks and drive back into their own yard).
                        if (count _targetSize >= 2) then {
                            private _hc = _x getVariable ["MISSION_CORE_MARKER_CENTER", getPos leader _x];
                            private _tA = (_targetSize select 0) max 1;
                            private _tB = (_targetSize select 1) max 1;
                            private _tD = if (count _targetSize > 2) then { _targetSize select 2 } else { 0 };
                            private _dx = (_hc select 0) - (_targetPos select 0);
                            private _dy = (_hc select 1) - (_targetPos select 1);
                            private _rx = (_dx * cos _tD) - (_dy * sin _tD);
                            private _ry = (_dx * sin _tD) + (_dy * cos _tD);
                            if ((_rx * _rx) / (_tA * _tA) + (_ry * _ry) / (_tB * _tB) <= 1) then { _skip = "home is target area"; };
                        };
                        if (_skip == "" && { (_x getVariable ["MISSION_CORE_ORDER", ""]) != "" }) then {
                            // PERMANENT RULE (STALE-ORDER RELEASE): a one-way order
                            // ("attack"/"counterattack"/"reinforce") is only a bar to joining a NEW
                            // assault while its target is still LIVE: either this assault itself
                            // (already committed to it) or one of the side's currently contested
                            // zones. A group still carrying such an order from a PREVIOUS engagement
                            // whose target marker flipped / is no longer contested is parked on a dead
                            // task - clear the stale order and let it rejoin the assault instead of
                            // sitting idle forever.
                            private _ord = _x getVariable ["MISSION_CORE_ORDER", ""];
                            private _stale = false;
                            if (_ord in ["attack", "counterattack", "reinforce", "staging"]) then {
                                private _at = _x getVariable ["MISSION_CORE_ATTACK_TARGET", [0, 0, 0]];
                                if (count _at == 0) then {
                                    _stale = true;
                                } else {
                                    private _onThisAssault = (_at distance2D _targetPos) <= 300;
                                    // "Am I standing on a contested marker?" - the NAMES come from MISSION_CORE_CONTESTED and the
                // 250m position test from MISSION_CORE_CACHED_POSITIONS. Two vars, two questions.
                private _onLiveZone = false;
                if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
                    _onLiveZone = (_contestedNames) findIf {
                        private _n = _x;
                        private _zi = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _n };
                        _zi >= 0 && { ((MISSION_CORE_CACHED_POSITIONS select _zi) select 1) distance2D _at <= 250 }
                    } != -1;
                };
                                    _stale = !_onThisAssault && { !_onLiveZone };
                                };
                            };
                            if (_stale) then {
                                diag_log format ["AI ASSAULT: %1 releasing stale %2 order (target no longer contested) to rejoin", groupId _x, _ord];
                                _x setVariable ["MISSION_CORE_ORDER", ""];
                                _x setVariable ["MISSION_CORE_ASSAULT_GROUP", false];
                            } else {
                                _skip = format ["order=%1", _ord];
                            };
                        }
                        else {
                            if ((_x getVariable ["MISSION_CORE_ARMOR_SLOT", ""]) != "") then { _skip = "armor slot"; }
                            else {
                                if (_x getVariable ["MISSION_CORE_AA_TANK", false]) then { _skip = "AA tank"; }
                                else {
                                    if (_x getVariable ["MISSION_CORE_AA_DEFENSE", false]) then { _skip = "AA defense"; }
                                    else {
                                        if (_x getVariable ["MISSION_CORE_DEFENSE_GROUP", false]) then { _skip = "defense group"; }
                                        else {
                                            if ((leader _x) distance _targetPos > 6000) then {
                                                _skip = "way too far";
                                                _despawnTooFar pushBack _x;
                                            };
                                        };
                                    };
                                };
                            };
                        };
                        if (_skip == "") then {
                            diag_log format ["AI ASSAULT: marker patrol %1 stages to assault %2", groupId _x, _targetName];
                            // Committed to the assault - the "target no longer contested" neighbor
                            // cleanup must never retreat/despawn these groups mid-assault.
                            _x setVariable ["MISSION_CORE_ASSAULT_GROUP", true];
                            // STAGED ASSAULT: the group moves to the EDGE of its own (source) marker
                            // on the compass bearing toward the target and HOLDS there. The whole
                            // force advances only once the target is contested / released / the
                            // auto-activate wait expires - never before.
                            [_x, _locPos, (_loc select 1) select 1, _targetPos, _targetSize, _targetName] call MISSION_CORE_fnc_stageAssaultGroup;
                        } else {
                            diag_log format ["AI ASSAULT: %1 skip (%2)", groupId _x, _skip];
                        };
                    };
                } forEach allGroups;

                {
                    diag_log format ["AI ASSAULT: despawning %1 (way too far from target)", groupId _x];
                    [_x] call MISSION_CORE_fnc_deleteGroupCompletely;
                } forEach _despawnTooFar;

                private _srcLabel = [_locName] call MISSION_CORE_fnc_getLocationLabel;
                private _tgtLabel = [_targetName] call MISSION_CORE_fnc_getLocationLabel;
                diag_log format ["AI ASSAULT CALLED: %1 (lvl%2) -> %3 (%4m)", _srcLabel, _importance, _tgtLabel, round(_locPos distance _targetPos)];
                ["DynOps_Assault",
                    ["ENEMY ASSAULT", format ["%1 is staging an attack on %2!\nForces hold at the edge awaiting tank support before the push.", _srcLabel, _tgtLabel]]
                ] remoteExec ["BIS_fnc_showNotification", 0];
                ["Enemy assault staging at %1! They wait at the edge for armor before pushing.", _tgtLabel] remoteExec ["systemChat", 0];

                if (isNil "MISSION_CORE_SPAWNED_GROUPS") then { MISSION_CORE_SPAWNED_GROUPS = []; };
                // PERMANENT RULE: never spawn BLUFOR defenses inside a marker the player JUST
                // captured (still in its 10-minute occupied/hold phase). The occupier must hold it
                // with their own units; BLUFOR bunkers materialize only the NEXT time it is defended.
                private _defGrp = grpNull;
                if (!([_targetName] call MISSION_CORE_fnc_isOccupied)) then {
                    _defGrp = [_targetPos, _targetSize, WEST, MISSION_CORE_BLUFOR_DATA, _target select 7, _locPos] call MISSION_CORE_fnc_spawnDefenses;
                    if (!isNull _defGrp) then { MISSION_CORE_SPAWNED_GROUPS pushBack _defGrp; };
                    if (isNil "MISSION_CORE_DEFENSE_ASSIGN") then { MISSION_CORE_DEFENSE_ASSIGN = createHashMap; };
                    if (!isNull _defGrp) then { MISSION_CORE_DEFENSE_ASSIGN set [_targetName, _defGrp]; };
                } else {
                    diag_log format ["AI ASSAULT: %1 target %2 still occupied - no BLUFOR defenses spawned", _locName, _targetName];
                };

                [_targetPos, _locPos, _locName, _targetName, _importance, _defGrp, _targetSize, _assaultTanks, (_loc select 1) select 1] spawn {
                    params ["_targetPos", "_sourcePos", "_sourceName", "_targetName", "_importance", "_defGrp", "_targetSize", "_assaultTanks", "_srcSize"];
                    // PERMANENT RULE (NON-COMBAT-EFFECTIVE MARKERS): this controller is ONE assault
                    // released FROM _sourceName, and it never calls sendCounterAttack - the wave
                    // groups below and the delivered tank columns build their own waypoints and set
                    // MISSION_CORE_ORDER directly. That makes this path a real bypass of the
                    // fn_sendCounterAttack backstop, so it needs its own gate. exitWith rather than
                    // continue, because the unit of refusal is the whole release, not one wave.
                    // The log and the early return are SEPARATE statements on purpose: a bare
                    // exitWith nested inside a then block is this mission's documented parse-error
                    // trap (fn_isMarkerContested.sqf:208), so the return is hoisted to a
                    // function-scope one-liner and only the diag_log stays in the then block.
                    private _srcRow = [];
                    if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
                        _srcRow = MISSION_CORE_CACHED_POSITIONS select { (_x select 0) == _sourceName };
                    };
                    private _srcBlocked = (count _srcRow > 0) && { [_srcRow select 0] call MISSION_CORE_fnc_isNonCombatEffective };
                    if (_srcBlocked) then {
                        diag_log format ["NON-COMBAT-EFFECTIVE RULE: %1 mounts no assault on %2 - source marker is non-combat-effective", _sourceName, _targetName];
                    };
                    if (_srcBlocked) exitWith {};
                    // Assault waves use proper CfgGroups infantry squad templates (real combat
                    // riflemen); all-men combat groups only as a last resort.
                    private _infPool = [(MISSION_CORE_REDFOR_DATA select 17)] call MISSION_CORE_fnc_getInfTemplates;
                    // The assault waits for the requested factory/base tanks to be built and
                    // delivered to the marker before launching. The wait scales with the request so
                    // the tank economy (tankBuildInterval seconds per tank) actually has time to
                    // produce them all; a 2-tank request waits ~2 build-cycles, 3 ~3, 4 ~4. If the
                    // tanks still never materialize the all-out waves roll in regardless. The
                    // deadline is anchored to ASSAULT START and the tanks build DURING the staged
                    // edge wait, so columns materialize around the moment the force is released.
                    private _buildPeriod = ["tankBuildInterval", 600] call MISSION_CORE_fnc_tune;
                    private _tankDeadline = time + (_assaultTanks * _buildPeriod) + 60;
                    // REDFOR GATE: the force holds at its source edge ONLY until the requested
                    // factory tanks are built and delivered (delivery ledger hits the request) or
                    // the deadline passes and the waves roll in regardless. No contested check and
                    // no player release - the AI commander presses the attack itself the moment its
                    // armor is on the ground. Tanks build DURING this edge wait, so their columns
                    // materialize around the exact moment the force is released.
                    private _tanksArrived = false;
                    while { time < _tankDeadline } do {
                        if ((MISSION_CORE_TANK_DELIVERED getOrDefault [_sourceName, 0]) >= _assaultTanks) exitWith { _tanksArrived = true; };
                        sleep 10;
                    };
                    [_targetPos, _targetSize, _targetName] call MISSION_CORE_fnc_releaseStagedAssault;
                    diag_log format ["AI ASSAULT STAGING: %1 released toward %2 (tanksArrived=%3)", _sourceName, _targetName, _tanksArrived];
                    if (_tanksArrived) then {
                        private _held = MISSION_CORE_TANK_DELIVERED_GROUPS getOrDefault [_sourceName, []];
                        private _delivered = MISSION_CORE_TANK_DELIVERED getOrDefault [_sourceName, 0];
                        // Any tanks that were delivered ABSTRACTLY (never materialized - no player was
                        // near enough to see the convoy) have no live column to commit. Spawn them now
                        // so the assault still gets its full factory-built tank force on the ground.
                        private _missing = (_delivered - (count _held)) max 0;
                        private _tankGroups = +_held;
                        if (_missing > 0) then {
                            private _col = [_sourcePos, _sourceName, _missing, _targetPos] call MISSION_CORE_fnc_assaultSpawnTankColumn;
                            if (!isNull _col) then { _tankGroups pushBack _col; };
                        };
                        [_tankGroups, _targetPos, _targetSize] call MISSION_CORE_fnc_assaultCommitTankColumns;
                        MISSION_CORE_TANK_DELIVERED_GROUPS set [_sourceName, []];
                        diag_log format ["AI ASSAULT: %1 committing %2 tank columns to %3", _sourceName, count _tankGroups, _targetName];
                    } else {
                        diag_log format ["AI ASSAULT: %1 no factory tanks delivered - waves launch anyway", _sourceName];
                    };
                    private _srcLbl2 = [_sourceName] call MISSION_CORE_fnc_getLocationLabel;
                    private _tgtLbl2 = [_targetName] call MISSION_CORE_fnc_getLocationLabel;
                    // Declared here rather than read from upstream: the only gate on this
                    // block is the armor wait at L334-337, so _tanksArrived already says
                    // which of the two conditions released the wave. It was undefined at the
                    // log line below, which threw every time an assault launched.
                    private _releaseReason = if (_tanksArrived) then { "armor delivered" } else { "armor deadline" };
                    diag_log format ["AI ASSAULT WAVE: %1 -> %2 arriving now (release: %3)", _srcLbl2, _tgtLbl2, _releaseReason];
                    ["DynOps_AssaultWarn",
                        ["ASSAULT UNDERWAY", format ["Enemy forces from %1 are attacking %2!\nDefend the position!", _srcLbl2, _tgtLbl2]]
                    ] remoteExec ["BIS_fnc_showNotification", 0];

                    private _waveRes = [_sourcePos, _sourceName, _importance, _infPool, _targetPos, _targetSize] call MISSION_CORE_fnc_assaultSpawnWaves;
                    private _assaultWaves = _waveRes select 0;
                    private _waveTrucks = _waveRes select 1;
                    private _waveDrvGroups = _waveRes select 2;

                    sleep 300;
                    private _totalKilled = 0;
                    private _totalUnits = 0;
                    {
                        if (!isNull _x) then {
                            private _units = units _x;
                            _totalUnits = _totalUnits + count _units;
                            private _toKill = floor (count _units * 0.8);
                            for "_i" from 1 to _toKill do {
                                if (count _units > 0 && {alive (_units select 0)}) then {
                                    (_units select 0) setDamage 1;
                                    _totalKilled = _totalKilled + 1;
                                };
                            };
                        };
                    } forEach _assaultWaves;
                    // Wave resolution complete - clear the trucks and their dedicated driver groups
                    {
                        private _drvGrp = _x;
                        if (!isNull _drvGrp) then { { deleteVehicle _x; } forEach (units _drvGrp); };
                    } forEach _waveDrvGroups;
                    { if (!isNull _x) then { deleteVehicle _x; }; } forEach _waveTrucks;
                    { if (!isNull _x) then { deleteGroup _x; }; } forEach _waveDrvGroups;
                    // Wave infantry groups were registered in MISSION_CORE_SPAWNED_GROUPS to count
                    // toward the foot cap. They are now resolved (killed) - drop them from the global
                    // registry so the cap isn't cluttered with dead residue.
                    if (!isNil "MISSION_CORE_SPAWNED_GROUPS") then { MISSION_CORE_SPAWNED_GROUPS = MISSION_CORE_SPAWNED_GROUPS - _assaultWaves; };
                    private _tgtLbl3 = [_targetName] call MISSION_CORE_fnc_getLocationLabel;
                    diag_log format ["AI ASSAULT ENDED: %1/%2 OPFOR killed (80%% resolution)", _totalKilled, _totalUnits];
                    ["DynOps_AssaultRepelled",
                        ["ASSAULT REPELLED", format ["%1 OPFOR eliminated at %2.\nNext assault window opens in 40 minutes.", _totalKilled, _tgtLbl3]]
                    ] remoteExec ["BIS_fnc_showNotification", 0];
                    MISSION_CORE_ASSAULT_ACTIVE = false;
                    MISSION_CORE_ASSAULT_TARGET = "";
                    publicVariable "MISSION_CORE_ASSAULT_TARGET";
                    [_targetPos] call MISSION_CORE_fnc_renewDefenses;
                    if (!isNull _defGrp && { !(isNil "MISSION_CORE_DEFENSE_ASSIGN") }) then { MISSION_CORE_DEFENSE_ASSIGN deleteAt _targetName; };

                    // PERMANENT RULE: ownership NEVER flips through an assault resolution. A marker
                    // is captured only in the replenish loop (active + BLUFOR inside + 50% manpower
                    // loss). Winning an assault only hardens the defense score and drains confidence.
                    private _score = MISSION_CORE_DEFENSE_SCORE getOrDefault [_targetName, 0];
                    MISSION_CORE_DEFENSE_SCORE set [_targetName, _score + 1];
                    diag_log format ["AI ASSAULT: %1 defended (score now %2) - future assaults on it reduced", _targetName, _score + 1];
                    // Being repelled drains the SOURCE marker's confidence. Fresh markers (conf 5)
                    // are highly likely to attack on their first try, but every repel drops that
                    // chance hard until confidence bottoms out at 0, which fires the marker's ONE
                    // all-out attack and then permanently exhausts it (defend only).
                    if !(isNil "MISSION_CORE_AI_CONFIDENCE") then {
                        private _cv = MISSION_CORE_AI_CONFIDENCE getOrDefault [_sourceName, 5];
                        MISSION_CORE_AI_CONFIDENCE set [_sourceName, (_cv - 1) max 0];
                    };
                };
            };
        } forEach _redLocs;
        };
    };
};
