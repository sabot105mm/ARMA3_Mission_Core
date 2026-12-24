// =====================================================================
// QUADRANT LOGIC - the RULES for how a quadrant is fought.
//
// The task authority (fn_taskAuthority.sqf) decides WHETHER a group gets a
// quadrant task. This file decides everything about HOW that quadrant is
// run: which players map to which quadrant, the staged backlog, the batch
// throttle, the one-by-one release, the patrol tiering, the purge and the
// re-eval / hunt-sight repoint rules. It draws no waypoint itself - it calls
// the ACTION script (fn_quadrantEngage.sqf) which owns issueQuadrantSAD.
// =====================================================================

// Returns true while a group sits in the quadrant staging backlog (claimed but not yet released).
// Every other re-tasker (commitToBattle, sendCounterAttack, defenseSpotLoop, suppressedReaction,
// restartPatrol, longRangeReaction) must skip staged squads or they get stolen between staging and
// release. The backlog itself is authoritative - the flag dies automatically on purge/release.
MISSION_CORE_fnc_isQuadrantStaged = {
    params ["_grp"];
    if (isNil "MISSION_CORE_QUAD_BACKLOG") exitWith { false };
    (MISSION_CORE_QUAD_BACKLOG findIf { (_x select 1) == _grp }) != -1
};

// Per-marker engagement tick. Returns true if foot defenders were (scheduled to be) engaged.
MISSION_CORE_fnc_quadrantEngage = {
    params ["_loc", "_engagedPlayers", "_defenders", "_markerName", "_locPos", "_engageRadius"];
    if (count _engagedPlayers == 0) exitWith { false };
    // PERMANENT RULE: Outposts and light infrastructure (Powerplants / Solar) are tiny markers -
    // a quadrant sweep collapses the whole defense onto the player's exact feet. They never get the
    // quadrilateral sweep/SAD order; the garrison simply holds its own marker.
    if (!([_loc] call MISSION_CORE_fnc_markerAllowsQuad)) exitWith { false };
    private _mkrArea = _loc select 1;
    private _size = if (count _mkrArea > 1) then { _mkrArea select 1 } else { [200, 200] };
    private _dir = if (count _mkrArea > 2) then { _mkrArea select 2 } else { 0 };
    private _shape = if (count _mkrArea > 3) then { _mkrArea select 3 } else { "ELLIPSE" };
    private _perTargetMax = ["quadrantPerTargetMax", 99] call MISSION_CORE_fnc_tune;
    private _releasePerTick = ["quadrantReleasePerTick", 3] call MISSION_CORE_fnc_tune;
    private _batchInterval = ["quadrantBatchInterval", 90] call MISSION_CORE_fnc_tune;
    if (isNil "MISSION_CORE_QUAD_BACKLOG") then { MISSION_CORE_QUAD_BACKLOG = []; };
    if (isNil "MISSION_CORE_QUAD_BATCH_TIMER") then { MISSION_CORE_QUAD_BATCH_TIMER = createHashMap; };
    if (isNil "MISSION_CORE_QUAD_SENT") then { MISSION_CORE_QUAD_SENT = createHashMap; };

    // 1) Distinct quadrant targets from engaged players (dedupe by quadrant -> bigger per-quadrant
    //    force when several players share it).
    private _targets = [];   // [_targetPos, quadrantIdx, depthFrac]
    {
        private _p = _x;
        private _qi = [_locPos, _size, _dir, getPos _p, _shape] call MISSION_CORE_fnc_quadrantOf;
        private _q = _qi select 0;
        if (_targets findIf { (_x select 1) == _q } == -1) then {
            private _qt = [_locPos, _size, _dir, getPos _p, (_qi select 1), _shape] call MISSION_CORE_fnc_quadrantTarget;
            _targets pushBack [getPosATL _p, _q, _qt select 1, _qt select 0];
        };
    } forEach _engagedPlayers;

    // Log each distinct quadrant target: the driving player's position IS the sweep box center (approach/
    // SAD/ring center all pivot on it, no exception); the anchor is the old depth-fraction proxy, kept
    // for comparison only.
    {
        _x params ["_pPos", "_tQ", "_tDepth", "_anchor"];
        diag_log format ["AI COMMANDER: QUAD TARGET %1 (q=%2) player=%3 center=%4 anchor=%5 depth=%6", _markerName, (["NE", "SE", "SW", "NW"] select _tQ), _pPos, _pPos, _anchor, _tDepth];
    } forEach _targets;

    // 2) Purge stale staged tasks for this marker (dead / already ordered / out of range).
    //    Dismounted counter-attack squads (MISSION_CORE_QUAD_ARRIVED) are exempt from the staging
    //    radius while they march in - they were already heading to this marker on foot, so an
    //    ARRIVED squad outside the 300m ring must not be purged before its release turn.
    MISSION_CORE_QUAD_BACKLOG = MISSION_CORE_QUAD_BACKLOG select {
        ((_x select 0) != _markerName) ||
        { !isNull (_x select 1) &&
          { { alive _x } count units (_x select 1) > 0 } &&
          { (((_x select 1) getVariable ["MISSION_CORE_ORDER", ""]) == "" ||
            { (((_x select 1) getVariable ["MISSION_CORE_ORDER", ""]) == "defendSpawn") &&
              { ((_x select 1) getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == _markerName } }) } &&
          { ((leader (_x select 1)) distance _locPos <= _engageRadius) ||
            { (_x select 1) getVariable ["MISSION_CORE_QUAD_ARRIVED", false] } ||
            { ((_x select 1) getVariable ["MISSION_CORE_ORDER", ""]) == "defendSpawn" } } }
    };

    // 3) Stage up to _perTargetMax NEW groups per target per tick, nearest-first, from eligible
    //    defenders. This is a per-tick staging BATCH gated by a per-target throttle: we send a batch
    //    of up to _perTargetMax, then WAIT _batchInterval seconds (a few minutes) in case MORE
    //    players become spotted before committing the next batch - so a lone player gets one wave,
    //    a pause, then the next wave, instead of the whole garrison dumping in at once. Step 4 still
    //    releases one group per tick within a batch. "Always keep sending all the foot groups, one
    //    batch of them at a time."
    {
        _x params ["_target", "_q", "_depth"];
        // Per-target batch throttle: no new staging for this target until the interval has elapsed.
        private _tkey = _markerName + "_" + str _target;
        if (time < (MISSION_CORE_QUAD_BATCH_TIMER getOrDefault [_tkey, -1e10])) then { continue; };
        private _stagedThisTick = 0;
        for "_s" from 0 to (_perTargetMax - 1) do {
            // Every squad already queued in this marker's backlog is excluded regardless of its
            // stored target position - a moving target must never allow a double-stage.
            private _stagedGroups = MISSION_CORE_QUAD_BACKLOG select { (_x select 0) == _markerName } apply { _x select 1 };
            private _pick = _defenders select {
                (((_x getVariable ["MISSION_CORE_ORDER", ""]) == "") ||
                 { ((_x getVariable ["MISSION_CORE_ORDER", ""]) == "counterattack") ||
                   { ((_x getVariable ["MISSION_CORE_ORDER", ""]) == "defendSpawn") &&
                     { (_x getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == _markerName } } }) &&
                // Never SAD a group still mounted in its transport truck for a quadrant - that has
                // the truck roll straight at the player. Only on-foot groups participate: the truck
                // keeps driving in, splitAfterDismount breaks the foot off, and footArrival makes
                // those foot groups eligible once they're dismounted and sweeping the marker.
                { { vehicle _x == _x } count units _x == count units _x } &&
                { ((leader _x) distance _locPos <= _engageRadius) ||
                  { ((_x getVariable ["MISSION_CORE_ORDER", ""]) == "defendSpawn") &&
                    { (_x getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == _markerName } } } &&
                { !(_x in _stagedGroups) } &&
                // Never stage a squad owned by a rolling abstract leg or holding a live task lock.
                // A BLU DEFEND-displaced defender is the exception: its saved lock froze for the
                // displacement, and the quad claim supersedes it until the restore writes it back.
                { (!([_x] call MISSION_CORE_fnc_groupBusy)) ||
                  { ((_x getVariable ["MISSION_CORE_ORDER", ""]) == "defendSpawn") &&
                    { (_x getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == _markerName } } } &&
                // Dismounted counter-attack squads queued by splitAfterDismount are already in the
                // backlog - never re-stage them, even if the driving player shifted a few meters and
                // the target-position match above missed them.
                { !(_x getVariable ["MISSION_CORE_QUAD_ARRIVED", false]) }
            };
            if (count _pick == 0) exitWith {};
            _pick = [_pick, [], { (leader _x) distance2D _target }, "ASCEND"] call BIS_fnc_sortBy;
            private _stagedGrp = _pick select 0;
            // An on-foot counter-attack squad is now owned by the quadrant response: drop the old
            // counter-attack order so the release step can hand it the quadrant sweep instead of a
            // stale counter-attack that would otherwise sit in the backlog forever.
            if ((_stagedGrp getVariable ["MISSION_CORE_ORDER", ""]) == "counterattack") then {
                _stagedGrp setVariable ["MISSION_CORE_ORDER", ""];
            };
            MISSION_CORE_QUAD_BACKLOG pushBack [_markerName, _stagedGrp, _target, _q, _depth];
            _stagedThisTick = _stagedThisTick + 1;
        };
        // This batch of defenders is committed - hold the next batch until the interval elapses (a
        // paused wave), so a lone player isn't swamped by every group at once.
        if (_stagedThisTick > 0) then { MISSION_CORE_QUAD_BATCH_TIMER set [_tkey, time + _batchInterval]; };
    } forEach _targets;

    // 4) Release "one by one": up to _releasePerTick group per target this tick, rest stay staged.
    private _counts = createHashMap;
    private _remaining = [];
    {
        _x params ["_m", "_g", "_target", "_q", "_depth"];
        if (_m != _markerName) then { _remaining pushBack _x; continue; };
        private _key = str _target;
        if ((_counts getOrDefault [_key, 0]) >= _releasePerTick) then { _remaining pushBack _x; continue; };
        if (isNull _g) then { continue; };
        if ({ alive _x } count units _g == 0) then { continue; };
        // A staged squad whose ORDER became non-empty was hijacked after staging (some re-tasker
        // missed the isQuadrantStaged guard). Log it so the culprit surfaces instead of silently
        // dropping the squad from the backlog. A BLU DEFEND-displaced squad keeps ORDER
        // "defendSpawn" through staging on purpose - it is still valid here.
        private _gOrder = _g getVariable ["MISSION_CORE_ORDER", ""];
        private _isDisplaced = (_gOrder == "defendSpawn") && { (_g getVariable ["MISSION_CORE_BLU_DEFEND_MARKER", ""]) == _markerName };
        if ((_gOrder != "") && { !_isDisplaced }) then {
            diag_log format ["AI COMMANDER: QUAD %1 staged %2 hijacked while staged (order=%3) - dropped from backlog", _markerName, groupId _g, _gOrder];
            continue;
        };
        // Tier the patrol box: squads ALREADY on this quadrant define the shrink for the newcomer.
        // At release time this squad's order is still "" (or "defendSpawn" for a displaced
        // defender), so _pat counts only the squads already patrolling the same marker+quadrant -
        // the newcomer is one more.
        private _pat = { (_x getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_x getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _m } && { (_x getVariable ["MISSION_CORE_QUAD_Q", -1]) == _q } } count _defenders;
        // LOGIC stamps; the action script above issues only waypoints. issueQuadrantSAD normally
        // refuses a non-empty ORDER; a displaced defender's defendSpawn is force-replaced here.
        [_g, "quad", _m] call MISSION_CORE_fnc_claimTask;
        [_g, _target, _m, _q, _depth, _isDisplaced, _locPos, _size, _dir, (0.9 ^ _pat), _shape] call MISSION_CORE_fnc_issueQuadrantSAD;
        _counts set [_key, (_counts getOrDefault [_key, 0]) + 1];
        MISSION_CORE_QUAD_SENT set [_markerName, (MISSION_CORE_QUAD_SENT getOrDefault [_markerName, 0]) + 1];
        diag_log format ["AI COMMANDER: QUAD released %1 for %2 (targets=%3, releasePerTick=%4, backlog=%5, dispatched=%6)", groupId _g, _markerName, count _targets, _releasePerTick, count MISSION_CORE_QUAD_BACKLOG, MISSION_CORE_QUAD_SENT getOrDefault [_markerName, 0]];
    } forEach MISSION_CORE_QUAD_BACKLOG;
    MISSION_CORE_QUAD_BACKLOG = _remaining;

    // 5) Every few minutes, re-evaluate groups HOLDING AN OLD quadrant order: if the player(s)
    //    driving that quadrant have since moved into a different quadrant, force-repoint the squad
    //    to the new quadrant (a fresh sweep + SAD) instead of leaving it patrolling where the
    //    player used to be. Fresh (< re-eval interval) quadrant orders are left alone.
    private _reEvalInterval = ["quadrantReEvalInterval", 300] call MISSION_CORE_fnc_tune;
    if (isNil "MISSION_CORE_QUAD_REEVAL") then { MISSION_CORE_QUAD_REEVAL = createHashMap; };
    private _rkey = "reeval_" + _markerName;
    if (time >= (MISSION_CORE_QUAD_REEVAL getOrDefault [_rkey, 0])) then {
        MISSION_CORE_QUAD_REEVAL set [_rkey, time + _reEvalInterval];
        {
            private _grp = _x;
            if ((_grp getVariable ["MISSION_CORE_ORDER", ""]) == "engage" &&
                { (_grp getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _markerName } &&
                { (_grp getVariable ["MISSION_CORE_QUAD_TIME", 0]) < (time - _reEvalInterval) } &&
                { count _engagedPlayers > 0 }) then {
                private _p0 = _engagedPlayers select 0;
                private _qi = [_locPos, _size, _dir, getPos _p0, _shape] call MISSION_CORE_fnc_quadrantOf;
                private _nq = _qi select 0;
                private _oldQ = _grp getVariable ["MISSION_CORE_QUAD_Q", -1];
                if (_nq != _oldQ) then {
                    private _qt = [_locPos, _size, _dir, getPos _p0, (_qi select 1), _shape] call MISSION_CORE_fnc_quadrantTarget;
                    // The group already holds "engage" on _markerName, so _pat counts it too - the
                    // repointed squad keeps its own patrol tier (no re-tiering from the move).
                    private _pat = { (_x getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_x getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _markerName } && { (_x getVariable ["MISSION_CORE_QUAD_Q", -1]) == _nq } } count _defenders;
                    // Re-point re-claims the SAME key; claimTask is idempotent and never extends the clock.
                    [_grp, "quad", _markerName] call MISSION_CORE_fnc_claimTask;
                    [_grp, getPosATL _p0, _markerName, _nq, _qt select 1, true, _locPos, _size, _dir, (0.9 ^ (_pat - 1)), _shape] call MISSION_CORE_fnc_issueQuadrantSAD;
                    diag_log format ["AI COMMANDER: QUAD re-eval %1 repointed %2 -> %3 (player moved quadrants)", groupId _grp, (["NE", "SE", "SW", "NW"] select _oldQ), (["NE", "SE", "SW", "NW"] select _nq)];
                };
            };
        } forEach _defenders;
    };

    private _ongoingQ = { (_x getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_x getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _markerName } } count _defenders;
    diag_log format ["AI COMMANDER: QUAD %1 targets=%2 defenders=%3 staged/backlog=%4 releasePerTick=%5 onQuadrant=%6 dispatched=%7", _markerName, count _targets, count _defenders, count MISSION_CORE_QUAD_BACKLOG, _releasePerTick, _ongoingQ, MISSION_CORE_QUAD_SENT getOrDefault [_markerName, 0]];

    true
};

// Hunt-sighting quadrant update: when a hunt contingent ACTUALLY re-sights a player (real LOS
// contact - not the stale LKP), that is fresh shared intel. Repoint every quadrant order currently
// held ("marked") for that player's contested marker onto his fresh position, even if he only crept
// WITHIN the same quadrant - the re-eval step above only repoints when he crosses into a DIFFERENT
// quadrant, so without this a player who hides in one sector would keep every sweep box locked onto
// where he used to stand. Fires only on a real hunt sighting (rare), so the geometry cost is fine.
MISSION_CORE_fnc_updateQuadrantsForPlayer = {
    params ["_player", "_pos"];
    if (isNull _player) exitWith {};
    if (isNil "MISSION_CORE_SPAWNED_GROUPS") exitWith {};
    if (isNil "MISSION_CORE_CACHED_POSITIONS") exitWith {};
    // TWO SEPARATE QUESTIONS, TWO SEPARATE VARS.
    // (1) which markers are contested - MISSION_CORE_CONTESTED, written solely by fn_isMarkerContested.
    // (2) their positions - MISSION_CORE_CACHED_POSITIONS, for the closest-zone-to-the-sight pick and
    //     for the size lookup below.
    if (isNil "MISSION_CORE_CONTESTED") exitWith {};
    if (isNil "MISSION_CORE_CACHED_POSITIONS") exitWith {};
    private _markerName = "";
    private _zd = 1e10;
    {
        private _n = _x;
        private _i = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _n };
        if (_i >= 0) then {
            private _d = ((MISSION_CORE_CACHED_POSITIONS select _i) select 1) distance2D _pos;
            if (_d < _zd) then { _zd = _d; _markerName = _n; };
        };
    } forEach (keys MISSION_CORE_CONTESTED);
    if (_markerName == "") exitWith {};
    // The single contested zone this player drives (closest contested marker to the sight).
    private _idx = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _markerName };
    if (_idx < 0) exitWith {};
    private _loc = MISSION_CORE_CACHED_POSITIONS select _idx;
    private _locPos = _loc select 1;
    private _size = [200, 200];
    if (count _loc > 8) then { private _sz = _loc select 8; if (count _sz > 0) then { _size = _sz; }; };
    private _dir = if (count _size > 2) then { _size select 2 } else { 0 };
    private _shape = markerShape _markerName;
    if (_shape == "ICON") then { _shape = "ELLIPSE"; };
    private _qi = [_locPos, _size, _dir, _pos, _shape] call MISSION_CORE_fnc_quadrantOf;
    private _nq = _qi select 0;
    private _qt = [_locPos, _size, _dir, _pos, (_qi select 1), _shape] call MISSION_CORE_fnc_quadrantTarget;
    // Mirror the re-eval tiering: the repointed squad already holds "engage" on this marker, so it
    // counts itself in _pat and keeps its own patrol tier (no re-tiering from the move).
    private _pat = { (_x getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_x getVariable ["MISSION_CORE_QUAD_MARKER", ""]) == _markerName } && { (_x getVariable ["MISSION_CORE_QUAD_Q", -1]) == _nq } } count MISSION_CORE_SPAWNED_GROUPS;
    private _upd = 0;
    {
        private _grp = _x;
        if (isNull _grp || { { alive _x } count units _grp == 0 }) then { continue; };
        if ((_grp getVariable ["MISSION_CORE_ORDER", ""]) != "engage") then { continue; };
        if ((_grp getVariable ["MISSION_CORE_QUAD_MARKER", ""]) != _markerName) then { continue; };
        // Re-point re-claims the SAME key; claimTask is idempotent and never extends the clock.
        [_grp, "quad", _markerName] call MISSION_CORE_fnc_claimTask;
        [_grp, getPosATL _player, _markerName, _nq, _qt select 1, true, _locPos, _size, _dir, (0.9 ^ (_pat - 1)), _shape] call MISSION_CORE_fnc_issueQuadrantSAD;
        _upd = _upd + 1;
    } forEach MISSION_CORE_SPAWNED_GROUPS;
    if (_upd > 0) then {
        diag_log format ["AI COMMANDER: QUAD hunt-sight repointed %1 group(s) for %2 at %3 onto %4", _upd, (name _player), _markerName, (["NE", "SE", "SW", "NW"] select _nq)];
    };
};
