do
local TaskManager={}
local epoch,alive,serial=0,false,0
local records={}
local logger
function TaskManager:Init(all)
    epoch=epoch+1;alive=true;records={};logger=all.RuntimeLog
    taskScope=self:Scope("CoreServices")
end
local function schedule(name,mode,seconds,fn,...)
    if not alive then return nil end
    -- Preserve native coroutine semantics; all known feature workers pass functions.
    if type(fn)=="thread" then
        if mode=="delay" then return rawTask.delay(seconds,fn,...) end
        if mode=="defer" then return rawTask.defer(fn,...) end
        return rawTask.spawn(fn,...)
    end
    if type(fn)~="function" then error("TaskManager expected a function or thread",2) end
    serial=serial+1
    local id,token=serial,epoch
    local args=table.pack(...)
    records[id]={name=name,phase="QUEUED",started=os.clock()}
    local function execute()
        if token~=epoch or not alive then return end
        records[id].phase="RUNNING"
        local ok,err=xpcall(function() fn(table.unpack(args,1,args.n)) end,debug.traceback)
        if token==epoch then
            records[id]=nil
            if not ok and logger then pcall(logger.Write,logger,"ERROR","TaskManager",tostring(name)..": "..tostring(err)) end
        end
    end
    if mode=="delay" then return rawTask.delay(seconds,execute) end
    if mode=="defer" then return rawTask.defer(execute) end
    return rawTask.spawn(execute)
end
function TaskManager:Spawn(name,fn,...) return schedule(name,"spawn",0,fn,...) end
function TaskManager:Delay(name,seconds,fn,...) return schedule(name,"delay",math.max(0,tonumber(seconds) or 0),fn,...) end
function TaskManager:Defer(name,fn,...) return schedule(name,"defer",0,fn,...) end
function TaskManager:Scope(name)
    local token=epoch
    return {
        spawn=function(fn,...) if token==epoch then return self:Spawn(name,fn,...) end end,
        delay=function(seconds,fn,...) if token==epoch then return self:Delay(name,seconds,fn,...) end end,
        defer=function(fn,...) if token==epoch then return self:Defer(name,fn,...) end end,
    }
end
function TaskManager:GetStats()
    local queued,running=0,0
    local byModule={}
    for _,record in pairs(records) do
        if record.phase=="QUEUED" then queued=queued+1 else running=running+1 end
        local name=record.name or "Unknown"
        byModule[name]=(byModule[name] or 0)+1
    end
    return {queued=queued,running=running,total=queued+running,byModule=byModule}
end
function TaskManager:Destroy()
    -- Do not kill in-flight transactions; their module guards/Destroy own cleanup.
    alive=false;epoch=epoch+1;records={};logger=nil
end
Bundle.TaskManager=TaskManager
end

return Bundle
