-- the names of the machine's input fields -> fields.txt
local o = io.open("fields.txt", "w")
for tag, port in pairs(manager.machine.ioport.ports) do for name, f in pairs(port.fields) do o:write(tag .. " | " .. name .. "\n") end end
o:close()
manager.machine:exit()
