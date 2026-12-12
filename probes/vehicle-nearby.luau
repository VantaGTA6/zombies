-- Independent diagnostic based on the managed-array ABI described in
-- Kali's zombie mod (credited in probes/vehicle-targeting-1.0.2.1.md);
-- that source credits the layout to Kerosene / VISE.
-- One manual call; read-only; no traffic deletion or door changes.
local attempted=false
local function log(s: string) vise.log("[vehicle-access] NEARBY "..s) end
local function call(n: string,s: string,...) return pcall(vise.native.call,n,s,...) end
local function finite(n: any): boolean return type(n)=="number" and n==n and math.abs(n)<1000000 end
local function run()
    if attempted then log("already attempted; reload required"); return end
    local ok,ped=call("PLAYER::PLAYER_PED_ID","->h")
    if not ok or not vise.native.handle_valid(ped) then log("no player"); return end
    local pos,px,py,pz=call("ENTITY::GET_ENTITY_COORDS","h,b->v3",ped,true)
    if not pos or not (finite(px) and finite(py) and finite(pz)) then log("invalid player position"); return end
    if type(vise.memory)~="table" or type(vise.memory.read)~="function" then log("memory API unavailable"); return end
    attempted=true
    local dest=buffer.create(64)
    log("BEGIN h,buf->")
    local success,err=call("PED::GET_PED_NEARBY_VEHICLES","h,buf->",ped,dest)
    if not success then log("CALL ERROR "..tostring(err)); return end
    local address=buffer.readu32(dest,4)*4294967296+buffer.readu32(dest,0)
    if address<65536 or address>=140737488355328 or address%8~=0 then log("invalid array pointer"); return end
    local readable,header=pcall(vise.memory.read,address,0x30)
    if not readable or typeof(header)~="buffer" or buffer.len(header)<0x30 then log("array header unavailable"); return end
    local count=buffer.readu32(header,0x10)
    log("COUNT "..tostring(count))
    if count==0 or count>256 then log("empty or out of bounds; stopped"); return end
    local read_ok,items=pcall(vise.memory.read,address+0x28,count*16)
    if not read_ok or typeof(items)~="buffer" or buffer.len(items)<count*16 then log("array items unavailable"); return end
    local seen={}
    local nearest=math.huge
    local valid=0
    for index=0,count-1 do
        local h=buffer.readstring(items,index*16,16)
        if not seen[h] and vise.native.handle_valid(h) then
            seen[h]=true
            local a,exists=call("ENTITY::DOES_ENTITY_EXIST","h->b",h)
            if a and exists==true then
                local b,vehicle=call("ENTITY::IS_ENTITY_A_VEHICLE","h->b",h)
                if b and vehicle==true then
                    local c,x,y,z=call("ENTITY::GET_ENTITY_COORDS","h,b->v3",h,true)
                    if c and finite(x) and finite(y) and finite(z) then
                        local dx,dy,dz=x-px,y-py,z-pz
                        local distance=math.sqrt(dx*dx+dy*dy+dz*dz)
                        valid+=1
                        nearest=math.min(nearest,distance)
                        if distance<=10 then log(string.format("VEHICLE index=%d distance=%.2fm",index,distance)) end
                    end
                end
            end
        end
    end
    if valid>0 then log(string.format("DONE valid=%d nearest=%.2fm",valid,nearest)) else log("DONE valid=0") end
end
vise.on_tick(function(_dt: number)
    if vise.native.available() and vise.input.just_pressed(0x32) and not vise.input.is_down("CTRL") and not vise.input.is_down("SHIFT") and not vise.input.is_down("ALT") then run() end
end)
log("ready v0.1; key=2; read-only")
