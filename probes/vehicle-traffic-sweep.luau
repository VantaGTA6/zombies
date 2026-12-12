-- Traffic removal experiment, informed by Kali's zombie mod (credited in probes/vehicle-targeting-1.0.2.1.md).
-- 2: read-only classification. 8: remove ONE eligible occupied vehicle.
-- Never deletes pedestrians directly; no automatic deletion at this stage.
local clock=0
local next_at=0
local pending=nil
local disabled=false
local function log(s: string) vise.log("[vehicle-access] SWEEP "..s) end
local function call(n: string,s: string,...) return pcall(vise.native.call,n,s,...) end
local function finite(n: any): boolean return type(n)=="number" and n==n and math.abs(n)<1000000 end
local function valid(h: any): boolean return type(h)=="string" and vise.native.handle_valid(h) end
local function exists(h: any): boolean
    if not valid(h) then return false end
    local a,b=call("ENTITY::DOES_ENTITY_EXIST","h->b",h)
    return a and b==true
end
local function nearby(ped: string)
    local dest=buffer.create(64)
    local ok,err=call("PED::GET_PED_NEARBY_VEHICLES","h,buf->",ped,dest)
    if not ok then log("ARRAY ERROR "..tostring(err)); disabled=true; return nil end
    local addr=buffer.readu32(dest,4)*4294967296+buffer.readu32(dest,0)
    if addr<65536 or addr>=140737488355328 or addr%8~=0 then return nil end
    local a,h=pcall(vise.memory.read,addr,0x30)
    if not a or typeof(h)~="buffer" or buffer.len(h)<0x30 then return nil end
    local n=buffer.readu32(h,0x10)
    if n==0 then return {} end
    if n>256 then log("ARRAY count out of range"); return nil end
    local b,items=pcall(vise.memory.read,addr+0x28,n*16)
    if not b or typeof(items)~="buffer" or buffer.len(items)<n*16 then return nil end
    local out,seen={},{}
    for i=0,n-1 do
        local v=buffer.readstring(items,i*16,16)
        if valid(v) and not seen[v] then seen[v]=true; table.insert(out,v) end
    end
    return out
end
local function ambient_ped(p: string): boolean
    local a,isplayer=call("PED::IS_PED_A_PLAYER","h->b",p)
    local b,pop=call("ENTITY::GET_ENTITY_POPULATION_TYPE","h->u32",p)
    return a and isplayer==false and b and type(pop)=="number" and pop>=1 and pop<=6
end
local function classify(v: string,ped: string,mine: any,entering: any)
    if v==mine or v==entering then return "protected" end
    if not exists(v) then return "invalid" end
    local a,isveh=call("ENTITY::IS_ENTITY_A_VEHICLE","h->b",v)
    if not a or isveh~=true then return "invalid" end
    local b,pop=call("ENTITY::GET_ENTITY_POPULATION_TYPE","h->u32",v)
    if not b or type(pop)~="number" or pop<1 or pop>6 then return "protected" end
    local c,model=call("ENTITY::GET_ENTITY_MODEL","h->u64",v)
    if not c or model==nil then return "unknown" end
    local d,train=call("VEHICLE::IS_THIS_MODEL_A_TRAIN","u64->b",model)
    local e,class=call("VEHICLE::GET_VEHICLE_CLASS","h->u32",v)
    if not d or not e or type(class)~="number" or train~=false or class==21 then return "protected" end
    local f,driver=call("VEHICLE::GET_PED_IN_VEHICLE_SEAT","h,i32->h",v,-1)
    if not f then return "unknown" end
    if not valid(driver) then return "empty" end
    if not exists(driver) or driver==ped or not ambient_ped(driver) then return "protected" end
    local g,seats=call("VEHICLE::GET_VEHICLE_MODEL_NUMBER_OF_SEATS","u64->i32",model)
    if not g or type(seats)~="number" or seats<1 or seats>16 or seats%1~=0 then return "unknown" end
    for i=0,seats-2 do
        local q,occ=call("VEHICLE::GET_PED_IN_VEHICLE_SEAT","h,i32->h",v,i)
        if not q then return "unknown" end
        if valid(occ) and (not exists(occ) or occ==ped or not ambient_ped(occ)) then return "protected" end
    end
    return "eligible"
end
local function run(remove: boolean)
    if disabled or pending~=nil or clock<next_at then return end
    next_at=clock+1
    local a,ped=call("PLAYER::PLAYER_PED_ID","->h")
    if not a or not exists(ped) then log("NO PLAYER"); return end
    local b,mine=call("PED::GET_VEHICLE_PED_IS_USING","h,b->h",ped,false)
    local c,entering=call("PED::GET_VEHICLE_PED_IS_ENTERING","h,b->h",ped,false)
    if not b or not c then log("PLAYER VEHICLE QUERY ERROR"); return end
    local ok,px,py,pz=call("ENTITY::GET_ENTITY_COORDS","h,b->v3",ped,true)
    if not ok or not (finite(px) and finite(py) and finite(pz)) then return end
    log(if remove then "MANUAL DELETE BEGIN" else "PREVIEW BEGIN")
    local list=nearby(ped)
    if list==nil then log("ARRAY unavailable; no deletion"); return end
    local counts={eligible=0,empty=0,protected=0,unknown=0,invalid=0}
    local target=nil
    local best=math.huge
    for _,v in ipairs(list) do
        local status=classify(v,ped,mine,entering)
        counts[status]+=1
        if status=="eligible" then
            local q,x,y,z=call("ENTITY::GET_ENTITY_COORDS","h,b->v3",v,true)
            if q and finite(x) and finite(y) and finite(z) then
                local dx,dy,dz=x-px,y-py,z-pz
                local dist=math.sqrt(dx*dx+dy*dy+dz*dz)
                if dist<best then target=v; best=dist end
            end
        end
    end
    log(string.format("SCAN total=%d eligible=%d empty=%d protected=%d unknown=%d invalid=%d",#list,counts.eligible,counts.empty,counts.protected,counts.unknown,counts.invalid))
    if target==nil then log("NO ELIGIBLE VEHICLE"); return end
    log(string.format("NEAREST NPC VEHICLE %.2fm",best))
    if not remove then return end
    if best>45 or best<3 then log("SKIP distance outside 3-45m"); return end
    if classify(target,ped,mine,entering)~="eligible" then log("RECHECK FAILED"); return end
    log("DELETE BEGIN one vehicle")
    local own,err=call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY","h,b,b->",target,true,true)
    if not own then log("CLAIM ERROR "..tostring(err)); disabled=true; return end
    local ref=buffer.create(16)
    buffer.writestring(ref,0,target)
    local del,why=call("VEHICLE::DELETE_VEHICLE","buf->",ref)
    if not del then log("DELETE ERROR "..tostring(why)); disabled=true; return end
    pending={h=target,at=clock+0.25}
    log("DELETE RETURNED; awaiting existence check")
end
vise.on_tick(function(dt: number)
    clock+=dt
    if pending and clock>=pending.at then
        local a,b=call("ENTITY::DOES_ENTITY_EXIST","h->b",pending.h)
        if a and b==false then log("DELETE CONFIRMED")
        else log("DELETE NOT CONFIRMED; stopped"); disabled=true end
        pending=nil
    end
    if not vise.native.available() or vise.input.is_down("CTRL") or vise.input.is_down("SHIFT") or vise.input.is_down("ALT") then return end
    if vise.input.just_pressed(0x32) then run(false)
    elseif vise.input.just_pressed(0x38) then run(true) end
end)
log("ready v0.2; 2=preview 8=manual one-vehicle removal")
