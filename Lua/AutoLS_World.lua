-- AutoLS World - automatic weapon reactions for Monster Hunter: World.
-- Iceborne 15.23. Iai, Foresight, dodges and Great Sword tackles are driven
-- entirely by this script.

local CONFIG = {
    enabled = true,
    edition = "LEGIT",
    version = "0.2.2-AutoDefenseR17",
    show_startup_message = true,
    debug_log = true,

    greatsword_weapon_type = 0,
    longsword_weapon_type = 3,
    dual_blades_weapon_type = 2,
    bow_weapon_type = 11,
    lance_weapon_type = 6,
    bow_drawn_dodge = 18,
    bow_charge_step_front = 85, -- WP_11::CHARGE_STEP_FRONT
    bow_charge_step_back = 86,
    bow_charge_step_left = 87,
    bow_charge_step_right = 88,

    greatsword_charge_start_action = 84,  -- WP_00::IDLE_TO_CHARGE
    greatsword_charge_action = 85,        -- WP_00::CHARGE
    greatsword_charge_turn_action = 100, -- WP_00::CHARGE_TURN
    greatsword_tackle_action = 79,        -- WP_00::SPIRIT_TACKLE
    greatsword_strong_charge_action = 86, -- WP_00::STRONG_CHARGE
    greatsword_strong_charge_turn_action = 101,
    greatsword_side_charge_action = 102,  -- WP_00::SIDE_CHARGE
    greatsword_tackle_2_action = 80,

    iai_stance_action = 99,      -- WP_03::IAIGIRI_LOOP
    iai_release_action = 102,    -- WP_03::IAIGIRI_H
    foresight_action = 86,       -- WP_03::BACK_STEP_ATTACK

    drawn_roll_forward = 18,
    drawn_roll_left = 20,        -- WP_03::DODGE_L
    drawn_roll_right = 21,       -- WP_03::DODGE_R
    drawn_roll_back = 22,        -- WP_03::DODGE_B
    dual_blades_normal_dodge = 18, -- WP_02::DODGE
    dual_blades_demon_dodge = 105, -- WP_02::KIJIN_DODGE
    sheathed_roll_start = 53,
    input_override_frames = 6,

    roll_entry_grace_frames = 8,
    roll_min_tail_frames = 18,
    roll_quiet_release_frames = 6,
    roll_max_protection_frames = 120,

    foresight_quiet_frames = 1,
}

local SETTINGS_PATH = "./Lua/AutoLS_Settings.ini"
local ISS_LOG_PATH = "./logs/AutoLS_ISS.log"

local GAMEPAD_BASE_ADDRESS = 0x1451C4558

local state = {
    enabled = CONFIG.enabled,
    weapon_enabled = {
        [CONFIG.greatsword_weapon_type] = false,
        [CONFIG.longsword_weapon_type] = true,
        [CONFIG.dual_blades_weapon_type] = false,
        [CONFIG.bow_weapon_type] = false,
        [CONFIG.lance_weapon_type] = false,
    },
    frame = 0,
    player = nil,
    weapon_data = nil,
    gamepad = nil,
    invulnerable = false,
    armed_reaction = nil,
    armed_action_id = nil,
    armed_action_target = nil,
    armed_weapon_type = nil,
    fault_reported = false,
    input_override = nil,
    roll_protection = nil,
    has_foresight_hit = false,
    last_hit_observed_frame = -100000,
    last_foresight_hit_source = nil,
    last_foresight_source_action = nil,
    key_ctrl_1_down = false,
    key_ctrl_2_down = false,
    key_ctrl_3_down = false,
    key_ctrl_4_down = false,
    key_ctrl_5_down = false,
}

local PRE_HIT_HOOK_ADDRESS = 0x141F5180B

local FORCED_DAMAGE_HOOK_ADDRESS = 0x141218BF1
local REAL_DAMAGE_HOOK_ADDRESS = 0x141218C57
local DAMAGE_ABORT_ADDRESS = 0x141218EF5
local PLAYER_SLOT_STRIDE = 0x13F40
local hit_count = 0
local hit_source = nil
local hit_invulnerable = false
local pending_hit_source = nil
local pending_hit_info = nil
local roar_hit_pending = false
local greatsword_prehit_armed = false
local remote_hunters = {}
local last_hit_meta = nil
local last_skip_log_frame = -100000
local last_skip_sig = nil
local last_seen_contact = nil
local active_iai_track = nil
local pending_immediate_proc_log = nil
local prev_ls_action_target = nil
local prev_ls_action_id = nil
local prev_ls_was_auto_iai = false

local function matches_remote_hunter_slot(pointer, local_player)
    if type(pointer) ~= "number" or type(local_player) ~= "number" then
        return false
    end
    local delta = math.abs(pointer - local_player)
    return delta == PLAYER_SLOT_STRIDE
        or delta == PLAYER_SLOT_STRIDE * 2
        or delta == PLAYER_SLOT_STRIDE * 3
end

local function is_remote_hunter(pointer, local_player)
    return type(pointer) == "number"
        and (remote_hunters[pointer] == true
            or matches_remote_hunter_slot(pointer, local_player))
end

local function hook_read_pointer(base, offset)
    if type(base) ~= "number" or base <= 0
        or type(SafeGetAddress) ~= "function"
    then
        return nil
    end
    local ok, pointer = pcall(SafeGetAddress, base, { offset })
    if ok and type(pointer) == "number" and pointer > 0 then
        return pointer
    end
    return nil
end

local function hook_read_value(address, value_type)
    if type(address) ~= "number" or address <= 0
        or type(SafeGetAddressData) ~= "function"
    then
        return nil
    end
    local ok, value = pcall(SafeGetAddressData, address, value_type)
    if ok and type(value) == "number" then
        return value
    end
    return nil
end

local function iss_log(tag, msg)
    if not CONFIG.debug_log or type(io) ~= "table" or type(io.open) ~= "function" then
        return
    end
    pcall(function()
        local f = io.open(ISS_LOG_PATH, "a")
        if not f then
            return
        end
        local ts = type(os) == "table" and type(os.date) == "function"
            and os.date("%Y-%m-%d %H:%M:%S") or "?"
        f:write(string.format("[%s] [%s] %s\n", ts, tostring(tag), tostring(msg)))
        f:close()
    end)
end

local function read_ls_vitals(player)
    if type(player) ~= "number" or player <= 0 then
        return nil, nil
    end
    local entity = hook_read_pointer(player, 0x76B0)
    local lvl = entity and hook_read_value(entity + 0x2370, "int") or nil
    local health = hook_read_pointer(player, 0x7630)
    local hp = health and hook_read_value(health + 0x64, "float") or nil
    return lvl, hp
end

local function read_ls_iai_flags(player)
    if type(player) ~= "number" or player <= 0 then
        return nil, nil
    end
    local entity = hook_read_pointer(player, 0x76B0)
    if not entity then
        return nil, nil
    end
    local raw_ok = hook_read_value(entity + 0x2CED, "byte")
    local counter_ok = type(raw_ok) == "number" and (raw_ok == 1 and 1 or 0) or nil
    local slash_timer = hook_read_value(entity + 0x2D10, "float")
    local slash_hit = (type(slash_timer) == "number" and slash_timer == slash_timer and math.abs(slash_timer) > 0.001) and 1 or 0
    return counter_ok, slash_hit
end

local function is_player_in_live_action(player, target, action_id)
    if type(player) ~= "number" or player <= 0 then
        return false
    end
    return hook_read_value(player + 0x6274, "int") == target
        and hook_read_value(player + 0x6278, "int") == action_id
end

local function create_iai_track(proc_meta, immediate, entered_102, start_lvl, start_hp)
    return {
        proc_frame = state.frame,
        hit_frame = proc_meta and proc_meta.frame or state.frame,
        immediate = immediate == true,
        hook = proc_meta and proc_meta.hook or "?",
        react = proc_meta and string.format("(%s,%s)", tostring(proc_meta.ra), tostring(proc_meta.rb)) or "(?,?)",
        entered_102 = entered_102 == true,
        enter_delay = entered_102 and 0 or -1,
        dur_102 = 0,
        prehits = 0,
        first_prehit_offset = nil,
        dmghooks = 0,
        first_dmg_offset = nil,
        start_lvl = start_lvl,
        min_lvl = start_lvl,
        max_lvl = start_lvl,
        start_hp = start_hp,
        min_hp = start_hp,
        iai_ok = 0,
        iai_hit = 0,
    }
end

local function format_hp(hp)
    if type(hp) == "number" and hp == hp and math.abs(hp) < math.huge then
        return string.format("%.1f", hp)
    end
    return "?"
end

local function should_log_skip(sig)
    if sig ~= last_skip_sig or (state.frame - last_skip_log_frame) >= 20 then
        last_skip_sig = sig
        last_skip_log_frame = state.frame
        return true
    end
    return false
end

local function format_hit_nonzero_hint(hit_data)
    if type(hit_data) ~= "number" or hit_data <= 0 then
        return ""
    end
    local parts = {}
    for off = 0x28, 0xFC, 4 do
        if off ~= 0x44 and off ~= 0xA0 and off ~= 0xC0 then
            local iv = hook_read_value(hit_data + off, "int")
            local fv = hook_read_value(hit_data + off, "float")
            if type(iv) == "number" and iv ~= 0 and iv ~= -1 then
                if type(fv) == "number" and fv == fv and math.abs(fv) > 0.001 and math.abs(fv) < 100000 then
                    parts[#parts + 1] = string.format("0x%X=%.2f", off, fv)
                else
                    parts[#parts + 1] = string.format("0x%X=%d", off, iv)
                end
                if #parts >= 10 then
                    break
                end
            end
        end
    end
    return #parts > 0 and (" nz=[" .. table.concat(parts, ",") .. "]") or ""
end

local function resolve_contact_owner(hit_info, source, src_flags)
    local link = hook_read_pointer(hit_info, 0x38)
    link = link and hook_read_pointer(link, 0x78)
    local owner = link and hook_read_pointer(link, 0x1D8)
    if type(owner) ~= "number" or owner <= 0 then
        if type(src_flags) == "number" and type(source) == "number" and source > 0 then
            if (src_flags & 0x400) ~= 0 then
                owner = hook_read_pointer(source, 0xB40)
            elseif (src_flags & 0x2000000) ~= 0 then
                owner = hook_read_pointer(source, 0x9E0)
            else
                owner = source
            end
        end
    end
    return owner
end

local function resolve_meta_owner_action(hit_info, source, src_flags)
    local owner = resolve_contact_owner(hit_info, source, src_flags)
    return owner and hook_read_value(owner + 0x6278, "int") or nil
end

local function collect_hit_meta(hook_name, hit_info, source, dmg, suppressed, in_mon)
    local sf = type(source) == "number" and hook_read_value(source + 0x60, "int") or nil
    local hd = hit_info and hook_read_pointer(hit_info, 0xB8) or nil
    return {
        hook = hook_name,
        frame = state.frame,
        dmg = dmg or 0,
        sf = sf,
        ra = hd and hook_read_value(hd + 0xA0, "int") or nil,
        rb = hd and hook_read_value(hd + 0xC0, "int") or nil,
        fa = hd and hook_read_value(hd + 0x20, "float") or nil,
        fb = hd and hook_read_value(hd + 0x24, "float") or nil,
        fc = hd and hook_read_value(hd + 0x44, "float") or nil,
        owner_act = resolve_meta_owner_action(hit_info, source, sf),
        suppressed = suppressed == true,
        in_mon = in_mon,
    }
end

local function format_hit_meta(m)
    if not m then
        return "meta=nil"
    end
    return string.format(
        "hook=%s hit_frame=%d dmg=%.2f forces=(%.2f,%.2f,%.2f) react=(%s,%s) sf=%s owner_act=%s in_mon=%s sup=%s%s",
        tostring(m.hook),
        tonumber(m.frame) or -1,
        tonumber(m.dmg) or 0,
        tonumber(m.fa) or 0,
        tonumber(m.fb) or 0,
        tonumber(m.fc) or 0,
        tostring(m.ra),
        tostring(m.rb),
        tostring(m.sf),
        tostring(m.owner_act),
        tostring(m.in_mon),
        tostring(m.suppressed),
        m.nz or "")
end

local function is_roar_contact(hit_info, source)
    if not hit_info or not source then
        return false
    end

    local source_flags = hook_read_value(source + 0x60, "int")
    if source_flags ~= 1024 then
        return false
    end

    local hit_data = hook_read_pointer(hit_info, 0xB8)
    if not hit_data then
        return false
    end

    local reaction_a = hook_read_value(hit_data + 0xA0, "int")
    local reaction_b = hook_read_value(hit_data + 0xC0, "int")
    local force_a = hook_read_value(hit_data + 0x20, "float")
    local force_b = hook_read_value(hit_data + 0x24, "float")
    local force_c = hook_read_value(hit_data + 0x44, "float")
    return reaction_a == 5
        and reaction_b == 6
        and type(force_a) == "number" and math.abs(force_a) < 0.001
        and type(force_b) == "number" and math.abs(force_b) < 0.001
        and type(force_c) == "number" and math.abs(force_c) < 0.001
end

local function is_effluvium_tick(hit_info, source, damage)
    -- MR effluvium/acid ticks exceed 2 dmg (e.g. 5.0); sf=1024 + react=(7,6) is always non-counterable DoT
    if type(hit_info) ~= "number" or type(source) ~= "number"
        or type(damage) ~= "number"
        or damage <= 0
    then
        return false
    end

    local source_flags = hook_read_value(source + 0x60, "int")
    if source_flags ~= 1024 then
        return false
    end

    local hit_data = hook_read_pointer(hit_info, 0xB8)
    if not hit_data then
        return false
    end
    local reaction_a = hook_read_value(hit_data + 0xA0, "int")
    local reaction_b = hook_read_value(hit_data + 0xC0, "int")
    return reaction_a == 7 and reaction_b == 6
end

local function is_fatalis_continuous_tick(source)
    if type(source) ~= "number" or source <= 0 then
        return false
    end

    local flags = hook_read_value(source + 0x60, "int")
    local source_type = hook_read_value(source + 0xC, "byte")
    if not flags or (flags & 0x400) == 0
        or not source_type or (source_type & 0xE) == 0
    then
        return false
    end

    local descriptor = hook_read_pointer(source, 0x288)
    if not descriptor
        or hook_read_value(descriptor + 0x1A0, "int") ~= 41
        or hook_read_value(descriptor + 0x3A8, "int") ~= 0
    then
        return false
    end
    local collision_resource = hook_read_pointer(descriptor, 0x198)
    if not collision_resource then
        return false
    end

    local bytes = {}
    for offset = 0, 79 do
        local byte = hook_read_value(collision_resource + 0xC + offset, "byte")
        if not byte or byte < 0 or byte > 127 then
            return false
        end
        if byte == 0 then
            local path = string.lower(table.concat(bytes)):gsub("\\", "/")

            return path == "em/em013/00/shell/collision/object"
                or path == "em/em013/00/shell/collision/object.col"
        end
        bytes[#bytes + 1] = string.char(byte)
    end
    return false
end

local function is_ls_zero_damage_contact(hit_info, source)
    if not hit_info or not source then
        return false, nil
    end
    if is_fatalis_continuous_tick(source) then
        return false, "FATALIS"
    end

    local hit_data = hook_read_pointer(hit_info, 0xB8)
    if not hit_data then
        return false, "NO_HITDATA"
    end

    local source_flags = hook_read_value(source + 0x60, "int")
    local reaction_a = hook_read_value(hit_data + 0xA0, "int")
    local reaction_b = hook_read_value(hit_data + 0xC0, "int")
    local force_a = hook_read_value(hit_data + 0x20, "float")
    local force_b = hook_read_value(hit_data + 0x24, "float")
    local force_c = hook_read_value(hit_data + 0x44, "float")
    if source_flags == 1024 and reaction_a == 7 and reaction_b == 6 then
        return false, "EFFLUVIUM", hit_data, source_flags, reaction_a, reaction_b, force_a, force_b, force_c
    end

    local is_zero_force = type(force_a) == "number" and math.abs(force_a) < 0.001
        and type(force_b) == "number" and math.abs(force_b) < 0.001
        and type(force_c) == "number" and math.abs(force_c) < 0.001
    if not is_zero_force then
        return false, nil
    end

    -- 4 = wind/aura flinch (0% ISS rate on sf=132096), 39 = Velkhana frost mist/telegraph; wait for real hits
    if reaction_a == 4 or reaction_a == 7 or reaction_a == 37 or reaction_a == 39 then
        return false, "REACT_" .. tostring(reaction_a) .. "_" .. tostring(reaction_b),
            hit_data, source_flags, reaction_a, reaction_b, force_a, force_b, force_c
    end

    local has_reaction = (type(reaction_a) == "number" and reaction_a > 0 and reaction_a <= 64 and reaction_a ~= 4 and reaction_a ~= 7 and reaction_a ~= 37 and reaction_a ~= 39)
        or (type(reaction_b) == "number" and reaction_b > 0 and reaction_b <= 64 and reaction_a ~= 4 and reaction_a ~= 7 and reaction_a ~= 37 and reaction_a ~= 39)
    if has_reaction then
        return true
    end

    return false, "REACT_0_0", hit_data, source_flags, reaction_a, reaction_b, force_a, force_b, force_c
end

local lance_memory = { native = GetCameraData, ready = nil, capability = nil }

function lance_memory.bootstrap()
    if lance_memory.ready ~= nil then return lance_memory.ready end
    lance_memory.ready = false
    if type(lance_memory.native) ~= "function" then return false end
    local ok, capability = pcall(lance_memory.native, -1)
    if not ok or type(capability) ~= "number" or capability < 0x10000 then return false end
    local readable, header = pcall(lance_memory.native, 0x140000000, capability)
    if not readable or type(header) ~= "number" or (header & 0xFFFF) ~= 0x5A4D then
        return false
    end
    lance_memory.capability = capability
    lance_memory.ready = true
    return true
end

function lance_memory.raw(address)
    if type(address) ~= "number" or address < 0x10000 or address > 0x7FFFFFFFFFF7
        or not lance_memory.bootstrap() then return nil end
    local ok, bits = pcall(lance_memory.native, address, lance_memory.capability)

    if ok and type(bits) == "number" then return bits end
    return nil
end

function lance_memory.read(address, kind, local_fallback)
    local bits = lance_memory.raw(address)
    if bits == nil then

        if local_fallback and not lance_memory.ready
            and type(SafeGetAddressData) == "function" then
            local ok, value = pcall(SafeGetAddressData, address, kind)
            if ok then return value end
        end
        return nil
    end
    local low = bits & 0xFFFFFFFF
    if kind == "int" then return low >= 0x80000000 and low - 0x100000000 or low end
    if kind == "u16" then return low & 0xFFFF end
    if kind == "bool" then return (low & 0xFF) ~= 0 end
    if kind == "byte" then
        local byte = low & 0xFF
        return byte >= 128 and byte - 256 or byte
    end
    if kind == "float" then
        local value = string.unpack("<f", string.pack("<I4", low))
        if value == value and value ~= math.huge and value ~= -math.huge then return value end
    end
    return nil
end

function lance_memory.pointer(base, offset, local_fallback)
    if type(base) ~= "number" or base <= 0 then return nil end
    local address = base + (offset or 0)
    local bits = lance_memory.raw(address)
    if bits == nil and local_fallback and not lance_memory.ready then

        local low = lance_memory.read(address, "int", true)
        local high = lance_memory.read(address + 4, "int", true)
        if type(low) == "number" and type(high) == "number" then
            bits = ((high & 0xFFFFFFFF) << 32) | (low & 0xFFFFFFFF)
        end
    end
    if type(bits) == "number" and bits >= 0x10000 and bits <= 0x7FFFFFFFFFFF then
        return bits
    end
    return nil
end

local lance_read_pointer = lance_memory.pointer
local lance_read_value = lance_memory.read

local function lance_read_global(address)
    return lance_read_pointer(address, 0)
end

local function lance_is_roar_data(source, data)

    if not source or not data or lance_read_value(source + 0x60, "int") ~= 1024
        or lance_read_value(data + 0xA0, "int") ~= 5
        or lance_read_value(data + 0xC0, "int") ~= 6 then return false end
    for _, offset in ipairs({0x20, 0x24, 0x44}) do
        local amount = lance_read_value(data + offset, "float")
        if type(amount) ~= "number" or math.abs(amount) >= 0.001 then return false end
    end
    return true
end

local function lance_is_effluvium_tick(hit_info, source, damage)
    -- MR effluvium/acid ticks exceed 2 dmg (e.g. 5.0); sf=1024 + react=(7,6) is always non-counterable DoT
    if type(hit_info) ~= "number" or type(source) ~= "number"
        or type(damage) ~= "number"
        or damage <= 0
    then
        return false
    end

    local source_flags = lance_read_value(source + 0x60, "int")
    if source_flags ~= 1024 then
        return false
    end

    local hit_data = lance_read_pointer(hit_info, 0xB8)
    if not hit_data then
        return false
    end
    local reaction_a = lance_read_value(hit_data + 0xA0, "int")
    local reaction_b = lance_read_value(hit_data + 0xC0, "int")
    return reaction_a == 7 and reaction_b == 6
end

local function lance_is_fatalis_continuous_tick(source)
    if type(source) ~= "number" or source <= 0 then
        return false
    end

    local flags = lance_read_value(source + 0x60, "int")
    local source_type = lance_read_value(source + 0xC, "byte")
    if not flags or (flags & 0x400) == 0
        or not source_type or (source_type & 0xE) == 0
    then
        return false
    end

    local descriptor = lance_read_pointer(source, 0x288)
    if not descriptor
        or lance_read_value(descriptor + 0x1A0, "int") ~= 41
        or lance_read_value(descriptor + 0x3A8, "int") ~= 0
    then
        return false
    end
    local collision_resource = lance_read_pointer(descriptor, 0x198)
    if not collision_resource then
        return false
    end

    local bytes = {}
    for offset = 0, 79 do
        local byte = lance_read_value(collision_resource + 0xC + offset, "byte")
        if not byte or byte < 0 or byte > 127 then
            return false
        end
        if byte == 0 then
            local path = string.lower(table.concat(bytes)):gsub("\\", "/")

            return path == "em/em013/00/shell/collision/object"
                or path == "em/em013/00/shell/collision/object.col"
        end
        bytes[#bytes + 1] = string.char(byte)
    end
    return false
end

local lance_on_contact
local lance_on_roar
local lance_on_damage
local lance_reset
local bow_defense
local function lance_is_local_victim(victim)
    if type(victim) ~= "number" or victim <= 0
        or type(SetCameraData) ~= "function"
    then
        return false
    end

    local ok, player = pcall(SetCameraData)
    if not ok or type(player) ~= "number" or player <= 0 or victim ~= player then
        return false
    end
    local entity = lance_read_pointer(player, 0x76B0, true)
    if not entity then
        return false
    end
    local entity_type = lance_read_value(entity + 0xC, "byte", true)
    return type(entity_type) == "number" and (entity_type & 0xE) ~= 0
        and lance_read_value(entity + 0x9F8, "int", true) == CONFIG.lance_weapon_type
end

local function lance_clear_artificial_immunity()
    hit_invulnerable = false
    state.invulnerable = false
end

local defense_detection={}

function defense_detection.player()
    if type(SetCameraData)~="function" then return nil end
    local ok,player=pcall(SetCameraData)
    if not ok or type(player)~="number" or player<=0 or player~=state.player then return nil end
    return player
end

function defense_detection.pre_local(registers,checked_victim)
    local player=defense_detection.player()
    local victim=checked_victim

    if not victim and not lance_memory.ready then
        victim=hook_read_pointer(registers.rcx,0x60)
    end
    local allowed=player~=nil and victim==player
    return allowed,player
end

function defense_detection.hostile(info,source,player)
    return defense_detection.owner and defense_detection.owner(info,source,player)~=nil
end

function defense_detection.charge_contact(info,source,player)
    if not defense_detection.hostile(info,source,player) then
        return false
    end
    local damaging=false
    local data=hook_read_pointer(info,0xB8)
    for _,offset in ipairs({0x20,0x24,0x44}) do
        local value=data and hook_read_value(data+offset,"float")
        damaging=damaging or (type(value)=="number" and value>0 and value<math.huge)
    end
    local roar=is_roar_contact(info,source)
    return damaging or roar
end

local function is_ls_external_source(hit_info, source, local_player)
    if type(source) ~= "number" or source <= 0 then
        return false, nil, false, "NO_SOURCE"
    end
    if source == local_player then
        return false, source, false, "SELF"
    end
    if is_remote_hunter(source, local_player) then
        return false, source, false, "REMOTE_HUNTER"
    end
    local sf = hook_read_value(source + 0x60, "int")
    local owner = resolve_contact_owner(hit_info, source, sf)
    if owner == local_player then
        return false, owner, false, "SELF"
    end
    if is_remote_hunter(owner, local_player) then
        return false, owner, false, "REMOTE_HUNTER"
    end
    local in_mon = defense_detection.hostile(hit_info, source, local_player) == true
    return true, owner, in_mon, nil
end

local function try_immediate_ls_iai(player, meta)
    if state.enabled ~= true
        or state.weapon_enabled[CONFIG.longsword_weapon_type] ~= true
        or state.armed_reaction ~= "auto_iai"
        or state.armed_weapon_type ~= CONFIG.longsword_weapon_type
        or type(player) ~= "number" or player <= 0
        or type(RunFsmAction) ~= "function"
    then
        return false
    end

    if not is_player_in_live_action(player, 3, CONFIG.iai_stance_action)
        or hook_read_value(player + 0x112C, "byte") ~= 0
        or hook_read_value(player + 0xB780, "int") ~= 0
    then
        return false
    end

    local ok, err = pcall(RunFsmAction, 3, CONFIG.iai_release_action)
    if not ok or err == false then
        return false
    end

    local queued = hook_read_value(player + 0x6284, "int") == 3
        and hook_read_value(player + 0x6288, "int") == CONFIG.iai_release_action
    local in_live_102 = is_player_in_live_action(player, 3, CONFIG.iai_release_action)
    if not queued and not in_live_102 then
        return false
    end

    hit_count = 0
    roar_hit_pending = false
    last_hit_meta = nil

    state.armed_reaction = "iai_slash_locked"
    state.armed_action_target = 3
    state.armed_action_id = CONFIG.iai_release_action
    state.armed_weapon_type = CONFIG.longsword_weapon_type
    greatsword_prehit_armed = false
    hit_invulnerable = true
    state.invulnerable = true

    local start_lvl, start_hp = read_ls_vitals(player)
    active_iai_track = create_iai_track(meta, true, in_live_102, start_lvl, start_hp)
    prev_ls_was_auto_iai = false
    pending_immediate_proc_log = {
        frame = state.frame,
        lvl = start_lvl,
        hp = start_hp,
        meta = meta,
    }
    return true
end

function AutoLS_PreHitHook(registers)

    local lance_victim = lance_read_pointer(registers.rcx, 0x60, true)
    local local_lance=lance_is_local_victim(lance_victim)

    if local_lance then
        lance_clear_artificial_immunity()
        defense_detection.lance_prepare(registers.rdx,lance_victim)
        if lance_on_roar and lance_on_roar(registers.rdx,lance_victim) then return registers end
        if lance_on_contact then lance_on_contact(registers.rdx, lance_victim) end
        return registers
    end

    if lance_is_local_victim(registers.rbx) then
        lance_clear_artificial_immunity()
        return registers
    end

    local local_contact,contact_player=defense_detection.pre_local(registers,lance_victim)
    if not local_contact then return registers end

    pending_hit_source = nil
    pending_hit_info = nil
    if type(registers.rdx) == "number" then
        pending_hit_info = registers.rdx
        pending_hit_source = hook_read_pointer(registers.rdx, 0x8)
    end

    if is_fatalis_continuous_tick(pending_hit_source) then

        return registers
    end

    if greatsword_prehit_armed then
        if not defense_detection.charge_contact(registers.rdx,pending_hit_source,contact_player) then return registers end
        local local_player = contact_player
        local victim = contact_player
        if type(local_player) ~= "number" or type(victim) ~= "number" then
            return registers
        end
        if victim ~= local_player then
            if matches_remote_hunter_slot(victim, local_player) then
                remote_hunters[victim] = true
            end
            return registers
        end
        if is_remote_hunter(registers.r10, local_player) then
            return registers
        end

        hit_count = hit_count + 1
        hit_source = pending_hit_source or 0
        roar_hit_pending = false
        if hit_invulnerable then
            registers.rcx = 0
        end
        return registers
    end

    bow_defense.verify_pre_contact(contact_player,pending_hit_info,pending_hit_source)
    local suppress=bow_defense.suppresses_contact(contact_player)
    local allow_ls_zero_damage = state.armed_reaction == "auto_iai"
        and state.armed_weapon_type == CONFIG.longsword_weapon_type
    local track_ls_102 = active_iai_track ~= nil
        and state.armed_reaction == "iai_slash_locked"
        and state.armed_weapon_type == CONFIG.longsword_weapon_type
    local in_live_102 = is_player_in_live_action(contact_player, 3, CONFIG.iai_release_action)
    local suppress_prehit = suppress and not (state.armed_reaction == "iai_slash_locked" and in_live_102)
    local track_bow=state.armed_reaction=="bow_charge_step" or bow_defense.active~=nil
    if type(registers.rdx) == "number" then
        if track_ls_102 and in_live_102 then
            local ext_ok = is_ls_external_source(registers.rdx, pending_hit_source, contact_player)
            if ext_ok and active_iai_track then
                active_iai_track.prehits = active_iai_track.prehits + 1
                if not active_iai_track.first_prehit_offset then
                    active_iai_track.first_prehit_offset = state.frame - active_iai_track.proc_frame
                end
            end
        end

        local handled_ls = false
        if allow_ls_zero_damage then
            local ext_ok, _, in_mon, rej_reason = is_ls_external_source(registers.rdx, pending_hit_source, contact_player)
            if ext_ok then
                local seen = collect_hit_meta("PREHIT_SEEN", registers.rdx, pending_hit_source, 0, false, in_mon)
                local zero_force_seen = type(seen.fa) == "number" and math.abs(seen.fa) < 0.001
                    and type(seen.fb) == "number" and math.abs(seen.fb) < 0.001
                    and type(seen.fc) == "number" and math.abs(seen.fc) < 0.001
                if zero_force_seen then
                    seen.nz = format_hit_nonzero_hint(hook_read_pointer(registers.rdx, 0xB8))
                end
                last_seen_contact = seen

                local ls_zero_ok, skip_reason, skip_hd, skip_sf, skip_ra, skip_rb, skip_fa, skip_fb, skip_fc =
                    is_ls_zero_damage_contact(registers.rdx, pending_hit_source)
                if ls_zero_ok then
                    local meta = collect_hit_meta(
                        "PREHIT_ZERO", registers.rdx, pending_hit_source, 0, suppress_prehit, in_mon)
                    if suppress_prehit then registers.rcx = 0 end
                    hit_source = pending_hit_source or 0
                    bow_defense.record_contact(contact_player,"verified_roar")
                    if not try_immediate_ls_iai(contact_player, meta) then
                        hit_count = hit_count + 1
                        roar_hit_pending = true
                        last_hit_meta = meta
                    end
                    handled_ls = true
                elseif skip_reason ~= nil then
                    local sig = string.format("PRE:%s:%s:%s:%s:%s",
                        tostring(skip_reason), tostring(in_mon), tostring(skip_sf), tostring(skip_ra), tostring(skip_rb))
                    if should_log_skip(sig) then
                        iss_log("SKIP_PREHIT", string.format(
                            "frame=%d reason=%s in_mon=%s sf=%s react=(%s,%s) forces=(%.2f,%.2f,%.2f) owner_act=%s%s",
                            state.frame,
                            tostring(skip_reason),
                            tostring(in_mon),
                            tostring(skip_sf),
                            tostring(skip_ra),
                            tostring(skip_rb),
                            tonumber(skip_fa) or 0,
                            tonumber(skip_fb) or 0,
                            tonumber(skip_fc) or 0,
                            tostring(resolve_meta_owner_action(registers.rdx, pending_hit_source, skip_sf)),
                            format_hit_nonzero_hint(skip_hd)))
                    end
                end
            else
                local seen = collect_hit_meta(
                    "PREHIT_REJ_" .. tostring(rej_reason), registers.rdx, pending_hit_source, 0, false, false)
                local zero_force_seen = type(seen.fa) == "number" and math.abs(seen.fa) < 0.001
                    and type(seen.fb) == "number" and math.abs(seen.fb) < 0.001
                    and type(seen.fc) == "number" and math.abs(seen.fc) < 0.001
                if zero_force_seen then
                    seen.nz = format_hit_nonzero_hint(hook_read_pointer(registers.rdx, 0xB8))
                end
                last_seen_contact = seen
                local sig = string.format("PRE_REJ:%s:%s:%s:%s",
                    tostring(rej_reason), tostring(seen.sf), tostring(seen.ra), tostring(seen.rb))
                if should_log_skip(sig) then
                    iss_log("SKIP_PREHIT", string.format(
                        "frame=%d reason=EXT_%s %s",
                        state.frame,
                        tostring(rej_reason),
                        format_hit_meta(seen)))
                end
            end
        end

        if not handled_ls
            and (suppress_prehit or track_bow)
            and defense_detection.hostile(registers.rdx, pending_hit_source, contact_player)
            and is_roar_contact(registers.rdx, pending_hit_source)
        then
            hit_count = hit_count + 1
            hit_source = pending_hit_source or 0
            roar_hit_pending = true
            bow_defense.record_contact(contact_player,"verified_roar")
            if suppress_prehit then registers.rcx = 0 end
            if allow_ls_zero_damage then
                last_hit_meta = collect_hit_meta(
                    "PREHIT_ROAR", registers.rdx, pending_hit_source, 0, suppress_prehit, true)
            end
        end
    end
    return registers
end

local function commit_real_damage(registers, require_positive)

    local lance_victim = lance_read_pointer(registers.rdi, 0x60, true)
    if lance_is_local_victim(lance_victim) then
        lance_clear_artificial_immunity()
        if lance_on_damage then lance_on_damage(registers) end
        defense_detection.lance_damage(registers,require_positive,lance_victim)

        return registers
    end

    local damage = registers.xmm6
    if type(damage) ~= "number" or damage ~= damage or damage==math.huge or damage==-math.huge
        or (require_positive and damage <= 0)
    then
        return registers
    end

    local local_player = defense_detection.player()
    if type(local_player) ~= "number"
        or type(registers.rdi) ~= "number"
        or type(SafeGetAddress) ~= "function"
    then
        return registers
    end

    local ok, victim = pcall(
        SafeGetAddress, registers.rdi, { 0x60 })
    if not ok or victim ~= local_player then
        return registers
    end

    local hit_info = hook_read_pointer(registers.rsp, 0x2B8)
    local source = hook_read_pointer(hit_info, 0x8)
    local is_ls = state.armed_weapon_type == CONFIG.longsword_weapon_type
    local ls_armed_iai = is_ls and state.armed_reaction == "auto_iai"
    local rej = nil
    local ext_ok, in_mon = false, false
    if source == local_player then
        rej = "SELF_SRC"
    elseif is_remote_hunter(source, local_player) then
        rej = "REMOTE_SRC"
    elseif is_effluvium_tick(hit_info, source, damage) then
        rej = "EFFLUVIUM"
    elseif is_fatalis_continuous_tick(source) then
        rej = "FATALIS"
    else
        local rej_reason
        ext_ok, _, in_mon, rej_reason = is_ls_external_source(hit_info, source, local_player)
        if not ext_ok then
            rej = "EXT_" .. tostring(rej_reason)
        end
    end

    if rej ~= nil then
        if ls_armed_iai then
            local prefix = require_positive and "REAL_REJ_" or "FORCED_REJ_"
            local seen = collect_hit_meta(prefix .. rej, hit_info, source, damage, false, false)
            if damage <= 0 then
                seen.nz = format_hit_nonzero_hint(hook_read_pointer(hit_info, 0xB8))
            end
            last_seen_contact = seen
            local sig = string.format("DMG_REJ:%s:%s:%s:%s:%s",
                tostring(prefix), tostring(rej), tostring(seen.sf), tostring(seen.ra), tostring(seen.rb))
            if should_log_skip(sig) then
                iss_log("SKIP_DMG", string.format(
                    "frame=%d reason=%s %s",
                    state.frame,
                    tostring(rej),
                    format_hit_meta(seen)))
            end
        end
        return registers
    end

    if active_iai_track ~= nil and is_ls and state.armed_reaction == "iai_slash_locked"
        and is_player_in_live_action(local_player, 3, CONFIG.iai_release_action)
    then
        active_iai_track.dmghooks = active_iai_track.dmghooks + 1
        if not active_iai_track.first_dmg_offset then
            active_iai_track.first_dmg_offset = state.frame - active_iai_track.proc_frame
        end
    end

    if damage <= 0 then
        local hd = hook_read_pointer(hit_info, 0xB8)
        local ra = hd and hook_read_value(hd + 0xA0, "int")
        local rb = hd and hook_read_value(hd + 0xC0, "int")
        local sf = type(source) == "number" and hook_read_value(source + 0x60, "int")
        local skip_reason = nil
        if not hd then
            skip_reason = "NO_HITDATA"
        elseif sf == 1024 and ra == 7 and rb == 6 then
            skip_reason = "EFFLUVIUM"
        elseif ra == 4 or ra == 7 or ra == 37 or ra == 39 then
            skip_reason = "REACT_" .. tostring(ra) .. "_" .. tostring(rb)
        elseif not ((type(ra) == "number" and ra > 0 and ra <= 64 and ra ~= 4 and ra ~= 7 and ra ~= 37 and ra ~= 39)
            or (type(rb) == "number" and rb > 0 and rb <= 64 and ra ~= 4 and ra ~= 7 and ra ~= 37 and ra ~= 39))
        then
            skip_reason = "REACT_INVALID"
        elseif not is_ls and not in_mon then
            skip_reason = "NON_HOSTILE"
        end

        if skip_reason then
            if ls_armed_iai then
                local seen = collect_hit_meta("FORCED_SEEN", hit_info, source, damage, false, in_mon)
                seen.nz = format_hit_nonzero_hint(hd)
                last_seen_contact = seen
                local sig = string.format("FORCED:%s:%s:%s:%s:%s",
                    tostring(skip_reason), tostring(in_mon), tostring(sf), tostring(ra), tostring(rb))
                if should_log_skip(sig) then
                    iss_log("SKIP_FORCED", string.format(
                        "frame=%d reason=%s in_mon=%s sf=%s react=(%s,%s) owner_act=%s%s",
                        state.frame,
                        tostring(skip_reason),
                        tostring(in_mon),
                        tostring(sf),
                        tostring(ra),
                        tostring(rb),
                        tostring(resolve_meta_owner_action(hit_info, source, sf)),
                        seen.nz or ""))
                end
            end
            return registers
        end
    end

    local suppressed = bow_defense.suppresses_contact(local_player)
    if ls_armed_iai then
        local meta = collect_hit_meta(
            require_positive and "REAL_DMG" or "FORCED_DMG",
            hit_info, source, damage, suppressed, in_mon)
        if suppressed then
            registers.xmm6 = 0
            if type(registers.rip) == "number" then
                registers.rip = DAMAGE_ABORT_ADDRESS
            end
        end
        hit_source = source or 0
        if damage>0 then bow_defense.record_damage(local_player,hit_info,source) end
        if not try_immediate_ls_iai(local_player, meta) then
            hit_count = hit_count + 1
            last_hit_meta = meta
        end
    else
        hit_count = hit_count + 1
        hit_source = source or 0
        if damage>0 then bow_defense.record_damage(local_player,hit_info,source) end
        if suppressed then
            registers.xmm6 = 0
            if type(registers.rip) == "number" then
                registers.rip = DAMAGE_ABORT_ADDRESS
            end
        end
    end

    return registers
end

function AutoLS_ForcedDamageHook(registers)

    return commit_real_damage(registers, false)
end

function AutoLS_RealDamageHook(registers)

    return commit_real_damage(registers, true)
end

function Invulnerable(enabled)
    hit_invulnerable = enabled == true
end

function GetHitCount()
    return hit_count
end

function ResetHitCount()
    hit_count = 0
    roar_hit_pending = false
    last_hit_meta = nil
end

function GetCameraData()
    return hit_source or 0
end

local restore_roll_input

local function make_set(values)
    local result = {}
    for _, value in ipairs(values) do
        result[value] = true
    end
    return result
end

local FORESIGHT_FROM_ATTACK = make_set({
    11, 12,
    67, 68, 70, 71, 72,
    79, 80, 81, 82, 83, 84, 85,
    104, 105, 106, 107, 108, 109, 110, 111, 112,
})

local DRAWN_ROLL_FROM = make_set({ 0, 1, 2, 3, 4 })

local SHEATHED_ROLL_FROM = make_set({ 0, 1, 2, 3, 4, 5, 8 })
local DRAWN_ROLL_ACTIVE = make_set({ 18, 19, 20, 21, 22, 1005 })
local DUAL_BLADES_ROLL_ACTIVE = make_set({
    18, 19, 20, 21, 22,
    65, 66,
    105, 106, 107, 108, 109, 110,
    141, 142, 143, 144, 145,
    146, 147, 148, 149,
    151, 152, 153, 154, 155, 156, 157, 158, 159,
})
local SHEATHED_ROLL_ACTIVE = make_set({ 53, 55, 56, 57 })

local DUAL_BLADES_NORMAL_ROLL_FROM = make_set({
    0, 1, 2, 3, 4,
})

local DUAL_BLADES_DEMON_ROLL_FROM = make_set({
    100, 101, 102, 103, 104,
})

local BOW_DRAWN_FROM = make_set({
    0, 1, 2, 3, 4,
    65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76,
    78, 79, 80,
})
local BOW_ROLL_FROM = make_set({ 0, 1, 2, 3, 4, 65, 66, 67, 68 })
local BOW_ROLL_ACTIVE = make_set({
    18, 19, 20, 21, 22, 85, 86, 87, 88, 92, 93,
})

local GREAT_SWORD_TACKLE_1_FROM = make_set({
    CONFIG.greatsword_charge_start_action,
    CONFIG.greatsword_charge_action,
    CONFIG.greatsword_charge_turn_action,
})

local GREAT_SWORD_TACKLE_2_FROM = make_set({
    CONFIG.greatsword_strong_charge_action,
    CONFIG.greatsword_strong_charge_turn_action,
    CONFIG.greatsword_side_charge_action,
})

local GREAT_SWORD_TACKLE_REACTION = make_set({
    "greatsword_tackle_1",
    "greatsword_tackle_2",
})

local ROLL_REACTION = make_set({
    "roll",
    "dual_blades_normal_roll",
    "dual_blades_demon_roll",
    "bow_roll",
    "bow_charge_step",
})

local function notify(message)
    local line = "[AutoLS World] " .. tostring(message)
    if Console_Info then
        pcall(Console_Info, line)
    end
end

local function load_settings()
    state.weapon_enabled[CONFIG.greatsword_weapon_type] = false
    state.weapon_enabled[CONFIG.longsword_weapon_type] = true
    state.weapon_enabled[CONFIG.dual_blades_weapon_type] = false
    state.weapon_enabled[CONFIG.bow_weapon_type] = false
    state.weapon_enabled[CONFIG.lance_weapon_type] = false
    if type(io) ~= "table" or type(io.open) ~= "function" then
        return
    end

    local ok, content = pcall(function()
        local file = io.open(SETTINGS_PATH, "r")
        if not file then
            return nil
        end
        local text = file:read("*a")
        file:close()
        return text
    end)
    if not ok or type(content) ~= "string" then
        return
    end

    for key, value in string.gmatch(content, "([%w_]+)%s*=%s*([%w]+)") do
        local enabled = string.lower(value) == "true"
            or value == "1"
            or string.lower(value) == "on"
        if key == "long_sword" then
            state.weapon_enabled[CONFIG.longsword_weapon_type] = enabled
        end
    end
end

local function save_settings()
    if type(io) ~= "table" or type(io.open) ~= "function" then
        return false
    end
    local ok = pcall(function()
        local file = assert(io.open(SETTINGS_PATH, "w"))
        file:write("great_sword=",
            tostring(state.weapon_enabled[CONFIG.greatsword_weapon_type]),
            "\n")
        file:write("long_sword=",
            tostring(state.weapon_enabled[CONFIG.longsword_weapon_type]),
            "\n")
        file:write("dual_blades=",
            tostring(state.weapon_enabled[CONFIG.dual_blades_weapon_type]),
            "\n")
        file:write("bow=", tostring(state.weapon_enabled[CONFIG.bow_weapon_type]),
            "\n")
        file:write("lance=", tostring(state.weapon_enabled[CONFIG.lance_weapon_type]),
            "\n")
        file:close()
    end)
    return ok
end

local function set_invulnerable(value)
    value = not not value
    if state.invulnerable == value then
        return
    end
    if pcall(Invulnerable, value) then
        state.invulnerable = value
    end
end

local function reset_hits()
    pcall(ResetHitCount)
end

local function get_hit_count()
    local ok, count = pcall(GetHitCount)
    if not ok or type(count) ~= "number" then
        return 0
    end
    return count
end

local function clear_armed(reset_counter)
    set_invulnerable(false)
    greatsword_prehit_armed = false
    state.armed_reaction = nil
    state.armed_action_id = nil
    state.armed_action_target = nil
    state.armed_weapon_type = nil
    state.roll_protection = nil
    if reset_counter then
        reset_hits()
    end
end

local function weapon_name(weapon_type)
    if weapon_type == CONFIG.greatsword_weapon_type then
        return "Great Sword"
    elseif weapon_type == CONFIG.longsword_weapon_type then
        return "Long Sword"
    elseif weapon_type == CONFIG.dual_blades_weapon_type then
        return "Dual Blades"
    elseif weapon_type == CONFIG.bow_weapon_type then
        return "Bow"
    elseif weapon_type == CONFIG.lance_weapon_type then
        return "Lance"
    end
    return "weapon " .. tostring(weapon_type)
end

local function set_weapon_enabled(weapon_type, enabled)
    enabled = not not enabled
    if state.weapon_enabled[weapon_type] == enabled then
        return
    end
    state.weapon_enabled[weapon_type] = enabled
    restore_roll_input()
    clear_armed(true)
    save_settings()
    notify(weapon_name(weapon_type) .. ": "
        .. (enabled and "ON" or "OFF"))
end

local function key_pressed(vk)
    if type(CheckKeyIsPressed) ~= "function" then
        return false
    end
    local ok, pressed = pcall(CheckKeyIsPressed, vk)
    return ok and pressed == true
end

local function process_toggle_hotkeys()
    local ctrl_pressed = key_pressed(17)
    local ctrl_1_pressed = ctrl_pressed and key_pressed(49)
    if ctrl_1_pressed and not state.key_ctrl_1_down then
        local weapon_type = CONFIG.longsword_weapon_type
        set_weapon_enabled(weapon_type, not state.weapon_enabled[weapon_type])
    end

    state.key_ctrl_5_down = false
    state.key_ctrl_4_down = false
    state.key_ctrl_1_down = ctrl_1_pressed
    state.key_ctrl_2_down = false
    state.key_ctrl_3_down = false
end

local function invalidate_pointers()
    state.player = nil
    state.weapon_data = nil
    state.gamepad = nil
end

local function safe_global_pointer(address)
    if type(address) ~= "number" or address <= 0
        or type(SafeGetAddress) ~= "function"
    then
        return nil
    end
    local ok, pointer = pcall(SafeGetAddress, address, {})
    if ok and type(pointer) == "number" and pointer > 0 then
        return pointer
    end
    return nil
end

local function safe_read(address, value_type)
    if type(address) ~= "number" or address <= 0
        or type(SafeGetAddressData) ~= "function"
    then
        return nil
    end
    local ok, value = pcall(SafeGetAddressData, address, value_type)
    if not ok or value == false and value_type ~= "bool" then
        return nil
    end
    return value
end

local function direct_read(address, value_type)
    if type(address) ~= "number" or address <= 0
        or type(GetAddressData) ~= "function"
    then
        return nil
    end
    local ok, value = pcall(GetAddressData, address, value_type)
    if not ok or value == false and value_type ~= "bool" then
        return nil
    end
    return value
end

local function direct_write(address, value_type, value)
    if type(address) ~= "number" or address <= 0
        or type(SetAddressData) ~= "function"
    then
        return false
    end
    local ok, written = pcall(SetAddressData, address, value_type, value)
    return ok and written == true
end

local function live_player_pointers()

    if type(SetCameraData) ~= "function" then
        return nil, nil
    end
    local ok, player, weapon_data = pcall(SetCameraData)
    if ok
        and type(player) == "number" and player > 0
        and type(weapon_data) == "number" and weapon_data > 0
    then
        return player, weapon_data
    end
    return nil, nil
end

local function reset_foresight_debounce()
    state.has_foresight_hit = false
    state.last_hit_observed_frame = -100000
    state.last_foresight_hit_source = nil
    state.last_foresight_source_action = nil
end

local function refresh_player_pointers()
    local player, weapon_data = live_player_pointers()
    if not player or not weapon_data then
        if state.player and restore_roll_input then
            restore_roll_input()
            clear_armed(true)
            reset_foresight_debounce()
        end
        invalidate_pointers()
        return false
    end

    local player_changed = player ~= state.player
    local weapon_changed = weapon_data ~= state.weapon_data
    if player_changed or weapon_changed then
        if restore_roll_input then
            restore_roll_input()
        end
        clear_armed(true)
        reset_foresight_debounce()
        state.player = player
        state.weapon_data = weapon_data
        if player_changed then
            state.gamepad = nil
            pending_hit_source = nil
            remote_hunters = {}
        end
    end
    return true
end

local function bow_finite(value)
    return type(value) == "number" and value == value
        and value > -math.huge and value < math.huge
end

local function bow_input_flag_ready(primary, fallback, bit)
    return type(primary) == "number" and type(fallback) == "number"
        and ((primary & (1 << bit)) ~= 0 or (fallback & 0x800) ~= 0)
end

local function read_bow_state(player, action_target, action_id)

    local result = { charge_context = false, charge_ready = false,
        roll_ready = false }
    local entity = hook_read_pointer(player, 0x76B0)
    local entity_type = entity and safe_read(entity + 0xC, "byte")
    if type(entity_type) ~= "number" or (entity_type & 0xE) == 0
        or safe_read(entity + 0x9F8, "int") ~= CONFIG.bow_weapon_type
    then
        return result
    end

    local locks = hook_read_pointer(player, 0x7658)
    local hurt = hook_read_pointer(player, 0x7D20)
    local stamina = hook_read_pointer(player, 0x7638)
    local flags = hook_read_pointer(player, 0xE480)
    local parameters = safe_global_pointer(0x145011F58)
    if not locks or not hurt or not stamina or not flags or not parameters then
        return result
    end
    if safe_read(locks + 0xA4, "byte") ~= 0
        or safe_read(locks + 0xA5, "byte") ~= 0
        or safe_read(locks + 0xA6, "byte") ~= 0
        or safe_read(hurt + 0x661, "byte") ~= 0
    then
        return result
    end

    local secondary_target = safe_read(player + 0x6924, "int")
    local secondary_action = safe_read(player + 0x6928, "int")
    local charge_state = safe_read(player + 0x893C, "int")
    local secondary_active = safe_read(player + 0xE44C, "byte")
    if type(secondary_target) ~= "number"
        or type(secondary_action) ~= "number"
        or type(charge_state) ~= "number"
        or type(secondary_active) ~= "number"
    then
        return result
    end
    local native_source,interruptible=bow_defense.sources(action_target,action_id,secondary_target,secondary_action)
    local secondary_blocked=(secondary_action==7 or secondary_action==8) and not interruptible
    result.native_source=native_source
    result.interruptible=interruptible
    result.charge_context = interruptible or (charge_state & 8) ~= 0
        or (secondary_target == 3
            and (secondary_action == 12 or secondary_action == 13))
        or (action_target == 3
            and ((action_id >= 74 and action_id <= 76)
                or action_id == 78 or action_id == 79
                or (action_id >= 43 and action_id <= 52)))
        or action_id == 84 or action_id == 29

    local primary = safe_read(flags + 8, "int")
    local fallback = safe_read(flags + 0x20, "int")

    local conservative_primary = CONFIG.iai_mode ~= "op"
    local charge_input = not conservative_primary
        or bow_input_flag_ready(primary, fallback, 9)
    local roll_input = not conservative_primary
        or bow_input_flag_ready(primary, fallback, 11)
    if secondary_active ~= 0 then
        local secondary = safe_read(flags + 0x68, "int")
        local secondary_fallback = safe_read(flags + 0x80, "int")
        charge_input = charge_input and
            bow_input_flag_ready(secondary, secondary_fallback, 9)
        roll_input = roll_input and
            bow_input_flag_ready(secondary, secondary_fallback, 11)
    end

    local current = safe_read(stamina + 0x6C, "float")
    local charge_minimum = safe_read(parameters + 0x460, "float")
    local roll_minimum = safe_read(parameters + 0x370, "float")
    if not bow_finite(current) or current < 0 then
        return result
    end
    result.recovery_valid=true
    result.hard_ready=bow_finite(charge_minimum) and charge_minimum>=0 and current>=charge_minimum
    result.charge_ready=native_source and result.charge_context and result.hard_ready
        and not secondary_blocked and (charge_input or interruptible)

    local roll_state = safe_read(player + 0x8954, "int")
    local roll_lock = safe_read(player + 0x14C4, "byte")
    local roll_unlock = safe_read(player + 0x6F28, "byte")
    result.roll_ready = not secondary_blocked and roll_input
        and type(roll_state) == "number" and (roll_state & 0x100000) == 0
        and type(roll_lock) == "number" and type(roll_unlock) == "number"
        and (roll_lock == 0 or roll_unlock ~= 0)
        and bow_finite(roll_minimum) and roll_minimum >= 0
        and current >= roll_minimum
    return result
end

local function read_player_state()
    if not refresh_player_pointers() then
        return nil
    end

    local weapon_type = direct_read(state.weapon_data + 0x2E8, "int")
    local action_target = direct_read(state.player + 0x6274, "int")
    local action_id = direct_read(state.player + 0x6278, "int")
    local using_item = direct_read(state.player + 0xB780, "int")
    local airborne = direct_read(state.player + 0x112C, "bool")
    if type(weapon_type) ~= "number"
        or type(action_target) ~= "number"
        or type(action_id) ~= "number"
        or type(using_item) ~= "number"
        or type(airborne) ~= "boolean"
    then
        invalidate_pointers()
        return nil
    end

    return {
        weapon_type = weapon_type,
        action_target = action_target,
        action_id = action_id,
        using_item = using_item,
        airborne = airborne,
        bow = weapon_type == CONFIG.bow_weapon_type
            and read_bow_state(state.player, action_target, action_id) or nil,
    }
end

local function is_eligible_player(snapshot)
    if not snapshot or state.weapon_enabled[snapshot.weapon_type] ~= true then
        return false
    end
    if snapshot.airborne then
        return false
    end
    if snapshot.using_item ~= 0 and snapshot.using_item ~= false then
        return false
    end
    return type(snapshot.action_id) == "number"
end

local function finite_number(value)
    return type(value) == "number"
        and value == value
        and value > -math.huge
        and value < math.huge
end

local function classify_action(snapshot)
    local action_target = snapshot.action_target
    local action_id = snapshot.action_id
    local weapon_type = snapshot.weapon_type

    if weapon_type == CONFIG.greatsword_weapon_type then
        if action_target == 3 and GREAT_SWORD_TACKLE_1_FROM[action_id] then
            return "greatsword_tackle_1"
        end
        if action_target == 3 and GREAT_SWORD_TACKLE_2_FROM[action_id] then
            return "greatsword_tackle_2"
        end
        if action_target == 3 and DRAWN_ROLL_FROM[action_id] then
            return "roll"
        end
        if action_target == 1 and SHEATHED_ROLL_FROM[action_id] then
            return "roll"
        end
        return nil
    end

    if weapon_type == CONFIG.longsword_weapon_type then
        if action_target == 3 and action_id == CONFIG.iai_stance_action then
            return "auto_iai"
        end
        if action_target == 3 and action_id == CONFIG.iai_release_action then
            return "iai_slash_locked"
        end
        return nil
    end

    if weapon_type == CONFIG.bow_weapon_type then
        local bow = snapshot.bow
        if not bow then
            return nil
        end
        if action_target == 1 and SHEATHED_ROLL_FROM[action_id]
            and bow.roll_ready
        then
            return "bow_roll"
        end
        if action_target ~= 3 or not BOW_DRAWN_FROM[action_id] then
            return nil
        end
        if bow.charge_context then
            if bow.charge_ready then
                return "bow_charge_step"
            end

            return nil
        end
        if BOW_ROLL_FROM[action_id] and bow.roll_ready then
            return "bow_roll"
        end
        return nil
    end

    if weapon_type == CONFIG.dual_blades_weapon_type then
        if action_target == 3
            and DUAL_BLADES_DEMON_ROLL_FROM[action_id]
        then
            return "dual_blades_demon_roll"
        end
        if action_target == 3
            and DUAL_BLADES_NORMAL_ROLL_FROM[action_id]
        then
            return "dual_blades_normal_roll"
        end
        if action_target == 1 and SHEATHED_ROLL_FROM[action_id] then
            return "roll"
        end
    end
    return nil
end

local function player_horizontal_position()
    local px = direct_read(state.player + 0x160, "float")
    local pz = direct_read(state.player + 0x168, "float")
    if not finite_number(px) or not finite_number(pz) then
        return nil
    end
    return px, pz
end

local function hit_source_pointer()

    if type(GetCameraData) ~= "function" then
        return nil
    end
    local ok, hit_pointer = pcall(GetCameraData)
    if not ok or type(hit_pointer) ~= "number" or hit_pointer < 0x100000000 then
        return nil
    end
    return hit_pointer
end

local function hit_source_position()
    local hit_pointer = hit_source_pointer()
    if not hit_pointer then
        return nil
    end
    local px, pz = player_horizontal_position()
    if not px then
        return nil
    end
    local hx = safe_read(hit_pointer + 0x160, "float")
    local hz = safe_read(hit_pointer + 0x168, "float")
    if not finite_number(hx) or not finite_number(hz) then
        return nil
    end

    local dx = hx - px
    local dz = hz - pz
    local distance_sq = dx * dx + dz * dz
    if distance_sq < 0.0025 or distance_sq > 40000 then
        return nil
    end
    return { x = hx, z = hz, px = px, pz = pz, source = "hit" }
end

local function nearest_monster_position()
    if type(GetAllMonster) ~= "function" then
        return nil
    end
    local ok, monsters = pcall(GetAllMonster)
    if not ok or type(monsters) ~= "table" then
        return nil
    end

    local px, pz = player_horizontal_position()
    if not px then
        return nil
    end

    local nearest = nil
    local nearest_distance_sq = math.huge
    for monster_ptr, _ in pairs(monsters) do
        if type(monster_ptr) == "number" and monster_ptr > 0 then

            local mx = safe_read(monster_ptr + 0x160, "float")
            local mz = safe_read(monster_ptr + 0x168, "float")
            if finite_number(mx) and finite_number(mz) then
                local dx = mx - px
                local dz = mz - pz
                local distance_sq = dx * dx + dz * dz
                if distance_sq < nearest_distance_sq then
                    nearest_distance_sq = distance_sq
                    nearest = {
                        x = mx,
                        z = mz,
                        px = px,
                        pz = pz,
                        source = "monster",
                    }
                end
            end
        end
    end
    return nearest
end

local function away_direction()
    local origin = hit_source_position() or nearest_monster_position()
    if not origin then
        return "back"
    end

    local w = direct_read(state.player + 0x170, "float")
    local x = direct_read(state.player + 0x174, "float")
    local y = direct_read(state.player + 0x178, "float")
    local z = direct_read(state.player + 0x17C, "float")
    if not finite_number(w) or not finite_number(x)
        or not finite_number(y) or not finite_number(z)
    then
        return "back"
    end

    local norm = math.sqrt(w * w + x * x + y * y + z * z)
    if norm < 0.0001 then
        return "back"
    end
    w, x, y, z = w / norm, x / norm, y / norm, z / norm

    local away_x = origin.px - origin.x
    local away_z = origin.pz - origin.z
    local forward_x = 2 * (x * z + w * y)
    local forward_z = 1 - 2 * (x * x + y * y)
    local right_x = 1 - 2 * (y * y + z * z)
    local right_z = 2 * (x * z - w * y)
    local forward_amount = away_x * forward_x + away_z * forward_z
    local right_amount = away_x * right_x + away_z * right_z

    if math.abs(forward_amount) >= math.abs(right_amount) then
        if forward_amount >= 0 then
            return "forward"
        end
        return "back"
    end
    if right_amount >= 0 then
        return "right"
    end
    return "left"
end

local function roll_action_for_reaction(reaction, action_target)
    local direction = away_direction()
    if action_target == 1 then
        return CONFIG.sheathed_roll_start, direction
    end

    if action_target == 3 then
        if reaction == "bow_charge_step" then
            if direction == "forward" then
                return CONFIG.bow_charge_step_front, direction
            elseif direction == "left" then
                return CONFIG.bow_charge_step_left, direction
            elseif direction == "right" then
                return CONFIG.bow_charge_step_right, direction
            end
            return CONFIG.bow_charge_step_back, "back"
        elseif reaction == "bow_roll" then
            return CONFIG.bow_drawn_dodge, direction
        elseif reaction == "dual_blades_normal_roll" then
            return CONFIG.dual_blades_normal_dodge, direction
        elseif reaction == "dual_blades_demon_roll" then
            return CONFIG.dual_blades_demon_dodge, direction
        end
        if direction == "forward" then
            return CONFIG.drawn_roll_forward, direction
        elseif direction == "left" then
            return CONFIG.drawn_roll_left, direction
        elseif direction == "right" then
            return CONFIG.drawn_roll_right, direction
        end
        return CONFIG.drawn_roll_back, "back"
    end

    return nil, direction
end

restore_roll_input = function()
    local override = state.input_override
    state.input_override = nil
    if not override then
        return
    end
    direct_write(override.pointer + 0xC40, "float", override.original_x)
    direct_write(override.pointer + 0xC44, "float", override.original_y)
end

local function maintain_roll_input()
    local override = state.input_override
    if not override then
        return
    end
    if state.frame > override.restore_frame then
        restore_roll_input()
        return
    end
    direct_write(override.pointer + 0xC40, "float", override.x)
    direct_write(override.pointer + 0xC44, "float", override.y)
end

local function apply_roll_input(direction)
    restore_roll_input()
    local pointer = state.gamepad
    if not pointer then
        pointer = safe_global_pointer(GAMEPAD_BASE_ADDRESS)
        state.gamepad = pointer
    end
    if not pointer then
        return false
    end
    local original_x = direct_read(pointer + 0xC40, "float")
    local original_y = direct_read(pointer + 0xC44, "float")
    if not finite_number(original_x) or not finite_number(original_y) then
        return false
    end

    local x, y = 0.0, 0.0
    if direction == "forward" then
        y = 1.0
    elseif direction == "back" then
        y = -1.0
    elseif direction == "left" then
        x = -1.0
    elseif direction == "right" then
        x = 1.0
    end

    state.input_override = {
        pointer = pointer,
        original_x = original_x,
        original_y = original_y,
        x = x,
        y = y,
        restore_frame = state.frame + CONFIG.input_override_frames,
    }
    maintain_roll_input()
    return true
end

local function arm(reaction, action_target, action_id, weapon_type)
    state.armed_reaction = reaction
    state.armed_action_id = action_id
    state.armed_action_target = action_target
    state.armed_weapon_type = weapon_type
    greatsword_prehit_armed =
        GREAT_SWORD_TACKLE_REACTION[reaction] == true
    set_invulnerable(reaction~="bow_charge_step")
end

local function start_roll_protection(action_target, action_id, weapon_type)
    greatsword_prehit_armed = false
    state.armed_reaction = nil
    state.armed_action_id = nil
    state.armed_action_target = nil
    state.armed_weapon_type = nil
    state.roll_protection = {
        action_target = action_target,
        requested_action = action_id,
        weapon_type = weapon_type,
        start_frame = state.frame,
        entered = false,
        exit_frame = nil,
        last_contact_frame = state.frame,
    }
    set_invulnerable(true)
end

local function roll_action_is_active(snapshot, protection)
    if snapshot.action_target ~= protection.action_target then
        return false
    end
    if protection.action_target == 3 then
        if protection.weapon_type == CONFIG.bow_weapon_type then
            return BOW_ROLL_ACTIVE[snapshot.action_id] == true
        end
        if protection.weapon_type == CONFIG.dual_blades_weapon_type then
            return DUAL_BLADES_ROLL_ACTIVE[snapshot.action_id] == true
        end
        return DRAWN_ROLL_ACTIVE[snapshot.action_id] == true
    end
    if protection.action_target == 1 then
        return SHEATHED_ROLL_ACTIVE[snapshot.action_id] == true
    end
    return false
end

local function maintain_roll_protection(snapshot)
    local protection = state.roll_protection
    if not protection then
        return false
    end

    local hit_count = get_hit_count()
    if hit_count > 0 then
        protection.last_contact_frame = state.frame
        reset_hits()
    end

    local elapsed = state.frame - protection.start_frame
    if elapsed > CONFIG.roll_max_protection_frames then
        state.roll_protection = nil
        set_invulnerable(false)
        reset_hits()

        return false
    end

    local active = roll_action_is_active(snapshot, protection)
    if not protection.entered then
        if active then
            protection.entered = true
        elseif elapsed <= CONFIG.roll_entry_grace_frames then
            set_invulnerable(true)
            return true
        else
            state.roll_protection = nil
            set_invulnerable(false)
            reset_hits()

            return false
        end
    end

    if active then
        protection.exit_frame = nil
        set_invulnerable(true)
        return true
    end

    if not protection.exit_frame then
        protection.exit_frame = state.frame
    end
    local tail_elapsed = state.frame - protection.exit_frame
    local contact_quiet = state.frame - protection.last_contact_frame
    if tail_elapsed <= CONFIG.roll_min_tail_frames
        or contact_quiet <= CONFIG.roll_quiet_release_frames
    then
        set_invulnerable(true)
        return true
    end

    state.roll_protection = nil
    set_invulnerable(false)
    reset_hits()
    return false
end

local function run_reaction(reaction, action_target, weapon_type, bow_action_id)
    if weapon_type == CONFIG.bow_weapon_type then

        local live = read_player_state()
        if not is_eligible_player(live) or live.weapon_type ~= weapon_type
            or live.action_target ~= action_target or live.action_id ~= bow_action_id
            or classify_action(live) ~= reaction
        then
            return false
        end
    end
    local action_id
    local roll_direction
    if reaction == "foresight" then
        action_id = CONFIG.foresight_action
    elseif reaction == "auto_iai" then
        action_id = CONFIG.iai_release_action
    elseif reaction == "greatsword_tackle_1" then
        action_id = CONFIG.greatsword_tackle_action
    elseif reaction == "greatsword_tackle_2" then
        action_id = CONFIG.greatsword_tackle_2_action
    elseif ROLL_REACTION[reaction] then
        action_id, roll_direction =
            roll_action_for_reaction(reaction, action_target)
    end

    if type(action_id) ~= "number"
        or type(action_target) ~= "number"
        or action_target < 0
    then

        return false
    end

    if roll_direction
        and (action_target == 1
            or reaction == "dual_blades_normal_roll"
            or reaction == "dual_blades_demon_roll"
            or reaction == "bow_roll"
            or (action_target == 3
                and action_id == CONFIG.drawn_roll_forward))
    then
        apply_roll_input(roll_direction)
    end

    if reaction=="bow_charge_step" then
        return bow_defense.defer(action_id,"verified_hit")
    end

    local ok, err = pcall(RunFsmAction, action_target, action_id)

    local declined=ok and err==false
    if ok and not declined then
        local pt=direct_read(state.player+0x6284,"int")
        local pa=direct_read(state.player+0x6288,"int")
        if type(pt)=="number" and type(pa)=="number" and (pt~=action_target or pa~=action_id) then
            declined=direct_read(state.player+0x6274,"int")~=action_target
                or direct_read(state.player+0x6278,"int")~=action_id
        end
    end
    if declined then
        if roll_direction then restore_roll_input() end

        return false
    end
    if not ok then
        state.enabled = false
        clear_armed(true)
        if not state.fault_reported then
            state.fault_reported = true
            notify("disabled: failed to execute action.")
        end

        return false
    end

    if reaction == "foresight" then

        clear_armed(true)
        reset_foresight_debounce()
    elseif reaction == "auto_iai" then
        arm("iai_slash_locked", 3, CONFIG.iai_release_action, weapon_type)
    elseif GREAT_SWORD_TACKLE_REACTION[reaction] then

        clear_armed(true)
    else
        start_roll_protection(action_target, action_id, weapon_type)
    end
    return true
end

local LANCE_GUARD_COMMAND = 0x78
local lance_runtime = { threat = nil, hold = nil, roar = nil }
local lance_geometry
local LANCE_COUNTER_CORE = make_set({
    0, 1, 2, 3, 4, 65, 66, 67, 69, 70, 71, 73, 74, 75,
    135, 136, 137, 140,
})
local LANCE_COUNTER_OP = make_set({95, 105, 119, 102, 117, 93, 106, 94, 162})

local LANCE_OP_INTERRUPT = make_set({
    34,65,66,67,68,69,70,71,72,73,74,75,93,94,95,100,101,102,105,106,107,117,
})
local LANCE_PASSIVE_DEFENSE = make_set({
    35, 36, 37, 38, 39, 40, 76, 77, 78, 79, 80, 81, 82, 83,
    96, 97, 98, 99, 134, 135, 136, 137, 138, 139, 140,
})

local function lance_current_player()
    if type(SetCameraData) ~= "function" then return nil end
    local ok, player = pcall(SetCameraData)
    if ok and type(player) == "number" and player > 0 then return player end
    return nil
end

local function lance_live_player()
    local player = lance_current_player()
    if lance_is_local_victim(player) then return player end
    return nil
end

local function lance_release_hold()

    lance_runtime.hold = nil
end

lance_reset = function(keep_drawn)
    if lance_runtime.sheathed and lance_runtime.sheathed.input and state.input_override==lance_runtime.sheathed.input then restore_roll_input() end
    lance_runtime.sheathed=nil
    if lance_runtime.roar and lance_runtime.roar.input then restore_roll_input() end
    lance_runtime.roar=nil
    if not keep_drawn then
        lance_runtime.manual_handoff=nil
        lance_runtime.drawn=nil;lance_runtime.drawn_stop=nil;lance_runtime.drawn_hold=nil;lance_runtime.drawn_evade=nil
        lance_release_hold()
    end
    lance_runtime.threat = nil
end

local function lance_maintain_hold(player)
    local component = lance_read_pointer(player, 0x14F8)
    local controller = component and component + 0x10
    if not controller or lance_read_pointer(controller, 0x30) ~= player then
        lance_release_hold()
        return false
    end
    local address = controller + 0x780 + 4 * (LANCE_GUARD_COMMAND >> 5)
    local mask = 1 << (LANCE_GUARD_COMMAND & 31)
    local hold = lance_runtime.hold
    if hold and (hold.player ~= player or hold.controller ~= controller) then
        lance_release_hold()
        hold = nil
    end
    local word = lance_read_value(address, "int")
    if type(word) ~= "number" then return false end
    hold = hold or {player = player, controller = controller,
        address = address, mask = mask}
    lance_runtime.hold = hold
    if (word & mask) ~= 0 then return true end
    if not direct_write(address, "int", word | mask) then return false end
    return true
end

local function lance_actor_valid(actor)
    local kind = actor and lance_read_value(actor + 0xC, "byte")
    return type(kind) == "number" and (kind & 0xE) ~= 0
end

local function lance_monster_registered(owner)
    if not owner or type(GetAllMonster) ~= "function" then return false end
    local ok, monsters = pcall(GetAllMonster)
    return ok and type(monsters) == "table" and monsters[owner] ~= nil
end

local function lance_source_owner(info, source, player)
    if not lance_actor_valid(source) then return nil end

    local link = lance_read_pointer(info, 0x38)
    link = link and lance_read_pointer(link, 0x78)
    local owner = link and lance_read_pointer(link, 0x1D8)
    if not lance_actor_valid(owner) then
        local flags = lance_read_value(source + 0x60, "int")
        if type(flags) ~= "number" then return nil end
        if (flags & 0x400) ~= 0 then
            owner = lance_read_pointer(source, 0xB40)
        elseif (flags & 0x2000000) ~= 0 then
            owner = lance_read_pointer(source, 0x9E0)
        else
            owner = source
        end
    end
    if owner == player or not lance_actor_valid(owner)
        or not lance_monster_registered(owner)
    then
        return nil
    end
    return owner
end

defense_detection.owner=lance_source_owner

local function lance_input_ready(flags, secondary_active, bit)
    local word_offset = bit and 4 * (bit >> 5) or 0
    local bit_mask = bit and (1 << (bit & 31)) or 0
    local primary = lance_read_value(flags + 8 + word_offset, "int")
    local fallback = lance_read_value(flags + 0x20, "int")
    if type(primary) ~= "number" or type(fallback) ~= "number" then
        return false
    end
    local ready = (fallback & 0x800) ~= 0
        or (bit ~= nil and (primary & bit_mask) ~= 0)
    if secondary_active ~= 0 then
        local secondary = lance_read_value(flags + 0x68 + word_offset, "int")
        local secondary_fallback = lance_read_value(flags + 0x80, "int")
        ready = ready and type(secondary) == "number"
            and type(secondary_fallback) == "number"
            and ((secondary_fallback & 0x800) ~= 0
                or (bit ~= nil and (secondary & bit_mask) ~= 0))
    end
    return ready
end

local function lance_counter_ready(flags, secondary_active, action, target)

    if target==3 and CONFIG.iai_mode=="op" and LANCE_OP_INTERRUPT[action] then return true end

    if action < 0 or action > 4 then
        return lance_input_ready(flags, secondary_active, 87)
    end
    if secondary_active == 0 then return true end
    local secondary = lance_read_value(flags + 0x70, "int")
    local fallback = lance_read_value(flags + 0x80, "int")
    return type(secondary) == "number" and type(fallback) == "number"
        and ((secondary & 0x800000) ~= 0 or (fallback & 0x800) ~= 0)
end

local function lance_snapshot(player, allow_sheathed)
    if not lance_memory.bootstrap() or not lance_is_local_victim(player) then return nil end
    local target = lance_read_value(player + 0x6274, "int")
    local action = lance_read_value(player + 0x6278, "int")
    local airborne = lance_read_value(player + 0x112C, "bool")
    if (target ~= 3 and not (allow_sheathed and target == 1)) or type(action) ~= "number"
        or airborne ~= false
    then
        return nil
    end
    local locks = lance_read_pointer(player, 0x7658)
    local hurt = lance_read_pointer(player, 0x7D20)
    local stamina = lance_read_pointer(player, 0x7638)
    local flags = lance_read_pointer(player, 0xE480)
    if not locks or not hurt or not stamina or not flags
        or lance_read_value(locks + 0xA4, "byte") ~= 0
        or lance_read_value(locks + 0xA5, "byte") ~= 0
        or lance_read_value(locks + 0xA6, "byte") ~= 0
        or lance_read_value(hurt + 0x661, "byte") ~= 0
    then
        return nil
    end
    local active = lance_read_value(player + 0xE44C, "byte")
    local current = lance_read_value(stamina + 0x6C, "float")

    if type(active) ~= "number" or not finite_number(current) or current < 1.0
    then
        return nil
    end
    return { target = target, action = action, stamina = current,
        evade_ready = lance_input_ready(flags, active, 11),
        generic_ready = lance_input_ready(flags, active, nil),

        counter_ready = lance_counter_ready(flags, active, action, target),
        power_ready = lance_input_ready(flags, active, 15) }
end

local function lance_origin_direction(player, source)
    local px = lance_read_value(player + 0x160, "float")
    local pz = lance_read_value(player + 0x168, "float")
    if not finite_number(px) or not finite_number(pz) then return nil end
    local function position(base, xo, zo)
        local x, z = lance_read_value(base + xo, "float"), lance_read_value(base + zo, "float")
        if not finite_number(x) or not finite_number(z) then return nil end
        local dx, dz = x - px, z - pz
        local distance = dx * dx + dz * dz

        if not finite_number(distance) or distance < 0.0025 then
            return nil
        end
        return {x = x, z = z, dx = dx, dz = dz}
    end

    local origin = position(source, 0x160, 0x168)
    if not origin then return nil end
    local x, y = lance_read_value(player + 0x170, "float"), lance_read_value(player + 0x174, "float")
    local z, w = lance_read_value(player + 0x178, "float"), lance_read_value(player + 0x17C, "float")
    if not finite_number(w) or not finite_number(x)
        or not finite_number(y) or not finite_number(z)
    then return nil end
    local norm = math.sqrt(w*w + x*x + y*y + z*z)
    if not finite_number(norm) or norm < 0.0001 then return nil end
    w, x, y, z = w/norm, x/norm, y/norm, z/norm
    local forward = origin.dx * (2*(x*z+w*y)) + origin.dz * (1-2*(x*x+y*y))
    local right = origin.dx * (1-2*(y*y+z*z)) + origin.dz * (2*(x*z-w*y))
    origin.forward,origin.right=forward,right
    origin.front = forward > math.abs(right)
    return origin
end

local function lance_threat_current(threat, player)
    return threat and (not threat.geometry or
        (threat.body and lance_read_value(threat.body+0xB1,"byte")==1))
        and threat.player == player and lance_monster_registered(threat.owner)
        and lance_actor_valid(threat.owner)
        and lance_read_value(threat.owner + 0x6278, "int") == threat.owner_action
end

local function lance_counter_from(action)
    return LANCE_COUNTER_CORE[action] == true
        or (CONFIG.iai_mode == "op" and (LANCE_COUNTER_OP[action] == true
            or LANCE_OP_INTERRUPT[action] == true))
end

function defense_detection.lance_eligible(player)
    if CONFIG.iai_mode~="op" or not state.enabled
        or not state.weapon_enabled[CONFIG.lance_weapon_type] then return end
    local live=lance_snapshot(player,true)
    if not live then return end
    local action=live.action
    local covered
    if live.target==1 then
        covered=SHEATHED_ROLL_FROM[action]==true or SHEATHED_ROLL_ACTIVE[action]==true
    elseif live.target==3 then
        covered=(lance_counter_from(action) and live.counter_ready)
            or (action>=76 and action<=83) or action==138 or action==139 or action==140
            or action==19 or action==20 or action==21 or action==22
            or (action>=35 and action<=40) or (action>=96 and action<=99)
    end
    return covered and live or nil
end

function defense_detection.lance_prepare(info,player)
    defense_detection.lance_lease=nil
    local live=defense_detection.lance_eligible(player)
    if not live then return end
    local source=lance_read_pointer(info,8)
    local owner=source and lance_source_owner(info,source,player)
    if not owner then return end
    local owner_action=lance_read_value(owner+0x6278,"int")
    if type(owner_action)~="number" or owner_action<0 then return end
    local data=lance_read_pointer(info,0xB8)
    local damaging=false
    for _,offset in ipairs({0x20,0x24,0x44}) do
        local value=data and lance_read_value(data+offset,"float")
        damaging=damaging or (type(value)=="number" and value>0 and value<math.huge)
    end
    local flags=lance_read_value(source+0x60,"int")
    local descriptor=type(flags)=="number" and (flags & 0x400)~=0 and lance_read_pointer(source,0x288)
    local trigger=descriptor and lance_read_value(descriptor+0x3A8,"int")
    local forced=trigger==107 or trigger==109 or trigger==113

    if not damaging and not forced then return end

    defense_detection.lance_lease={frame=state.frame,player=player,info=info,source=source,
        owner=owner,owner_action=owner_action,
        target=live.target,action=live.action}
end

function defense_detection.lance_damage(registers,require_positive,player)
    local lease=defense_detection.lance_lease
    defense_detection.lance_lease=nil
    if CONFIG.iai_mode~="op" or not state.enabled
        or not state.weapon_enabled[CONFIG.lance_weapon_type] or not lance_is_local_victim(player) then return end
    local damage=registers.xmm6
    if type(damage)~="number" or damage~=damage or damage==math.huge or damage==-math.huge
        or (require_positive and damage<=0) then return end

    local info=lance_read_pointer(registers.rsp,0x2B8)
    local source=info and lance_read_pointer(info,8)
    if not source then return end
    if lance_is_effluvium_tick(info,source,damage)
        or lance_is_fatalis_continuous_tick(source) then return end
    local owner=lance_source_owner(info,source,player)
    if not owner then return end
    local live=defense_detection.lance_eligible(player)
    local pre_eligible=lease and lease.frame==state.frame and lease.player==player
        and lease.info==info and lease.source==source and lease.owner==owner
        and lease.owner_action==lance_read_value(owner+0x6278,"int")
    if not live and not pre_eligible then return end
    registers.xmm6=0

    if not require_positive and type(registers.rip)=="number" then
        registers.rip=DAMAGE_ABORT_ADDRESS
    end
    defense_detection.lance_op_last={frame=state.frame,player=player,target=live and live.target or lease.target,
        action=live and live.action or lease.action,source=source,owner=owner,original_damage=damage,
        pre_eligible=pre_eligible==true,
        native_guard_flow_preserved=require_positive,
        forced_path=not require_positive,rip=registers.rip or false}
end

local function lance_request_pending(player,target,action)
    return lance_read_value(player+0x6284,"int")==target
        and lance_read_value(player+0x6288,"int")==action
end

local function lance_request_allowed(player,target,action)
    local pt=lance_read_value(player+0x6284,"int")
    local pa=lance_read_value(player+0x6288,"int")
    if type(pt)~="number" or type(pa)~="number" then return false,false end
    if pt==target and pa==action then return true,true end
    if pt==-1 or pa==-1 then return true,false end

    if CONFIG.iai_mode=="op" and target==3 and action==76 and pt==3
        and LANCE_OP_INTERRUPT[pa] then
        local current=lance_read_value(player+0x6278,"int")
        if LANCE_OP_INTERRUPT[current] then return true,false end
    end
    if target==3 and action==76 and pt==3
        and (pa==134 or pa==135 or pa==136) then
        local live=lance_snapshot(player)
        if live and lance_counter_from(live.action) and live.counter_ready then
            return true,false
        end
    end
    return pt==target and pa>=0 and pa<=4,false
end

local LANCE_MANUAL_HANDOFF_MAX_FRAMES=120

local function lance_manual_handoff_tick(player,live,frame,phase)
    local handoff=lance_runtime.manual_handoff
    local prep=live and live.target==3 and (live.action==76 or live.action==82
        or live.action==138 or live.action==139)
    local stop=lance_runtime.drawn_stop
    if stop and stop.manual_handoff then
        if stop.player==player and prep then lance_release_hold();return true end
        lance_runtime.drawn_stop=nil
    end
    if handoff then
        local reason
        if handoff.player~=player or not state.enabled
            or not state.weapon_enabled[CONFIG.lance_weapon_type] or not live then
            reason="invalid_context"
        elseif frame>handoff.until_frame then reason="timeout"
        elseif not prep then reason="native_exit" end
        if reason then
            lance_runtime.manual_handoff=nil
            if reason=="timeout" and prep then
                lance_runtime.drawn_stop={player=player,manual_handoff=true}
                lance_release_hold()
                return true
            end
            return false
        end

        lance_release_hold()
        handoff.last_phase=phase
        return true
    end
    local intent=lance_runtime.drawn
    if not intent or intent.player~=player or not state.enabled
        or not state.weapon_enabled[CONFIG.lance_weapon_type] or not live
        or live.target~=3 or (live.action~=82 and live.action~=138 and live.action~=139)
        or lance_live_player()~=player then return false end
    local component=lance_read_pointer(player,0x14F8)
    local controller=component and component+0x10
    local valid_controller=controller and lance_read_pointer(controller,0x30)==player
    local held=valid_controller and lance_read_value(controller+0x78C,"int")
    local tap=false
    if valid_controller then
        for _,offset in ipairs({0x780,0x7C0,0x820}) do
            local triangle=lance_read_value(controller+offset,"int")
            local circle=lance_read_value(controller+offset+4,"int")
            tap=tap or (type(triangle)=="number" and (triangle & 0x02000000)~=0)
                or (type(circle)=="number" and (circle & 0x00000001)~=0)
        end
    end
    local pt=lance_read_value(player+0x6284,"int")
    local pa=lance_read_value(player+0x6288,"int")
    local keep=type(held)=="number" and (held & 0x00500000) or 0
    local pending_attack=pt==3 and type(pa)=="number"
        and (LANCE_OP_INTERRUPT[pa]==true or pa==83)

    if keep==0 and not tap and not pending_attack then return false end
    handoff={player=player,frame=frame,until_frame=frame+LANCE_MANUAL_HANDOFF_MAX_FRAMES,
        from_action=live.action,last_phase=phase,attack_keep=keep,
        attack_tap=tap,
        pending_target=pt or false,pending_action=pa or false,
        reason=pending_attack and "native_pending_attack" or (tap and "physical_attack_tap" or "physical_attack_keep")}
    lance_runtime.manual_handoff=handoff
    lance_runtime.drawn=nil;lance_runtime.drawn_hold=nil;lance_runtime.drawn_stop=nil
    lance_release_hold()
    return true
end

local LANCE_DRAWN_PREP_MAX_FRAMES=120
local LANCE_POWER_QUIET_FRAMES=18

local function lance_rear_evade_window(live)
    return live and (live.evade_ready or (CONFIG.iai_mode=="op" and LANCE_OP_INTERRUPT[live.action]==true))
end

local function lance_drawn_evade_tick(player,live)
    local evade=lance_runtime.drawn_evade
    if not evade then return false end
    if evade.player~=player or not state.enabled or not live or live.target~=3 then
        lance_runtime.drawn_evade=nil;return false
    end
    if lance_request_pending(player,3,evade.action) then return true end
    if live.action==evade.action then evade.entered=true;return true end
    lance_runtime.drawn_evade=nil
    return false
end

local function lance_drawn_rear_evade(player,live,danger)
    local origin=danger and danger.origin
    if not origin or not finite_number(origin.forward) or origin.forward>=0
        or not live or live.target~=3 or not lance_rear_evade_window(live)
        or live.action==138 or live.action==139
        or not (lance_counter_from(live.action) or live.action==76 or live.action==82)
        or ((live.action==76 or live.action==82) and live.power_ready)
        or type(RunFsmAction)~="function" then return false end
    local parameters=lance_read_global(0x145011F58)
    local minimum=parameters and lance_read_value(parameters+0x370,"float")
    if not finite_number(minimum) or minimum<0 or live.stamina<minimum then return false end
    local selected=(origin.right or 0)>=0 and 20 or 21
    local pt=lance_read_value(player+0x6284,"int")
    local pa=lance_read_value(player+0x6288,"int")
    if type(pt)~="number" or type(pa)~="number" then return false end
    local allowed=pt==-1 or pa==-1 or (pt==3 and pa>=0 and pa<=4)
        or (pt==3 and (pa==134 or pa==135 or pa==136))
        or (pt==3 and CONFIG.iai_mode=="op" and LANCE_OP_INTERRUPT[live.action]==true
            and LANCE_OP_INTERRUPT[pa]==true)
    local intent=lance_runtime.drawn
    if pt==3 and intent and intent.player==player and pa==intent.requested
        and (pa==76 or pa==138) then allowed=true end
    if not allowed then return false end
    local fresh=lance_snapshot(player)
    if not fresh or fresh.action~=live.action or not lance_rear_evade_window(fresh)
        or fresh.stamina<minimum or lance_live_player()~=player then return false end

    local ok,result=pcall(RunFsmAction,3,selected)

    if not ok or result==false or not lance_request_pending(player,3,selected) then return false end
    lance_runtime.drawn=nil;lance_runtime.drawn_hold=nil;lance_runtime.drawn_stop=nil
    lance_release_hold()
    lance_runtime.drawn_evade={player=player,action=selected,frame=state.frame,
        source=danger.source,data=danger.data,entered=false}
    return true
end

local function lance_drawn_forget()
    lance_runtime.drawn=nil
    lance_runtime.drawn_hold=nil
    lance_release_hold()
end

local function lance_drawn_remember(player,action,power)
    if action~=76 and action~=138 then return end
    local intent=lance_runtime.drawn
    if not intent or intent.player~=player then
        intent={player=player,frame=state.frame,entered=false}
        lance_runtime.drawn=intent
    end
    intent.requested=action
    if action==138 then intent.power_requested_frame=state.frame end
end

local function lance_drawn_fresh_danger(player,for_power)
    local candidate=lance_geometry and lance_geometry.current
    if lance_geometry and lance_geometry.current_frame==state.frame
        and candidate and candidate.player==player
        and (for_power and candidate.entry_credible or not for_power and candidate.hold_credible)
        and (not for_power or candidate.power)
        and lance_threat_current(candidate,player) then return candidate,"geometry" end
    local threat=lance_runtime.threat

    if threat and threat.player==player and threat.contact_seen==true
        and state.frame>=threat.frame and state.frame-threat.frame<=1
        and lance_threat_current(threat,player)
        and (not for_power or threat.power==true) then return threat,"contact" end
    return nil
end

local function lance_drawn_publish_hold(player,intent)
    intent.lease_until=state.frame+2
    lance_runtime.drawn_hold={player=player,until_frame=intent.lease_until}
    return lance_maintain_hold(player)
end

local function lance_drawn_tick(player,snapshot)
    local intent=lance_runtime.drawn
    local stop=lance_runtime.drawn_stop
    if not intent and not stop then return false end
    local live=snapshot or lance_snapshot(player)
    local prep=live and live.target==3 and (live.action==76 or live.action==82
        or live.action==138 or live.action==139)
    if stop then
        if stop.player==player and prep then lance_release_hold();return true end
        lance_runtime.drawn_stop=nil
    end
    if not intent then return false end
    if intent.player~=player or not state.enabled
        or not state.weapon_enabled[CONFIG.lance_weapon_type]
        or not live or live.target~=3 or lance_live_player()~=player then
        lance_drawn_forget();return false
    end
    local action=live.action
    if action~=139 and state.frame-intent.frame>LANCE_DRAWN_PREP_MAX_FRAMES then
        if prep then lance_runtime.drawn_stop={player=player} end
        lance_drawn_forget();return prep==true
    end
    local roar=lance_runtime.roar
    if roar and roar.player==player and prep then roar.started=true end
    if lance_request_pending(player,3,intent.requested) then
        if not lance_drawn_publish_hold(player,intent) then lance_drawn_forget();return false end
        return true
    end
    if action==139 then
        if not intent.loop_frame then
            intent.loop_frame=state.frame
            intent.quiet_until=state.frame+LANCE_POWER_QUIET_FRAMES
        end
        local danger,reason=lance_drawn_fresh_danger(player,false)
        if danger then
            intent.last_danger_frame=state.frame;intent.last_danger_reason=reason
            intent.quiet_until=state.frame+LANCE_POWER_QUIET_FRAMES
        end
        if state.frame>intent.quiet_until then lance_drawn_forget();return false end
        if not lance_drawn_publish_hold(player,intent) then lance_drawn_forget();return false end
        return true
    end
    if action==138 then
        intent.entered=true;intent.requested=138
        if not lance_drawn_publish_hold(player,intent) then lance_drawn_forget();return false end
        return true
    end
    if action~=76 and action~=82 then lance_drawn_forget();return false end
    intent.entered=true
    if not lance_drawn_publish_hold(player,intent) then lance_drawn_forget();return false end
    local danger,reason=lance_drawn_fresh_danger(player,true)
    if danger and lance_drawn_rear_evade(player,live,danger) then return true end
    intent.power=danger~=nil
    intent.power_reason=reason or "no_current_danger"
    if not danger or not live.power_ready or type(RunFsmAction)~="function" then return true end
    local allowed,already_pending=lance_request_allowed(player,3,138)
    if not allowed then return true end
    if already_pending then intent.requested=138;return true end
    local fresh=lance_snapshot(player)
    if not fresh or fresh.action~=action or not fresh.power_ready
        or lance_live_player()~=player or not lance_drawn_fresh_danger(player,true) then return true end

    local ok,result=pcall(RunFsmAction,3,138)

    if ok and result~=false and lance_request_pending(player,3,138) then
        intent.requested=138;intent.power_requested_frame=state.frame
    end
    return true
end

function on_lance_input()
    if not lance_runtime.drawn and not lance_runtime.manual_handoff then return end
    do
        local player=lance_live_player()
        local live=player and lance_snapshot(player)
        if lance_manual_handoff_tick(player,live,state.frame+1,"preinput") then return end
    end
    local intent=lance_runtime.drawn
    local hold=lance_runtime.drawn_hold
    if not intent or not hold or not state.enabled
        or not state.weapon_enabled[CONFIG.lance_weapon_type] then return end
    local frame=state.frame+1
    local player=lance_live_player()
    local live=player and lance_snapshot(player)
    if not player or player~=intent.player or player~=hold.player
        or not live or live.target~=3 or frame>hold.until_frame
        or (live.action~=139 and frame-intent.frame>LANCE_DRAWN_PREP_MAX_FRAMES) then
        lance_drawn_forget();return
    end
    local action=live.action
    intent.preinput_frame=frame;intent.preinput_action=action
    if action==76 or action==82 or action==138 or action==139 then
        if not lance_maintain_hold(player) then lance_drawn_forget() end
    elseif not lance_request_pending(player,3,intent.requested) then lance_drawn_forget() end
end

local function lance_queue(threat, player, snapshot, action)
    local live = lance_snapshot(player)
    if not live or live.action ~= snapshot.action or lance_live_player() ~= player
        or not lance_threat_current(threat, player)
        or (action == 138 and not live.power_ready)
        or (action == 76 and not live.counter_ready)
        or (action ~= 138 and action ~= 76 and not live.generic_ready)
        or type(RunFsmAction) ~= "function"
    then
        return false
    end

    if threat.queued_action and threat.queued_from == live.action
        and lance_request_pending(player,3,threat.queued_action) then return false end
    local allowed,already_pending=lance_request_allowed(player,3,action)
    if not allowed then return false end
    if not lance_maintain_hold(player) then lance_reset(); return false end
    if already_pending then
        threat.queued_action,threat.queued_from=action,live.action
        lance_drawn_remember(player,action,threat.power)
        return true
    end

    local ok, result = pcall(RunFsmAction, 3, action)

    if not ok or result == false or not lance_request_pending(player,3,action) then
        lance_reset(); return false
    end
    threat.queued_action, threat.queued_from = action, live.action
    lance_drawn_remember(player,action,threat.power)
    return true
end

local function lance_plan(player, snapshot)
    if lance_drawn_tick(player,snapshot) then return end
    local threat = lance_runtime.threat
    if not lance_threat_current(threat, player) then lance_reset(); return end
    if not lance_geometry.drawn_entry_current(player,threat) then
        lance_release_hold();return
    end
    if lance_drawn_rear_evade(player,snapshot,threat) then return end
    if threat.queued_action and snapshot.action ~= threat.queued_from then
        if snapshot.action ~= threat.queued_action then
            lance_reset()
            return
        end
        threat.queued_action, threat.queued_from = nil, nil
    end
    if threat.queued_action and snapshot.action == threat.queued_from then
        if lance_request_pending(player,3,threat.queued_action) then
            if not lance_maintain_hold(player) then lance_reset() end
            return
        end

        if threat.queued_action==76 then threat.last_counter_event=nil end
        threat.queued_action,threat.queued_from=nil,nil
    end
    if LANCE_PASSIVE_DEFENSE[snapshot.action] then
        if snapshot.action==76 or snapshot.action==82 or snapshot.action==138 then
            if not lance_maintain_hold(player) then lance_reset(); return end
        else lance_release_hold() end
        if (snapshot.action == 76 or snapshot.action == 82)
            and threat.power and snapshot.power_ready
        then
            lance_queue(threat, player, snapshot, 138)
        elseif lance_counter_from(snapshot.action) and snapshot.counter_ready
            and threat.last_counter_event ~= threat.event_serial
        then
            if lance_queue(threat, player, snapshot, 76) then
                threat.last_counter_event = threat.event_serial
            end
        elseif (snapshot.action >= 76 and snapshot.action <= 83)
            or snapshot.action == 138 or snapshot.action == 139
        then
            threat.last_counter_event = threat.event_serial
        end

        return
    end
    if lance_counter_from(snapshot.action) and snapshot.counter_ready
        and threat.last_counter_event ~= threat.event_serial
    then
        if lance_queue(threat, player, snapshot, 76) then
            threat.last_counter_event = threat.event_serial
        end
        return
    end

    if snapshot.action == 107 and threat.origin.front and snapshot.generic_ready then
        local parameters = lance_read_global(0x145011F58)
        local minimum = parameters and lance_read_value(parameters + 0x370, "float")
        if finite_number(minimum) and minimum >= 0 and snapshot.stamina >= minimum then
            lance_queue(threat, player, snapshot, 96)
            return
        end
    end
    lance_reset()
end

local function lance_roar_forget()
    if lance_runtime.roar and lance_runtime.roar.input then restore_roll_input() end
    if lance_runtime.roar then lance_release_hold() end
    lance_runtime.roar=nil
end

local function lance_roar_remember(player,source,data,owner)
    if not state.enabled or not state.weapon_enabled[CONFIG.lance_weapon_type]
        or not lance_is_local_victim(player) or not lance_is_roar_data(source,data)
        or owner==player or not lance_monster_registered(owner)
        or not lance_actor_valid(owner) then return false end
    local roar=lance_runtime.roar
    if roar and roar.player==player and roar.source==source and roar.owner==owner then

        roar.data=data
        roar.last_seen=state.frame
        return true
    end
    lance_roar_forget()
    lance_release_hold()
    lance_runtime.threat=nil
    local origin=lance_origin_direction(player,source)
    lance_runtime.roar={player=player,source=source,data=data,owner=owner,
        last_seen=state.frame,started=false,power=origin and not origin.front or false,origin=origin}
    return true
end

local function lance_roar_forward_input()
    restore_roll_input()
    local pad=lance_read_global(GAMEPAD_BASE_ADDRESS)
    if not pad then return false end
    local x,y=lance_read_value(pad+0xC40,"float"),lance_read_value(pad+0xC44,"float")
    if not finite_number(x) or not finite_number(y) then return false end
    state.input_override={pointer=pad,original_x=x,original_y=y,x=0.0,y=1.0,
        restore_frame=state.frame+CONFIG.input_override_frames}
    maintain_roll_input()
    return true
end

local function lance_roar_tick(player)
    local roar=lance_runtime.roar
    if not roar then return false end
    if lance_drawn_tick(player) then return true end

    if roar.player~=player or state.frame-roar.last_seen>8
        or not lance_is_local_victim(player) or not lance_actor_valid(roar.source)
        or lance_read_value(roar.source+0x60,"int")~=1024
        or lance_read_pointer(roar.source,0xB40)~=roar.owner
        or not lance_monster_registered(roar.owner) then
        lance_roar_forget()
        return false
    end
    local target=lance_read_value(player+0x6274,"int")
    local action=lance_read_value(player+0x6278,"int")
    local live=lance_snapshot(player,true)
    if not live then return true end
    if target==3 and (action==76 or action==82 or action==138 or action==139) then
        if not lance_maintain_hold(player) then lance_roar_forget();return false end
        roar.started=true

        if not ((action==76 or action==82) and roar.power and live.power_ready) then
            return true
        end
    elseif roar.queued_action then
        if target==roar.queued_target and action==roar.queued_action then
            roar.started=true
            return true
        end
        if lance_request_pending(player,roar.queued_target,roar.queued_action) then
            if roar.queued_target==3 and (roar.queued_action==76 or roar.queued_action==138)
                and not lance_maintain_hold(player) then
                lance_roar_forget();return false
            end
            return true
        end
        roar.queued_action=nil
    end

    if roar.started and not (target==3 and (action==76 or action==82)
        and roar.power and live.power_ready) then
        if target==3 and ((action>=76 and action<=83) or action==138 or action==139) then
            if action==76 or action==82 or action==138 or action==139 then
                if not lance_maintain_hold(player) then lance_roar_forget();return false end
            else lance_release_hold() end
            return true
        end
        return false
    end
    if not roar.started and live.target==3 and roar.origin
        and lance_drawn_rear_evade(player,live,roar) then
        roar.queued_target,roar.queued_action=3,lance_runtime.drawn_evade.action
        roar.defense_kind="native_rear_evade"
        return true
    end
    local selected
    local idle=live.action>=0 and live.action<=4
    if live.target==3 then
        if (action==76 or action==82) and roar.power and live.power_ready then
            selected=138
        elseif lance_counter_from(live.action) and live.counter_ready then
            selected=76
        elseif LANCE_PASSIVE_DEFENSE[live.action] then

            lance_release_hold()
            return true
        end
    elseif live.target==1 and SHEATHED_ROLL_FROM[live.action]
        and (idle or live.evade_ready) then
        selected=CONFIG.sheathed_roll_start
    end
    if not selected then return true end
    local allowed,already_pending=lance_request_allowed(player,live.target,selected)
    if not allowed then return true end
    if already_pending then
        if live.target==3 and not lance_maintain_hold(player) then return true end
        roar.queued_target,roar.queued_action=live.target,selected
        if live.target==3 then lance_drawn_remember(player,selected,roar.power) end
        lance_runtime.threat=nil
        return true
    end
    if live.target==1 then
        roar.input=lance_roar_forward_input()
        if not roar.input then return true end
    end
    local fresh=lance_snapshot(player,true)
    if not fresh or fresh.target~=live.target or fresh.action~=live.action
        or (selected==76 and (not fresh.counter_ready or not lance_counter_from(fresh.action)))
        or (selected==138 and not fresh.power_ready)
        or (live.target==1 and not idle and not fresh.evade_ready) then
        if roar.input then restore_roll_input();roar.input=nil end
        return true
    end
    if live.target==3 then
        if not lance_maintain_hold(player) then return true end
    else lance_release_hold() end

    local ok,result=pcall(RunFsmAction,live.target,selected)

    if ok and result~=false and lance_request_pending(player,live.target,selected) then
        roar.queued_target,roar.queued_action=live.target,selected
        if live.target==3 then lance_drawn_remember(player,selected,roar.power) end
        lance_runtime.threat=nil
    else
        if live.target==3 then lance_release_hold() end
        if roar.input then restore_roll_input();roar.input=nil end
    end
    return true
end

lance_on_roar=function(info,player)
    local live=lance_snapshot(player,true)
    if lance_manual_handoff_tick(player,live,state.frame,"roar_contact") then return true end
    local source=lance_read_pointer(info,8)
    local data=lance_read_pointer(info,0xB8)
    if not lance_is_roar_data(source,data) then return false end
    local owner=lance_source_owner(info,source,player)
    if not lance_roar_remember(player,source,data,owner) then return false end
    lance_roar_tick(player)
    return true
end

local function lance_sheathed_forget()
    local roll=lance_runtime.sheathed
    if roll and roll.input and state.input_override==roll.input then restore_roll_input() end
    lance_runtime.sheathed=nil
end

local function lance_sheathed_input(player,origin)
    if not origin then return nil end
    local px=lance_read_value(player+0x160,"float")
    local pz=lance_read_value(player+0x168,"float")
    local ox,oz=origin.x,origin.z
    local x=lance_read_value(player+0x170,"float")
    local y=lance_read_value(player+0x174,"float")
    local z=lance_read_value(player+0x178,"float")
    local w=lance_read_value(player+0x17C,"float")
    if not finite_number(px) or not finite_number(pz) or not finite_number(ox)
        or not finite_number(oz) or not finite_number(x) or not finite_number(y)
        or not finite_number(z) or not finite_number(w) then return nil end
    local norm=math.sqrt(x*x+y*y+z*z+w*w)
    if not finite_number(norm) or norm<0.0001 then return nil end
    x,y,z,w=x/norm,y/norm,z/norm,w/norm
    local dx,dz=px-ox,pz-oz
    if not finite_number(dx) or not finite_number(dz) or dx*dx+dz*dz<0.0025 then return nil end
    local forward=dx*(2*(x*z+w*y))+dz*(1-2*(x*x+y*y))
    local right=dx*(1-2*(y*y+z*z))+dz*(2*(x*z-w*y))
    local input_x,input_y=0.0,0.0
    if math.abs(forward)>=math.abs(right) then
        input_y=forward>=0 and 1.0 or -1.0
    else input_x=right>=0 and 1.0 or -1.0 end
    local pad=lance_read_global(GAMEPAD_BASE_ADDRESS)
    local original_x=pad and lance_read_value(pad+0xC40,"float")
    local original_y=pad and lance_read_value(pad+0xC44,"float")
    if not finite_number(original_x) or not finite_number(original_y) then return nil end
    restore_roll_input()
    state.input_override={pointer=pad,original_x=original_x,original_y=original_y,
        x=input_x,y=input_y,restore_frame=state.frame+CONFIG.input_override_frames}
    maintain_roll_input()
    return state.input_override
end

local function lance_sheathed_tick(player,snapshot)
    local live=lance_snapshot(player,true)
    if not live or live.target~=1 or lance_live_player()~=player then
        lance_sheathed_forget();return false
    end
    local roll=lance_runtime.sheathed
    if roll then
        if roll.player~=player then lance_sheathed_forget();return false end
        if SHEATHED_ROLL_ACTIVE[live.action] then roll.entered=true;return true end
        if not roll.entered and state.frame-roll.frame<=CONFIG.roll_entry_grace_frames
            and lance_request_pending(player,1,CONFIG.sheathed_roll_start) then return true end

        lance_sheathed_forget()
    end
    if SHEATHED_ROLL_ACTIVE[live.action] then return true end
    local threat=lance_runtime.threat
    if not threat or threat.ordinary_damage~=true or threat.roar
        or not lance_threat_current(threat,player)
        or threat.last_sheathed_event==threat.event_serial
        or not SHEATHED_ROLL_FROM[live.action]
        or not (live.action>=0 and live.action<=4 or live.evade_ready)
        or type(RunFsmAction)~="function" then return false end
    if snapshot and (snapshot.target~=live.target or snapshot.action~=live.action) then return false end
    local allowed,already_pending=lance_request_allowed(player,1,CONFIG.sheathed_roll_start)
    if not allowed then return false end
    if already_pending then
        lance_release_hold()
        threat.last_sheathed_event=threat.event_serial
        lance_runtime.sheathed={player=player,frame=state.frame,entered=false}
        return true
    end
    local input=lance_sheathed_input(player,threat.origin)
    if not input then return false end
    local fresh=lance_snapshot(player,true)
    if not fresh or fresh.target~=1 or fresh.action~=live.action
        or not (fresh.action>=0 and fresh.action<=4 or fresh.evade_ready)
        or not lance_threat_current(threat,player) then
        if state.input_override==input then restore_roll_input() end
        return false
    end

    local still_allowed,now_pending=lance_request_allowed(player,1,CONFIG.sheathed_roll_start)
    if not still_allowed or now_pending then
        if state.input_override==input then restore_roll_input() end
        return false
    end
    lance_release_hold()

    local ok,result=pcall(RunFsmAction,1,CONFIG.sheathed_roll_start)

    if not ok or result==false or not lance_request_pending(player,1,CONFIG.sheathed_roll_start) then
        if state.input_override==input then restore_roll_input() end
        return false
    end
    threat.last_sheathed_event=threat.event_serial
    lance_runtime.sheathed={player=player,frame=state.frame,input=input,entered=false}
    return true
end

lance_on_contact = function(info, player)
    if not state.enabled or not state.weapon_enabled[CONFIG.lance_weapon_type]
        or type(info) ~= "number" or info <= 0
    then return end
    local snapshot = lance_snapshot(player,true)
    if not snapshot then lance_reset(); return end
    if lance_manual_handoff_tick(player,snapshot,state.frame,"contact") then return end
    local source = lance_read_pointer(info, 8)
    local data = lance_read_pointer(info, 0xB8)
    if not source or not data or lance_is_fatalis_continuous_tick(source) then return end
    local positive = false
    for _, offset in ipairs({0x20, 0x24, 0x44}) do
        local potential = lance_read_value(data + offset, "float")
        positive = positive or (finite_number(potential) and potential > 0)
    end
    if not positive then return end
    local owner = lance_source_owner(info, source, player)
    local owner_action = owner and lance_read_value(owner + 0x6278, "int")
    local origin = owner and lance_origin_direction(player, source)
    if type(owner_action) ~= "number" or not origin then return end
    local threat = lance_runtime.threat
    if lance_threat_current(threat, player) and threat.owner == owner
        and threat.owner_action == owner_action
    then

        local repeated = threat.contact_seen ~= false
            and (source ~= threat.source or data ~= threat.data
                or state.frame ~= threat.frame)
        threat.contact_seen = true
        threat.ordinary_damage = true
        if repeated then threat.event_serial = threat.event_serial + 1 end
        threat.power = not origin.front or repeated
        threat.source, threat.data, threat.info = source, data, info
        threat.frame, threat.origin = state.frame, origin
    else
        lance_reset(true)
        threat = {player = player, owner = owner, owner_action = owner_action,
            source = source, data = data, info = info, frame = state.frame, ordinary_damage = true, contact_seen = true,
            origin = origin, power = not origin.front, event_serial = 1}
        lance_runtime.threat = threat
    end
    if snapshot.target==1 then lance_sheathed_tick(player,snapshot) else lance_plan(player,snapshot) end
end

lance_on_damage = function(registers)
    local threat = lance_runtime.threat
    if not threat then return end
    local info = lance_read_pointer(registers.rsp, 0x2B8)
    local source = lance_read_pointer(info, 8)
    if info == threat.info and source == threat.source
        and lance_is_effluvium_tick(info, source, registers.xmm6)
    then

        lance_reset()
    end
end

lance_geometry = { history = {}, targets = {}, frame = -1, player = nil }

function lance_geometry.vector(base, offset)
    local p = {lance_read_value(base+offset,"float"), lance_read_value(base+offset+4,"float"),
        lance_read_value(base+offset+8,"float")}
    for i=1,3 do
        if not finite_number(p[i]) or math.abs(p[i])>10000000 then return nil end
    end
    return p
end

function lance_geometry.shape(element, container)
    local descriptor = lance_read_pointer(element,8)
    local body = lance_read_pointer(element,0x30)
    local world = lance_read_pointer(element,0x18)
    local element_enabled = lance_read_value(element+0x38,"byte")
    if not descriptor or not body or not world
        or type(element_enabled)~="number" or element_enabled==0
        or lance_read_value(body+0xB1,"byte")~=1
        or lance_read_pointer(body,0x78)~=container
        or not lance_read_pointer(body,0x80) or not lance_read_pointer(body,0x98)
    then return nil end
    local enabled = lance_read_value(container+0x1F0,"int")
    local bit = lance_read_value(descriptor+0xC,"byte")
    local blocked = lance_read_value(container+0x9E0,"int")
    local block_index = lance_read_value(body+0xB8,"int")
    if type(enabled)~="number" or type(bit)~="number"
        or (enabled & (1 << (bit & 31)))==0
        or type(blocked)~="number" or type(block_index)~="number"
        or (block_index~=0xFFFF and (blocked & (1 << (block_index & 31)))~=0)
    then return nil end
    local param = lance_read_pointer(body,0xA0)
    local role = param and lance_read_value(param+0x50,"int")
    local kind = lance_read_value(descriptor+8,"byte")
    local world_kind = lance_read_value(world+8,"int")
    if type(role)~="number" or not ((kind==0 and world_kind==5)
        or (kind==1 and world_kind==6)) then return nil end
    local a = lance_geometry.vector(world,0x20)
    local b = kind==0 and a or lance_geometry.vector(world,0x30)
    local radius = lance_read_value(world+(kind==0 and 0x2C or 0x40),"float")
    if not a or not b or not finite_number(radius) or radius<=0 or radius>100000 then
        ;return nil
    end
    return {a=a,b=b,r=radius,role=role,body=body,element=element,
        data=lance_read_pointer(body,0xA8),attack_id=lance_read_value(body+0x70,"int")}
end

function lance_geometry.damage_owner(actor,container)

    local owner=lance_read_pointer(container,0x1D8)
    if lance_actor_valid(owner) then return owner end
    local flags=lance_read_value(actor+0x60,"int")
    if type(flags)~="number" then return nil end
    if (flags & 0x400)~=0 then owner=lance_read_pointer(actor,0xB40)
    elseif (flags & 0x2000000)~=0 then owner=lance_read_pointer(actor,0x9E0)
    else owner=actor end
    return lance_actor_valid(owner) and owner or nil
end

function lance_geometry.collect(actor, role_mask, budget)
    local flags = lance_read_value(actor+0x60,"int")
    if type(flags)~="number" then

        return {}
    end

    local offset = (flags & 0x400)~=0 and 0xBA8 or 0x6A8
    local container = lance_read_pointer(actor,offset)
    if not container or lance_read_pointer(container,0x1A8)~=actor then

        return {}
    end
    local count = lance_read_value(container+0x158,"int")
    local groups = lance_read_pointer(container,0x168)

    if type(count)~="number" or count<0 or count>4096 or not groups then

        return {}
    end
    local out = {}
    for gi=0,math.min(count,256)-1 do
        local group = lance_read_pointer(groups,gi*8)
        local size = group and lance_read_value(group+0x58,"int")
        local elements = group and lance_read_pointer(group,0x68)
        local param = group and lance_read_pointer(group,0xA0)
        local group_role = param and lance_read_value(param+0x50,"int")

        if type(size)=="number" and size>=0 and size<=4096 and elements
            and type(group_role)=="number" and (group_role & role_mask)~=0
            and lance_read_value(group+0xB1,"byte")==1
            and lance_read_pointer(group,0x78)==container
            and (role_mask~=0x20003 or lance_geometry.damage_positive(
                {source=actor,data=lance_read_pointer(group,0xA8)})) then
            for ei=0,math.min(size,256)-1 do
                if budget.left<=0 then

                    return out
                end
                budget.left=budget.left-1

                local element = lance_read_pointer(elements,ei*8)
                local body = element and lance_read_pointer(element,0x30)
                local param = body and lance_read_pointer(body,0xA0)
                local role = param and lance_read_value(param+0x50,"int")
                if body==group and type(role)=="number" and (role & role_mask)~=0 then
                    local shape = lance_geometry.shape(element,container)

                    if shape then
                        shape.container=container
                        shape.source=actor
                        out[#out+1]=shape
                        if #out>=16 then

                            return out
                        end
                    end
                end
            end
        end
    end

    return out
end

function lance_geometry.damage_positive(attack)
    if not attack.data then return false end
    for _,offset in ipairs({0x20,0x24,0x44}) do
        local amount=lance_read_value(attack.data+offset,"float")
        if finite_number(amount) and amount>0 then return true end
    end
    return lance_is_roar_data(attack.source, attack.data)
end

function lance_geometry.damage_allowed(attack, target)
    if not lance_geometry.damage_positive(attack) then return false end

    local from=attack.category or lance_read_value(attack.container+0x1F4,"int")
    local to=lance_read_value(target.container+0x1F4,"int")
    local mask=lance_read_value(attack.data+0xC,"int")
    local flags=lance_read_value(target.container+0x198,"int")
    if type(from)~="number" or from<1 or from>7
        or type(to)~="number" or to<1 or to>7
        or type(mask)~="number" or type(flags)~="number" then return false end
    local function accepts(table_address,special)
        if mask==0 then
            local byte=lance_read_value(table_address+from*8+to,"byte")
            return type(byte)=="number" and byte~=0
        end
        return (special and (flags & 0x800)~=0 and to==7)
            or (mask & (1 << (to & 31)))~=0
    end
    return ((attack.role & 0x20001)~=0 and accepts(0x143249640,true))
        or ((attack.role & 2)~=0 and accepts(0x143249600,false))
end

function lance_geometry.distance(a,b)
    local d,e,r={},{},{}
    local aa,ee,bb,cc,ff=0,0,0,0,0
    for i=1,3 do
        d[i]=a.b[i]-a.a[i];e[i]=b.b[i]-b.a[i];r[i]=a.a[i]-b.a[i]
        aa=aa+d[i]*d[i];ee=ee+e[i]*e[i];bb=bb+d[i]*e[i]
        cc=cc+d[i]*r[i];ff=ff+e[i]*r[i]
    end
    local function clamp(x) return math.max(0,math.min(1,x)) end
    local s,t=0,0
    if aa<=1e-12 then
        if ee>1e-12 then t=clamp(ff/ee) end
    elseif ee<=1e-12 then s=clamp(-cc/aa)
    else
        local denominator=aa*ee-bb*bb
        if denominator>1e-12 then s=clamp((bb*ff-cc*ee)/denominator) end
        t=(bb*s+ff)/ee
        if t<0 then t=0;s=clamp(-cc/aa)
        elseif t>1 then t=1;s=clamp((bb-cc)/aa) end
    end
    local point,distance={},0
    for i=1,3 do
        point[i]=a.a[i]+s*d[i]
        local delta=point[i]-(b.a[i]+t*e[i])
        distance=distance+delta*delta
    end
    return math.sqrt(math.max(0,distance))-a.r-b.r,point
end

function lance_geometry.project(current,previous,t)
    local out={a={},b={},r=math.max(0,current.r+(current.r-previous.r)*t)}
    for i=1,3 do
        out.a[i]=current.a[i]+(current.a[i]-previous.a[i])*t
        out.b[i]=current.b[i]+(current.b[i]-previous.b[i])*t
    end
    return out
end

function lance_geometry.approaches(attack,target,old_attack,old_target)
    local gap,point=lance_geometry.distance(attack,target)
    if gap<=0 then return true,point,gap end
    if not old_attack then

        return gap<=math.max(attack.r,target.r),point,gap
    end
    old_target=old_target or target
    local relative,velocity,dot,speed,movement={},{},0,0,0
    for i=1,3 do
        relative[i]=(attack.a[i]+attack.b[i]-target.a[i]-target.b[i])*0.5
        velocity[i]=((attack.a[i]-old_attack.a[i])+(attack.b[i]-old_attack.b[i])
            -(target.a[i]-old_target.a[i])-(target.b[i]-old_target.b[i]))*0.5
        dot=dot+relative[i]*velocity[i];speed=speed+velocity[i]*velocity[i]
        for _,key in ipairs({"a","b"}) do
            local da=attack[key][i]-old_attack[key][i]
            local db=target[key][i]-old_target[key][i]
            movement=movement+(da-db)*(da-db)
        end
    end
    local growth=(attack.r-old_attack.r)+(target.r-old_target.r)
    if movement<=1e-12 and growth<=0 then return false,point,gap end
    local closest=speed>1e-12 and math.max(0,math.min(1,-dot/speed)) or 1
    for _,t in ipairs({0.5,1,closest}) do
        local pa=lance_geometry.project(attack,old_attack,t)
        local pb=lance_geometry.project(target,old_target,t)
        local predicted,origin=lance_geometry.distance(pa,pb)
        if predicted<=0 then return true,origin,gap end
    end
    return false,point,gap
end

function lance_geometry.origin(player,point)
    local x,z=lance_read_value(player+0x160,"float"),lance_read_value(player+0x168,"float")
    if not finite_number(x) or not finite_number(z) then return nil end
    local dx,dz=point[1]-x,point[3]-z
    if dx*dx+dz*dz<0.0025 then return nil end
    local qx,qy,qz,w=lance_read_value(player+0x170,"float"),lance_read_value(player+0x174,"float"),
        lance_read_value(player+0x178,"float"),lance_read_value(player+0x17C,"float")
    if not finite_number(w) or not finite_number(qx) or not finite_number(qy)
        or not finite_number(qz) then return nil end
    local norm=math.sqrt(w*w+qx*qx+qy*qy+qz*qz)
    if norm<0.0001 or not finite_number(norm) then return nil end
    w,qx,qy,qz=w/norm,qx/norm,qy/norm,qz/norm
    local forward=dx*(2*(qx*qz+w*qy))+dz*(1-2*(qx*qx+qy*qy))
    local right=dx*(1-2*(qy*qy+qz*qz))+dz*(2*(qx*qz-w*qy))
    return {x=point[1],z=point[3],dx=dx,dz=dz,forward=forward,right=right,front=forward>math.abs(right)}
end

function lance_geometry.sources(monsters)
    local sources, added = {}, {}
    local owners = 0
    for owner in pairs(monsters) do
        if owners >= 64 then break end
        if type(owner)=="number" and lance_actor_valid(owner) then
            sources[#sources+1]={actor=owner,owner=owner}
            added[owner]=true;owners=owners+1
        end
    end

    local manager=lance_read_global(0x1451238C8)
    local groups=manager and lance_read_value(manager+0x4A40,"int")
    if type(groups)~="number" or groups<1 or groups>64 then return sources end
    for group=0,groups-1 do
        local base=manager+group*0xF8
        local count=lance_read_value(base+0x9A,"u16")
        local unit=lance_read_pointer(base,0x80)
        local visited={}

        if type(count)=="number" then
            for _=1,math.min(count,16) do
                if not unit or visited[unit] then break end
                visited[unit]=true
                if lance_read_value(unit+0x10,"int")~=group then break end
                local older=lance_read_pointer(unit,0x30)
                local flags=lance_read_value(unit+0x60,"int")
                if not added[unit] and lance_actor_valid(unit) and type(flags)=="number"
                    and (flags & 0x400)~=0 then
                    local owner=lance_read_pointer(unit,0xB40)
                    if owner and monsters[owner]~=nil and lance_actor_valid(owner) then
                        sources[#sources+1]={actor=unit,owner=owner}
                        added[unit]=true
                    end
                end
                unit=older
            end
        end
    end
    return sources
end

local function lance_early_roar_template(source)
    if not lance_actor_valid(source) or lance_read_value(source+0x60,"int")~=1024 then
        return nil
    end
    local lifecycle=lance_read_value(source+0x1B90,"int")

    if type(lifecycle)~="number" or (lifecycle & 0x20001)~=0 then return nil end
    local elapsed=lance_read_value(source+0xE4C,"float")
    local delay=lance_read_value(source+0xE54,"float")
    local delta=lance_read_value(source+0x68,"float")
    if not finite_number(elapsed) or elapsed<0 or not finite_number(delay)
        or not finite_number(delta) or delta<0 then return nil end
    if delay>0 and delay>elapsed+delta then return nil end

    if lance_memory.raw(source+0x138)~=0 or lance_memory.raw(source+0x280)~=0 then
        return nil
    end
    for _,offset in ipairs({0x180,0x184,0x188,0xE58}) do
        if lance_read_value(source+offset,"float")~=1.0 then return nil end
    end
    local container=lance_read_pointer(source,0xBA8)
    if not container or lance_read_pointer(container,0x1A8)~=source then return nil end
    local live_groups=lance_read_value(container+0x158,"int")

    if live_groups~=0 then return nil end
    local resource=lance_read_pointer(source,0x1238)
    local resource_vtable=resource and lance_read_pointer(resource,0)
    if not resource or resource_vtable~=0x1433E9CE8 then return nil end
    local node_resource=lance_read_pointer(resource,0xA8)
    local node_vtable=node_resource and lance_read_pointer(node_resource,0)
    if not node_vtable or lance_read_pointer(node_vtable,0x88)~=0x140F675B0
        or lance_read_pointer(node_vtable,0x90)~=0x14047F890 then return nil end
    local index=lance_read_value(source+0xE2C,"int")
    local count=lance_read_value(node_resource+0xB0,"int")
    local nodes=lance_read_pointer(node_resource,0xA8)
    if type(index)~="number" or type(count)~="number" or index<0 or index>=count
        or count>4096 or not nodes then return nil end
    local node=nodes+index*0x48
    local geometry_index=lance_read_value(node+0x10,"int")
    local damage_index=lance_read_value(node+0x20,"int")
    local function entry(array_resource,entry_index)
        if not array_resource or type(entry_index)~="number" or entry_index<0 then return nil end
        local n=lance_read_value(array_resource+0xB8,"int")
        local entries=lance_read_pointer(array_resource,0xC8)
        if type(n)~="number" or n<0 or n>8192 or entry_index>=n or not entries then return nil end
        return lance_read_pointer(entries,entry_index*8)
    end

    local geometry_param=entry(lance_read_pointer(resource,0xB0),geometry_index)
    local data=entry(lance_read_pointer(resource,0xB8),damage_index)
    if not data or not lance_is_roar_data(source,data) then return nil end
    local role=geometry_param and lance_read_value(geometry_param+0x50,"int")
    if type(role)~="number" or (role & 0x20003)==0 then return nil end
    local block_index=lance_read_value(geometry_param+0x28,"int")
    local blocked=lance_read_value(container+0x9E0,"int")
    if type(block_index)~="number" or type(blocked)~="number"
        or (block_index~=0xFFFF and (blocked & (1 << (block_index & 31)))~=0) then
        return nil
    end
    local geometry=geometry_param and lance_read_pointer(geometry_param,8)
    local shapes_count=geometry and lance_read_value(geometry+0xB0,"int")
    local descriptors=geometry and lance_read_pointer(geometry,0xC0)
    if type(shapes_count)~="number" or shapes_count<1 or shapes_count>4096 or not descriptors then
        return nil
    end
    local category=lance_read_value(source+0xC18,"int")
    local center=lance_geometry.vector(source,0x160)
    if not center or type(category)~="number" or category<1 or category>7 then return nil end
    local spheres={}
    for i=0,math.min(shapes_count,16)-1 do
        local descriptor=lance_read_pointer(descriptors,i*8)
        if descriptor then
            local kind=lance_read_value(descriptor+8,"byte")
            local flags=lance_read_value(descriptor+9,"byte")
            local radius=lance_read_value(descriptor+0x18,"float")
            local joint_a=lance_read_value(descriptor+0x10,"u16")
            local joint_b=lance_read_value(descriptor+0x12,"u16")
            local enabled=lance_read_value(descriptor+0x60,"byte")
            local a=lance_geometry.vector(descriptor,0x30)
            local b=kind==1 and lance_geometry.vector(descriptor,0x40) or a
            local root_points=a and b and a[1]==0 and a[2]==0 and a[3]==0
                and b[1]==0 and b[2]==0 and b[3]==0
            if (kind==0 or kind==1) and type(enabled)=="number" and enabled~=0
                and type(flags)=="number" and (flags & 6)==0
                and joint_a==0xFFFF and joint_b==0xFFFF and root_points
                and finite_number(radius) and radius>0 and radius<=100000 then
                local endpoint=kind==1 and {center[1],center[2]+0.10000000149011612,center[3]} or center
                spheres[#spheres+1]={source=source,data=data,container=container,
                    category=category,role=role,a=center,b=endpoint,r=radius,
                    descriptor=descriptor,template=true,template_kind=kind}
            end
        end
    end
    return #spheres>0 and spheres or nil
end

function lance_geometry.drawn_forecast(attack,target,old_attack,old_target,horizon)
    local gap,point=lance_geometry.distance(attack,target)
    if gap<=0 then
        local previous_gap=old_attack and lance_geometry.distance(old_attack,old_target or target)
        return true,point,gap,0,not old_attack or previous_gap>0
    end
    if not old_attack then return false,point,gap,nil,false end
    old_target=old_target or target
    local dot,speed,movement=0,0,0
    for i=1,3 do
        local relative=(attack.a[i]+attack.b[i]-target.a[i]-target.b[i])*0.5
        local velocity=((attack.a[i]-old_attack.a[i])+(attack.b[i]-old_attack.b[i])
            -(target.a[i]-old_target.a[i])-(target.b[i]-old_target.b[i]))*0.5
        dot=dot+relative*velocity;speed=speed+velocity*velocity
        for _,key in ipairs({"a","b"}) do
            local da=attack[key][i]-old_attack[key][i]
            local db=target[key][i]-old_target[key][i]
            movement=movement+(da-db)*(da-db)
        end
    end
    local growth=(attack.r-old_attack.r)+(target.r-old_target.r)
    if movement<=1e-12 and growth<=0 then return false,point,gap,nil,false end
    local closest=speed>1e-12 and math.max(0,math.min(horizon,-dot/speed)) or horizon
    local earliest=nil
    for _,t in ipairs({0.5,1,closest,horizon*0.5,horizon}) do
        if t<=horizon then
            local predicted=lance_geometry.distance(lance_geometry.project(attack,old_attack,t),
                lance_geometry.project(target,old_target,t))
            if predicted<=0 and (not earliest or t<earliest) then earliest=t end
        end
    end
    return earliest~=nil,point,gap,earliest,earliest~=nil and earliest<=1
end

function lance_geometry.drawn_origin(player,attack,target,old_attack,old_target,current_point,gap)
    local point=current_point
    if gap<=0 and old_attack then
        local old_gap,old_point=lance_geometry.distance(old_attack,old_target or target)
        if old_gap>0 then
            local center={0,0,0}
            local previous_target=old_target or target
            local player_point=lance_geometry.vector(player,0x160)
            if player_point then
                for i=1,3 do
                    center[i]=player_point[i]+old_point[i]-(previous_target.a[i]+previous_target.b[i])*0.5
                end
                point=center
            end
        end
    end
    local origin=lance_geometry.origin(player,point)
    if origin then return origin end

    if old_attack then
        local previous_target=old_target or target
        local player_point=lance_geometry.vector(player,0x160)
        if player_point then
            local incoming={}
            for i=1,3 do
                local velocity=((attack.a[i]-old_attack.a[i])+(attack.b[i]-old_attack.b[i])
                    -(target.a[i]-previous_target.a[i])-(target.b[i]-previous_target.b[i]))*0.5
                incoming[i]=player_point[i]-velocity
            end
            return lance_geometry.origin(player,incoming)
        end
    end
    return nil
end

function lance_geometry.drawn_entry_current(player,threat)
    local current=lance_geometry.current
    if current and lance_geometry.current_frame==state.frame and current.player==player
        and current.entry_credible and threat and current.source==threat.source
        and current.data==threat.data and current.owner==threat.owner
        and current.owner_action==threat.owner_action then return true end
    return threat and threat.contact_seen==true and threat.player==player
        and state.frame>=threat.frame and state.frame-threat.frame<=1
end

function lance_geometry.scan(player,cache,clock,registry)
    cache=cache or lance_geometry
    clock=clock or state.frame

    local targets=lance_geometry.collect(player,0x4008C,{left=128})

    local target_id=lance_read_value(player+0x6274,"int")
    local drawn=target_id==3
    local drawn_power_loop=drawn and lance_read_value(player+0x6278,"int")==139
    local sheathed_roar_priority=target_id==1 or target_id==3
    local same_frame=cache.player==player and cache.frame==clock
    local consecutive=cache.player==player and cache.frame==clock-1
    local old=same_frame and cache.frame_history or (consecutive and cache.history or {})
    local old_targets=same_frame and cache.frame_targets or (consecutive and cache.targets or {})
    old=old or {};old_targets=old_targets or {}

    if not same_frame then
        cache.frame_history=old;cache.frame_targets=old_targets
    end
    local next_history,next_targets={},{}
    for _,target in ipairs(targets) do next_targets[target.element]=target end
    local monsters=registry
    if type(monsters)~="table" then
        local ok,value=pcall(GetAllMonster)
        monsters=ok and type(value)=="table" and value or {}
    end
    local candidate=nil
    local sources=lance_geometry.sources(monsters)

    for _,entry in ipairs(sources) do
        local source,owner=entry.actor,entry.owner
        if source~=player and owner~=player and lance_actor_valid(source) then
            local action=lance_read_value(owner+0x6278,"int")
            if type(action)=="number" and not lance_is_fatalis_continuous_tick(source) then

                local attacks=lance_geometry.collect(source,0x20003,{left=256})
                if #attacks==0 then
                    local templates=lance_early_roar_template(source)
                    if templates then attacks=templates end
                end

                for _,attack in ipairs(attacks) do
                    local damage_owner=lance_geometry.damage_owner(source,attack.container)
                    local previous=old[attack.element]
                    if not previous or previous.owner~=owner or previous.action~=action
                        or previous.shape.attack_id~=attack.attack_id
                        or previous.shape.data~=attack.data then previous=nil end
                    if attack.element and lance_geometry.damage_positive(attack) then
                        next_history[attack.element]={owner=owner,action=action,shape=attack}
                    end
                    for _,target in ipairs(targets) do
                        if (damage_owner==owner and damage_owner~=player
                            and monsters[damage_owner]~=nil)
                            and lance_geometry.damage_allowed(attack,target) then
                            local danger,point,gap,tti,entry_credible
                            if attack.template then
                                gap,point=lance_geometry.distance(attack,target)
                                danger=gap<=0;tti=0;entry_credible=danger
                            elseif drawn then
                                danger,point,gap,tti,entry_credible=lance_geometry.drawn_forecast(attack,target,
                                    previous and previous.shape,old_targets[target.element],drawn_power_loop and 6 or 1)
                            else
                                danger,point,gap=lance_geometry.approaches(attack,target,
                                    previous and previous.shape,old_targets[target.element])
                                entry_credible=danger
                            end
                            local origin
                            if danger then
                                if drawn then origin=lance_geometry.drawn_origin(player,attack,target,
                                    previous and previous.shape,old_targets[target.element],point,gap)
                                else origin=lance_geometry.origin(player,point) end
                            end

                            local roar_attack=lance_is_roar_data(source,attack.data)
                            local preferred=sheathed_roar_priority and roar_attack
                            local previous_preferred=candidate and sheathed_roar_priority and candidate.roar or false
                            local choose=not candidate or (preferred and not previous_preferred)
                                or (preferred==previous_preferred and gap<candidate.gap)
                            if drawn and candidate and not roar_attack and not candidate.roar then
                                choose=(entry_credible and not candidate.entry_credible)
                                    or (entry_credible==candidate.entry_credible
                                        and ((tti or 1000)<(candidate.tti or 1000)
                                            or ((tti or 1000)==(candidate.tti or 1000) and gap<candidate.gap)))
                            end
                            if origin and choose then
                                candidate={player=player,owner=owner,owner_action=action,
                                    source=source,data=attack.data,body=attack.body,
                                    element=attack.element,origin=origin,power=not origin.front,
                                    roar=roar_attack,ordinary_damage=not roar_attack,
                                    geometry=not attack.template,early_template=attack.template==true,
                                    entry_credible=entry_credible==true,hold_credible=danger==true,tti=tti,
                                    gap=gap,event_serial=1,frame=state.frame,
                                    contact_seen=false}
                            end
                        end
                    end
                end
            end
        end
    end
    cache.history=next_history;cache.targets=next_targets
    cache.frame=clock;cache.player=player
    cache.current=candidate;cache.current_frame=clock

    return candidate
end

function lance_geometry.observe(player,preserve_drawn)
    local candidate=lance_geometry.scan(player)
    if not candidate then return end
    if candidate.roar then
        lance_roar_remember(player,candidate.source,candidate.data,candidate.owner)
        if lance_runtime.roar then
            lance_runtime.roar.origin=candidate.origin
            lance_runtime.roar.power=candidate.power
        end
        return
    end
    if lance_read_value(player+0x6274,"int")==3 and not candidate.entry_credible
        and preserve_drawn~=true then return end
    local current=lance_runtime.threat
    if lance_threat_current(current,player) and current.owner==candidate.owner
        and current.owner_action==candidate.owner_action then
        current.origin=candidate.origin
        current.power=candidate.power
        current.body,current.element=candidate.body,candidate.element
        current.last_geometry_frame=state.frame
    else
        lance_reset(preserve_drawn==true)
        lance_runtime.threat=candidate
    end
end

local function tick_lance(snapshot)
    local player = lance_live_player()
    local live = player and lance_snapshot(player,true)
    if not live then
        if player and lance_runtime.roar then lance_roar_tick(player) else lance_reset() end
        return
    end
    if lance_manual_handoff_tick(player,live,state.frame,"planner") then return end
    if lance_drawn_evade_tick(player,live) then return end
    local geometry_refreshed=false
    if live.target==3 and lance_runtime.drawn then
        lance_geometry.observe(player,true)
        geometry_refreshed=true
    end
    if lance_drawn_tick(player,live) then return end

    if lance_roar_tick(player) then return end
    if lance_runtime.sheathed and lance_sheathed_tick(player,live) then return end

    if not geometry_refreshed then lance_geometry.observe(player) end
    if lance_roar_tick(player) then return end
    if live.target==1 then lance_sheathed_tick(player,live);return end
    if live.target~=3 then lance_release_hold();lance_runtime.threat=nil;return end
    if not lance_runtime.threat then lance_release_hold(); return end
    lance_plan(player, live)
end

bow_defense={epoch=0,quiet_frames=6,max_frames=240,lease_ticks=45,geometry={}}

function bow_defense.native_ready()
    local early=lance_runtime.early_hook
    return early and early.ready==true and type(early.native_status)=="number"
        and lance_read_value(early.native_status+0x48,"int")==14
        and lance_read_value(early.native_status+0x858,"int")==0x354B4C42
end

function bow_defense.upper_firing(target,action)
    return target==3 and (action==7 or action==8 or action==12 or action==13)
end

function bow_defense.suppresses_contact(player)
    local active=bow_defense.active
    local roll=state.roll_protection
    if not active and not hit_invulnerable then return false end
    if state.armed_reaction=="bow_charge_step" then return false end
    if not active and state.armed_weapon_type~=CONFIG.bow_weapon_type
        and (not roll or roll.weapon_type~=CONFIG.bow_weapon_type) then
        return hit_invulnerable
    end

    local entity=lance_read_pointer(player,0x76B0,true)
    if not entity or lance_read_value(entity+0x9F8,"int",true)~=CONFIG.bow_weapon_type then return false end
    local target=lance_read_value(player+0x6274,"int",true)
    local action=lance_read_value(player+0x6278,"int",true)
    local upper_target=lance_read_value(player+0x6924,"int",true)
    local upper_action=lance_read_value(player+0x6928,"int",true)
    if active then
        if active.player~=player or active.finished_epoch or not state.enabled
            or state.weapon_enabled[CONFIG.bow_weapon_type]~=true or not bow_defense.native_ready() then
            return false
        end
        local upper_safe=(upper_target==1 and upper_action==0) or (upper_target==3 and upper_action==11)
        return target==3 and action==active.action and upper_safe
            and lance_read_pointer(lance_runtime.early_hook.native_status,0x830,true)==player
    end

    if type(target)~="number" or type(action)~="number"
        or type(upper_target)~="number" or type(upper_action)~="number" then return false end
    return not (target==3 and action>=74 and action<=79)
        and not bow_defense.upper_firing(upper_target,upper_action)
end

function bow_defense.sources(target,action,secondary_target,secondary_action)
    if target~=3 or not BOW_DRAWN_FROM[action] or not bow_defense.native_ready() then return false,false end
    local normal=(action>=0 and action<=4) or (action>=65 and action<=76)
        or action==79 or action==80
    local upper_fire=bow_defense.upper_firing(secondary_target,secondary_action)
    local upper_idle=secondary_target==1 and secondary_action==0
    local shooting=action==74 or action==75 or action==76 or action==79 or upper_fire
    if normal and (upper_idle or upper_fire) then return true,shooting end
    local other_source=(action>=44 and action<=51) or action==78 or action==84
    return upper_idle and other_source,false
end

function bow_defense.native(operation,value)
    if not bow_defense.native_ready() then return false,false end
    local ok,result=pcall(lance_memory.native,operation,value)
    return ok and result==true,ok
end

function bow_defense.release(reason)
    if bow_defense.active then bow_defense.release_at_input=true end
    bow_defense.pre_contact=nil
    bow_defense.active=nil;bow_defense.pending=nil
    if reason=="context_changed" or reason=="weapon_changed" or reason=="scene_changed"
        or reason=="invalid_primary_phase" or reason=="disabled" then
        bow_defense.geometry={};bow_defense.scan_epoch=nil
    end
end

function bow_defense.valid(snapshot,entry)
    return state.enabled and snapshot and is_eligible_player(snapshot)
        and snapshot.weapon_type==CONFIG.bow_weapon_type and snapshot.action_target==3
        and snapshot.bow and (entry and snapshot.bow.native_source==true and snapshot.bow.hard_ready==true
            or not entry and snapshot.bow.recovery_valid==true)
end

function bow_defense.scan(player)
    if bow_defense.scan_epoch==bow_defense.epoch and bow_defense.scan_player==player then
        return bow_defense.candidate,bow_defense.scan_known
    end
    bow_defense.scan_epoch=bow_defense.epoch;bow_defense.scan_player=player
    local ok,monsters=pcall(GetAllMonster)
    if not ok or type(monsters)~="table" then
        bow_defense.candidate=nil;bow_defense.scan_known=false;return nil,false
    end
    local cache=bow_defense.geometry
    local candidate=lance_geometry.scan(player,cache,bow_defense.epoch,monsters)
    bow_defense.candidate=candidate
    bow_defense.scan_known=cache.current_frame==bow_defense.epoch and next(cache.targets or {})~=nil
    return candidate,bow_defense.scan_known
end

function bow_defense.away(candidate)
    local origin=candidate and candidate.origin
    if not origin or not finite_number(origin.forward) or not finite_number(origin.right) then return nil end
    if math.abs(origin.right)>math.abs(origin.forward) then
        return origin.right>0 and CONFIG.bow_charge_step_left or CONFIG.bow_charge_step_right
    end
    return origin.forward>=0 and CONFIG.bow_charge_step_back or CONFIG.bow_charge_step_front
end

function bow_defense.verify_pre_contact(player,info,source)
    if state.armed_reaction~="bow_charge_step" then return end
    bow_defense.pre_contact=nil
    if info and source and defense_detection.hostile(info,source,player) then
        bow_defense.pre_contact={player=player,info=info,source=source,frame=state.frame,epoch=bow_defense.epoch}
    end
end

function bow_defense.record_contact(player,reason)
    if state.armed_reaction~="bow_charge_step" or bow_defense.active then return end
    local action=roll_action_for_reaction("bow_charge_step",3)
    bow_defense.pending={player=player,frame=state.frame,epoch=bow_defense.epoch,action=action,reason=reason}
end

function bow_defense.record_damage(player,info,source)
    local pre=bow_defense.pre_contact
    if pre and pre.player==player and pre.info==info and pre.source==source
        and state.frame-pre.frame<=1 and bow_defense.epoch-pre.epoch<=1 then
        bow_defense.pre_contact=nil
        bow_defense.record_contact(player,"verified_hit")
    end
end

function bow_defense.defer(action,reason)
    if not bow_defense.native_ready() or action<85 or action>88 then return false end
    if bow_defense.active then return true end
    local live=read_player_state()
    if not bow_defense.valid(live,true) or not live.bow.charge_ready then return false end
    bow_defense.pending={player=state.player,frame=state.frame,epoch=bow_defense.epoch,
        action=action,reason=reason or "verified_hit"}
    arm("bow_charge_step",3,live.action_id,CONFIG.bow_weapon_type)
    return true
end

function bow_defense.start(action,reason)
    if action<85 or action>88 or bow_defense.active then return false end
    local live=read_player_state()
    if not bow_defense.valid(live,true) or not live.bow.charge_ready then return false end
    local player=state.player

    local accepted=bow_defense.native(-4,action)

    if not accepted then
        return false
    end
    bow_defense.active={player=player,frame=state.frame,epoch=bow_defense.epoch,action=action,
        reason=reason,last_danger=bow_defense.epoch,entered=false}
    bow_defense.pending=nil
    clear_armed(false)
    return true
end

function bow_defense.tick(snapshot)
    local active=bow_defense.active
    if not active then return false end
    if not state.enabled or state.weapon_enabled[CONFIG.bow_weapon_type]~=true
        or not bow_defense.valid(snapshot) or state.player~=active.player then
        bow_defense.release("context_changed");return false
    end
    if bow_defense.epoch-active.epoch>bow_defense.max_frames then
        bow_defense.release("bounded_recovery_timeout");return false
    end

    if bow_defense.running and not bow_defense.native(-5,bow_defense.lease_ticks) then
        bow_defense.release("native_lease_lost");return false
    end
    local action=snapshot.action_id
    local in_step=(action>=85 and action<=88) or action==92 or action==93
    if action==active.action then active.entered=true end
    if active.entered then
        if in_step then active.finished_epoch=nil
        else active.finished_epoch=active.finished_epoch or bow_defense.epoch end
    elseif bow_defense.epoch-active.epoch>8 then
        bow_defense.release("step_destination_not_observed");return false
    end
    local candidate,known=bow_defense.scan(active.player)
    if not known or (candidate and candidate.hold_credible) then
        active.last_danger=bow_defense.epoch
    end
    if get_hit_count()>0 then active.last_danger=bow_defense.epoch end
    reset_hits()
    local quiet_from=active.finished_epoch and math.max(active.finished_epoch,active.last_danger)
    if quiet_from and known and bow_defense.epoch-quiet_from>=bow_defense.quiet_frames then
        bow_defense.release("native_step_finished_and_danger_quiet")
        return false
    end
    return true
end

function on_bow_input()
    if bow_defense.active and (not state.enabled or state.weapon_enabled[CONFIG.bow_weapon_type]~=true) then
        bow_defense.release("disabled_before_commands")
    end
    if bow_defense.release_at_input then
        if bow_defense.native(-5,0) then bow_defense.release_at_input=nil end
        return
    end
    if bow_defense.active then bow_defense.native(-5,bow_defense.lease_ticks) end
end

function on_bow_fsm()
    if bow_defense.running or not bow_defense.native_ready() then return end
    bow_defense.running=true
    local saved_frame=state.frame
    local ok=pcall(function()
        bow_defense.epoch=bow_defense.epoch+1
        state.frame=saved_frame+1
        local live=read_player_state()
        if not bow_defense.valid(live) then bow_defense.release("invalid_primary_phase");return end
        if bow_defense.tick(live) then return end
        if bow_defense.release_at_input then return end
        local pending=bow_defense.pending
        if pending then
            if pending.player~=state.player or state.frame-pending.frame>4
                or bow_defense.epoch-pending.epoch>4 then
                bow_defense.release("stale_deferred_request")
            else
                bow_defense.pending=nil
                reset_hits()
                bow_defense.start(pending.action,pending.reason)
                return
            end
        end
        if not live.bow.charge_ready then return end
        local candidate=bow_defense.scan(state.player)
        if candidate and candidate.frame==state.frame and candidate.entry_credible
            and lance_threat_current(candidate,state.player) then
            local action=bow_defense.away(candidate)
            if action then bow_defense.start(action,candidate.roar and "early_roar" or "early_geometry") end
        end
    end)
    state.frame=saved_frame;bow_defense.running=false
    if not ok then
        bow_defense.release("callback_error")
    end
end

lance_runtime.early_hook={ready=false,running=false,failed=false,native_status=false}

function on_lance_fsm()
    local early=lance_runtime.early_hook
    if not early or not early.ready or early.failed or early.running then return end
    local saved_frame,saved_phase=state.frame,lance_runtime.early_phase
    early.running=true
    local ok=pcall(function()
        if not state.enabled or not state.weapon_enabled[CONFIG.lance_weapon_type] then
            return
        end
        local root=lance_read_pointer(0x1450139A0,0)
        local player=root and lance_read_pointer(root,0x50)
        if not player or not lance_is_local_victim(player) then
            return
        end
        if type(saved_frame)~="number" or saved_frame<0 then
            return
        end
        local target=lance_read_value(player+0x6274,"int")
        state.frame=saved_frame+1
        lance_runtime.early_phase=target==1 and "sheathed_before_commands"
            or "drawn_after_commands_before_fsm"
        tick_lance()

    end)
    state.frame=saved_frame
    lance_runtime.early_phase=saved_phase
    early.running=false
    if not ok then
        early.ready=false;early.failed=true
    end
end

local function lance_install_early_phase()
    local early=lance_runtime.early_hook
    if early.running or early.failed then return false end
    local ok,result=pcall(function()
        if not lance_memory.bootstrap() then
            return false
        end

        local installed,ready=pcall(lance_memory.native,-2)
        if not installed or ready~=true then
            early.ready=false
            return false
        end
        local readable,address=pcall(lance_memory.native,-3)
        early.native_status=readable and type(address)=="number" and address>0x10000 and address or false
        early.ready=true
        return true
    end)
    if not ok then
        early.ready=false;early.failed=true
        return false
    end
    return result==true
end

local LS_VOLUNTARY_3 = make_set({
    0, 1, 2, 3, 4,
    18, 19, 20, 21, 22,
    98, 99, 100, 101, 102, 103,
})

local function is_ls_voluntary_exit(snapshot)
    if not snapshot then
        return true
    end
    local t, a = snapshot.action_target, snapshot.action_id
    if t == 3 and (LS_VOLUNTARY_3[a] or (type(a) == "number" and a <= 10)) then
        return true
    end
    if t == 1 and type(a) == "number" and ((a >= 0 and a <= 15) or (a >= 53 and a <= 56)) then
        return true
    end
    return false
end

local function update_ls_diag(snapshot)
    if pending_immediate_proc_log ~= nil then
        local p = pending_immediate_proc_log
        pending_immediate_proc_log = nil
        iss_log("PROC", string.format(
            "frame=%d result=EXECUTED_IMM act=3:99 lvl=%s hp=%s %s",
            tonumber(p.frame) or state.frame,
            tostring(p.lvl),
            format_hp(p.hp),
            format_hit_meta(p.meta)))
    end

    if not snapshot or snapshot.weapon_type ~= CONFIG.longsword_weapon_type
        or state.weapon_enabled[CONFIG.longsword_weapon_type] ~= true
    then
        active_iai_track = nil
        prev_ls_was_auto_iai = false
        prev_ls_action_target = nil
        prev_ls_action_id = nil
        return
    end

    local in_102 = snapshot.action_target == 3 and snapshot.action_id == CONFIG.iai_release_action
    if active_iai_track ~= nil then
        local cur_lvl, cur_hp = read_ls_vitals(state.player)
        local f_ok, f_hit = read_ls_iai_flags(state.player)
        if f_ok == 1 then
            active_iai_track.iai_ok = 1
        end
        if f_hit == 1 then
            active_iai_track.iai_hit = 1
        end
        if type(cur_lvl) == "number" then
            if type(active_iai_track.min_lvl) ~= "number" or cur_lvl < active_iai_track.min_lvl then
                active_iai_track.min_lvl = cur_lvl
            end
            if type(active_iai_track.max_lvl) ~= "number" or cur_lvl > active_iai_track.max_lvl then
                active_iai_track.max_lvl = cur_lvl
            end
        end
        if type(cur_hp) == "number" and cur_hp == cur_hp and math.abs(cur_hp) < math.huge then
            if type(active_iai_track.min_hp) ~= "number" or cur_hp < active_iai_track.min_hp then
                active_iai_track.min_hp = cur_hp
            end
        end

        if in_102 then
            if not active_iai_track.entered_102 then
                active_iai_track.entered_102 = true
                active_iai_track.enter_delay = state.frame - active_iai_track.proc_frame
            end
            active_iai_track.dur_102 = active_iai_track.dur_102 + 1
        elseif active_iai_track.entered_102 or (state.frame - active_iai_track.proc_frame) >= 45 then
            local tr = active_iai_track
            local hit_to_102 = tr.entered_102
                and (tr.proc_frame + tr.enter_delay - (tr.hit_frame or tr.proc_frame))
                or -1
            iss_log("OUTCOME", string.format(
                "proc_frame=%d imm=%s hit_to_102=%d hook=%s react=%s entered102=%s enter_delay=%d dur102=%d prehits_in_102=%d(first=%s) dmghooks_in_102=%d(first=%s) iai_ok=%d iai_hit=%d end_act=%s:%s lvl=%s->%s(min=%s,max=%s) hp=%s->%s(min=%s)",
                tr.proc_frame,
                tostring(tr.immediate == true),
                hit_to_102,
                tostring(tr.hook),
                tostring(tr.react),
                tostring(tr.entered_102),
                tr.enter_delay,
                tr.dur_102,
                tr.prehits,
                tostring(tr.first_prehit_offset),
                tr.dmghooks,
                tostring(tr.first_dmg_offset),
                tr.iai_ok or 0,
                tr.iai_hit or 0,
                tostring(snapshot.action_target),
                tostring(snapshot.action_id),
                tostring(tr.start_lvl),
                tostring(cur_lvl),
                tostring(tr.min_lvl),
                tostring(tr.max_lvl),
                format_hp(tr.start_hp),
                format_hp(cur_hp),
                format_hp(tr.min_hp)))
            active_iai_track = nil
        end
    end

    local in_99 = snapshot.action_target == 3 and snapshot.action_id == CONFIG.iai_stance_action
    if prev_ls_was_auto_iai and not in_99 and active_iai_track == nil then
        if not is_ls_voluntary_exit(snapshot) then
            local seen_str = "last_seen=none"
            if last_seen_contact and (state.frame - (last_seen_contact.frame or -100000)) <= 10 then
                seen_str = "last_seen={" .. format_hit_meta(last_seen_contact) .. "}"
            end
            local miss_lvl, miss_hp = read_ls_vitals(state.player)
            iss_log("MISSED", string.format(
                "frame=%d prev=%s:%s -> cur=%s:%s airborne=%s lvl=%s hp=%s %s",
                state.frame,
                tostring(prev_ls_action_target),
                tostring(prev_ls_action_id),
                tostring(snapshot.action_target),
                tostring(snapshot.action_id),
                tostring(snapshot.airborne),
                tostring(miss_lvl),
                format_hp(miss_hp),
                seen_str))
        end
    end

    prev_ls_was_auto_iai = in_99
    prev_ls_action_target = snapshot.action_target
    prev_ls_action_id = snapshot.action_id
end

local function tick()
    state.frame = state.frame + 1
    process_toggle_hotkeys()
    if not state.enabled then

        lance_reset()

        bow_defense.release("disabled")
        restore_roll_input()
        clear_armed(true)
        active_iai_track = nil
        pending_immediate_proc_log = nil
        prev_ls_was_auto_iai = false
        prev_ls_action_target = nil
        prev_ls_action_id = nil
        return
    end

    local snapshot = read_player_state()
    if not snapshot or snapshot.weapon_type~=CONFIG.bow_weapon_type then bow_defense.release("weapon_changed") end
    maintain_roll_input()
    update_ls_diag(snapshot)

    if snapshot and lance_is_local_victim(state.player) then
        if not ((lance_runtime.roar and lance_runtime.roar.input) or (lance_runtime.sheathed and lance_runtime.sheathed.input)) then restore_roll_input() end
        clear_armed(true)
        lance_clear_artificial_immunity()
        if state.weapon_enabled[CONFIG.lance_weapon_type] then
            tick_lance(snapshot)
        else
            lance_reset()
        end
        return
    end

    lance_reset()

    if not is_eligible_player(snapshot) then
        clear_armed(true)
        return
    end

    if snapshot.weapon_type==CONFIG.bow_weapon_type and bow_defense.tick(snapshot) then return end
    if maintain_roll_protection(snapshot) then
        return
    end

    local reaction = classify_action(snapshot)

    if state.armed_reaction == "iai_slash_locked"
        and active_iai_track ~= nil
        and not active_iai_track.entered_102
        and (state.frame - active_iai_track.proc_frame) <= 3
        and snapshot.weapon_type == CONFIG.longsword_weapon_type
    then
        local qt = direct_read(state.player + 0x6284, "int")
        local qa = direct_read(state.player + 0x6288, "int")
        if qt == 3 and qa == CONFIG.iai_release_action and reaction ~= "iai_slash_locked" then
            if get_hit_count() > 0 then
                reset_hits()
            end
            return
        end
    end

    if reaction == "iai_slash_locked" then

        if get_hit_count() > 0 then
            reset_hits()
        end
        arm("iai_slash_locked", snapshot.action_target, snapshot.action_id,
            snapshot.weapon_type)
        return
    end

    if not state.armed_reaction then
        if not reaction then

            clear_armed(false)
            return
        end
        reset_hits()
        arm(reaction, snapshot.action_target, snapshot.action_id,
            snapshot.weapon_type)
        return
    end

    local hit_count = get_hit_count()
    if hit_count <= 0 then
        if state.armed_reaction == "foresight"
            and reaction ~= "foresight"
        then

            reset_foresight_debounce()
        end
        if not reaction then
            clear_armed(false)
        else

            arm(reaction, snapshot.action_target, snapshot.action_id,
                snapshot.weapon_type)
        end
        return
    end

    local latched_reaction = state.armed_reaction
    local latched_action_target = state.armed_action_target
    local latched_weapon_type = state.armed_weapon_type
    local target_is_stable = snapshot.action_target == latched_action_target
    local weapon_is_stable = snapshot.weapon_type == latched_weapon_type
    local reaction_to_run = latched_reaction

    local longsword_iai_transition = latched_reaction == "foresight"
        and latched_weapon_type == CONFIG.longsword_weapon_type
        and weapon_is_stable and target_is_stable and reaction == "auto_iai"
    local longsword_iai_wait = latched_reaction == "foresight"
        and snapshot.weapon_type == CONFIG.longsword_weapon_type
        and snapshot.action_target == 3
        and snapshot.action_id == (CONFIG.iai_start_action or 98)
        and reaction ~= "auto_iai"
    local dual_blades_mode_transition = latched_weapon_type == CONFIG.dual_blades_weapon_type
        and (latched_reaction == "dual_blades_normal_roll" or latched_reaction == "dual_blades_demon_roll")
        and (reaction == "dual_blades_normal_roll" or reaction == "dual_blades_demon_roll")
        and weapon_is_stable and target_is_stable
    if longsword_iai_transition or dual_blades_mode_transition then reaction_to_run = reaction end
    local greatsword_charge_transition =
        GREAT_SWORD_TACKLE_REACTION[latched_reaction]
        and GREAT_SWORD_TACKLE_REACTION[reaction]
    if greatsword_charge_transition then

        reaction_to_run = reaction
    end
    local roar_override = roar_hit_pending
        and latched_reaction ~= nil
        and latched_reaction ~= "auto_iai"
        and weapon_is_stable
    local can_execute = roar_override
        or (latched_reaction == "foresight"
            and weapon_is_stable and target_is_stable and not longsword_iai_wait)
        or (latched_reaction == "auto_iai"
            and weapon_is_stable
            and target_is_stable
            and reaction == "auto_iai")
        or dual_blades_mode_transition
        or (greatsword_charge_transition
            and weapon_is_stable
            and target_is_stable)
        or (ROLL_REACTION[latched_reaction]
            and weapon_is_stable
            and target_is_stable
            and reaction == latched_reaction)

    if latched_weapon_type == CONFIG.bow_weapon_type then

        can_execute = can_execute and weapon_is_stable and target_is_stable
            and reaction == latched_reaction
    end

    if reaction_to_run == "foresight" then
        local hit_source = hit_source_pointer()
        local frames_since_hit = state.frame - state.last_hit_observed_frame

        local source_action = hit_source and lance_read_value(hit_source+0x6278,"int")
        if type(source_action) ~= "number" or source_action < 0 then source_action = nil end
        local changed_source_action = source_action ~= nil
            and state.last_foresight_source_action ~= nil
            and source_action ~= state.last_foresight_source_action
        local same_identified_hitbox = hit_source ~= nil
            and state.last_foresight_hit_source ~= nil
            and hit_source == state.last_foresight_hit_source and not changed_source_action
        local unidentified_continuation = hit_source == nil
            and state.has_foresight_hit
            and frames_since_hit <= CONFIG.foresight_quiet_frames
        local sustained_collision =
            same_identified_hitbox or unidentified_continuation
        state.has_foresight_hit = true
        state.last_hit_observed_frame = state.frame
        if hit_source ~= nil then
            state.last_foresight_hit_source = hit_source
            state.last_foresight_source_action = source_action
        end
        if sustained_collision then

            reset_hits()

            return
        end
    end

    local proc_meta = nil
    if latched_reaction == "auto_iai"
        and latched_weapon_type == CONFIG.longsword_weapon_type
    then
        proc_meta = last_hit_meta
    end

    reset_hits()
    set_invulnerable(false)
    state.armed_reaction = nil
    state.armed_action_id = nil
    state.armed_action_target = nil
    state.armed_weapon_type = nil

    if can_execute then

        local executed = run_reaction(reaction_to_run, latched_action_target,
            latched_weapon_type, snapshot.action_id)
        local track_proc = proc_meta or reaction_to_run == "auto_iai"
        local start_lvl, start_hp = nil, nil
        if track_proc then
            start_lvl, start_hp = read_ls_vitals(state.player)
        end
        if executed and reaction_to_run == "auto_iai"
            and latched_weapon_type == CONFIG.longsword_weapon_type
        then
            active_iai_track = create_iai_track(proc_meta, false, false, start_lvl, start_hp)
            prev_ls_was_auto_iai = false
        end
        if track_proc then
            iss_log("PROC", string.format(
                "frame=%d result=%s act=%s:%s lvl=%s hp=%s %s",
                state.frame,
                executed and "EXECUTED" or "DECLINED",
                tostring(snapshot.action_target),
                tostring(snapshot.action_id),
                tostring(start_lvl),
                format_hp(start_hp),
                format_hit_meta(proc_meta)))
        end
    elseif proc_meta then
        iss_log("PROC", string.format(
            "frame=%d result=BLOCKED_NOT_STANCE armed=%s:%s cur=%s:%s %s",
            state.frame,
            tostring(latched_action_target),
            tostring(latched_reaction),
            tostring(snapshot.action_target),
            tostring(snapshot.action_id),
            format_hit_meta(proc_meta)))
    end
end

function on_init()
    bow_defense.release("scene_changed")

    if not lance_memory.bootstrap() then
        notify("AutoDefenseR17: install this pack's LuaEngine.dll; memory reader unavailable.")
    end

    lance_reset()

    restore_roll_input()
    clear_armed(true)
    invalidate_pointers()
    reset_foresight_debounce()
    load_settings()
    state.enabled = CONFIG.enabled
    state.frame = 0
    state.fault_reported = false
    state.key_ctrl_1_down = false
    state.key_ctrl_2_down = false
    state.key_ctrl_3_down = false
    state.key_ctrl_4_down = false
    state.key_ctrl_5_down = false
    hit_count = 0
    hit_source = nil
    hit_invulnerable = false
    pending_hit_source = nil
    pending_hit_info = nil
    roar_hit_pending = false
    greatsword_prehit_armed = false
    remote_hunters = {}
    last_hit_meta = nil
    last_skip_log_frame = -100000
    last_skip_sig = nil
    last_seen_contact = nil
    active_iai_track = nil
    pending_immediate_proc_log = nil
    prev_ls_action_target = nil
    prev_ls_action_id = nil
    prev_ls_was_auto_iai = false
    local pre_hook_ok, pre_hook_error = pcall(
        InstallHook, PRE_HIT_HOOK_ADDRESS, AutoLS_PreHitHook)
    if not pre_hook_ok then
        notify("pre-hit hook failed: " .. tostring(pre_hook_error))
    end
    local damage_hook_ok, damage_hook_error = pcall(
        InstallHook, REAL_DAMAGE_HOOK_ADDRESS, AutoLS_RealDamageHook)
    if not damage_hook_ok then
        notify("damage hook failed: " .. tostring(damage_hook_error))
    end
    local forced_hook_ok, forced_hook_error = pcall(
        InstallHook, FORCED_DAMAGE_HOOK_ADDRESS, AutoLS_ForcedDamageHook)
    if not forced_hook_ok then
        notify("forced-damage hook failed: " .. tostring(forced_hook_error))
    end

    if type(io) == "table" and type(io.open) == "function" and type(os) == "table" and type(os.rename) == "function" then
        pcall(function()
            local f = io.open(ISS_LOG_PATH, "rb")
            if not f then return end
            local sz = f:seek("end")
            f:close()
            if type(sz) == "number" and sz > 2097152 then
                if type(os.remove) == "function" then os.remove(ISS_LOG_PATH .. ".old") end
                os.rename(ISS_LOG_PATH, ISS_LOG_PATH .. ".old")
            end
        end)
    end

    iss_log("INIT", string.format("long_sword=%s edition=%s version=%s",
        tostring(state.weapon_enabled[CONFIG.longsword_weapon_type] == true),
        tostring(CONFIG.edition),
        tostring(CONFIG.version)))

    if CONFIG.show_startup_message then
        notify("AutoLS World (Long Sword Auto-ISS Only - LEGIT): "
            .. (state.weapon_enabled[CONFIG.longsword_weapon_type] and "ON" or "OFF")
            .. " (Ctrl+1 to toggle)")
    end

end

function on_switch_scenes()
    bow_defense.release("scene_changed")

    lance_reset()

    restore_roll_input()
    clear_armed(true)
    invalidate_pointers()
    reset_foresight_debounce()
    pending_hit_source = nil
    pending_hit_info = nil
    remote_hunters = {}
    last_hit_meta = nil
    last_skip_log_frame = -100000
    last_skip_sig = nil
    last_seen_contact = nil
    active_iai_track = nil
    pending_immediate_proc_log = nil
    prev_ls_action_target = nil
    prev_ls_action_id = nil
    prev_ls_was_auto_iai = false
end

function on_time()
    local ok, err = pcall(tick)

    if not ok then

        state.enabled = false
        bow_defense.release("disabled")

        lance_reset()

        restore_roll_input()
        clear_armed(true)
        invalidate_pointers()
        reset_foresight_debounce()
        if not state.fault_reported then
            state.fault_reported = true
            notify("Auto-defense disabled for safety: " .. tostring(err))
        end

    end
end
