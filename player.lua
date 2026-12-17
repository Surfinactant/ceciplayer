-- CC:Tweaked colour video player. Run with a raw manifest URL.
local manifestURL, controls = ...
if type(controls) ~= "table" then controls = nil end
local paused, lost = nil, 0
local function now()
    return (paused or os.epoch("utc")) - lost
end
local function waitUntil(deadline)
    repeat
        sleep(math.max(0, (deadline - now()) / 1000))
        while paused do os.pullEvent("ceciplayer_resume") end
    until now() >= deadline
end
local baseURL = type(manifestURL) == "string"
    and manifestURL:match("^(https://.+/)manifest%.json$")

if not baseURL then
    error("Usage: player <HTTPS manifest.json URL>", 0)
end

local function download(url, timeout)
    if not http or not http.get then
        error("This server has disabled the CC HTTP API.", 0)
    end
    local response, reason, failed
    if timeout then
        response, reason, failed = http.get { url = url, binary = true, timeout = timeout }
    else
        response, reason, failed = http.get(url, nil, true)
    end
    if not response then
        if failed then failed.close() end
        error("Cannot download " .. url .. ": " .. tostring(reason), 0)
    end
    local ok, body = pcall(response.readAll)
    response.close()
    if not ok then error(body, 0) end
    if not body then error("Empty response from " .. url, 0) end
    return body
end

local function integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum
        and value <= maximum and value % 1 == 0
end

local manifest = textutils.unserialiseJSON(download(manifestURL))
if type(manifest) ~= "table" or manifest.version ~= 1
    or not integer(manifest.columns, 2, 164)
    or not integer(manifest.rows, 2, 81)
    or (manifest.fps ~= 5 and manifest.fps ~= 10 and manifest.fps ~= 20)
    or (manifest.palette ~= "standard" and manifest.palette ~= "adaptive")
    or type(manifest.chunks) ~= "table" or #manifest.chunks == 0 then
    error("Invalid or unsupported video manifest.", 0)
end
for _, chunk in ipairs(manifest.chunks) do
    if type(chunk) ~= "table" or type(chunk.file) ~= "string"
        or not chunk.file:match("^frames/%d+%.bin$")
        or not integer(chunk.frames, 1, manifest.fps * 5) then
        error("Invalid frame chunk in manifest.", 0)
    end
end

local monitor = peripheral.find("monitor", function(_, device)
    return device.isColor()
end)
if not monitor then error("Connect an Advanced Monitor to this computer.", 0) end

local columns, rows = manifest.columns, manifest.rows
local adaptive = manifest.palette == "adaptive"
local headerSize = adaptive and 48 or 0
local oldScale = monitor.getTextScale()
local oldForeground, oldBackground = monitor.getTextColor(), monitor.getBackgroundColor()
local oldPalette = {}
for index = 0, 15 do
    oldPalette[index] = { monitor.getPaletteColor(2 ^ index) }
end
local standard = {
    0xf0f0f0, 0xf2b233, 0xe57fd8, 0x99b2f2, 0xdede6c, 0x7fcc19, 0xf2b2cc, 0x4c4c4c,
    0x999999, 0x4c99b2, 0xb266e5, 0x3366cc, 0x7f664c, 0x57a64e, 0xcc4c4c, 0x111111,
}

local glyphs, foregrounds, backgrounds = {}, {}, {}
for index = 0, 31 do glyphs[index] = string.char(128 + index) end
for index = 0, 255 do
    foregrounds[index] = ("%x"):format(math.floor(index / 16))
    backgrounds[index] = ("%x"):format(index % 16)
end

local function fetch(index)
    local chunk = manifest.chunks[index]
    local bytes = download(baseURL .. chunk.file)
    if #bytes ~= headerSize + columns * rows * 2 * chunk.frames then
        error("Invalid size for " .. chunk.file, 0)
    end
    return bytes
end

local activeSpeaker
local function prepareAudio()
    local chunks = type(manifest.audio) == "table" and manifest.audio.dfpwm
    if type(chunks) ~= "table" or #chunks == 0 then return end
    local speaker = peripheral.find("speaker", function(_, device)
        return type(device.playAudio) == "function"
    end)
    if not speaker then
        print("No speaker with playAudio. Playing video only.")
        return
    end
    local speakerName = peripheral.getName(speaker)
    local decode = require("cc.audio.dfpwm").make_decoder()

    local function samplesFor(chunk)
        if type(chunk) ~= "table" or type(chunk.file) ~= "string"
            or not chunk.file:match("^audio/%d+%.dfpwm$")
            or not integer(chunk.bytes, 1, 15000) then
            error("Invalid audio chunk in manifest.", 0)
        end
        local bytes = download(baseURL .. chunk.file, 5)
        if #bytes ~= chunk.bytes then error("Invalid size for " .. chunk.file, 0) end
        return decode(bytes)
    end

    local first = samplesFor(chunks[1])
    return function()
        if not speaker.playAudio(first) then
            error("Speaker rejected the first audio buffer.", 0)
        end
        first = nil
        activeSpeaker = speaker
        for index = 2, #chunks do
            local samples = samplesFor(chunks[index])
            if not speaker.playAudio(samples) then
                local timeout = os.startTimer(5)
                while true do
                    local event, id = os.pullEvent()
                    if event == "speaker_audio_empty" and id == speakerName
                        and speaker.playAudio(samples) then
                        os.cancelTimer(timeout)
                        break
                    end
                    if (event == "timer" and id == timeout)
                        or (event == "peripheral_detach" and id == speakerName) then
                        os.cancelTimer(timeout)
                        error("Speaker stopped accepting audio.", 0)
                    end
                end
            end
        end
    end
end

local function audioFailure(reason)
    if reason == "Terminated" then error(reason, 0) end
    print("Audio unavailable. Playing video only.")
    print(tostring(reason))
end

local function prepareNoteblock()
    if manifest.audio.noteblock ~= "notes.json" then error("Invalid noteblock filename.", 0) end
    local speaker = (controls and controls.cinema) or peripheral.find("speaker", function(_, device)
        return type(device.playNote) == "function"
    end)
    if not speaker then
        print("No speaker with playNote. Playing video only.")
        return
    end
    local score = textutils.unserialiseJSON(download(baseURL .. "notes.json", 5))
    if type(score) ~= "table" or (score.version ~= 1 and score.version ~= 2)
        or type(score.notes) ~= "table" then
        error("Invalid noteblock score.", 0)
    end
    local totalTicks = 0
    for _, chunk in ipairs(manifest.chunks) do
        totalTicks = totalTicks + chunk.frames * (20 / manifest.fps)
    end
    local allowed = {bass=true, guitar=true, harp=true, flute=true, bell=true,
                     basedrum=true, snare=true, hat=true}
    local previousTick, simultaneous = -1, 0
    local legacy = score.version == 1
    local notes = legacy and {} or score.notes
    for i, note in ipairs(score.notes) do
        if type(note) ~= "table" or not integer(note[1], math.max(0, previousTick), totalTicks - 1) then
            error("Invalid noteblock note.", 0)
        end
        simultaneous = note[1] == previousTick and simultaneous + 1 or 1
        local instrument, pitch, volume = "harp", note[2], 0.8
        if not legacy then instrument, pitch, volume = note[2], note[3], note[4] end
        if simultaneous > (legacy and 1 or 6) or not allowed[instrument]
            or not integer(pitch, 0, 24)
            or type(volume) ~= "number" or not (volume > 0 and volume <= 1) then
            error("Invalid noteblock note.", 0)
        end
        if legacy then notes[i] = {note[1], instrument, pitch, volume} end
        previousTick = note[1]
    end
    local index = 1
    local enabled, warned = true, false
    return function(firstTick, endTick, startTime)
        if not enabled then return end
        local note = notes[index]
        while note and note[1] < endTick do
            local target = (note[1] - firstTick) * 50 + startTime
            if paused or target > now() then waitUntil(target) end
            local ok, played = pcall(speaker.playNote, note[2], note[4], note[3])
            if not ok or (legacy and not played) then
                enabled = false
                audioFailure(ok and "Speaker rejected a note." or played)
                return
            elseif not played and not warned then
                print("Speaker rejected a note. Skipping rejected notes.")
                warned = true
            end
            index = index + 1
            note = notes[index]
        end
    end
end

local function fitMonitor()
    for halfSteps = 10, 1, -1 do
        monitor.setTextScale(halfSteps / 2)
        local width, height = monitor.getSize()
        if width >= columns and height >= rows then return end
    end
    local width, height = monitor.getSize()
    error(("Monitor is %dx%d at maximum resolution. Video needs %dx%d cells.")
        :format(width, height, columns, rows), 0)
end

local previousRows, characters, foreground, background = {}, {}, {}, {}
local function renderChunk(bytes, frames, startTime)
    if adaptive then
        for index = 0, 15 do
            local red, green, blue = bytes:byte(index * 3 + 1, index * 3 + 3)
            monitor.setPaletteColor(2 ^ index, red * 65536 + green * 256 + blue)
        end
    end
    local offset = headerSize + 1
    local rowBytes = columns * 2
    local frameTime = 1 / manifest.fps
    local deadline = startTime
    for _ = 1, frames do
        for row = 1, rows do
            local packed = bytes:sub(offset, offset + rowBytes - 1)
            offset = offset + rowBytes
            if packed ~= previousRows[row] then
                previousRows[row] = packed
                for column = 1, columns do
                    local glyph, colour = packed:byte(2 * column - 1, 2 * column)
                    characters[column] = glyphs[glyph]
                    if not characters[column] then error("Invalid video glyph.", 0) end
                    foreground[column] = foregrounds[colour]
                    background[column] = backgrounds[colour]
                end
                monitor.setCursorPos(1, row)
                monitor.blit(table.concat(characters), table.concat(foreground),
                    table.concat(background))
            end
        end
        deadline = deadline + frameTime * 1000
        waitUntil(deadline)
    end
end

local function playVideo(current, notes)
    local firstTick = 0
    for index, chunk in ipairs(manifest.chunks) do
        local endTick = firstTick + chunk.frames * (20 / manifest.fps)
        local following
        while paused do os.pullEvent("ceciplayer_resume") end
        local startTime = now()
        local tasks = {function() renderChunk(current, chunk.frames, startTime) end}
        if notes then
            tasks[#tasks + 1] = function() notes(firstTick, endTick, startTime) end
        end
        if index < #manifest.chunks then
            tasks[#tasks + 1] = function() following = fetch(index + 1) end
        end
        if #tasks > 1 then
            parallel.waitForAll(table.unpack(tasks))
        else
            tasks[1]()
        end
        current, firstTick = following, endTick
    end
end

local monitorChanged = false
local function play()
    local current = fetch(1)
    monitorChanged = true
    fitMonitor()
    monitor.setBackgroundColor(colors.black)
    monitor.clear()
    if not adaptive then
        for index, rgb in ipairs(standard) do
            monitor.setPaletteColor(2 ^ (index - 1), rgb)
        end
    end

    local noteblock = type(manifest.audio) == "table" and manifest.audio.noteblock ~= nil
    local available, stream = pcall(noteblock and prepareNoteblock or prepareAudio)
    if not available then
        audioFailure(stream)
        stream = nil
    end
    if noteblock then
        playVideo(current, stream)
    elseif stream then
        parallel.waitForAll(
            function()
                local played, problem = pcall(stream)
                if not played then audioFailure(problem) end
            end,
            function() playVideo(current) end
        )
    else
        playVideo(current)
    end
end

local action
local function listen()
    local name = peripheral.getName(monitor)
    while true do
        local event, key, held = os.pullEvent()
        local touch = event == "monitor_touch" and key == name
        if event == "key" and not held and (key == keys.q or key == keys.n) then
            action = key == keys.q and "stop" or "next"
            return
        elseif touch or (event == "key" and not held and key == keys.space) then
            if manifest.audio and manifest.audio.dfpwm then
                print("No pause for DFPWM.")
            elseif paused then
                lost = lost + os.epoch("utc") - paused
                paused = nil
                os.queueEvent("ceciplayer_resume")
                print("Playing")
            else
                paused = os.epoch("utc")
                print("Paused")
            end
        end
    end
end
local function run()
    if controls then parallel.waitForAny(play, listen) else play() end
end
local ready, problem = pcall(run)
local function restoreMonitor()
    monitor.setTextScale(oldScale)
    for index = 0, 15 do
        monitor.setPaletteColor(2 ^ index, table.unpack(oldPalette[index]))
    end
    monitor.setTextColor(oldForeground)
    monitor.setBackgroundColor(oldBackground)
    monitor.clear()
end
if monitorChanged then
    local restored, restoreError = pcall(restoreMonitor)
    if ready and not restored then error(restoreError, 0) end
end
if not ready or action then
    if activeSpeaker and activeSpeaker.stop then pcall(activeSpeaker.stop) end
    if not ready then error(problem, 0) end
end
return action
